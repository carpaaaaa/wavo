import AVFoundation
import CoreMedia
import Observation
import PlayerDSP

/// Il lettore: suona file locali e file remoti scaricabili a pezzi, e fa passare l'audio dalla catena di `PlayerDSP`.
///
/// Come è fatto. Due deck, ognuno un `AVPlayer` con il suo brano e il suo tap audio. Nel tap gira la catena del
/// deck: guadagno di normalizzazione, dissolvenza, equalizzatore, limitatore. I due deck hanno gli stessi
/// parametri ma memoria separata, perché ogni tap vede solo il suo brano.
///
/// Il compromesso da conoscere. Durante una dissolvenza i due deck suonano insieme e a sommarli è il sistema,
/// dopo i tap: il limitatore lavora quindi su ogni deck per conto suo e non vede la somma. Per non farla
/// uscire dal tetto, mentre i brani si sovrappongono ogni limitatore si tiene sotto la sua parte: a metà di una
/// dissolvenza (curve a potenza costante) sono 3 dB di margine in più per deck. Il prezzo è che due brani
/// tutti e due vicini al tetto vengono limitati un po' più del necessario proprio in quel punto; la musica
/// normalizzata, che sta più in basso, non se ne accorge. Anche equalizzatore e limitatore hanno una memoria
/// per deck: fra due brani attaccati quella dell'equalizzatore passa di mano solo se il tap del primo finisce
/// prima che parta quello del secondo (vedi `TapContext`).
///
/// Tutto va usato dal thread principale. Le proprietà si osservano con SwiftUI o `withObservationTracking`.
@MainActor
@Observable
public final class AudioEngine {
    // MARK: Stato da osservare

    public private(set) var state: EngineState = .idle
    /// La posizione nel brano, aggiornata dieci volte al secondo. Per un valore preciso all'istante usa `livePosition`.
    public private(set) var position: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    /// I tratti del brano già scaricati.
    public private(set) var bufferedRanges: [ClosedRange<TimeInterval>] = []
    /// Picco e livello medio dei due canali (solo con `isMeteringEnabled`).
    public private(set) var levels: Levels = .silent
    /// 32 bande in dBFS, da basso ad alto (solo con `isMeteringEnabled`).
    public private(set) var spectrum: [Float] = []
    public private(set) var currentItem: EngineItem?
    /// Il brano caricato per venire dopo.
    public private(set) var preparedItem: EngineItem?
    /// Le uscite audio disponibili.
    public private(set) var outputDevices: [OutputDevice] = []
    /// Il ritardo dell'uscita in uso, in secondi: i testi possono tenerne conto.
    public private(set) var outputLatency: TimeInterval = 0

    private var storedSettings: AudioSettings
    private var storedVolume: Float = 1
    private var storedMuted = false
    private var storedMetering = false
    private var storedDeviceUID: String?

    /// Le impostazioni audio. Cambiarle ha effetto subito, senza clic.
    public var settings: AudioSettings {
        get { storedSettings }
        set {
            let old = storedSettings
            storedSettings = newValue
            applySettings(old: old)
        }
    }

    /// Da 0 a 1.
    public var volume: Float {
        get { storedVolume }
        set {
            storedVolume = min(max(newValue, 0), 1)
            for deck in decks { deck.volume = storedVolume }
        }
    }

    public var isMuted: Bool {
        get { storedMuted }
        set {
            storedMuted = newValue
            for deck in decks { deck.isMuted = newValue }
        }
    }

    /// Accende livelli e spettro. Spento, il motore non sveglia l'interfaccia trenta volte al secondo.
    public var isMeteringEnabled: Bool {
        get { storedMetering }
        set {
            storedMetering = newValue
            for deck in decks {
                deck.control.metering = newValue
                deck.publishControl()
            }
            if !newValue {
                levels = .silent
                spectrum = []
            }
        }
    }

    /// L'uscita audio scelta (`nil`: quella di sistema). Su iOS non ha effetto: sceglie il sistema.
    public var outputDeviceUID: String? {
        get { storedDeviceUID }
        set {
            storedDeviceUID = newValue
            applyOutputDevice()
        }
    }

    /// Quando misurare da soli il volume dei brani che non lo dichiarano.
    @ObservationIgnored public var loudnessAnalysis: LoudnessAnalysisPolicy = .localFiles

    // MARK: Eventi

    @ObservationIgnored public var onItemEnded: (@MainActor (EngineItem) -> Void)?
    @ObservationIgnored public var onTransition: (@MainActor (_ from: EngineItem?, _ to: EngineItem) -> Void)?
    /// Chiede il brano successivo: 30 secondi prima della fine, o dissolvenza più 10 secondi se è di più.
    @ObservationIgnored public var onNeedsNext: (@MainActor (EngineItem) -> Void)?
    /// Gli stessi eventi come flusso.
    @ObservationIgnored public let events: AsyncStream<AudioEngineEvent>
    /// Chi misura il volume e ricorda le misure.
    @ObservationIgnored public let analyzer: LoudnessAnalyzer

    // MARK: Dentro

    private struct Scheduled {
        var plan: TransitionPlan
        var hostTime: CMTime
        var fromIndex: Int
    }

    private struct Overlap {
        var plan: TransitionPlan
        var outgoingIndex: Int
        var outgoingItem: EngineItem
    }

