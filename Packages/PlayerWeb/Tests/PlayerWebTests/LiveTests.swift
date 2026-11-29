// Le prove dal vivo: girano solo con LIVE=1, perché aprono il sito vero.
//
// Regole: niente si vede (finestre fuori schermo, trasparenti, mai attivate, niente icona nel Dock), niente si sente
// (l'uscita è a -100 dB, o dentro un guadagno a zero quando c'è il grafo), poca rete (due caricamenti del sito,
// quattro ricerche, una trentina di secondi di ascolto in tutto) e il processo esce da solo.
//
//   LIVE=1 swift test --filter Live

#if os(macOS)
import Testing
import Foundation
import AppKit
import WebKit
import PlayerModels
@testable import PlayerWeb

/// La cartella di lavoro delle prove dal vivo: si cancella all'uscita del processo, comunque esca.
nonisolated(unsafe) private var liveScratchPath = ""

/// Fuori da ogni attore: all'uscita la chiama il sistema, da un filo qualunque.
private func removeLiveScratch() {
    if !liveScratchPath.isEmpty { try? FileManager.default.removeItem(atPath: liveScratchPath) }
}

@MainActor
enum Live {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["LIVE"] == "1"
    static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("playerweb-live-\(ProcessInfo.processInfo.processIdentifier)")
    private static var shared: WebEngine?
    private static var ready = false

    static let bohemian = WebItem(id: "a", videoID: "BSTsnWoslP4", durationHint: 354, albumID: "opera")
    static let breakFree = WebItem(id: "b", videoID: "xQQxllqJXLc", durationHint: 223, albumID: "works")
    static let pressure = WebItem(id: "c", videoID: "BaxnrepwXck", durationHint: 249, albumID: "hot")

    static func prepare() {
        guard !ready else { return }
        ready = true
        // niente icona nel Dock, niente attivazione
        NSApplication.shared.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let path = scratch.path
        liveScratchPath = path
        atexit(removeLiveScratch)
        // qualunque cosa succeda, dopo quattro minuti il processo esce e non lascia niente acceso
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) {
            try? FileManager.default.removeItem(atPath: path)
            print("LIVE tempo scaduto: esco")
            exit(3)
        }
    }

    static func engine() -> WebEngine {
        prepare()
        if let shared { return shared }
        let engine = WebEngine(store: .nonPersistent, deck: WebDeck.Configuration(blockAds: true, silent: true, ruleListDirectory: scratch.appendingPathComponent("rules")))
        shared = engine
        return engine
    }

    static func say(_ text: String) { print("LIVE " + text) }

    static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    static func wait(_ timeout: Double, every: Double = 0.05, _ done: () -> Bool) async -> Bool {
        let end = WebClock.now() + timeout
        while WebClock.now() < end {
            if done() { return true }
            await pause(every)
        }
        return done()
    }

    static func ms(_ seconds: Double?) -> String { seconds.map { String(format: "%.0f ms", $0 * 1000) } ?? "n/d" }

    /// Il volume vero dell'elemento, riportato alla scala normale (le prove lo tengono a -100 dB).
    static func applied(_ deck: WebDeck) async -> (volume: Double, paused: Bool, muted: Bool, time: Double) {
        let d = await deck.diagnostics()
        let sound = d["sound"] as? [String: Any] ?? [:]
        let volume = (sound["elementVolume"] as? Double ?? 0) / WebDeck.silentScale
        return (volume, d["paused"] as? Bool ?? true, d["muted"] as? Bool ?? false, d["t"] as? Double ?? 0)
    }
}

@Suite(.serialized, .enabled(if: Live.enabled))
@MainActor
struct LiveTests {
    // MARK: Ricerca

