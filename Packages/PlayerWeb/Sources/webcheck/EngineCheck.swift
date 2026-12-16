// La terza prova: il motore intero, con le due piastre, per i comandi che le pagine girano all'app. Stesse regole:
// niente si vede, niente si sente, e un deposito solo in memoria (mai quello dell'app, dove c'è l'accesso di chi la usa).
//
//   webcheck --engine
//
// Fa i tre passaggi da un brano all'altro (dissolvenza, salto, fine senza dissolvenza) e scrive quali comandi sono
// arrivati all'app e quando. Una «pausa» arrivata da sola subito dopo un passaggio è il difetto delle pause a caso:
// col motore giusto non arriva mai, e quelle che la pagina spenta manda si leggono come «scartato» nel registro
// (`/usr/bin/log stream --predicate 'subsystem == "com.carpa.wavo"'`). Alla fine il controllo al contrario: un tasto
// premuto davvero sulla piastra che suona deve arrivare, uno sulla piastra spenta no.

#if os(macOS)
import AppKit
import WebKit
import PlayerWeb

@MainActor
enum EngineCheck {
    static func run(videos: [String], singleDeck: Bool = false) async -> [String: Any] {
        var facts: [String: Any] = [:]
        let rules = FileManager.default.temporaryDirectory.appendingPathComponent("webcheck-rules-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rules) }
        let engine = WebEngine(store: .nonPersistent, settings: WebEngine.Settings(crossfadeSeconds: 6, smartCrossfade: false, singleDeck: singleDeck),
                               deck: WebDeck.Configuration(silent: true, ruleListDirectory: rules))
        defer { engine.invalidate() }

        let start = WebClock.now()
        func at() -> Double { ((WebClock.now() - start) * 10).rounded() / 10 }
        var timeline: [[String: Any]] = []
        var commands: [(t: Double, what: String)] = []
        var queue = videos.enumerated().map { WebItem(id: "brano\($0.offset)", videoID: $0.element) }
        let first = queue.removeFirst()
        engine.onRemoteCommand = { command in
            commands.append((WebClock.now(), "\(command)"))
            timeline.append(["a": at(), "comando": "\(command)"])
        }
        engine.onNeedsNext = {
            guard !queue.isEmpty else { return }
            let next = queue.removeFirst()
            timeline.append(["a": at(), "prepara": next.id])
            engine.prepareNext(next)
        }
        engine.onTransition = { old, new in timeline.append(["a": at(), "passaggio": "\(old?.id ?? "-") -> \(new.id)"]) }
        engine.onItemEnded = { item in timeline.append(["a": at(), "finito": item.id]) }

        await engine.warmUp()
        await engine.load(first, autoplay: true)
        timeline.append(["a": at(), "stato": "\(engine.state)"])
        guard engine.state == .playing || engine.state == .adPlaying else { facts["timeline"] = timeline; return facts }
        _ = await waitFor(6) { engine.position > 2 && engine.duration > 40 }

        // 1. dissolvenza di 6 secondi, come nell'app: si salta vicino alla fine e si lascia sfumare
        engine.seek(to: engine.duration - 22)
        _ = await waitFor(40) { engine.current?.id != first.id }
        // la piastra di prima si spegne a fine dissolvenza: si aspetta che sia spenta e un po' oltre
        await pause(9)
        timeline.append(["a": at(), "dopoDissolvenza": "\(engine.state)", "posizione": round(engine.position)])

        // 2. salto: la piastra che suonava si spegne 0,2 secondi dopo, ancora piena
        let beforeSkip = engine.current?.id
        engine.skipToPrepared()
        _ = await waitFor(20) { engine.current?.id != beforeSkip && engine.state == .playing }
        await pause(4)
        timeline.append(["a": at(), "dopoSalto": "\(engine.state)", "posizione": round(engine.position)])

        // 3. senza dissolvenza: il brano finisce e parte quello preparato
        engine.settings.crossfadeSeconds = 0
        _ = await waitFor(6) { engine.duration > 40 }
        let beforeEnd = engine.current?.id
        engine.seek(to: engine.duration - 16)
        _ = await waitFor(40) { engine.current?.id != beforeEnd }
        await pause(5)
        timeline.append(["a": at(), "dopoFine": "\(engine.state)", "posizione": round(engine.position)])

        // nessuno ha premuto niente: ogni comando arrivato fin qui è arrivato da solo
        let spontaneous = commands.map(\.what)
        facts["comandiArrivatiDaSoli"] = spontaneous
        facts["suonaAncora"] = engine.state == .playing

        // 4. il controllo al contrario: un tasto vero sulla piastra che suona arriva, sulla piastra spenta no
        var control: [[String: Any]] = []
        for deck in engine.decks {
            let before = commands.count
            _ = try? await deck.webView.callAsyncJavaScript("document.dispatchEvent(new CustomEvent('__wavoremote', { detail: 'pause' })); return true",
                                                            arguments: [:], in: nil, contentWorld: .page)
            await pause(0.6)
            control.append(["piastra": deck.name, "stato": "\(deck.state)", "pausaArrivata": commands.count > before])
        }
        facts["tastoPremuto"] = control
        facts["timeline"] = timeline
        engine.stop()
        await pause(0.5)
        return facts
    }

    /// `webcheck --engine-fail`: il brano finisce mentre quello preparato sta ancora caricando, e poi quello preparato
    /// non si può suonare (un id che non esiste). Prima il motore restava «in caricamento» per sempre: il brano dopo
    /// ancora si caricava in pausa e nessuno lo faceva partire, la musica si fermava senza un avviso. Giusto è che il
    /// motore dica «finito», come quando non c'è niente di pronto, così l'app passa al brano dopo.
    static func runFailure(videos: [String]) async -> [String: Any] {
        var facts: [String: Any] = [:]
        let rules = FileManager.default.temporaryDirectory.appendingPathComponent("webcheck-rules-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rules) }
        let engine = WebEngine(store: .nonPersistent, settings: WebEngine.Settings(crossfadeSeconds: 0, smartCrossfade: false),
                               deck: WebDeck.Configuration(silent: true, ruleListDirectory: rules))
        defer { engine.invalidate() }
        let start = WebClock.now()
        func at() -> Double { ((WebClock.now() - start) * 10).rounded() / 10 }
        var timeline: [[String: Any]] = []
        let first = WebItem(id: "primo", videoID: videos[0])
        let broken = WebItem(id: "rotto", videoID: "zzzzzzzzzz0")
        let after = WebItem(id: "dopo", videoID: videos[1])
        var ended: [String] = []
        // come l'app: chi chiede il prossimo non risponde (lo si prepara a mano), chi è rifiutato lascia il posto al dopo
        engine.onNeedsNext = { timeline.append(["a": at(), "chiedeIlProssimo": true]) }
        engine.onPrepareFailed = { item, state in
            timeline.append(["a": at(), "rifiutato": item.id, "perche": "\(state)", "statoMotore": "\(engine.state)"])
            if item.id == broken.id { engine.prepareNext(after) }
        }
        engine.onTransition = { old, new in timeline.append(["a": at(), "passaggio": "\(old?.id ?? "-") -> \(new.id)"]) }
        engine.onItemEnded = { item in ended.append(item.id); timeline.append(["a": at(), "finito": item.id, "statoMotore": "\(engine.state)"]) }

        await engine.warmUp()
        await engine.load(first, autoplay: true)
        guard engine.state == .playing || engine.state == .adPlaying else {
            facts["partito"] = "\(engine.state)"; facts["timeline"] = timeline; return facts
        }
        _ = await waitFor(8) { engine.position > 2 && engine.duration > 40 }
        // il prossimo preparato presto (lontano dalla fine resta in attesa, non carica), poi un salto agli ultimi istanti:
        // il brano finisce e solo allora l'altro comincia a caricare, e si rompe
        engine.prepareNext(broken)
        timeline.append(["a": at(), "preparato": broken.id])
        await pause(0.5)
        engine.seek(to: engine.duration - 0.3)
        _ = await waitFor(40) { ended.contains(first.id) || engine.current?.id == after.id }
        await pause(3)
        facts["finitoDetto"] = ended.contains(first.id)
        facts["statoAllaFine"] = "\(engine.state)"
        facts["correnteAllaFine"] = engine.current?.id ?? "-"
        // bloccato vuol dire: nessun «finito», niente passaggio, e il motore ancora in caricamento
        facts["bloccato"] = !ended.contains(first.id) && engine.current?.id == first.id && engine.state == .loading
        facts["timeline"] = timeline
        engine.stop()
        await pause(0.5)
        return facts
    }

    static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    static func round(_ x: Double) -> Double { (x * 10).rounded() / 10 }

    static func waitFor(_ timeout: Double, _ done: () -> Bool) async -> Bool {
        let end = WebClock.now() + timeout
        while WebClock.now() < end {
            if done() { return true }
            await pause(0.1)
        }
        return done()
    }
}
#endif
