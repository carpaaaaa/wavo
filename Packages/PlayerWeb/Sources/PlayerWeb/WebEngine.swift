import Foundation
import Observation
import WebKit

/// Come è andato l'ultimo passaggio da un brano all'altro, misurato sui timbri delle due piastre.
public struct WebTransitionReport: Sendable, Equatable {
    public enum Kind: String, Sendable { case crossfade, gapless, skip }
    public var kind: Kind
    /// La dissolvenza chiesta, in secondi (zero senza dissolvenza).
    public var fadeSeconds: TimeInterval
    /// Dal comando di partenza al primo istante in cui il brano nuovo suona.
    public var startLatency: TimeInterval?
    /// Per quanto i due brani hanno suonato insieme (dissolvenza incrociata).
    public var overlap: TimeInterval?
    /// Il vuoto fra la fine dell'uno e l'inizio dell'altro (senza dissolvenza).
    public var gap: TimeInterval?
}

/// Il motore web: due piastre, una che suona e una che prepara il brano dopo, per passare dall'uno all'altro
/// con una dissolvenza incrociata o senza.
///
/// Ha la stessa forma dell'altro motore dell'app (quello che suona i file), così l'app li tiene uno accanto
/// all'altro. Quello che qui non si può fare è detto da `supportsEqualizer` e da `levels.available`.
@MainActor
@Observable
public final class WebEngine {
    public struct Settings: Sendable, Equatable {
        /// Da 0 a 12 secondi. Zero vuol dire davvero spenta: il brano dopo parte quando questo finisce.
        public var crossfadeSeconds: Double
        /// Niente dissolvenza fra due brani dello stesso album.
        public var smartCrossfade: Bool
        public var sound: WebSoundSettings
        /// Se c'è, il motore porta ogni brano a questo volume percepito usando quello che la pagina dichiara
        /// (al posto di `sound.normalizationGainDB`, che resta per i brani di cui la pagina non dice niente).
        public var loudnessTargetLUFS: Double?
        public var blockAds: Bool
        /// Una piastra sola per suonare (vedi `WebEngine.singleDeckByDefault`): vero di serie su iPhone e iPad.
        /// Sul Mac si accende solo nelle prove (`webcheck --engine-single`).
        public var singleDeck: Bool

        public init(crossfadeSeconds: Double = 0, smartCrossfade: Bool = true, sound: WebSoundSettings = WebSoundSettings(),
                    loudnessTargetLUFS: Double? = nil, blockAds: Bool = true, singleDeck: Bool = WebEngine.singleDeckByDefault) {
            self.crossfadeSeconds = crossfadeSeconds; self.smartCrossfade = smartCrossfade; self.sound = sound
            self.loudnessTargetLUFS = loudnessTargetLUFS; self.blockAds = blockAds; self.singleDeck = singleDeck
        }

        var crossfade: Double { min(12, max(0, crossfadeSeconds.isFinite ? crossfadeSeconds : 0)) }
    }

    // MARK: Stato che l'interfaccia guarda

    public private(set) var state: WebDeckState = .idle {
        didSet {
            guard state != oldValue else { return }
            #if os(iOS)
            switch state {
            case .loading, .buffering, .playing, .adPlaying: WebKeepAlive.shared.start(.web)
            default: WebKeepAlive.shared.stopSoon(.web)
            }
            #endif
            onStateChange?(state)
        }
    }
    public private(set) var current: WebItem?
    public private(set) var prepared: WebItem?
    public private(set) var duration: TimeInterval = 0
    /// L'ultima posizione nota col suo istante; `position` ci fa i conti sopra.
    public private(set) var anchor: WebPosition = .zero
    public private(set) var levels: WebLevels = .none
    public private(set) var isSignedIn: Bool?
    public private(set) var lastTransition: WebTransitionReport?

    /// La posizione adesso, calcolata dall'ultimo aggiornamento.
    public var position: TimeInterval { anchor.position(at: WebClock.now()) }

    public var volume: Double = 1 {
        didSet { for deck in decks { deck.setVolume(volume) } }
    }