    @Test func ricercaERisoluzione() async throws {
        let engine = Live.engine()
        let source = YouTubeMusicSource(transport: engine, cacheDirectory: Live.scratch.appendingPathComponent("cache"))
        let t0 = WebClock.now()
        let found = try await source.search("Queen Bohemian Rhapsody", limit: 5)
        Live.say("ricerca: \(found.count) brani in \(Live.ms(WebClock.now() - t0)) (sito compreso); primo: \(found.first?.title ?? "?") di \(found.first?.artistLine ?? "?")")
        #expect(found.count == 5)
        let first = try #require(found.first)
        #expect(first.title.localizedCaseInsensitiveContains("Bohemian Rhapsody"))
        #expect(first.artistLine.localizedCaseInsensitiveContains("Queen"))
        #expect(first.key.hasPrefix("yt:") && first.refs["youtube"] != nil)
        #expect(abs((first.durationMs ?? 0) - 355_000) < 4_000)

        let wanted: [(String, String, Int)] = [("Bohemian Rhapsody - Remastered 2011", "Queen", 354_000), ("Billie Jean", "Michael Jackson", 294_000),
                                               ("Smells Like Teen Spirit", "Nirvana", 301_000)]
        for (title, artist, ms) in wanted {
            let track = Track(key: TrackKey.hashed(title: title, artist: artist, durationMs: ms), title: title, artists: [ArtistRef(name: artist)], durationMs: ms)
            let t = WebClock.now()
            let playable = try await source.resolve(track)
            Live.say("risolto «\(title)» di \(artist): \(playable?.url.absoluteString ?? "niente") durata \(playable?.durationMs ?? 0) ms in \(Live.ms(WebClock.now() - t))")
            let hit = try #require(playable)
            #expect(hit.sourceID == "youtube")
            #expect(WebSite.videoID(from: hit.url) != nil)
            #expect(abs((hit.durationMs ?? 0) - ms) <= 3_000)
        }
        // la seconda volta viene dalla memoria: nessuna richiesta, quindi subito
        let again = WebClock.now()
        let track = Track(key: TrackKey.hashed(title: "Billie Jean", artist: "Michael Jackson", durationMs: 294_000), title: "Billie Jean",
                          artists: [ArtistRef(name: "Michael Jackson")], durationMs: 294_000)
        #expect(try await source.resolve(track) != nil)
        #expect(WebClock.now() - again < 0.2)
        #expect(engine.isSignedIn == false)
    }

    // MARK: Una piastra

    @Test func unaPiastraSuonaSiFermaESalta() async throws {
        let engine = Live.engine()
        engine.stop()
        let deck = engine.decks[0]
        var t = WebClock.now()
        #expect(await deck.warmUp())
        Live.say("sito pronto in \(Live.ms(WebClock.now() - t)) (zero se era già caldo)")

        var updates: [WebPosition] = []
        let stream = deck.events()
        let listener = Task { @MainActor in
            for await event in stream { if case .position(let p) = event { updates.append(p) } }
        }
        defer { listener.cancel() }

        t = WebClock.now()
        let state = await deck.load(videoID: Live.bohemian.videoID, autoplay: true)
        Live.say("da load al primo audio: \(Live.ms(deck.timings.loadToFirstAudio)) (stato \(state))")
        #expect(state == .playing)
        let first = try #require(deck.timings.loadToFirstAudio)
        #expect(first < 5)

        updates.removeAll()
        let from = deck.position.position()
        await Live.pause(5)
        let to = deck.position.position()
        let ticks = updates.filter { $0.rate > 0 }
        Live.say("in 5 s la posizione va da \(String(format: "%.2f", from)) a \(String(format: "%.2f", to)); \(ticks.count) aggiornamenti (\(String(format: "%.1f", Double(ticks.count) / 5)) al secondo); durata \(deck.position.duration); volume percepito \(deck.loudnessLUFS.map { String(format: "%.1f LUFS", $0) } ?? "n/d")")
        #expect(abs((to - from) - 5) < 0.6)
        #expect(ticks.count >= 14)
        #expect(zip(ticks, ticks.dropFirst()).allSatisfy { $0.hostTime <= $1.hostTime && $0.position <= $1.position + 0.01 })
        #expect(abs(deck.position.duration - 354) < 3)
        #expect(deck.loudnessLUFS != nil)
        let playing = await Live.applied(deck)
        // per il motore non è muto: è a volume pieno sulla scala delle prove
        #expect(!playing.paused && !playing.muted && abs(playing.volume - 1) < 0.01)

        deck.pause()
        await Live.pause(0.5)
        #expect(deck.state == .paused)
        let held = deck.position.position()
        await Live.pause(0.4)
        #expect(deck.position.position() == held)
        let paused = await Live.applied(deck)
        #expect(paused.paused && paused.volume == 0)

        deck.seek(to: 100)
        await Live.pause(0.8)
        #expect(deck.state == .paused)
        #expect(abs(deck.position.position() - 100) < 0.5)
        #expect(abs((await Live.applied(deck)).time - 100) < 0.5)

        deck.play()
        #expect(await Live.wait(3) { deck.state == .playing })
        Live.say("da play (in pausa, già caricato) all'audio: \(Live.ms(deck.timings.playToAudio))")
        await Live.pause(1.2)
        #expect(deck.position.position() > 100.7)

        deck.stop()
        await Live.pause(0.4)
        let stopped = await Live.applied(deck)
        #expect(deck.state == .idle)
        #expect(stopped.paused && stopped.volume == 0)
    }

