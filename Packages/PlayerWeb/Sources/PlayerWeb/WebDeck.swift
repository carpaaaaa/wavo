import Foundation
import OSLog
import WebKit

/// Quello che una piastra racconta mentre lavora.
public enum WebDeckEvent: Sendable {
    case state(WebDeckState)
    /// A che punto è, timbrato: circa quattro al secondo mentre suona, e subito a ogni salto, partenza e pausa.
    case position(WebPosition)
    /// Il volume percepito che la pagina dichiara per il brano, in LUFS.
    case loudness(Double)
    case levels(WebLevels)
    case ad(Bool)
    case signedIn(Bool)
    /// Un comando del sistema ricevuto dalla pagina al posto dell'app.
    case remote(WebRemoteCommand)
}

/// Quanto ci ha messo l'ultima partenza.
public struct WebDeckTimings: Sendable, Equatable {
    /// Da `load` al primo istante in cui l'elemento suona.
    public var loadToFirstAudio: TimeInterval?
    /// Da `play` su una piastra già preparata al primo istante in cui suona.
    public var playToAudio: TimeInterval?
}

/// Una piastra: una vista web nascosta con dentro la pagina vera del sito, e il suo lettore guidato da qui.
///
/// Non si estrae e non si scarica niente: suona l'elemento video della pagina, come in una scheda del browser.
/// Qui gli si dice che brano caricare (con il `loadVideoById` del lettore stesso), quando partire, fermarsi, saltare,
/// e a che volume stare. La piastra resta viva e si riusa: caricare un altro brano non ricarica la pagina.
///
/// Se il sito rifiuta (video non disponibile, paese, età, richiesta di accesso, controllo contro i programmi)
/// lo stato diventa `blocked` e ci si ferma lì: non si riprova e non si aggira.
@MainActor
public final class WebDeck: NSObject {
    public static let registro = Logger(subsystem: "com.carpa.wavo", category: "comandi")
    public struct Configuration: Sendable {
        /// Toglie la pubblicità come fa il browser del proprietario (vedi `WebAds`). Spenta, la pubblicità suona e basta.
        public var blockAds: Bool
        public var soundPath: WebSoundPath
        /// Per le prove: l'uscita è moltiplicata per dieci alla meno cinque (-100 dB). Per il motore l'elemento non è
        /// muto, quindi valgono le stesse regole di avvio di quando si sente; per le orecchie non esce niente.
        public var silent: Bool
        /// Dove WebKit conserva la lista di regole compilata; `nil` per il suo posto di serie.
        public var ruleListDirectory: URL?
        public var viewSize: CGSize
        /// Oltre questo tempo senza arrivare a suonare, il caricamento è fallito.
        public var loadTimeout: TimeInterval

        public init(blockAds: Bool = true, soundPath: WebSoundPath = .elementVolume, silent: Bool = false, ruleListDirectory: URL? = nil,
                    viewSize: CGSize = CGSize(width: 1280, height: 800), loadTimeout: TimeInterval = 25) {
            self.blockAds = blockAds; self.soundPath = soundPath; self.silent = silent; self.ruleListDirectory = ruleListDirectory
            self.viewSize = viewSize; self.loadTimeout = loadTimeout
        }
    }

    /// La scala delle prove silenziose.
    public static let silentScale = 1e-5
    /// Il nostro mondo nella pagina: gli script della piastra girano qui, dove la pagina non li vede.
    static let world = WKContentWorld.world(name: "player-web")
    static let handlerName = "deck"

    public let name: String
    /// La vista web. Su macOS sta già in una finestra invisibile; su iOS va messa nella gerarchia delle viste
    /// dell'app (nascosta o di un punto), perché una vista staccata lì non suona.
    public let webView: WKWebView
    public private(set) var configuration: Configuration