    @ObservationIgnored let decks: [Deck]
    @ObservationIgnored private var activeIndex = 0
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var wantsToPlay = false
    @ObservationIgnored private var transportTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var scheduled: Scheduled?
    @ObservationIgnored private var scheduling = false
    @ObservationIgnored private var scheduleGeneration = 0
    @ObservationIgnored private var overlap: Overlap?
    @ObservationIgnored private var askedNext = false
    @ObservationIgnored private var pendingAdvance = false
    @ObservationIgnored private var queuedPrepare: EngineItem??
    @ObservationIgnored private var prepareGeneration = 0
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var analyses: [String: TrackAnalysis] = [:]
    @ObservationIgnored private var albumLoudness: [String: (lufs: Double, peak: Double?)] = [:]
    @ObservationIgnored private var handoffToken: UInt32 = 0
    @ObservationIgnored private var deviceObserver: OutputDeviceObserver?
    @ObservationIgnored private var deviceKey: String?
    @ObservationIgnored private let continuation: AsyncStream<AudioEngineEvent>.Continuation
    @ObservationIgnored private var meters: MeterState?
    @ObservationIgnored private var resuming = false
    @ObservationIgnored private var pendingSeek: TimeInterval?
    @ObservationIgnored private var lastMeterUpdate = Date()

    private var active: Deck { decks[activeIndex] }
    private var other: Deck { decks[1 - activeIndex] }

    /// Quanto prima del punto di passaggio si programma la partenza del brano successivo.
    static let scheduleWindow: TimeInterval = 3
    /// Il margine minimo fra adesso e una partenza programmata.
    static let minimumScheduleLead: TimeInterval = 0.45

    public init(settings: AudioSettings = AudioSettings(), analyzer: LoudnessAnalyzer = LoudnessAnalyzer()) {
        storedSettings = settings
        self.analyzer = analyzer
        let (stream, made) = AsyncStream.makeStream(of: AudioEngineEvent.self, bufferingPolicy: .bufferingNewest(64))
        events = stream
        continuation = made
        // Due caselle, una per verso: chi finisce lascia la memoria dei filtri a chi comincia.
        let aToB = LatestValue(HandoffSnapshot())
        let bToA = LatestValue(HandoffSnapshot())
        decks = [Deck(name: "A", handoffOut: aToB, handoffIn: bToA), Deck(name: "B", handoffOut: bToA, handoffIn: aToB)]
        for deck in decks {
            deck.onEnded = { [weak self] deck in self?.deckEnded(deck) }
            deck.onStalled = { [weak self] deck in self?.deckStalled(deck) }
        }
        refreshDevices()
        deviceObserver = OutputDeviceObserver { [weak self] in
            Task { @MainActor in self?.devicesChanged() }
        }
    }