    // MARK: Da un brano all'altro

    @Test func dissolvenzaIncrociata() async throws {
        let engine = Live.engine()
        engine.stop()
        engine.settings = WebEngine.Settings(crossfadeSeconds: 4, smartCrossfade: true)
        var transitions: [(String?, String)] = [], ended: [String] = []
        var asked = 0
        engine.onTransition = { transitions.append(($0?.id, $1.id)) }
        engine.onItemEnded = { ended.append($0.id) }
        engine.onNeedsNext = { asked += 1 }
        defer { engine.onTransition = nil; engine.onItemEnded = nil; engine.onNeedsNext = nil }

        await engine.load(Live.bohemian, autoplay: true)
        #expect(engine.state == .playing)
        #expect(asked == 1)
        #expect(await Live.wait(3) { engine.duration > 300 && engine.position > 0.2 })
        engine.seek(to: engine.duration - 9)
        engine.prepareNext(Live.breakFree)
        let old = engine.decks[0], new = engine.decks[1]

        // dieci campioni al secondo delle due piastre: guadagno chiesto, volume vero dell'elemento, se suona
        struct Sample { var at: Double; var a: Double; var b: Double; var appliedA: Double; var appliedB: Double; var playsA: Bool; var playsB: Bool }
        var samples: [Sample] = []
        let start = WebClock.now()
        while WebClock.now() - start < 16 {
            let a = await Live.applied(old), b = await Live.applied(new)
            samples.append(Sample(at: WebClock.now() - start, a: old.gain, b: new.gain, appliedA: a.volume, appliedB: b.volume, playsA: !a.paused, playsB: !b.paused))
            if engine.lastTransition?.kind == .crossfade, engine.current == Live.breakFree, samples.count > 10, WebClock.now() - start > 10 { break }
            await Live.pause(0.1)
        }
        let report = try #require(engine.lastTransition)
        let both = samples.filter { $0.playsA && $0.playsB && $0.appliedA > 0.02 && $0.appliedB > 0.02 }
        let overlap = (both.last?.at ?? 0) - (both.first?.at ?? 0)
        let power = both.map { $0.a * $0.a + $0.b * $0.b }
        Live.say("dissolvenza chiesta \(String(format: "%.2f", report.fadeSeconds)) s: sovrapposizione misurata sui timbri \(String(format: "%.2f", report.overlap ?? -1)) s, sui campioni \(String(format: "%.2f", overlap)) s; partenza del brano nuovo dopo \(Live.ms(report.startLatency)); potenza sommata fra \(String(format: "%.3f", power.min() ?? 0)) e \(String(format: "%.3f", power.max() ?? 0))")
        #expect(report.kind == .crossfade)
        #expect((report.overlap ?? 0) > 2.5)
        #expect(overlap > 2.5)
        // le due curve insieme tengono la potenza a uno (i campioni delle due piastre distano qualche millisecondo)
        #expect(power.allSatisfy { abs($0 - 1) < 0.1 })
        // il volume vero dell'elemento segue il guadagno chiesto
        #expect(both.allSatisfy { abs($0.appliedA - $0.a) < 0.12 && abs($0.appliedB - $0.b) < 0.12 })
        // la vecchia scende e la nuova sale, senza tornare indietro
        #expect(zip(both, both.dropFirst()).allSatisfy { $1.a <= $0.a + 1e-6 && $1.b >= $0.b - 1e-6 })
        #expect(engine.current == Live.breakFree)
        #expect(engine.state == .playing)
        #expect(transitions.map(\.1) == ["b"] && transitions.first?.0 == "a")
        #expect(ended == ["a"])
        #expect(asked == 2)
        let after = await Live.applied(old)
        #expect(after.paused && after.volume == 0)
        #expect(abs((await Live.applied(new)).volume - 1) < 0.01)
        engine.stop()
    }