    public private(set) var state: WebDeckState = .idle {
        didSet { if state != oldValue { emit(.state(state)) } }
    }
    public private(set) var position: WebPosition = .zero
    public private(set) var levels: WebLevels = .none
    /// Il video chiesto per ultimo.
    public private(set) var videoID: String?
    /// Il volume percepito del brano come lo dichiara la pagina, in dB rispetto al suo riferimento.
    public private(set) var loudnessDB: Double?
    /// Lo stesso in LUFS, prendendo -14 come riferimento del sito.
    public var loudnessLUFS: Double? { loudnessDB.map { -14 + $0 } }
    /// Se la pagina dice che c'è un account dentro; `nil` finché il sito non è stato caricato.
    public private(set) var isSignedIn: Bool?
    public private(set) var isAdShowing = false
    /// Vero se i dati dell'ultimo brano annunciavano pubblicità (dopo il passaggio di `WebAds`, se è acceso).
    public private(set) var adsAnnounced: Bool?
    public private(set) var timings = WebDeckTimings()
    /// Il guadagno della dissolvenza in questo istante, da 0 a 1.
    public private(set) var gain: Double = 1
    public private(set) var volume: Double = 1
    public private(set) var isMuted = false
    public private(set) var sound = WebSoundSettings()
    /// L'istante (orologio di `WebClock`) dell'ultima volta che l'elemento ha cominciato a suonare, e dell'ultima fine.
    public private(set) var lastPlayingStamp: TimeInterval?
    public private(set) var lastEndedStamp: TimeInterval?
    /// Quante volte il processo della pagina è morto ed è stato rifatto.
    public private(set) var recoveries = 0

    private struct Wanted { var videoID: String; var startAt: TimeInterval; var playing: Bool; var cued: Bool }
    private var wanted: Wanted?
    private var generation = 0
    private var continuations: [UUID: AsyncStream<WebDeckEvent>.Continuation] = [:]
    private var relay: MessageRelay?
    private var ruleList: WKContentRuleList?
    private var prepared = false
    private var siteTask: Task<Bool, Never>?
    private var siteReady = false
    private var consentRounds = 0
    private var ramp: GainRamp?
    private var ticker: Timer?
    private var lastTick: TimeInterval = 0
    private var loadAskedAt: TimeInterval?
    private var playAskedAt: TimeInterval?
    private var seekBackDone = false
    private var lastReady = 0
    private var crashTimes: [TimeInterval] = []
    private var watchTask: Task<Void, Never>?
    /// Quando la pagina ha ricevuto per l'ultima volta la presenza della persona (`WebPresence`).
    private var presenceAt: TimeInterval = 0
    /// Cosa il sistema deve leggere di cosa suona; si riscrive nella pagina a ogni caricamento.
    private var nowPlaying: WebNowPlaying?
    #if os(macOS)
    private var host: WebHost?
    #endif

    public init(name: String = "deck", dataStore: WKWebsiteDataStore, configuration: Configuration = Configuration()) {
        self.name = name
        self.configuration = configuration
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        // i comandi arrivano dal nativo, non da un clic nella pagina
        config.mediaTypesRequiringUserActionForPlayback = []
        // la vista è nascosta: di serie WebKit addormenta la sua pagina appena smette di suonare, e i comandi del sistema
        // (pausa e play dal notch, tasti multimediali), che arrivano alla pagina, restavano in coda per secondi e poi
        // partivano tutti insieme, anche dentro al brano dopo. La pagina resta sveglia anche ferma.
        config.preferences.inactiveSchedulingPolicy = .none
        config.applicationNameForUserAgent = WebIdentity.applicationName
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        #endif
        webView = WKWebView(frame: CGRect(origin: .zero, size: configuration.viewSize), configuration: config)
        super.init()
        let relay = MessageRelay(self)
        self.relay = relay
        webView.configuration.userContentController.add(relay, contentWorld: Self.world, name: Self.handlerName)
        installScripts()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        #if os(macOS)
        host = WebHost(view: webView, size: configuration.viewSize)
        #else
        WebParking.park(webView)
        #endif
    }

    /// Chiude tutto: la vista smette di suonare, lascia la sua finestra e non manda più niente.
    public func invalidate() {
        stop()
        ticker?.invalidate(); ticker = nil
        watchTask?.cancel(); siteTask?.cancel()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        for continuation in continuations.values { continuation.finish() }
        continuations.removeAll()
        #if os(macOS)
        host?.close(); host = nil
        #else
        webView.removeFromSuperview()
        #endif
    }

    // MARK: Gli script