    public var isMuted = false {
        didSet { for deck in decks { deck.setMuted(isMuted) } }
    }

    public var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            for deck in decks { applySound(to: deck) }
            if settings.blockAds != oldValue.blockAds {
                let on = settings.blockAds
                Task { for deck in decks { await deck.setBlockAds(on) } }
            }
            check()
        }
    }

    /// Vero solo con la strada `graph`: altrimenti equalizzatore, limitatore e mono non hanno effetto su questa sorgente.
    public var supportsEqualizer: Bool { deckConfiguration.soundPath == .graph }

    // MARK: Richiami

    /// Un brano è finito (da solo, o sfumato dentro al successivo).
    @ObservationIgnored public var onItemEnded: ((WebItem) -> Void)?
    /// Lo stato è cambiato (parte, si ferma, si blocca): chi racconta cosa suona lo ridice. Senza, dopo «riprendi» il
    /// sistema restava a «in pausa», perché `play()` chiede alla pagina e lo stato cambia solo quando lei risponde.
    @ObservationIgnored public var onStateChange: ((WebDeckState) -> Void)?
    /// Il brano che si sente è cambiato: da quale a quale.
    @ObservationIgnored public var onTransition: ((WebItem?, WebItem) -> Void)?
    /// Il motore non ha un brano pronto per dopo: è il momento di chiamare `prepareNext`.
    @ObservationIgnored public var onNeedsNext: (() -> Void)?
    /// Il brano preparato non si può suonare (rifiutato dal sito, o errore): l'app ne sceglie un altro.
    @ObservationIgnored public var onPrepareFailed: ((WebItem, WebDeckState) -> Void)?
    /// Un comando del sistema (tasti, Centro di Controllo, app del notch) arrivato a una delle pagine: lo esegue l'app.
    @ObservationIgnored public var onRemoteCommand: ((WebRemoteCommand) -> Void)?

    // MARK: Dentro

    @ObservationIgnored public let account: WebAccount
    @ObservationIgnored public let decks: [WebDeck]
    @ObservationIgnored private let deckConfiguration: WebDeck.Configuration
    @ObservationIgnored private var activeIndex = 0
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []

    private enum Preparation: Equatable { case none, waiting, loading, ready, failed }
    @ObservationIgnored private var preparation: Preparation = .none
    @ObservationIgnored private var startWhenReady = false
    @ObservationIgnored private var askedForNext = false
    /// Vero quando `onItemEnded` è già stato chiamato per il brano corrente: non lo si chiama due volte.
    @ObservationIgnored private var endNotified = false
    /// Appena scambiate le piastre: finché la nuova non parte, il suo «ferma» non è una pausa da mostrare.
    @ObservationIgnored private var awaitingStart = false
    /// Quanti caricamenti nella stessa piastra (`startOnActiveDeck`): risponde solo l'ultimo.
    @ObservationIgnored private var singleLoads = 0
    @ObservationIgnored private var pendingReport: (report: WebTransitionReport, askedAt: TimeInterval, oldEnded: TimeInterval?)?

    private struct Outgoing { let deck: WebDeck; let item: WebItem?; let startedAt: TimeInterval; var timeout: Task<Void, Never>? }
    @ObservationIgnored private var outgoing: Outgoing?

    /// Quanto prima della fine si carica il brano dopo, oltre alla dissolvenza.
    static let prepareLead: TimeInterval = 12

    /// Su iPhone e iPad suona sempre la stessa piastra: il brano dopo si carica nella sua pagina quando questo è finito.
    /// iOS non lascia suonare due media insieme: appena la seconda piastra carica il brano dopo (la pagina lo fa partire
    /// un attimo da sola) il sistema manda «pausa» a quella che suona, e la musica si fermava a 12 secondi dalla fine
    /// (provato l'11 dic 2026). Niente dissolvenza e niente brano pronto in anticipo: fra un brano e l'altro passa circa
    /// un secondo. L'altra piastra serve solo per la ricerca.
    #if os(iOS)
    public nonisolated static let singleDeckByDefault = true
    #else
    public nonisolated static let singleDeckByDefault = false
    #endif

    private var active: WebDeck { decks[activeIndex] }
    private var standby: WebDeck { decks[1 - activeIndex] }

    public init(store: WebStore = .standard, settings: Settings = Settings(), deck: WebDeck.Configuration = WebDeck.Configuration()) {
        let dataStore = store.make()
        var configuration = deck
        configuration.blockAds = settings.blockAds
        self.deckConfiguration = configuration
        self.settings = settings
        self.account = WebAccount(dataStore: dataStore)
        self.decks = [WebDeck(name: "a", dataStore: dataStore, configuration: configuration),
                      WebDeck(name: "b", dataStore: dataStore, configuration: configuration)]
        for deck in decks {
            let stream = deck.events()
            listeners.append(Task { @MainActor [weak self, weak deck] in
                for await event in stream {
                    guard let self, let deck else { return }
                    self.handle(event, from: deck)
                }
            })
        }
        account.engineHook = { [weak self] signedIn in self?.accountChanged(signedIn) }
    }

    /// Spegne le due piastre e lascia le loro finestre. Dopo, il motore non si usa più.
    public func invalidate() {
        for task in listeners { task.cancel() }
        listeners.removeAll()
        outgoing?.timeout?.cancel()
        for deck in decks { deck.invalidate() }
        current = nil; prepared = nil
        state = .idle
    }

    // MARK: Comandi

    /// Carica il sito nelle due piastre senza suonare niente, così il primo brano parte in decimi di secondo.
    public func warmUp() async {
        async let first = decks[0].warmUp()
        async let second = decks[1].warmUp()
        _ = await (first, second)
    }

    /// Cosa il sistema legge di cosa suona, scritto in tutte e due le piastre: quella che suona e quella che si prepara
    /// possono tutte e due avere una sessione, e ognuna deve dire il brano di adesso, non il suo.
    public func setNowPlaying(_ meta: WebNowPlaying?) {
        for deck in decks { deck.setNowPlaying(meta) }
    }

    public func load(_ item: WebItem, autoplay: Bool) async {
        endOutgoing(notify: false)
        standby.stop()
        prepared = nil; preparation = .none; startWhenReady = false
        askedForNext = false; awaitingStart = false; pendingReport = nil
        current = item
        endNotified = false
        duration = item.durationHint ?? 0
        anchor = WebPosition(position: 0, duration: duration, rate: 0, hostTime: WebClock.now())
        state = .loading
        let deck = active
        deck.setGain(1)
        applySound(to: deck)
        let result = await deck.load(videoID: item.videoID, startAt: 0, autoplay: autoplay)
        guard current == item, deck === active else { return }
        state = result
        askForNext()
    }

    /// Il brano che verrà dopo; `nil` per toglierlo. Si carica fermo qualche secondo prima che serva.
    public func prepareNext(_ item: WebItem?) {
        guard item != prepared else { return }
        // la piastra di riserva può essere ancora quella che sta sfumando via: quella non si tocca
        if outgoing == nil, preparation != .none { standby.stop() }
        prepared = item
        preparation = item == nil ? .none : .waiting
        startWhenReady = false
        if item != nil { askedForNext = true }
        if state == .ended, let item, settings.singleDeck {
            startOnActiveDeck(item, kind: .gapless)
            return
        }
        if state == .ended, item != nil {
            // il brano di prima è già finito: questo parte appena è pronto
            startWhenReady = true
            loadStandby()
            return
        }
        check()
    }

    public func play() {
        guard current != nil else { return }
        active.play()
        outgoing?.deck.play()
    }

    public func pause() {
        guard current != nil else { return }
        active.pause()
        outgoing?.deck.pause()
        awaitingStart = false
        if state == .playing || state == .buffering { state = .paused }
    }

    public func seek(to seconds: TimeInterval) {
        guard current != nil else { return }
        // un salto durante una dissolvenza la chiude: resta solo il brano nuovo
        endOutgoing(notify: true)
        active.setGain(1)
        active.seek(to: seconds)
        anchor = active.position
        check()
    }

    /// Passa subito al brano preparato, se c'è.
    public func skipToPrepared() {
        guard let next = prepared else { return }
        if settings.singleDeck {
            startOnActiveDeck(next, kind: .skip)
            return
        }
        endOutgoing(notify: false)
        let old = active, oldItem = current
        let wasReady = preparation == .ready
        let asked = WebClock.now()
        activeIndex = 1 - activeIndex
        let new = active
        prepared = nil; preparation = .none; startWhenReady = false
        current = next
        endNotified = false
        duration = next.durationHint ?? 0
        askedForNext = false
        // quello di prima sfuma via in un attimo invece di troncarsi
        old.setGain(0, rampSeconds: 0.12, curve: .linear)
        retire(old, item: nil, after: 0.2)
        new.setGain(1)
        applySound(to: new)
        pendingReport = (WebTransitionReport(kind: .skip, fadeSeconds: 0), asked, nil)
        if wasReady {
            awaitingStart = true
            anchor = new.position
            new.play()
            if state != .playing { state = .loading }
        } else {
            state = .loading
            anchor = WebPosition(position: 0, duration: duration, rate: 0, hostTime: WebClock.now())
            Task {
                let result = await new.load(videoID: next.videoID, startAt: 0, autoplay: true)
                if self.current == next, new === self.active { self.state = result }
            }
        }
        onTransition?(oldItem, next)
        askForNext()
    }

    public func stop() {
        endOutgoing(notify: false)
        for deck in decks { deck.stop(); deck.setGain(1) }
        current = nil; prepared = nil; preparation = .none
        startWhenReady = false; awaitingStart = false; askedForNext = false; pendingReport = nil
        endNotified = false
        duration = 0
        anchor = .zero
        state = .idle
    }

    // MARK: Il suono

    /// I parametri per una piastra: quelli dell'app, col guadagno di volume percepito del suo brano se c'è un obiettivo.
    private func applySound(to deck: WebDeck) {
        var sound = settings.sound
        if let target = settings.loudnessTargetLUFS, let measured = deck.loudnessLUFS {
            sound.normalizationGainDB = min(12, max(-24, target - measured))
        }
        deck.setSound(sound)
    }

    // MARK: Eventi delle piastre

    private func handle(_ event: WebDeckEvent, from deck: WebDeck) {
        // da qualunque piastra, anche quella ferma o che sta sfumando: il sistema parla con la pagina che vede. Tranne
        // «suona» e «pausa» da una piastra che abbiamo appena spento noi (vedi `acceptsRemote`)
        if case .remote(let command) = event {
            guard Self.acceptsRemote(command, isActive: deck === active, state: deck.state) else {
                WebDeck.registro.notice("comando \(String(describing: command), privacy: .public) scartato: la piastra \(deck.name, privacy: .public) non ha un brano che suona (\(String(describing: deck.state), privacy: .public))")
                return
            }
            onRemoteCommand?(command)
            return
        }
        if case .signedIn(let value) = event {
            isSignedIn = value
            account.note(signedIn: value)
            return
        }
        if case .loudness = event { applySound(to: deck) }

        if let out = outgoing, deck === out.deck {
            if case .state(let s) = event, s == .ended || s == .idle { endOutgoing(notify: true) }
            return
        }
        if deck === active {
            switch event {
            case .state(let s): activeChanged(s)
            case .position(let p):
                guard current != nil else { return }
                anchor = p
                if p.duration > 0 { duration = p.duration }
                check()
            case .levels(let l): levels = l
            default: break
            }
        } else if case .state(let s) = event {
            standbyChanged(s)
        }
    }

    /// Se un comando arrivato a una pagina va all'app. Quando si spegne la piastra del brano di prima (fine della
    /// dissolvenza, salto, brano finito) WebKit ferma e sospende il suo media, e la pagina riceve un «pausa» che nessuno
    /// ha premuto: preso per buono, la musica si fermava da sola a ogni cambio brano (provato con `webcheck --engine`).
    /// Lo stesso fa `stop()` di tutto il motore, e una piastra che riprende il media per caricare manda un «suona».
    /// Quindi «suona» e «pausa» valgono solo da una pagina che ha davvero un brano dentro (che suona, sfuma, è pronta
    /// in pausa); da una piastra spenta mai, da una che carica solo la pausa sulla piastra che suona, da una finita solo
    /// se è quella che suona. Avanti, indietro e i salti valgono da qualunque piastra.
    nonisolated static func acceptsRemote(_ command: WebRemoteCommand, isActive: Bool, state: WebDeckState) -> Bool {
        switch command {
        case .play, .pause: break
        case .next, .previous, .seek, .skip: return true
        }
        switch state {
        case .idle: return false
        case .loading: return command == .pause && isActive
        case .ended: return isActive
        default: return true
        }
    }

    private func activeChanged(_ s: WebDeckState) {
        guard current != nil else { return }
        switch s {
        case .ended:
            awaitingStart = false
            trackEnded()
        case .idle:
            break
        case .paused, .loading:
            if awaitingStart { return }
            state = s
        case .playing, .adPlaying:
            awaitingStart = false
            state = s
            if s == .playing { finishReport() }
        default:
            awaitingStart = false
            state = s
        }
    }

    private func standbyChanged(_ s: WebDeckState) {
        guard let next = prepared, preparation == .loading else { return }
        switch s {
        case .paused:
            preparation = .ready
            if startWhenReady { startPrepared() } else { check() }
        case .blocked, .failed:
            let waitedToStart = startWhenReady
            preparation = .failed
            prepared = nil
            startWhenReady = false
            onPrepareFailed?(next, s)
            if waitedToStart, state == .loading {
                // il brano di prima era già finito e aspettava questo per partire: si dice «finito» come quando non
                // c'è niente di pronto, e chi usa il motore passa al brano dopo. Prima si restava «in caricamento» per
                // sempre: il brano preparato al suo posto si caricava in pausa e nessuno lo faceva partire
                state = .ended
                notifyEnded(current)
            } else if state == .ended { askedForNext = false; askForNext() }
        default:
            break
        }
    }

    // MARK: Da un brano all'altro

    private var sameAlbumAsNext: Bool {
        guard let a = current?.albumID, let b = prepared?.albumID else { return false }
        return a == b
    }

    /// La dissolvenza che vale per il prossimo passaggio: zero se è spenta, o se i due brani sono dello stesso album.
    private var crossfadeForNext: Double {
        let fade = settings.crossfade
        guard fade > 0, !(settings.smartCrossfade && sameAlbumAsNext) else { return 0 }
        // un brano più corto di due dissolvenze non si incrocia
        guard duration >= fade * 2 + 1 else { return 0 }
        return fade
    }

    /// A ogni aggiornamento di posizione: è ora di caricare il brano dopo? di cominciare la dissolvenza?
    private func check() {
        guard current != nil, duration > 0, outgoing == nil else { return }
        let remaining = duration - position
        if prepared == nil {
            if remaining <= Self.prepareLead + settings.crossfade + 10 { askForNext() }
            return
        }
        // una piastra sola: il brano dopo aspetta la fine di questo (`trackEnded`)
        if settings.singleDeck { return }
        let fade = crossfadeForNext
        if preparation == .waiting, remaining <= Self.prepareLead + fade { loadStandby() }
        if fade > 0, preparation == .ready, state == .playing, remaining <= fade, remaining > 0.3 {
            beginCrossfade(fade: remaining)
        }
    }

    private func askForNext() {
        guard prepared == nil, !askedForNext else { return }
        askedForNext = true
        onNeedsNext?()
    }

    private func loadStandby() {
        guard let next = prepared, outgoing == nil, preparation == .waiting else { return }
        preparation = .loading
        let deck = standby
        // con la dissolvenza parte da zero e sale; senza, parte già piena
        deck.setGain(crossfadeForNext > 0 && !startWhenReady ? 0 : 1)
        applySound(to: deck)
        Task {
            let result = await deck.load(videoID: next.videoID, startAt: 0, autoplay: false)
            // di solito lo stato è già arrivato dagli eventi; questo copre il caso in cui il caricamento torna prima
            if self.prepared == next, self.preparation == .loading, deck === self.standby { self.standbyChanged(result) }
        }
    }

    private func beginCrossfade(fade: TimeInterval) {
        guard let next = prepared else { return }
        let old = active, oldItem = current
        let new = standby
        let asked = WebClock.now()
        new.setGain(0)
        new.play()
        new.setGain(1, rampSeconds: fade, curve: .equalPower)
        old.setGain(0, rampSeconds: fade, curve: .equalPower)
        activeIndex = 1 - activeIndex
        prepared = nil; preparation = .none; startWhenReady = false
        current = next
        endNotified = false
        duration = next.durationHint ?? 0
        anchor = new.position
        awaitingStart = true
        askedForNext = false
        pendingReport = (WebTransitionReport(kind: .crossfade, fadeSeconds: fade), asked, nil)
        // quello di prima si spegne quando finisce o, al più tardi, poco dopo la dissolvenza
        retire(old, item: oldItem, after: fade + 0.6)
        onTransition?(oldItem, next)
        askForNext()
    }

    /// Senza dissolvenza: il brano dopo parte quando questo è finito.
    private func trackEnded() {
        let old = current
        if settings.singleDeck, let next = prepared {
            startOnActiveDeck(next, kind: .gapless)
            return
        }
        guard prepared != nil else {
            state = .ended
            notifyEnded(old)
            askedForNext = false
            askForNext()
            return
        }
        switch preparation {
        case .ready:
            startPrepared()
        case .waiting:
            startWhenReady = true
            loadStandby()
            state = .loading
        case .loading:
            startWhenReady = true
            state = .loading
        case .failed, .none:
            state = .ended
            notifyEnded(old)
        }
    }

    /// Una piastra sola (`Settings.singleDeck`): il brano dopo si carica nella pagina che ha appena suonato e parte appena c'è.
    private func startOnActiveDeck(_ next: WebItem, kind: WebTransitionReport.Kind) {
        endOutgoing(notify: false)
        let deck = active, oldItem = current
        let asked = WebClock.now()
        let wasEnded = state == .ended
        prepared = nil; preparation = .none; startWhenReady = false
        current = next
        duration = next.durationHint ?? 0
        anchor = WebPosition(position: 0, duration: duration, rate: 0, hostTime: WebClock.now())
        askedForNext = false; awaitingStart = false
        state = .loading
        pendingReport = (WebTransitionReport(kind: kind, fadeSeconds: 0), asked, kind == .gapless ? deck.lastEndedStamp : nil)
        deck.setGain(1)
        applySound(to: deck)
        // come `startPrepared`: prima il passaggio, poi la fine del brano di prima (se non l'ha già detta chi era fermo)
        onTransition?(oldItem, next)
        if kind == .gapless, !wasEnded { notifyEnded(oldItem) }
        endNotified = false
        deck.forget()
        singleLoads += 1
        let thisLoad = singleLoads
        Task {
            let result = await deck.load(videoID: next.videoID, startAt: 0, autoplay: true)
            // lo stesso brano due volte (ripeti, o un salto sullo stesso) non distingue i caricamenti: conta il numero
            guard thisLoad == self.singleLoads, self.current == next, deck === self.active else { return }
            self.state = result
            if result == .playing { self.finishReport() }
            self.askForNext()
        }
    }

    private func notifyEnded(_ item: WebItem?) {
        guard let item, !endNotified else { return }
        endNotified = true
        onItemEnded?(item)
    }

    private func startPrepared() {
        guard let next = prepared else { return }
        let old = active, oldItem = current
        let new = standby
        let asked = WebClock.now()
        new.setGain(1)
        new.play()
        activeIndex = 1 - activeIndex
        prepared = nil; preparation = .none; startWhenReady = false
        current = next
        duration = next.durationHint ?? 0
        anchor = new.position
        awaitingStart = true
        askedForNext = false
        if state != .playing { state = .loading }
        pendingReport = (WebTransitionReport(kind: .gapless, fadeSeconds: 0), asked, old.lastEndedStamp)
        old.suspendMedia()
        old.setGain(1)
        // prima il passaggio, poi la fine del brano di prima: chi ascolta sa già che si è andati avanti. Al contrario, chi
        // sentiva «finito» col brano vecchio ancora corrente faceva partire il brano dopo da capo, sopra quello appena partito
        onTransition?(oldItem, next)
        notifyEnded(oldItem)
        endNotified = false
        askForNext()
    }

    /// Mette una piastra fra quelle che stanno uscendo: si spegne alla sua fine o allo scadere del tempo.
    private func retire(_ deck: WebDeck, item: WebItem?, after seconds: TimeInterval) {
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, let out = self.outgoing, out.deck === deck else { return }
            // in pausa la dissolvenza è ferma: si aspetta ancora
            if self.state == .paused { self.retire(deck, item: item, after: 1); return }
            self.endOutgoing(notify: true)
        }
        outgoing?.timeout?.cancel()
        outgoing = Outgoing(deck: deck, item: item, startedAt: outgoing?.startedAt ?? WebClock.now(), timeout: timeout)
    }

    private func endOutgoing(notify: Bool) {
        guard let out = outgoing else { return }
        out.timeout?.cancel()
        outgoing = nil
        // quanto hanno suonato insieme: dalla partenza del nuovo alla fine (o allo spegnimento) del vecchio
        if var pending = pendingReport, pending.report.kind == .crossfade {
            pending.oldEnded = out.deck.lastEndedStamp.flatMap { $0 >= out.startedAt ? $0 : nil } ?? WebClock.now()
            pendingReport = pending
            finishReport()
        }
        out.deck.suspendMedia()
        out.deck.setGain(1)
        if notify, let item = out.item { onItemEnded?(item) }
        check()
    }

    /// Chiude il conto dell'ultimo passaggio quando ci sono i timbri che servono.
    private func finishReport() {
        guard var pending = pendingReport, let started = active.lastPlayingStamp, started >= pending.askedAt - 0.05 else { return }
        pending.report.startLatency = max(0, started - pending.askedAt)
        switch pending.report.kind {
        case .crossfade:
            guard let ended = pending.oldEnded else { return }
            pending.report.overlap = max(0, ended - started)
        case .gapless:
            if let ended = pending.oldEnded { pending.report.gap = started - ended }
        case .skip:
            break
        }
        lastTransition = pending.report
        pendingReport = nil
    }

    // MARK: Account

    private func accountChanged(_ signedIn: Bool) {
        isSignedIn = signedIn
        // le piastre ferme ricaricano il sito per vedere l'account nuovo; quella che suona lo vedrà al prossimo caricamento
        for deck in decks where deck.state == .idle || deck.state == .ended {
            if deck.isSignedIn != signedIn { deck.webView.load(URLRequest(url: WebSite.home)) }
        }
    }
}

// MARK: - La ricerca passa da una piastra

/// Chi sa fare una ricerca dentro la pagina del sito e ridare il JSON com'è.
public protocol WebSearchTransport: Sendable {
    func searchJSON(query: String, params: String?) async throws -> Data
}

extension WebEngine: WebSearchTransport {
    /// La ricerca gira nella pagina della piastra che non sta suonando; se suonano tutte e due va bene lo stesso,
    /// una richiesta della pagina non tocca l'audio.
    public func searchJSON(query: String, params: String?) async throws -> Data {
        let idle = decks.first { $0.state == .idle } ?? standby
        return try await idle.searchJSON(query: query, params: params)
    }
}

/// Chi sa chiedere dentro la pagina del sito una pagina della libreria di chi ha fatto l'accesso.
public protocol WebBrowseTransport: Sendable {
    func browseJSON(browseID: String?, continuation: String?) async throws -> Data
}

extension WebEngine: WebBrowseTransport {
    /// Come la ricerca: nella pagina della piastra che non sta suonando.
    public func browseJSON(browseID: String?, continuation: String?) async throws -> Data {
        let idle = decks.first { $0.state == .idle } ?? standby
        return try await idle.browseJSON(browseID: browseID, continuation: continuation)
    }
}