    @Test func senzaDissolvenzaIlVuotoÈBreve() async throws {
        let engine = Live.engine()
        engine.stop()
        engine.settings = WebEngine.Settings(crossfadeSeconds: 0)
        var transitions: [String] = []
        engine.onTransition = { transitions.append($1.id) }
        defer { engine.onTransition = nil }

        await engine.load(Live.breakFree, autoplay: true)
        #expect(engine.state == .playing)
        #expect(await Live.wait(3) { engine.duration > 200 && engine.position > 0.2 })
        engine.seek(to: engine.duration - 4)
        engine.prepareNext(Live.pressure)
        #expect(await Live.wait(12) { engine.current == Live.pressure && engine.state == .playing && engine.lastTransition?.kind == .gapless })
        let report = try #require(engine.lastTransition)
        Live.say("senza dissolvenza: vuoto fra la fine e l'inizio \(Live.ms(report.gap)); dal comando all'audio \(Live.ms(report.startLatency))")
        #expect(report.kind == .gapless)
        let gap = try #require(report.gap)
        #expect(gap > -0.05 && gap < 1)
        await Live.pause(1)
        #expect(engine.position > 0.5)
        #expect(transitions == ["c"])

        // stesso album con la dissolvenza accesa: quella «intelligente» non incrocia
        engine.settings = WebEngine.Settings(crossfadeSeconds: 6, smartCrossfade: true)
        engine.prepareNext(WebItem(id: "d", videoID: Live.bohemian.videoID, durationHint: 354, albumID: "hot"))
        await Live.pause(0.3)
        #expect(engine.prepared?.id == "d")
        engine.stop()
        #expect(engine.state == .idle)
        #expect(engine.current == nil)
    }

    // MARK: Presenza

    @Test func laPaginaSaQuandoQualcunoHaUsatoIlComputer() async throws {
        let engine = Live.engine()
        engine.stop()
        let deck = engine.decks[0]
        #expect(await deck.warmUp())
        let before = WebPresence.secondsSinceInput
        defer { WebPresence.secondsSinceInput = before }
        func idleSeconds() async -> Double {
            let ms = try? await deck.webView.callAsyncJavaScript("return Date.now() - window._lact", arguments: [:], in: nil, contentWorld: .page)
            return ((ms as? Double) ?? (ms as? Int).map(Double.init) ?? -1) / 1000
        }
        func pretendPageIdle(_ seconds: Double) async {
            _ = try? await deck.webView.callAsyncJavaScript("window._lact = Date.now() - \(seconds * 1000); return 0;", arguments: [:], in: nil, contentWorld: .page)
        }

        // la pagina non vede nessuno da un'ora (oltre i 40 minuti il sito fermerebbe il brano); la persona ha usato il
        // computer due secondi fa: col brano il sito deve ricevere i due secondi
        await pretendPageIdle(3600)
        WebPresence.secondsSinceInput = { 2 }
        #expect(await deck.load(videoID: Live.pressure.videoID, autoplay: true) == .playing)
        let present = await idleSeconds()
        Live.say("presenza: la pagina crede che nessuno la usi da \(String(format: "%.1f", present)) s (prima un'ora)")
        #expect(present >= 0 && present < 10)

        // senza un dato vero la pagina resta com'è, e una persona lontana non la porta mai indietro
        await pretendPageIdle(3600)
        WebPresence.secondsSinceInput = { nil }
        deck.play()
        await Live.pause(0.5)
        #expect(await idleSeconds() > 3590)
        await pretendPageIdle(60)
        WebPresence.secondsSinceInput = { 7200 }
        deck.play()
        await Live.pause(0.5)
        let away = await idleSeconds()
        #expect(away > 59 && away < 70)
        deck.stop()
    }