    nonisolated static func resource(_ name: String) -> String {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    private func installScripts() {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        func add(_ source: String, in world: WKContentWorld) {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }
        #if os(iOS)
        // prima di tutto il resto, prima del sito: la pagina sempre in primo piano e il solo audio (vedi i due file)
        add(Self.resource("ios-visibile"), in: .page)
        add(Self.resource("ios-solo-audio"), in: .page)
        // niente salti di 15 secondi nel Centro di Controllo e sul blocco schermo: lì vanno brano precedente e successivo (guard.js)
        add("window.__wavoSenzaSalti = true;", in: .page)
        #endif
        add(Self.resource("guard"), in: .page)
        if configuration.blockAds {
            for script in WebAds.userScripts(world: Self.world) { controller.addUserScript(script) }
        }
        let quiet = configuration.silent ? Self.silentScale : 1
        add("window.__deckConfig = { sound: '\(configuration.soundPath == .graph ? "graph" : "volume")', quiet: \(quiet) };", in: Self.world)
        add(Self.resource("sound"), in: Self.world)
        add(Self.resource("deck"), in: Self.world)
    }

    /// La lista di regole si compila una volta, prima del primo caricamento.
    private func prepare() async {
        guard !prepared else { return }
        prepared = true
        guard configuration.blockAds else { return }
        let store = configuration.ruleListDirectory.flatMap { WKContentRuleListStore(url: $0) }
        if let list = try? await WebAds.ruleList(in: store) {
            ruleList = list
            webView.configuration.userContentController.add(list)
        }
    }

    /// Accende o spegne il trattamento della pubblicità. Vale dalla prossima pagina: se la piastra è ferma la si ricarica.
    public func setBlockAds(_ on: Bool) async {
        guard on != configuration.blockAds else { return }
        configuration.blockAds = on
        installScripts()
        if let ruleList { webView.configuration.userContentController.remove(ruleList) }
        ruleList = nil
        prepared = false
        siteReady = false
        if wanted == nil || !(wanted?.playing ?? false) { webView.load(URLRequest(url: WebSite.home)) }
    }

    // MARK: Eventi

    /// Gli eventi della piastra. Ogni chiamata dà un flusso suo, che parte dallo stato di adesso.
    public func events() -> AsyncStream<WebDeckEvent> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.yield(.state(state))
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    private func emit(_ event: WebDeckEvent) {
        for continuation in continuations.values { continuation.yield(event) }
    }

    // MARK: Comandi

    /// Prepara il sito senza suonare niente: la pagina si carica, il consenso si sistema, il lettore nasce.
    /// Dopo, caricare un brano è questione di decimi di secondo.
    @discardableResult
    public func warmUp() async -> Bool {
        await ensureSite()
    }

    /// Da qui i messaggi della pagina sul brano che c'era non contano più. Serve a chi carica il brano dopo nella stessa
    /// piastra (iPhone, `Settings.singleDeck`): `load` lo fa da sé, ma un passo dopo, e in quel passo un «finito» o un
    /// tempo del brano vecchio verrebbero presi per quelli del nuovo.
    public func forget() {
        generation += 1
        watchTask?.cancel()
    }

    /// Carica un brano. Con `autoplay` torna quando suona; senza, quando è fermo e pronto a partire subito
    /// (o, in ogni caso, quando il sito ha rifiutato o è scaduto il tempo).
    @discardableResult
    public func load(videoID: String, startAt: TimeInterval = 0, autoplay: Bool) async -> WebDeckState {
        generation += 1
        let token = generation
        watchTask?.cancel()
        guard WebSite.isVideoID(videoID) else {
            wanted = nil
            state = .failed("identificativo del video non valido")
            return state
        }
        let start = max(0, startAt)
        // senza trattamento della pubblicità non si prepara suonando in silenzio: una pubblicità passerebbe non vista
        let cued = !autoplay && !configuration.blockAds
        wanted = Wanted(videoID: videoID, startAt: start, playing: autoplay, cued: cued)
        self.videoID = videoID
        loudnessDB = nil; adsAnnounced = nil; isAdShowing = false
        seekBackDone = false; lastReady = 0
        timings = WebDeckTimings()
        loadAskedAt = WebClock.now(); playAskedAt = nil
        update(WebPosition(position: start, duration: 0, rate: 0, hostTime: WebClock.now()))
        state = .loading

        await resumeMediaIfSuspended()
        guard await ensureSite(), token == generation else { return state }
        // prima si dice al nostro mondo che cosa si vuole (aperto o chiuso), poi si dà il comando al lettore
        _ = await ours("return window.__deck ? window.__deck.want(token, playing, loading) : false",
                       ["token": token, "playing": autoplay, "loading": !cued])
        pushSound()
        guard token == generation else { return state }
        if nowPlaying != nil { await pushNowPlaying() }
        let answer = await page(WebPageScripts.load, ["id": videoID, "start": start, "cue": cued, "idle": WebPresence.idleMilliseconds])
        guard token == generation else { return state }
        guard answer?["ok"] as? Bool == true else {
            siteReady = false
            state = .failed("il lettore della pagina non risponde")
            return state
        }
        watch(token)
        return await settled(token)
    }

    public func play() {
        guard var w = wanted else { return }
        if state == .ended {
            // finito: si riparte dall'inizio
            Task { await load(videoID: w.videoID, startAt: 0, autoplay: true) }
            return
        }
        if case .blocked = state { return }
        w.playing = true
        wanted = w
        playAskedAt = WebClock.now()
        lastTick = WebClock.now()
        let token = generation
        run("window.__deck && window.__deck.want(\(token), true); window.__sound && window.__sound.wake();")
        Task {
            // nel frattempo può essere arrivato un altro comando: vale l'ultimo
            guard token == generation, wanted?.playing == true else { return }
            _ = await page(WebPageScripts.play, ["idle": WebPresence.idleMilliseconds])
        }
    }

    public func pause() {
        guard var w = wanted else { return }
        w.playing = false
        wanted = w
        let token = generation
        run("window.__deck && window.__deck.want(\(token), false);")
        Task {
            guard token == generation, wanted?.playing == false else { return }
            _ = await page(WebPageScripts.pause)
        }
        if state == .playing || state == .buffering || state == .adPlaying || state == .loading {
            update(WebPosition(position: position.position(), duration: position.duration, rate: 0, hostTime: WebClock.now(),
                               bufferedAhead: position.bufferedAhead))
        }
        if state == .playing || state == .buffering { state = .paused }
    }

    public func seek(to seconds: TimeInterval) {
        guard wanted != nil else { return }
        let target = max(0, position.duration > 0 ? min(seconds, max(0, position.duration - 0.25)) : seconds)
        update(WebPosition(position: target, duration: position.duration, rate: 0, hostTime: WebClock.now(), bufferedAhead: 0))
        if state == .ended {
            // dopo la fine il lettore non ha più il brano pronto: lo si ricarica fermo a quel punto
            if let w = wanted { Task { await load(videoID: w.videoID, startAt: target, autoplay: false) } }
            return
        }
        let token = generation
        Task {
            guard token == generation else { return }
            let answer = await page(WebPageScripts.seek, ["seconds": target])
            if answer?["ok"] as? Bool != true { run("window.__deck && window.__deck.seek(\(target));") }
        }
    }

    /// Il guadagno della dissolvenza. Con `rampSeconds` ci arriva seguendo la curva; il tempo della dissolvenza
    /// corre solo mentre la piastra deve suonare, così una pausa la ferma dov'è.
    public func setGain(_ gain: Double, rampSeconds: Double = 0, curve: FadeCurve = .linear) {
        let target = min(1, max(0, gain))
        if rampSeconds <= 0 {
            ramp = nil
            self.gain = target
            pushFade()
            return
        }
        ramp = GainRamp(from: self.gain, to: target, duration: rampSeconds, curve: curve)
        startTicker()
    }

    public func setVolume(_ volume: Double) {
        self.volume = min(1, max(0, volume))
        pushOutput()
    }

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        pushOutput()
    }