    #if !os(macOS)
    /// Su iOS l'app deve dire al sistema che suona musica, altrimenti l'audio tace con l'interruttore del silenzioso
    /// e si ferma andando sullo sfondo. Da chiamare una volta all'avvio (serve anche la modalità "audio" fra quelle
    /// di sfondo dell'app).
    public func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
    }
    #endif

    /// Ferma tutto e lascia andare le risorse. Da chiamare prima di buttare via il motore.
    public func shutdown() {
        stop()
        ticker?.cancel()
        ticker = nil
        deviceObserver = nil
        continuation.finish()
    }

    // MARK: Comandi

    /// Carica un brano al posto di quello che c'è. Se qualcosa sta suonando sfuma in fretta.
    public func load(_ item: EngineItem, autoplay: Bool = true) {
        epoch += 1
        let mine = epoch
        // Quello che era in coda per dopo non serve più: si riparte da questo brano.
        queuedPrepare = nil
        pendingAdvance = false
        cancelScheduled()
        endOverlapNow()
        prepareGeneration += 1
        preparedItem = nil

        // Se il deck corrente sta suonando, il brano nuovo va nell'altro e il vecchio sfuma intanto.
        let previous = active
        let target: Deck
        if previous.isStarted {
            target = other
            retire(previous, fade: TransitionPlanner.manualSkipFade)
            activeIndex = 1 - activeIndex
        } else {
            target = previous
            if !other.isRetiring { other.unload() }
        }
        // Un deck che sta ancora sfumando finisce di farlo: lo si aspetta più sotto.
        if !target.isRetiring { target.unload() }
        lateForSchedule = false

        currentItem = item
        position = 0
        duration = item.durationHint ?? 0
        bufferedRanges = []
        askedNext = false
        wantsToPlay = autoplay
        pendingSeek = nil
        state = .loading
        startTicker()

        Task { @MainActor in
            await target.retirement?.value
            guard mine == self.epoch else { return }
            do {
                try await target.load(item, eq: self.storedSettings.eq, control: self.initialControl(for: item),
                                      outputDeviceUID: self.storedDeviceUID)
            } catch EngineError.superseded {
                return
            } catch {
                guard mine == self.epoch else { return }
                self.fail(item, error)
                return
            }
            guard mine == self.epoch else { return }
            if target.duration > 0 { self.duration = target.duration }
            self.learnLoudness(of: item)
            await self.waitForBuffer(target, epoch: mine)
            guard mine == self.epoch else { return }
            // Un salto chiesto mentre caricava (per riprendere da dove si era rimasti) vale come punto di partenza.
            let asked = self.pendingSeek
            self.pendingSeek = nil
            let start = asked.map { self.clampedPosition($0) } ?? self.startPosition(for: item)
            if self.wantsToPlay {
                self.transport { await self.startActive(from: start, clean: asked == nil, epoch: mine) }
            } else {
                self.position = start
                self.state = .paused
                if start > 0 {
                    self.transport {
                        guard mine == self.epoch else { return }
                        await target.seek(to: start)
                    }
                }
            }
        }
    }

    /// Carica in anticipo il brano che verrà dopo (`nil` per toglierlo). Va chiamato quando arriva `onNeedsNext`,
    /// o prima: con un seguito pronto il passaggio è attaccato o dissolto, senza si sente un vuoto.
    public func prepareNext(_ item: EngineItem?) {
        if overlap != nil {
            // I due deck sono impegnati nella dissolvenza: si fa appena finisce.
            queuedPrepare = .some(item)
            return
        }
        cancelScheduled()
        prepareGeneration += 1
        let generation = prepareGeneration
        guard let item else {
            preparedItem = nil
            pendingAdvance = false
            if !other.isRetiring { other.unload() }
            return
        }
        if preparedItem == item, other.item == item { return }
        preparedItem = item
        let deck = other
        if !deck.isRetiring { deck.unload() }
        Task { @MainActor in
            await deck.retirement?.value
            guard generation == self.prepareGeneration else { return }
            do {
                try await deck.load(item, eq: self.storedSettings.eq, control: self.initialControl(for: item),
                                    outputDeviceUID: self.storedDeviceUID)
            } catch EngineError.superseded {
                return
            } catch {
                guard generation == self.prepareGeneration else { return }
                self.preparedItem = nil
                self.emit(.failed(item, Self.describe(error)))
                if self.pendingAdvance {
                    self.pendingAdvance = false
                    self.state = .ended
                }
                return
            }
            guard generation == self.prepareGeneration else { return }
            self.learnLoudness(of: item)
            if self.pendingAdvance { self.advance(manual: false) }
        }
    }

    public func play() {
        switch state {
        case .paused:
            wantsToPlay = true
            epoch += 1
            let mine = epoch
            state = .playing
            startTicker()
            transport { await self.resume(epoch: mine) }
        case .ended:
            guard let item = currentItem else { return }
            wantsToPlay = true
            epoch += 1
            let mine = epoch
            state = .playing
            startTicker()
            transport { await self.startActive(from: self.startPosition(for: item), clean: true, epoch: mine) }
        case .loading:
            wantsToPlay = true
        case .idle, .playing, .buffering, .failed:
            break
        }
    }

    public func pause() {
        switch state {
        case .loading:
            wantsToPlay = false
        case .playing, .buffering:
            wantsToPlay = false
            epoch += 1
            cancelScheduled()
            state = .paused
            let stopping = overlap.map { [active, decks[$0.outgoingIndex]] } ?? [active]
            transport {
                // Dieci millisecondi di discesa sull'uscita, poi si ferma: niente clic.
                let ramps = stopping.filter(\.isStarted).map { deck in
                    Task { @MainActor in await deck.rampVolume(to: 0, seconds: 0.012) }
                }
                for ramp in ramps { await ramp.value }
                for deck in stopping { deck.pauseNow() }
                self.position = self.clampedPosition(self.active.currentTime)
            }
        case .idle, .paused, .ended, .failed:
            break
        }
    }

    /// Va a un punto del brano corrente, in secondi.
    public func seek(to seconds: TimeInterval) {
        guard currentItem != nil, state != .idle else { return }
        if case .failed = state { return }
        if state == .loading {
            // Il brano non c'è ancora: il salto si fa appena è carico.
            pendingSeek = max(seconds, 0)
            position = max(seconds, 0)
            return
        }
        let target = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        seekGeneration += 1
        let mine = seekGeneration
        cancelScheduled()
        endOverlapNow()
        position = target
        askedNext = false
        if state == .ended { state = .paused }
        transport {
            // Di più salti in fila conta solo l'ultimo.
            guard mine == self.seekGeneration else { return }
            let deck = self.active
            if deck.isStarted {
                await deck.rampVolume(to: 0, seconds: 0.010)
                await deck.seek(to: target)
                // La salita la fa il tap sui primi campioni dopo il salto.
                deck.setRamp(1)
            } else {
                await deck.seek(to: target)
            }
            if mine == self.seekGeneration { self.position = self.clampedPosition(deck.currentTime) }
        }
    }

    /// Passa subito al brano preparato, con una dissolvenza corta. Falso se non ce n'è uno.
    @discardableResult
    public func skipToPrepared() -> Bool {
        if overlap != nil {
            // È già in corso il passaggio al brano preparato (che è diventato quello corrente): lo si chiude qui.
            endOverlapNow()
            return true
        }
        guard preparedItem != nil else { return false }
        guard other.isReady else {
            // Sta ancora caricando: parte appena è pronto.
            pendingAdvance = true
            return true
        }
        advance(manual: true)
        return true
    }

    /// Ferma e scarica tutto.
    public func stop() {
        epoch += 1
        prepareGeneration += 1
        cancelScheduled()
        overlap = nil
        pendingAdvance = false
        queuedPrepare = nil
        wantsToPlay = false
        for deck in decks {
            if deck.isStarted { retire(deck, fade: 0.012) } else { deck.unload() }
        }
        currentItem = nil
        preparedItem = nil
        position = 0
        duration = 0
        bufferedRanges = []
        levels = .silent
        state = .idle
    }

    /// La posizione nel brano letta in questo istante (per i testi sincronizzati).
    public var livePosition: TimeInterval {
        guard currentItem != nil, active.playerItem != nil else { return position }
        return clampedPosition(active.currentTime)
    }

    // MARK: Volume percepito

    /// Dice al motore il volume di un brano appena lo si conosce. Se il brano sta suonando ci arriva in 5 secondi.
    public func setLoudness(_ lufs: Double, truePeakDB: Double? = nil, forItemID id: String) {
        var analysis = analyses[id] ?? TrackAnalysis(integratedLUFS: nil, truePeakDB: 0, samplePeakDB: 0, leadingSilence: 0,
                                                     trailingSilence: 0, duration: 0)
        analysis.integratedLUFS = lufs
        // Senza picco si resta prudenti: come se il brano toccasse lo zero.
        analysis.truePeakDB = truePeakDB ?? 0
        analyses[id] = analysis
        reapplyGain(glide: 5)
    }

    /// Dice al motore il volume di un album intero (per il guadagno d'album).
    public func setAlbumLoudness(_ lufs: Double, truePeakDB: Double? = nil, forAlbumID id: String) {
        albumLoudness[id] = (lufs, truePeakDB)
        reapplyGain(glide: 5)
    }

    /// Il guadagno di normalizzazione che il motore sta applicando al brano corrente, in dB.
    public var currentNormalizationGainDB: Double {
        guard let item = currentItem else { return 0 }
        return gainDB(for: item)
    }

    // MARK: Partenze e passaggi

    /// Mette in fila un'operazione breve sul trasporto: una alla volta, nell'ordine in cui sono state chieste.
    private func transport(_ body: @escaping @MainActor () async -> Void) {
        let previous = transportTask
        transportTask = Task { @MainActor in
            await previous?.value
            await body()
        }
    }

    private func startPosition(for item: EngineItem) -> TimeInterval {
        guard storedSettings.trimSilence, let analysis = analyses[item.id] else { return 0 }
        return min(analysis.leadingSilence, max(analysis.duration - 0.05, 0))
    }

    /// Fa partire il deck corrente da `time`. La partenza è sempre a un'ora fissata, da un terzo a mezzo secondo
    /// più avanti: solo così il sistema non perde i primi campioni (con un `play()` semplice ne ammutolisce
    /// una sessantina di millisecondi).
    private func startActive(from time: TimeInterval, clean: Bool, epoch mine: Int) async {
        guard mine == epoch else { return }
        let deck = active
        guard deck.isReady else { return }
        if clean { deck.control.cleanStartToken &+= 1 }
        deck.control.endTime = deck.duration > 0 ? deck.duration : -1
        deck.control.gainDB = Float(deck.item.map { gainDB(for: $0) } ?? 0)
        deck.control.gainGlideSeconds = 0
        deck.publishControl()
        deck.pauseNow()
        await deck.seek(to: time)
        guard mine == epoch else { return }
        deck.setRamp(1)
        deck.start(atMediaTime: time, hostTime: CMTimeAdd(Deck.hostNow, Deck.time(clean ? Deck.cleanStartLead : Deck.startLead)))
        position = time
        state = .playing
        startTicker()
    }

    /// Riprende dopo una pausa. Se la pausa era caduta in mezzo a una dissolvenza ripartono tutti e due i deck insieme.
    private func resume(epoch mine: Int) async {
        guard mine == epoch else { return }
        guard let overlap else {
            let time = active.currentTime
            if active.duration > 0, time >= active.duration - 0.02 {
                // In pausa proprio in fondo: non c'è più niente da suonare, il brano è finito.
                naturalEnd()
                return
            }
            await startActive(from: time, clean: time < 0.0005, epoch: mine)
            return
        }
        let incoming = active
        let outgoing = decks[overlap.outgoingIndex]
        let inTime = incoming.currentTime
        let outTime = outgoing.currentTime
        await incoming.seek(to: inTime)
        await outgoing.seek(to: outTime)
        guard mine == epoch else { return }
        let host = CMTimeAdd(Deck.hostNow, Deck.time(Deck.startLead))
        incoming.setRamp(1)
        outgoing.setRamp(1)
        incoming.start(atMediaTime: inTime, hostTime: host)
        outgoing.start(atMediaTime: outTime, hostTime: host)
        state = .playing
    }

    /// Passa al brano preparato adesso: a mano (dissolvenza corta) o perché il brano è finito senza un passaggio programmato.
    private func advance(manual: Bool) {
        guard let next = preparedItem else { return }
        epoch += 1
        let mine = epoch
        cancelScheduled()
        endOverlapNow()
        let old = active
        let from = currentItem
        activeIndex = 1 - activeIndex
        let new = active
        currentItem = next
        preparedItem = nil
        askedNext = false
        pendingAdvance = false
        lateForSchedule = false
        duration = new.duration > 0 ? new.duration : (next.durationHint ?? 0)
        let start = startPosition(for: next)
        position = start
        bufferedRanges = new.bufferedRanges
        new.control.fadeInLength = 0
        new.control.fadeOutLength = 0
        if old.isStarted {
            // Il brano nuovo parte fra mezzo secondo: il vecchio resta pieno fino a 150 ms prima, poi scende.
            let fade = manual ? TransitionPlanner.manualSkipFade : 0.012
            retire(old, fade: fade, delay: wantsToPlay ? max(Deck.cleanStartLead - fade, 0) : 0)
        } else {
            old.unload()
        }
        emit(.transition(from: from, to: next))
        if wantsToPlay {
            state = .playing
            startTicker()
            transport { await self.startActive(from: start, clean: true, epoch: mine) }
        } else {
            state = .paused
            transport {
                guard mine == self.epoch else { return }
                await new.seek(to: start)
            }
        }
    }

    /// Sfuma un deck sull'uscita, lo ferma e lo svuota. Chi vuole riusarlo aspetta `retirement`.
    private func retire(_ deck: Deck, fade: TimeInterval, delay: TimeInterval = 0) {
        deck.retire(fade: fade, delay: delay)
    }

    private func waitForBuffer(_ deck: Deck, epoch mine: Int) async {
        // Un file remoto parte quando c'è abbastanza da suonare senza fermarsi subito (al più 15 secondi di attesa).
        guard let item = deck.item, !item.url.isFileURL else { return }
        var waited = 0.0
        while mine == epoch, !deck.isLikelyToKeepUp, waited < 15 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 0.05
        }
    }

    // MARK: Il battito

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.tick() else {
                    self?.ticker = nil
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    /// Un giro: aggiorna quello che si osserva e manda avanti i passaggi. Rende fra quanto rifarlo, o `nil` per smettere.
    @discardableResult
    func tick() -> TimeInterval? {
        guard currentItem != nil else { return nil }
        let deck = active

        if let scheduled, CMTimeCompare(Deck.hostNow, scheduled.hostTime) >= 0 { beginOverlap() }
        if let overlap {
            let outgoing = decks[overlap.outgoingIndex]
            if outgoing.hasEnded || !outgoing.isReady || outgoing.currentTime >= overlap.plan.outgoingEnd - 0.01 {
                finishOverlap()
            }
        }

        if state == .playing || state == .buffering || state == .paused, let item = currentItem, let why = deck.failureDescription {
            // Il lettore di sistema si è arreso a metà (rete caduta, file rovinato).
            cancelScheduled()
            deck.pauseNow()
            state = .failed(why)
            wantsToPlay = false
            emit(.failed(item, why))
            return nil
        }

        switch state {
        case .playing:
            if deck.isStarted, !deck.hasEnded { position = clampedPosition(deck.currentTime) }
            if deck.duration > 0 { duration = deck.duration }
            bufferedRanges = deck.bufferedRanges
            considerNext(deck)
        case .buffering:
            bufferedRanges = deck.bufferedRanges
            if deck.isLikelyToKeepUp, !resuming {
                // La rete ha recuperato: si riparte da dove ci si era fermati.
                resuming = true
                epoch += 1
                let mine = epoch
                transport {
                    await self.startActive(from: deck.currentTime, clean: false, epoch: mine)
                    self.resuming = false
                }
            }
        case .paused, .loading:
            if deck.isReady { bufferedRanges = deck.bufferedRanges }
        case .idle, .ended, .failed:
            if storedMetering {
                levels = .silent
                spectrum = []
            }
            return nil
        }
        updateMeters(playing: state == .playing)
        if state == .playing { return storedMetering ? 1.0 / 30 : 0.1 }
        return 0.25
    }

    private func clampedPosition(_ time: TimeInterval) -> TimeInterval {
        duration > 0 ? min(max(time, 0), duration) : max(time, 0)
    }

    private func timing(for item: EngineItem, deck: Deck) -> TrackTiming {
        let analysis = analyses[item.id]
        let length = deck.duration > 0 ? deck.duration : (item.durationHint ?? analysis?.duration ?? 0)
        return TrackTiming(duration: length, leadingSilence: analysis?.leadingSilence ?? 0, trailingSilence: analysis?.trailingSilence ?? 0)
    }

    /// Verso la fine del brano: chiede il successivo se manca, e programma il passaggio se c'è.
    private func considerNext(_ deck: Deck) {
        guard let item = currentItem, deck.isStarted, deck.duration > 0, overlap == nil else { return }
        let remaining = deck.duration - position
        if !askedNext, preparedItem == nil,
           remaining <= TransitionPlanner.needsNextLead(crossfadeSeconds: storedSettings.crossfadeSeconds) {
            askedNext = true
            emit(.needsNext(after: item))
        }
        guard scheduled == nil, !scheduling, !lateForSchedule, let next = preparedItem, other.isReady, other.item == next else { return }
        let plan = TransitionPlanner.plan(settings: storedSettings, outgoing: item, outgoingTiming: timing(for: item, deck: deck),
                                          incoming: next, incomingTiming: timing(for: next, deck: other))
        if plan.outgoingStart - position <= Self.scheduleWindow { schedule(from: deck, to: other, outgoing: item, incoming: next) }
    }

    /// Programma la partenza del brano successivo all'ora esatta in cui il corrente arriva al punto di passaggio.
    private func schedule(from outgoing: Deck, to incoming: Deck, outgoing outItem: EngineItem, incoming inItem: EngineItem) {
        scheduling = true
        scheduleGeneration += 1
        let generation = scheduleGeneration
        let mine = epoch
        Task { @MainActor in
            defer { self.scheduling = false }
            var plan = TransitionPlanner.plan(settings: self.storedSettings, outgoing: outItem, outgoingTiming: self.timing(for: outItem, deck: outgoing),
                                              incoming: inItem, incomingTiming: self.timing(for: inItem, deck: incoming),
                                              earliestOutgoingStart: outgoing.currentTime + Self.minimumScheduleLead)
            self.arm(plan, outgoing: outgoing, incoming: incoming, incomingItem: inItem)
            incoming.pauseNow()
            incoming.setRamp(1)
            await incoming.seek(to: plan.incomingStart)
            if plan.kind == .gapless, !self.storedSettings.eq.isFlat {
                // I blocchi del deck entrante cominciano a cadere da quando lo si avvia. Avviandolo subito dopo
                // una chiamata del tap uscente, il suo tap gira ogni volta poco dopo quell'altro: così, nel
                // blocco del cambio, chi esce ha già lasciato la memoria dei filtri quando chi entra la cerca.
                await self.waitForTapCallback(of: outgoing)
            }
            await incoming.preroll()

            let valid = generation == self.scheduleGeneration && mine == self.epoch && self.state == .playing
                && outgoing.isStarted && !outgoing.hasEnded && incoming.isReady && self.preparedItem == inItem
            guard valid else {
                if generation == self.scheduleGeneration { self.disarm(outgoing: outgoing, incoming: incoming) }
                return
            }
            var host = outgoing.hostTime(forMediaTime: plan.outgoingStart)
            if let h = host, CMTimeSubtract(h, Deck.hostNow).seconds < Deck.scheduledLead {
                // Preparare il secondo deck ha preso troppo: il punto di passaggio è ormai troppo vicino.
                // Lo si sposta più avanti accorciando la dissolvenza, se resta abbastanza brano.
                plan = TransitionPlanner.plan(settings: self.storedSettings, outgoing: outItem, outgoingTiming: self.timing(for: outItem, deck: outgoing),
                                              incoming: inItem, incomingTiming: self.timing(for: inItem, deck: incoming),
                                              earliestOutgoingStart: outgoing.currentTime + Deck.scheduledLead + 0.1)
                self.arm(plan, outgoing: outgoing, incoming: incoming, incomingItem: inItem)
                host = outgoing.hostTime(forMediaTime: plan.outgoingStart)
            }
            guard let host, CMTimeSubtract(host, Deck.hostNow).seconds >= Deck.scheduledLead,
                  plan.outgoingStart <= plan.outgoingEnd + 0.0005 else {
                // Non si fa più in tempo: il successivo partirà quando questo finisce, con un piccolo vuoto.
                self.disarm(outgoing: outgoing, incoming: incoming)
                self.scheduleGeneration += 1
                self.lateForSchedule = true
                return
            }
            incoming.start(atMediaTime: plan.incomingStart, hostTime: host)
            self.scheduled = Scheduled(plan: plan, hostTime: host, fromIndex: self.decks.firstIndex { $0 === outgoing } ?? 0)

            // Il battito se ne accorgerebbe comunque, ma con un decimo di secondo di grana: qui si passa all'ora giusta.
            let wait = max(CMTimeSubtract(host, Deck.hostNow).seconds, 0)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            if let now = self.scheduled, CMTimeCompare(now.hostTime, host) == 0 { self.tick() }
        }
    }

    @ObservationIgnored private var lateForSchedule = false

    /// Aspetta la prossima chiamata del tap di un deck (al più un decimo di secondo e qualcosa).
    private func waitForTapCallback(of deck: Deck) async {
        guard let context = deck.context else { return }
        var stats = TapStats()
        context.stats.take(into: &stats)
        let started = Date()
        while Date().timeIntervalSince(started) < 0.12 {
            try? await Task.sleep(nanoseconds: 1_000_000)
            if context.stats.take(into: &stats) { return }
        }
    }

    /// Dà ai due tap le dissolvenze del piano e, se i brani sono attaccati, il passaggio della memoria dei filtri.
    private func arm(_ plan: TransitionPlan, outgoing: Deck, incoming: Deck, incomingItem: EngineItem) {
        handoffToken &+= 1
        outgoing.control.fadeOutStart = plan.outgoingStart
        outgoing.control.fadeOutLength = plan.overlap
        outgoing.control.curve = plan.curve
        outgoing.control.endTime = plan.outgoingEnd
        incoming.control.fadeInStart = plan.incomingStart
        incoming.control.fadeInLength = plan.overlap
        incoming.control.fadeOutLength = 0
        incoming.control.curve = plan.curve
        incoming.control.cleanStartToken &+= 1
        incoming.control.endTime = incoming.duration > 0 ? incoming.duration : -1
        incoming.control.gainDB = Float(gainDB(for: incomingItem))
        incoming.control.gainGlideSeconds = 0
        if plan.kind == .gapless {
            outgoing.control.handoffOutToken = handoffToken
            incoming.control.handoffInToken = handoffToken
        }
        outgoing.publishControl()
        incoming.publishControl()
    }

    private func disarm(outgoing: Deck, incoming: Deck) {
        outgoing.control.fadeOutLength = 0
        outgoing.control.endTime = outgoing.duration > 0 ? outgoing.duration : -1
        incoming.control.fadeInLength = 0
        outgoing.publishControl()
        incoming.publishControl()
    }

    /// Annulla una partenza programmata che non è ancora avvenuta (pausa, salto, cambio di impostazioni).
    private func cancelScheduled() {
        scheduleGeneration += 1
        lateForSchedule = false
        guard let scheduled else { return }
        self.scheduled = nil
        let outgoing = decks[scheduled.fromIndex]
        let incoming = decks[1 - scheduled.fromIndex]
        incoming.pauseNow()
        disarm(outgoing: outgoing, incoming: incoming)
    }

    /// L'ora del passaggio è arrivata: il brano successivo diventa quello corrente.
    private func beginOverlap() {
        guard let scheduled, let next = preparedItem else {
            self.scheduled = nil
            return
        }
        self.scheduled = nil
        let outgoing = decks[scheduled.fromIndex]
        let from = currentItem
        activeIndex = 1 - scheduled.fromIndex
        let incoming = active
        currentItem = next
        preparedItem = nil
        askedNext = false
        lateForSchedule = false
        duration = incoming.duration > 0 ? incoming.duration : (next.durationHint ?? 0)
        position = clampedPosition(incoming.currentTime)
        bufferedRanges = incoming.bufferedRanges
        emit(.transition(from: from, to: next))
        if let from {
            overlap = Overlap(plan: scheduled.plan, outgoingIndex: scheduled.fromIndex, outgoingItem: from)
            if scheduled.plan.overlap <= 0 { finishOverlap() }
        } else {
            outgoing.unload()
        }
    }

    /// Il brano uscente ha finito di sentirsi.
    private func finishOverlap() {
        guard let overlap else { return }
        self.overlap = nil
        let outgoing = decks[overlap.outgoingIndex]
        emit(.itemEnded(overlap.outgoingItem))
        outgoing.pauseNow()
        outgoing.unload()
        active.control.fadeInLength = 0
        active.publishControl()
        if let queued = queuedPrepare {
            queuedPrepare = nil
            prepareNext(queued)
        }
    }

    /// Chiude subito una dissolvenza in corso (salto, nuovo brano): resta solo il brano entrante.
    private func endOverlapNow() {
        guard let overlap else { return }
        self.overlap = nil
        let outgoing = decks[overlap.outgoingIndex]
        if outgoing.isStarted { retire(outgoing, fade: 0.012) } else { outgoing.unload() }
        active.control.fadeInLength = 0
        active.publishControl()
        if let queued = queuedPrepare {
            queuedPrepare = nil
            prepareNext(queued)
        }
    }

    private func deckEnded(_ deck: Deck) {
        if let overlap, deck === decks[overlap.outgoingIndex] {
            finishOverlap()
            return
        }
        guard deck === active, currentItem != nil else { return }
        // Con un passaggio già programmato il successivo parte da solo proprio adesso.
        if scheduled != nil { return }
        guard state == .playing || state == .buffering else { return }
        naturalEnd()
    }

    /// Il brano corrente è arrivato in fondo senza un passaggio programmato.
    private func naturalEnd() {
        guard let item = currentItem else { return }
        position = duration
        emit(.itemEnded(item))
        if preparedItem != nil {
            if other.isReady {
                advance(manual: false)
            } else {
                pendingAdvance = true
                state = .loading
            }
        } else {
            wantsToPlay = false
            state = .ended
        }
    }

    private func deckStalled(_ deck: Deck) {
        guard deck === active, state == .playing, !deck.hasEnded else { return }
        // La rete non tiene il passo. Si ferma l'orologio: appena c'è di nuovo abbastanza audio si riparte.
        cancelScheduled()
        deck.pauseNow()
        state = .buffering
    }

    private func fail(_ item: EngineItem, _ error: Error) {
        let message = Self.describe(error)
        state = .failed(message)
        wantsToPlay = false
        emit(.failed(item, message))
    }

    private static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func emit(_ event: AudioEngineEvent) {
        continuation.yield(event)
        switch event {
        case .itemEnded(let item): onItemEnded?(item)
        case .transition(let from, let to): onTransition?(from, to)
        case .needsNext(let item): onNeedsNext?(item)
        case .failed: break
        }
    }

    // MARK: Impostazioni

    private func initialControl(for item: EngineItem) -> DeckControl {
        var control = DeckControl()
        control.gainDB = Float(gainDB(for: item))
        control.limiterEnabled = storedSettings.limiterEnabled
        control.mono = storedSettings.mono
        control.metering = storedMetering
        return control
    }

    private func applySettings(old: AudioSettings) {
        let new = storedSettings
        if new.eq != old.eq {
            for deck in decks { deck.setEQ(new.eq) }
            if new.rememberEQPerDevice, let deviceKey { storedSettings.deviceEQ[deviceKey] = new.eq }
        }
        if new.rememberEQPerDevice, !old.rememberEQPerDevice, let deviceKey {
            // Appena acceso: la curva di adesso è quella di questa uscita.
            storedSettings.deviceEQ[deviceKey] = new.eq
        }
        for deck in decks where deck.item != nil {
            deck.control.limiterEnabled = new.limiterEnabled
            deck.control.mono = new.mono
        }
        if new.normalization != old.normalization || new.albumMode != old.albumMode || new.limiterEnabled != old.limiterEnabled {
            reapplyGain(glide: 0.5)
        } else {
            for deck in decks where deck.item != nil { deck.publishControl() }
        }
        if new.crossfadeSeconds != old.crossfadeSeconds || new.smartCrossfade != old.smartCrossfade || new.trimSilence != old.trimSilence {
            // Il passaggio già programmato era fatto con le regole vecchie: si rifà.
            cancelScheduled()
        }
        if new.normalization != .off || new.trimSilence {
            if let item = currentItem { learnLoudness(of: item) }
            if let item = preparedItem { learnLoudness(of: item) }
        }
    }

    private func gainDB(for item: EngineItem) -> Double {
        let target = storedSettings.normalization
        guard target != .off else { return 0 }
        let analysis = analyses[item.id]
        var lufs = analysis?.integratedLUFS ?? item.loudnessLUFS
        var peak: Double? = analysis?.integratedLUFS != nil ? analysis?.truePeakDB : nil
        if storedSettings.albumMode, let album = item.albumID, let known = albumLoudness[album] {
            lufs = known.lufs
            peak = known.peak
        }
        guard let lufs else { return 0 }
        return NormalizationGain.gainDB(measuredLUFS: lufs, truePeakDB: peak, target: target,
                                        limiterAvailable: storedSettings.limiterEnabled)
    }

    private func reapplyGain(glide: Double) {
        for deck in decks {
            guard let item = deck.item else { continue }
            deck.control.gainDB = Float(gainDB(for: item))
            deck.control.gainGlideSeconds = Float(glide)
            deck.publishControl()
        }
    }

    /// Cerca la misura di un brano: prima in memoria, poi (se la regola lo permette) misurandolo.
    private func learnLoudness(of item: EngineItem) {
        guard analyses[item.id]?.duration ?? 0 <= 0 else { return }
        let wanted = storedSettings.normalization != .off || storedSettings.trimSilence
        let policy = loudnessAnalysis
        Task { @MainActor in
            var found = await self.analyzer.cached(item.id)
            if found == nil, wanted {
                let allowed = policy == .all || (policy == .localFiles && item.url.isFileURL)
                if allowed { found = try? await self.analyzer.analyze(item) }
            }
            guard var found else { return }
            if found.integratedLUFS == nil, let hint = self.analyses[item.id]?.integratedLUFS {
                // Una misura data a mano vale più di "silenzio".
                found.integratedLUFS = hint
            }
            self.analyses[item.id] = found
            if self.storedSettings.albumMode, let album = item.albumID, self.albumLoudness[album] == nil,
               let estimate = await self.analyzer.albumLoudness(albumID: album) {
                self.albumLoudness[album] = (estimate.lufs, estimate.truePeakDB)
            }
            // Scoperto a brano già partito: ci si arriva piano, in cinque secondi.
            self.reapplyGain(glide: 5)
        }
    }

    // MARK: Uscite audio

    private func refreshDevices() {
        outputDevices = OutputDeviceCatalog.devices()
        outputLatency = OutputDeviceCatalog.latency(forUID: storedDeviceUID)
        deviceKey = storedDeviceUID ?? OutputDeviceCatalog.defaultDeviceUID()
    }

    private func applyOutputDevice() {
        #if os(macOS)
        for deck in decks { deck.player.audioOutputDeviceUniqueID = storedDeviceUID }
        #endif
        devicesChanged()
    }

    private func devicesChanged() {
        let previousKey = deviceKey
        refreshDevices()
        // Se l'uscita scelta è sparita (cuffie staccate) si torna a quella di sistema.
        if let chosen = storedDeviceUID, !outputDevices.contains(where: { $0.uid == chosen }) {
            storedDeviceUID = nil
            #if os(macOS)
            for deck in decks { deck.player.audioOutputDeviceUniqueID = nil }
            #endif
            refreshDevices()
        }
        guard deviceKey != previousKey, storedSettings.rememberEQPerDevice, let deviceKey else { return }
        if let remembered = storedSettings.deviceEQ[deviceKey], remembered != storedSettings.eq {
            storedSettings.eq = remembered
            for deck in decks { deck.setEQ(remembered) }
        } else if storedSettings.deviceEQ[deviceKey] == nil {
            storedSettings.deviceEQ[deviceKey] = storedSettings.eq
        }
    }

    // MARK: Livelli e spettro

    private func updateMeters(playing: Bool) {
        guard storedMetering else { return }
        let stamp = Date()
        let elapsed = min(max(stamp.timeIntervalSince(lastMeterUpdate), 0), 1)
        lastMeterUpdate = stamp
        guard playing, let context = active.context, let format = context.currentFormat, format.usable, let ring = context.meterRing else {
            // Niente audio (pausa, caricamento): le lancette scendono col tempo che passa davvero.
            if let meters {
                meters.decay(seconds: elapsed)
                levels = meters.levels
                spectrum = meters.bands
            }
            return
        }
        if meters == nil || meters?.sampleRate != format.sampleRate {
            meters = MeterState(sampleRate: format.sampleRate)
        }
        guard let meters else { return }
        // Il tap lavora in anticipo: dal nastro si prende il tratto che sta suonando adesso.
        let now = Int64((active.currentTime * format.sampleRate).rounded())
        meters.update(from: ring, at: now)
        levels = meters.levels
        spectrum = meters.bands
    }
}