    @Test func ilSistemaLeggeIlBranoDiAdessoEIlSitoNonLoCambia() async throws {
        let engine = Live.engine()
        engine.stop()
        let deck = engine.decks[0]
        #expect(await deck.warmUp())
        func title() async -> String {
            let v = try? await deck.webView.callAsyncJavaScript("return navigator.mediaSession.metadata ? navigator.mediaSession.metadata.title : ''",
                                                                arguments: [:], in: nil, contentWorld: .page)
            return (v as? String) ?? "?"
        }
        // un brano, con i nostri dati
        deck.setNowPlaying(WebNowPlaying(title: "Primo (nostro)", artist: "Artista uno", album: "Album"))
        #expect(await deck.load(videoID: Live.pressure.videoID, autoplay: true) == .playing)
        await Live.pause(2)
        let primo = await title()
        Live.say("metadati dopo il primo brano: \(primo)")
        #expect(primo == "Primo (nostro)")
        // il secondo si carica dal programma, come fa l'app: il sito non deve riportare quelli suoi né tenere quelli vecchi
        deck.setNowPlaying(WebNowPlaying(title: "Secondo (nostro)", artist: "Artista due"))
        #expect(await deck.load(videoID: Live.bohemian.videoID, autoplay: true) == .playing)
        await Live.pause(3)
        let secondo = await title()
        Live.say("metadati dopo il secondo brano: \(secondo)")
        #expect(secondo == "Secondo (nostro)")
        // una scrittura del sito (finge di essere lui) non passa
        _ = try? await deck.webView.callAsyncJavaScript("navigator.mediaSession.metadata = new MediaMetadata({ title: 'Del sito' }); return 0;",
                                                        arguments: [:], in: nil, contentWorld: .page)
        #expect(await title() == "Secondo (nostro)")
        // e senza dati non c'è niente
        deck.setNowPlaying(nil)
        await Live.pause(0.5)
        #expect(await title() == "")
        deck.stop()
    }

    // MARK: Pubblicità e rifiuti

    @Test func nessunaPubblicitàEVideoInesistente() async throws {
        let engine = Live.engine()
        engine.stop()
        let deck = engine.decks[1]
        var lines: [String] = []
        for item in [Live.pressure, Live.bohemian, Live.breakFree] {
            let state = await deck.load(videoID: item.videoID, autoplay: true)
            var adSamples = 0, samples = 0
            let end = WebClock.now() + 2.2
            while WebClock.now() < end {
                samples += 1
                if deck.isAdShowing || deck.state == .adPlaying { adSamples += 1 }
                await Live.pause(0.1)
            }
            lines.append("\(item.videoID): stato \(state), pubblicità annunciate \(deck.adsAnnounced.map(String.init) ?? "n/d"), campioni con pubblicità \(adSamples)/\(samples)")
            #expect(state == .playing)
            #expect(adSamples == 0)
            #expect(deck.adsAnnounced == false)
        }
        for line in lines { Live.say("pubblicità: " + line) }

        // un video che non esiste: il sito dice di no, e ci si ferma lì
        let refused = await deck.load(videoID: "aaaaaaaaaaa", autoplay: true)
        Live.say("video inesistente: \(refused)")
        guard case .blocked(let reason) = refused else {
            Issue.record("atteso un rifiuto, arrivato \(refused)")
            return
        }
        #expect(reason.kind == .unavailable)
        let after = await Live.applied(deck)
        #expect(after.paused && after.volume == 0)
        deck.stop()
    }