    /// I parametri del suono, in un messaggio solo.
    public func setSound(_ settings: WebSoundSettings) {
        sound = settings
        run("window.__sound && window.__sound.apply(\(Self.literal(settings.message.json())));")
    }

    /// Ferma tutto. Dopo, niente suona finché non si carica di nuovo.
    public func stop() {
        generation += 1
        watchTask?.cancel()
        wanted = nil
        ramp = nil
        let token = generation
        run("window.__deck && window.__deck.want(\(token), false, false);")
        Task {
            // se intanto è partito un altro caricamento, fermare il lettore fermerebbe quello
            guard token == generation else { return }
            _ = await page(WebPageScripts.stop)
        }
        webView.pauseAllMediaPlayback(completionHandler: nil)
        isAdShowing = false
        update(.zero)
        state = .idle
    }

    /// La ricerca del sito, fatta dalla pagina di questa piastra: torna il JSON com'è.
    public func searchJSON(query: String, params: String?) async throws -> Data {
        guard await ensureSite() else {
            if case .blocked(let reason) = state { throw WebSearchError.blocked(reason) }
            throw WebSearchError.siteNotReady
        }
        guard let answer = await page(WebPageScripts.search, ["query": query, "params": params ?? ""]) else { throw WebSearchError.siteNotReady }
        let status = answer["status"] as? Int ?? 0
        guard status == 200, let body = answer["body"] as? String else {
            if status == 0 { siteReady = false }
            throw WebSearchError.http(status)
        }
        return Data(body.utf8)
    }