/// La memoria di lavoro per livelli e spettro, presa una volta per frequenza di campionamento.
@MainActor
final class MeterState {
    let sampleRate: Double
    private let analyzer: SpectrumAnalyzer
    private var left: LevelMeter
    private var right: LevelMeter
    nonisolated(unsafe) private let bufferL: UnsafeMutablePointer<Float>
    nonisolated(unsafe) private let bufferR: UnsafeMutablePointer<Float>
    private let capacity = 8192
    private var lastPosition: Int64 = -1
    private(set) var bands: [Float]
    private var scratch: [Float]

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        analyzer = SpectrumAnalyzer(sampleRate: sampleRate)
        left = LevelMeter(sampleRate: sampleRate)
        right = LevelMeter(sampleRate: sampleRate)
        bufferL = .allocate(capacity: capacity)
        bufferR = .allocate(capacity: capacity)
        bufferL.initialize(repeating: 0, count: capacity)
        bufferR.initialize(repeating: 0, count: capacity)
        bands = [Float](repeating: Decibels.floor, count: analyzer.bandCount)
        scratch = [Float](repeating: 0, count: analyzer.bandCount)
    }

    deinit {
        bufferL.deallocate()
        bufferR.deallocate()
    }

    var levels: Levels { Levels(left: left.level, right: right.level) }

    func decay(seconds: Double) {
        let frames = Int(seconds * sampleRate)
        left.decay(frames: frames)
        right.decay(frames: frames)
        for i in bands.indices { bands[i] = max(bands[i] - Float(seconds) * 40, Decibels.floor) }
    }

    func update(from ring: TapeRing, at position: Int64) {
        // Livelli: i campioni suonati dall'ultimo giro (al più la capienza).
        var window = lastPosition >= 0 ? Int(position - lastPosition) : Int(sampleRate / 30)
        lastPosition = position
        if window <= 0 || window > capacity { window = min(max(Int(sampleRate / 30), 1), capacity) }
        if ring.read(endingAt: position, frames: window, left: bufferL, right: bufferR) {
            left.process(bufferL, count: window)
            right.process(bufferR, count: window)
        } else {
            left.decay(frames: window)
            right.decay(frames: window)
        }
        // Spettro: gli ultimi 1024 campioni, i due canali sommati.
        let size = analyzer.fftSize
        if ring.read(endingAt: position, frames: size, left: bufferL, right: bufferR) {
            for i in 0..<size { bufferL[i] = (bufferL[i] + bufferR[i]) * 0.5 }
            scratch.withUnsafeMutableBufferPointer { analyzer.analyze(bufferL, into: $0.baseAddress!) }
            // Sale subito, scende piano: così le barre non tremano.
            let fall = Float(window) / Float(sampleRate) * 40
            for i in bands.indices { bands[i] = max(scratch[i], bands[i] - fall) }
        } else {
            let fall = Float(window) / Float(sampleRate) * 40
            for i in bands.indices { bands[i] = max(bands[i] - fall, Decibels.floor) }
        }
    }
}