    // MARK: Il processo della pagina muore

    @Test func seIlProcessoDellaPaginaMuoreSiRiparte() async throws {
        let engine = Live.engine()
        engine.stop()
        let deck = engine.decks[0]
        // parte da metà brano: così si prova anche il punto di partenza
        let state = await deck.load(videoID: Live.bohemian.videoID, startAt: 30, autoplay: true)
        #expect(state == .playing)
        await Live.pause(1.2)
        #expect(deck.position.position() > 30.5)

        // solo nelle prove: il numero del processo della pagina, per chiuderlo di forza e per vedere quanta memoria tiene
        let pids = engine.decks.compactMap { ($0.webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value }.filter { $0 > 0 }
        for pid in pids {
            let ps = Process()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps")
            ps.arguments = ["-o", "rss=", "-p", "\(pid)"]
            let pipe = Pipe()
            ps.standardOutput = pipe
            try? ps.run()
            ps.waitUntilExit()
            let kb = Int(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            Live.say("memoria del processo della pagina \(pid): \(kb / 1024) MB")
        }
        let victim = try #require(pids.first)
        let before = deck.position.position()
        let killedAt = WebClock.now()
        kill(victim, SIGKILL)
        #expect(await Live.wait(20) { deck.recoveries == 1 && deck.state == .playing })
        Live.say("processo della pagina chiuso di forza: di nuovo in ascolto dopo \(Live.ms(WebClock.now() - killedAt)), a \(String(format: "%.1f", deck.position.position())) s (era a \(String(format: "%.1f", before)) s)")
        #expect(deck.recoveries == 1)
        #expect(deck.position.position() >= before - 1 && deck.position.position() < before + 6)
        deck.stop()
        await Live.pause(0.3)
        #expect((await Live.applied(deck)).paused)
    }

    // MARK: Il grafo, su un file (senza rete)

    @Test func ilGrafoSuUnElementoCheSuonaUnFile() async throws {
        Live.prepare()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        let world = WKContentWorld.world(name: "player-web-prova")
        // l'uscita del grafo è a zero e il volume dell'elemento a un millesimo: non si sente niente in nessun caso
        for source in ["window.__deckConfig = { sound: 'graph', quiet: 0, elementVolume: 0.001 };", WebDeck.resource("sound")] {
            config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        let host = WebHost(view: view, size: CGSize(width: 640, height: 480))
        defer { host.close() }
        view.loadHTMLString("<!doctype html><html><body></body></html>", baseURL: nil)

        func js(_ body: String, _ arguments: [String: Any] = [:]) async -> [String: Any] {
            guard let text = try? await view.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: world) as? String,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [:] }
            return object
        }
        #expect(await Live.wait(5) { !view.isLoading })

        // tre toni (100 Hz, 1 kHz, 8 kHz) in un file WAV di trenta secondi fatto sul posto: un elemento che suona un
        // file, non MediaSource. Niente ripetizione: al giro di boa l'elemento smette di dare campioni al grafo.
        let setup = await js("""
            var rate = 48000, n = rate * 30, buf = new ArrayBuffer(44 + n * 2), v = new DataView(buf);
            function str(o, t) { for (var i = 0; i < t.length; i++) v.setUint8(o + i, t.charCodeAt(i)); }
            str(0, 'RIFF'); v.setUint32(4, 36 + n * 2, true); str(8, 'WAVE'); str(12, 'fmt '); v.setUint32(16, 16, true); v.setUint16(20, 1, true);
            v.setUint16(22, 1, true); v.setUint32(24, rate, true); v.setUint32(28, rate * 2, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true);
            str(36, 'data'); v.setUint32(40, n * 2, true);
            for (var i = 0; i < n; i++) { var t = i / rate;
              v.setInt16(44 + i * 2, Math.round(32767 * 0.1 * (Math.sin(2 * Math.PI * 100 * t) + Math.sin(2 * Math.PI * 1000 * t) + Math.sin(2 * Math.PI * 8000 * t))), true); }
            var a = document.createElement('audio');
            a.src = URL.createObjectURL(new Blob([buf], { type: 'audio/wav' }));
            document.body.appendChild(a);
            window.__element = a;
            var mode = __sound.attach(a, 'graph');
            __sound.output(1, false, 0); __sound.hold(false); __sound.fade(1); __sound.wake();
            var played = 'ok';
            try { await a.play(); } catch (e) { played = String(e); }
            return JSON.stringify({ mode: mode, played: played, snapshot: __sound.snapshot() });
            """)
        #expect(setup["mode"] as? String == "graph")
        #expect(setup["played"] as? String == "ok")

        func apply(_ message: WebSoundMessage) async {
            _ = await js("__sound.apply(json); return '{}'", ["json": message.json()])
            await Live.pause(0.45)
        }
        func levels() async -> (rms: Double, peak: Double, bands: [Double], reduction: Double) {
            // due letture: l'analizzatore fa la media di qualche finestra
            _ = await js("return JSON.stringify(__sound.levels())")
            await Live.pause(0.15)
            let l = await js("return JSON.stringify(__sound.levels())")
            return (l["rms"] as? Double ?? 0, l["peak"] as? Double ?? 0, l["spectrum"] as? [Double] ?? [], l["reduction"] as? Double ?? 0)
        }
        let flat = WebSoundMessage(eq: false, gains: Array(repeating: 0, count: 10), preampDB: 0, normalizationGainDB: 0, limiter: true, mono: false)
        // le bande dello spettro piccolo dove cadono i tre toni
        let low = 2, mid = 8, high = 14

        await apply(flat)
        await Live.pause(0.4)
        let snapshot = await js("return JSON.stringify(__sound.snapshot())")
        #expect(snapshot["context"] as? String == "running")
        let base = await levels()
        let expected = (3 * 0.1 * 0.1 / 2).squareRoot() * 0.001
        Live.say("grafo su un file: contesto \(snapshot["context"] ?? "?") a \(snapshot["sampleRate"] ?? "?") Hz; livello misurato \(String(format: "%.3e", base.rms)), atteso \(String(format: "%.3e", expected)) (limitatore acceso, sotto soglia)")
        #expect(base.bands.count == 16)
        // sotto la soglia il limitatore non cambia il volume: il guadagno che il compressore aggiunge da sé è tolto
        #expect(abs(base.rms / expected - 1) < 0.08)

        // una campana a 1 kHz: +12 dB lì, quasi niente a 100 Hz e a 8 kHz
        var bell = flat; bell.eq = true; bell.limiter = false; bell.gains[5] = 12
        await apply(bell)
        let boosted = await levels()
        let change = [boosted.bands[low] - base.bands[low], boosted.bands[mid] - base.bands[mid], boosted.bands[high] - base.bands[high]]
        Live.say("campana +12 dB a 1 kHz: cambia di \(change.map { String(format: "%.2f", $0) }) dB a 100 Hz, 1 kHz, 8 kHz (attesi 0.08, 12.00, 0.11)")
        #expect(abs(change[1] - 12) < 0.6)
        #expect(abs(change[0]) < 0.6 && abs(change[2]) < 0.6)

        // una curva intera: la risposta dei filtri di WebKit è quella che si calcola qui senza la pagina
        let rock = [4, 3, 1.5, 0, -1, -0.5, 1, 2.5, 3.5, 3.5]
        let settings = WebSoundSettings(eqEnabled: true, gains: rock, limiterEnabled: false)
        await apply(settings.message)
        let frequencies: [Double] = [20, 31.25, 50, 100, 250, 500, 1000, 2000, 4000, 8000, 12000, 16000, 20000]
        let rate = snapshot["sampleRate"] as? Double ?? 48000
        let answer = await js("return JSON.stringify({ r: __sound.response(f) })", ["f": frequencies])
        let theirs = answer["r"] as? [Double] ?? []
        let ours = frequencies.map { WebEqualizer.responseDB(gains: rock, at: $0, sampleRate: rate) }
        let worst = zip(theirs, ours).map { abs($0 - $1) }.max() ?? 99
        Live.say("curva «rock»: scarto massimo fra i filtri di WebKit e il calcolo nativo \(String(format: "%.4f", worst)) dB; preamplificatore automatico \(String(format: "%.2f", settings.autoPreampDB)) dB")
        #expect(theirs.count == frequencies.count)
        #expect(worst < 0.02)
        // col preamplificatore automatico ogni tono cambia di «curva + preamplificatore»
        let shaped = await levels()
        for (band, f) in [(low, 100.0), (mid, 1000.0), (high, 8000.0)] {
            let want = WebEqualizer.responseDB(gains: rock, at: f, sampleRate: rate) + settings.autoPreampDB
            #expect(abs((shaped.bands[band] - base.bands[band]) - want) < 0.7)
        }

        // la dissolvenza: a metà il livello è metà, a zero non resta niente
        await apply(flat)
        _ = await js("__sound.fade(0.5); return '{}'")
        await Live.pause(0.4)
        let half = await levels()
        _ = await js("__sound.fade(0); return '{}'")
        await Live.pause(0.4)
        let none = await levels()
        _ = await js("__sound.fade(1); return '{}'")
        Live.say("dissolvenza nel grafo: a 0,5 il livello è \(String(format: "%.3f", half.rms / base.rms)) di prima, a 0 è \(String(format: "%.5f", none.rms / base.rms))")
        #expect(abs(half.rms / base.rms - 0.5) < 0.05)
        #expect(none.rms / base.rms < 0.01)

        // il limitatore: un segnale spinto 5 dB oltre il fondo scala resta sotto, e senza limitatore no
        var loud = flat; loud.normalizationGainDB = 76; loud.limiter = false
        await apply(loud)
        let free = await levels()
        loud.limiter = true
        await apply(loud)
        let limited = await levels()
        Live.say("limitatore: picco senza \(String(format: "%.3f", free.peak)), con \(String(format: "%.3f", limited.peak)) (riduzione \(String(format: "%.1f", limited.reduction)) dB)")
        #expect(free.peak > 1.4)
        #expect(limited.peak < 1.0 && limited.peak > 0.5)
        #expect(limited.reduction < -3)

        // mono: si accende e si spegne senza rompere niente
        var mono = flat; mono.mono = true
        await apply(mono)
        let summed = await levels()
        Live.say("mono: livello \(String(format: "%.3f", summed.rms / base.rms)) di prima")
        #expect(abs(summed.rms / base.rms - 1) < 0.1)
        await apply(flat)

        // la strada senza grafo, su un altro elemento (fermo): tutto diventa il suo volume
        let plain = await js("""
            var b = document.createElement('audio'); document.body.appendChild(b);
            __element.pause();
            var out = { mode: __sound.attach(b, 'volume') };
            __sound.apply(json); __sound.output(0.8, false, 1); __sound.fade(0.5);
            out.volume = b.volume;
            __sound.hold(true); out.held = b.volume; __sound.hold(false);
            __sound.output(0.8, true, 1); out.muted = b.volume;
            __sound.output(1, false, 1); __sound.fade(1); __sound.apply(up); out.clamped = b.volume;
            return JSON.stringify(out);
            """, ["json": WebSoundSettings(normalizationGainDB: -6).message.json(), "up": WebSoundSettings(normalizationGainDB: 9).message.json()])
        #expect(plain["mode"] as? String == "volume")
        // dissolvenza 0,5 × volume 0,8 × -6 dB
        #expect(abs((plain["volume"] as? Double ?? 0) - 0.5 * 0.8 * pow(10, -6.0 / 20)) < 1e-6)
        #expect(plain["held"] as? Double == 0)
        #expect(plain["muted"] as? Double == 0)
        // senza grafo si può solo abbassare: +9 dB resta a volume pieno
        #expect(plain["clamped"] as? Double == 1)
        _ = await js("__element.pause(); __sound.sleep(); return '{}'")
    }
}
#endif