    /// Una pagina della libreria di chi ha fatto l'accesso, chiesta dalla pagina di questa piastra: torna il JSON com'è.
    public func browseJSON(browseID: String?, continuation: String?) async throws -> Data {
        guard await ensureSite() else {
            if case .blocked(let reason) = state { throw WebSearchError.blocked(reason) }
            throw WebSearchError.siteNotReady
        }
        guard let answer = await page(WebPageScripts.browse, ["browseId": browseID ?? "", "continuation": continuation ?? ""]) else {
            throw WebSearchError.siteNotReady
        }
        let status = answer["status"] as? Int ?? 0
        guard status == 200, let body = answer["body"] as? String else {
            if status == 0 { siteReady = false }
            throw WebSearchError.http(status)
        }
        return Data(body.utf8)
    }

    /// Lo stato visto dalla pagina, per le prove e per capire: elemento, volume vero, quello che si vuole.
    public func diagnostics() async -> [String: Any] {
        guard let text = await ours("return window.__deck ? JSON.stringify(window.__deck.status()) : '{}'") as? String,
              let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    /// Chiede i livelli al grafo (solo con la strada `graph`).
    @discardableResult
    public func refreshLevels() async -> WebLevels {
        guard configuration.soundPath == .graph,
              let text = await ours("return window.__sound ? JSON.stringify(window.__sound.levels()) : '{}'") as? String,
              let data = text.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              o["available"] as? Bool == true else {
            levels = .none
            return levels
        }
        levels = WebLevels(available: true, rms: o["rms"] as? Double ?? 0, peak: o["peak"] as? Double ?? 0,
                           spectrum: (o["spectrum"] as? [Double]) ?? [], reductionDB: o["reduction"] as? Double ?? 0)
        emit(.levels(levels))
        return levels
    }

    // MARK: Il sito

    /// Porta la vista sulla pagina del sito col lettore pronto. Chi arriva mentre è già in corso aspetta lo stesso giro.
    private func ensureSite() async -> Bool {
        if siteReady, webView.url?.host == WebSite.host { return true }
        if let siteTask { return await siteTask.value }
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            await self.prepare()
            self.consentRounds = 0
            var mustLoad = true
            if self.webView.url?.host == WebSite.host {
                // già sul sito: se sta ancora caricando si aspetta, se è pronto non si ricarica
                if self.webView.isLoading { mustLoad = false }
                else if let info = await self.pageInfo(), info.ready, info.api == true {
                    self.siteReady = true
                    self.noteSignedIn(info.loggedIn)
                    return true
                }
            }
            if mustLoad { self.webView.load(URLRequest(url: WebSite.home)) }
            let deadline = WebClock.now() + self.configuration.loadTimeout
            while WebClock.now() < deadline {
                if Task.isCancelled { return false }
                if case .blocked = self.state { return false }
                if self.webView.url?.host == WebSite.host, let info = await self.pageInfo(), info.ready, info.api == true {
                    self.siteReady = true
                    self.noteSignedIn(info.loggedIn)
                    return true
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            self.state = .failed("il sito non ha risposto in tempo")
            return false
        }
        siteTask = task
        let ok = await task.value
        siteTask = nil
        return ok
    }

    private func noteSignedIn(_ value: Bool?) {
        guard let value, value != isSignedIn else { return }
        isSignedIn = value
        emit(.signedIn(value))
    }

    func pageInfo() async -> WebPageInfo? {
        guard let object = await page(WebPageScripts.info), let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(WebPageInfo.self, from: data)
    }

    /// Dopo un caricamento: si chiede alla pagina, a intervalli, se il sito lascia suonare quel video e quanto è forte.
    private func watch(_ token: Int) {
        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            for attempt in 0..<48 {
                guard let self, !Task.isCancelled, token == self.generation, let w = self.wanted else { return }
                if let info = await self.pageInfo(), token == self.generation {
                    self.noteSignedIn(info.loggedIn)
                    if info.speaks(of: w.videoID) {
                        if let block = info.block {
                            self.refuse(block)
                            return
                        }
                        if info.status == "OK" {
                            self.adsAnnounced = info.adsAnnounced
                            if let db = info.loudnessDb, self.loudnessDB != db {
                                self.loudnessDB = db
                                self.emit(.loudness(-14 + db))
                            }
                            // messo in attesa senza caricare l'audio: è pronto appena il sito dice di sì
                            if w.cued, !w.playing, self.state == .loading { self.state = .paused }
                            return
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: attempt < 12 ? 150_000_000 : 400_000_000)
            }
        }
    }

    /// Il sito ha detto di no: ci si ferma, si chiude l'audio e non si riprova.
    private func refuse(_ reason: WebBlockReason) {
        if var w = wanted { w.playing = false; wanted = w }
        run("window.__deck && window.__deck.want(\(generation), false);")
        state = .blocked(reason)
    }

    /// Aspetta che il caricamento arrivi dove deve: a suonare, o fermo e pronto, o rifiutato.
    private func settled(_ token: Int) async -> WebDeckState {
        let deadline = WebClock.now() + configuration.loadTimeout
        while token == generation, WebClock.now() < deadline {
            if hasArrived { return state }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        if token == generation, !hasArrived { state = .failed("il brano non è partito in tempo") }
        return state
    }

    private var hasArrived: Bool {
        guard let w = wanted else { return true }
        switch state {
        case .playing, .adPlaying: return w.playing
        case .paused: return !w.playing
        case .blocked, .failed, .ended, .idle: return true
        case .loading, .buffering: return false
        }
    }

    // MARK: Il suono

    private func pushSound() {
        pushOutput()
        pushFade()
        setSound(sound)
    }

    private func pushFade() {
        run("window.__sound && window.__sound.fade(\(gain));")
    }

    private func pushOutput() {
        let quiet = configuration.silent ? Self.silentScale : 1
        run("window.__sound && window.__sound.output(\(volume), \(isMuted), \(quiet));")
    }

    private func startTicker() {
        lastTick = WebClock.now()
        guard ticker == nil else { return }
        // sessanta volte al secondo, dal nativo: i timer di una pagina nascosta vanno a un paio di colpi al secondo
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        let now = WebClock.now()
        let dt = now - lastTick
        lastTick = now
        guard var r = ramp else {
            ticker?.invalidate(); ticker = nil
            return
        }
        // la dissolvenza cammina solo mentre la piastra deve suonare
        guard wanted?.playing == true else { return }
        gain = r.advance(by: dt)
        ramp = r.isDone ? nil : r
        pushFade()
    }

    // MARK: JavaScript

    /// Una stringa come letterale JavaScript.
    nonisolated static func literal(_ text: String) -> String {
        guard let data = try? JSONEncoder().encode(text), let quoted = String(data: data, encoding: .utf8) else { return "''" }
        return quoted
    }

    /// Titolo, artista e copertina che il sistema legge di questa pagina; `nil` li toglie.
    public func setNowPlaying(_ meta: WebNowPlaying?) {
        nowPlaying = meta
        guard siteReady else { return }
        Task { await pushNowPlaying() }
    }

    /// Ferma la piastra e ne sospende il media: una pagina ferma con ancora il suo brano dentro resta una sessione «in
    /// riproduzione» in pausa a 0:00, e il sistema (Centro di Controllo, Charland) segue quella invece di quella che
    /// suona. Sospesa non conta più. Si riprende da sola al prossimo caricamento (`load`).
    func suspendMedia() {
        Self.registro.notice("piastra \(self.name, privacy: .public) spenta e sospesa")
        stop()
        mediaSuspended = true
        Task { await webView.setAllMediaPlaybackSuspended(true) }
    }

    @ObservationIgnored private var mediaSuspended = false

    private func resumeMediaIfSuspended() async {
        guard mediaSuspended else { return }
        mediaSuspended = false
        await webView.setAllMediaPlaybackSuspended(false)
    }

    private func pushNowPlaying() async {
        _ = await page(WebPageScripts.setMetadata, ["meta": nowPlaying?.script ?? NSNull()])
    }

    /// Nel nostro mondo, senza aspettare risposta.
    private func run(_ script: String) {
        webView.evaluateJavaScript(script + " void 0;", in: nil, in: Self.world, completionHandler: nil)
    }

    /// Nel nostro mondo, con la risposta.
    private func ours(_ body: String, _ arguments: [String: Any] = [:]) async -> Any? {
        try? await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: Self.world)
    }

    /// Nel mondo della pagina: la risposta è sempre un oggetto JSON.
    private func page(_ body: String, _ arguments: [String: Any] = [:]) async -> [String: Any]? {
        guard let value = try? await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page),
              let text = value as? String, let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: Messaggi dalla pagina

    private func update(_ new: WebPosition) {
        position = new
        emit(.position(new))
    }

    fileprivate func receive(_ body: Any) {
        guard let text = body as? String, let data = text.data(using: .utf8),
              let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let type = m["type"] as? String else { return }
        let token = m["token"] as? Int
        switch type {
        case "consent":
            consentRounds += 1
            // rifiutato, eppure la pagina del consenso torna: non c'è modo onesto di andare avanti
            if m["how"] is NSNull || m["how"] == nil || consentRounds > 2 {
                state = .blocked(WebBlockReason(.consentLoop))
            }
        case "element":
            pushSound()
            if let w = wanted, token == nil { run("window.__deck && window.__deck.want(\(generation), \(w.playing));") }
        case "ad":
            guard token == generation else { return }
            let showing = m["showing"] as? Bool ?? false
            if showing != isAdShowing { isAdShowing = showing; emit(.ad(showing)) }
        case "time":
            guard token == generation, wanted != nil else { return }
            time(m)
        case "state":
            guard token == generation, let w = wanted, let name = m["state"] as? String else { return }
            changed(name, wanted: w, at: m["at"] as? Double)
        case "meta":
            break
        case "remote":
            // niente controllo del brano: il comando è per l'app, qualunque cosa abbia dentro la piastra
            let text = m["what"] as? String ?? ""
            Self.registro.notice("comando dalla pagina \(text, privacy: .public) alla piastra \(self.name, privacy: .public), stato \(String(describing: self.state), privacy: .public)")
            if let command = WebRemoteCommand(page: text) { emit(.remote(command)) }
        case "error":
            guard token == generation, let w = wanted else { return }
            if case .blocked = state { return }
            let code = m["code"] as? Int ?? 0
            let current = generation
            Task {
                // un errore dell'elemento può essere solo l'effetto di un rifiuto del sito: prima si chiede il perché
                let info = await pageInfo()
                guard current == generation else { return }
                if case .blocked = state { return }
                if let info, info.speaks(of: w.videoID), let block = info.block { refuse(block) }
                else { state = .failed("errore dell'elemento (codice \(code))") }
            }
        default:
            break
        }
    }

    private func time(_ m: [String: Any]) {
        guard let w = wanted else { return }
        let ad = m["ad"] as? Bool ?? false
        // durante una pubblicità tempo e durata sono i suoi, non quelli del brano
        guard !ad else { return }
        let t = m["t"] as? Double ?? 0
        let d = m["d"] as? Double ?? 0
        let paused = m["paused"] as? Bool ?? true
        let ready = m["ready"] as? Int ?? 0
        let why = m["why"] as? String ?? ""
        lastReady = ready
        let moving = !paused && ready >= 3 && why != "seeking" && w.playing
        // la domanda del sito può essere fissata a metà brano e controllata allora: mentre suona, ogni dieci secondi la
        // pagina riceve la presenza vera (chi torna al computer prima di quel momento non viene fermato)
        if moving, WebClock.now() - presenceAt > 10 {
            presenceAt = WebClock.now()
            Task { _ = await page(WebPageScripts.notePresence, ["idle": WebPresence.idleMilliseconds]) }
        }
        update(WebPosition(position: t, duration: d, rate: moving ? (m["rate"] as? Double ?? 1) : 0,
                           hostTime: WebPosition.stamp(sentAtEpochMs: m["at"] as? Double), bufferedAhead: m["ahead"] as? Double ?? 0))
        // col grafo, a ogni aggiornamento si chiedono anche i livelli: qualche volta al secondo, come la posizione
        if moving, configuration.soundPath == .graph { Task { await refreshLevels() } }
        // una piastra che si prepara: quando è ferma coi dati pronti la si riporta al punto giusto ed è pronta
        if !w.playing, !w.cued, state == .loading, paused, ready >= 3 {
            if abs(t - w.startAt) > 0.03, !seekBackDone {
                seekBackDone = true
                Task { _ = await page(WebPageScripts.seek, ["seconds": w.startAt]) }
            } else if why != "seeking" {
                state = .paused
            }
        }
    }

    private func changed(_ name: String, wanted w: Wanted, at: Double?) {
        if case .blocked = state { return }
        switch name {
        case "playing":
            let stamp = WebPosition.stamp(sentAtEpochMs: at)
            if timings.loadToFirstAudio == nil, let asked = loadAskedAt { timings.loadToFirstAudio = max(0, stamp - asked) }
            if let asked = playAskedAt { timings.playToAudio = max(0, stamp - asked); playAskedAt = nil }
            if state != .playing { lastPlayingStamp = stamp }
            state = .playing
        case "ad":
            state = .adPlaying
        case "paused":
            // mentre si prepara, la pausa è la nostra: «pronta» lo dice il tempo, quando ci sono i dati
            if state == .loading, !w.playing { return }
            state = .paused
            // il sito ha fermato da sé: forse sta chiedendo se c'è ancora qualcuno
            if w.playing {
                Self.registro.notice("la pagina della piastra \(self.name, privacy: .public) si è fermata da sola mentre doveva suonare")
                Task { await self.checkIdlePrompt() }
            }
        case "buffering":
            if w.playing, state != .adPlaying { state = .buffering }
        case "ended":
            if var now = wanted { now.playing = false; wanted = now }
            lastEndedStamp = WebPosition.stamp(sentAtEpochMs: at)
            update(WebPosition(position: position.duration, duration: position.duration, rate: 0, hostTime: WebClock.now()))
            state = .ended
        default:
            break
        }
    }

    private func checkIdlePrompt() async {
        guard let info = await pageInfo(), info.youThere == true, state == .paused else { return }
        state = .blocked(WebBlockReason(.idleCheck))
    }

    // MARK: Dove va la pagina

    /// Dove si trova la vista dopo una navigazione: sul sito va bene, il resto è un muro.
    private func landed() {
        guard let url = webView.url, let host = url.host else { return }
        if host == WebSite.host || host.hasPrefix("consent.") { return }
        siteReady = false
        if host.hasSuffix("google.com"), url.path.hasPrefix("/sorry") {
            // la pagina che chiede di dimostrare di non essere un programma: non la si tocca
            state = .blocked(WebBlockReason(.botCheck))
        } else if host == "accounts.google.com" || host == "accounts.youtube.com" {
            state = .blocked(WebBlockReason(.signInRequired))
        }
    }

    private func recover() {
        siteReady = false
        siteTask?.cancel(); siteTask = nil
        let now = WebClock.now()
        crashTimes = crashTimes.filter { now - $0 < 60 } + [now]
        guard let w = wanted else {
            state = .idle
            return
        }
        // due volte in un minuto: non è un caso, ci si ferma
        guard crashTimes.count <= 2 else {
            wanted = nil
            state = .failed("il processo della pagina continua a chiudersi")
            return
        }
        recoveries += 1
        let at = position.position()
        Task { await load(videoID: w.videoID, startAt: at, autoplay: w.playing) }
    }
}

// MARK: - I delegati di WebKit

extension WebDeck: WKNavigationDelegate, WKUIDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // le cornici dentro la pagina sono affare suo; la pagina principale resta sul sito e sui suoi indirizzi di servizio
        guard navigationAction.targetFrame?.isMainFrame == true else {
            return navigationAction.targetFrame == nil ? .cancel : .allow
        }
        guard let url = navigationAction.request.url, let host = url.host else { return .allow }
        let allowed = host == WebSite.host || host.hasSuffix(".youtube.com") || host == "youtube.com" || host.hasSuffix(".google.com") || host == "google.com"
        return allowed ? .allow : .cancel
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        siteReady = false
        landed()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        landed()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        // una navigazione annullata da noi o superata da un'altra non è un errore
        guard code != NSURLErrorCancelled, code != 102 else { return }
        siteReady = false
        if wanted != nil || siteTask != nil { state = .failed("la pagina non si è caricata: \(error.localizedDescription)") }
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        recover()
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                        windowFeatures: WKWindowFeatures) -> WKWebView? {
        // niente finestre nuove da una vista nascosta
        nil
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {}

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { false }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                        initiatedByFrame frame: WKFrameInfo) async -> String? { nil }

    public func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                        type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}

/// Il tramite fra la pagina e la piastra: WebKit tiene stretto chi riceve i messaggi, la piastra no.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var deck: WebDeck?

    init(_ deck: WebDeck) { self.deck = deck }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        deck?.receive(message.body)
    }
}

/// Che cosa può andare storto in una ricerca.
public enum WebSearchError: Error, Sendable, Equatable {
    case siteNotReady
    case http(Int)
    case blocked(WebBlockReason)
    case backingOff(TimeInterval)
    case badAnswer
}
