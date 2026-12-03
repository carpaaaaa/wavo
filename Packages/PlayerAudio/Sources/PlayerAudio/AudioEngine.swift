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

    public private(set) var state: EngineState = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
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
    /// Lo stato è cambiato: chi racconta cosa suona lo ridice (come `WebEngine.onStateChange`).
    @ObservationIgnored public var onStateChange: (@MainActor (EngineState) -> Void)?
    @ObservationIgnored public var onTransition: (@MainActor (_ from: EngineItem?, _ to: EngineItem) -> Void)?
    /// Chiede il brano successivo: 30 secondi prima della fine, o dissolvenza più 10 secondi se è di più.
    /// Arriva di nuovo se il seguito dato non si apre.
    @ObservationIgnored public var onNeedsNext: (@MainActor (EngineItem) -> Void)?
    /// Un brano non si è potuto suonare (o preparare): lo stesso dell'evento `.failed`. Dopo un seguito che non
    /// si apre arriva di nuovo `onNeedsNext`.
    @ObservationIgnored public var onFailed: (@MainActor (_ item: EngineItem?, _ message: String) -> Void)?
    /// Quanti secondi di attesa della rete senza progressi, mentre si dovrebbe suonare, prima di arrendersi
    /// con `.failed`. Zero o meno: si aspetta per sempre.
    @ObservationIgnored public var bufferingTimeout: TimeInterval = 15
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
    /// Il compito che sta armando il passaggio, e il suo numero: annullare lo ferma e libera subito il posto.
    @ObservationIgnored private var schedulingTask: Task<Void, Never>?
    @ObservationIgnored private var schedulingID: Int?
    /// Il deck uscente di un passaggio armato (anche se non ancora programmato): annullare deve disarmarlo.
    @ObservationIgnored private var armedFromIndex: Int?
    @ObservationIgnored private var scheduleGeneration = 0
    @ObservationIgnored private var overlap: Overlap?
    @ObservationIgnored private var askedNext = false
    @ObservationIgnored private var pendingAdvance = false
    @ObservationIgnored private var queuedPrepare: EngineItem??
    @ObservationIgnored private var prepareGeneration = 0
    @ObservationIgnored private var seekGeneration = 0
    @ObservationIgnored private var analyses: [String: TrackAnalysis] = [:]
    @ObservationIgnored private var albumLoudness: [String: (lufs: Double, peak: Double?)] = [:]
    /// Gli album il cui volume è stato dato a mano: la stima dalle misure non lo sostituisce.
    @ObservationIgnored private var manualAlbums: Set<String> = []
    @ObservationIgnored private var handoffToken: UInt32 = 0
    @ObservationIgnored private var deviceObserver: OutputDeviceObserver?
    @ObservationIgnored private var deviceKey: String?
    @ObservationIgnored private let continuation: AsyncStream<AudioEngineEvent>.Continuation
    @ObservationIgnored private var meters: MeterState?
    @ObservationIgnored private var resuming = false
    @ObservationIgnored private var pendingSeek: TimeInterval?
    @ObservationIgnored private var lastMeterUpdate = Date()
    /// L'attesa della rete in corso: l'ultimo segno di progresso visto e quanto si è aspettato da allora.
    @ObservationIgnored private var waiting: (state: EngineState, mark: Double, waited: TimeInterval, last: Date)?
    /// Il brano è finito e si aspetta il seguito che sta caricando: se il seguito non si apre, è una fine.
    @ObservationIgnored private var endedWaitingForNext = false
    /// L'ultimo tempo dell'uscente visto andare avanti durante una dissolvenza.
    @ObservationIgnored private var outgoingWatch: (time: TimeInterval, since: Date)?

    private var active: Deck { decks[activeIndex] }
    private var other: Deck { decks[1 - activeIndex] }

    /// Quanto prima del punto di passaggio si programma la partenza del brano successivo.
    static let scheduleWindow: TimeInterval = 3
    /// Il margine minimo fra adesso e una partenza programmata.
    static let minimumScheduleLead: TimeInterval = 0.45
    /// Quanto dura la salita quando un'entrata si chiude prima del tempo (salto, uscente fermo).
    static let fadeInRelease: TimeInterval = 0.15
    /// Dopo quanto un uscente fermo (senza avvisi) chiude la dissolvenza.
    static let outgoingStuckLimit: TimeInterval = 1.5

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
            deck.onFailed = { [weak self] deck in self?.deckFailed(deck) }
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
        endedWaitingForNext = false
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
            endedWaitingForNext = false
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
                // Il seguito manca di nuovo: lo si richiede.
                self.askedNext = false
                if self.pendingAdvance {
                    self.pendingAdvance = false
                    // Solo una fine naturale in attesa del seguito diventa una fine; un salto chiesto mentre il
                    // brano suonava (o caricava) lo lascia stare.
                    if self.endedWaitingForNext {
                        self.endedWaitingForNext = false
                        self.wantsToPlay = false
                        self.state = .ended
                    }
                }
                // Per ultimo: chi riceve l'errore può già chiedere un altro brano.
                self.emit(.failed(item, Self.describe(error)))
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
                // Dodici millisecondi di discesa sull'uscita, poi si ferma: niente clic.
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
        // Dopo il salto il brano suona da solo: un'entrata rimasta (chiusa da poco) lo zittirebbe tornando indietro.
        clearFadeIn(active)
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
            if mine == self.seekGeneration {
                // Un passaggio programmato mentre il salto era in volo usava l'orologio di prima: si rifà.
                self.cancelScheduled()
                self.position = self.clampedPosition(deck.currentTime)
            }
        }
    }

    /// Passa subito al brano preparato, con una dissolvenza corta. Falso se non ce n'è uno.
    @discardableResult
    public func skipToPrepared() -> Bool {
        if overlap != nil {
            // È già in corso il passaggio al brano preparato (che è diventato quello corrente): lo si chiude qui,
            // portando su il brano entrante in fretta ma senza gradino.
            endOverlapNow(rampIn: true)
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
        endedWaitingForNext = false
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

    /// Dice al motore il volume di un album intero (per il guadagno d'album). Vale più della stima fatta dalle misure.
    public func setAlbumLoudness(_ lufs: Double, truePeakDB: Double? = nil, forAlbumID id: String) {
        albumLoudness[id] = (lufs, truePeakDB)
        manualAlbums.insert(id)
        reapplyGain(glide: 5)
    }

    /// Vero se il brano corrente arriva al tap in un formato che la catena non tratta (più di due canali, o non
    /// in virgola mobile a 32 bit): suona com'è, senza equalizzatore, normalizzazione e limitatore. Le
    /// dissolvenze in quel caso le fa il volume del lettore.
    public var isProcessingUnavailable: Bool {
        guard currentItem != nil, let format = active.context?.currentFormat else { return false }
        return !format.usable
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
        // Fuori da una dissolvenza il brano suona da solo: niente entrata rimasta da prima.
        if overlap == nil { deck.control.fadeInLength = 0 }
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
        endedWaitingForNext = false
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

        if let scheduled, CMTimeCompare(Deck.hostNow, scheduled.hostTime) >= 0 { beginOverlap() }
        if let overlap {
            let outgoing = decks[overlap.outgoingIndex]
            if let why = outgoing.failureDescription {
                // L'uscente si è rotto: la dissolvenza finisce qui.
                finishOverlap(early: true, failure: why)
            } else if outgoing.hasEnded || !outgoing.isReady || outgoing.currentTime >= overlap.plan.outgoingEnd - 0.01 {
                finishOverlap()
            } else if isOutgoingStuck(outgoing) {
                // Fermo senza che il sistema lo dica: non si aspetta per sempre, la coda deve poter ripartire.
                finishOverlap(early: true)
            }
        }
        // Dopo l'eventuale passaggio: il deck da leggere è quello entrante.
        let deck = active

        if state == .playing || state == .buffering || state == .paused, let why = deck.failureDescription {
            // Il lettore di sistema si è arreso a metà (rete caduta, file rovinato).
            failActive(why)
            return nil
        }
        if let why = waitedTooLong(deck) {
            failActive(why)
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
        // Con l'orologio fermo (salto appena fatto) l'ora del passaggio non si può ancora calcolare.
        guard scheduled == nil, schedulingID == nil, !lateForSchedule, let next = preparedItem, other.isReady, other.item == next,
              deck.isClockRunning else { return }
        let plan = TransitionPlanner.plan(settings: storedSettings, outgoing: item, outgoingTiming: timing(for: item, deck: deck),
                                          incoming: next, incomingTiming: timing(for: next, deck: other))
        if plan.outgoingStart - position <= Self.scheduleWindow { schedule(from: deck, to: other, outgoing: item, incoming: next) }
    }

    /// Programma la partenza del brano successivo all'ora esatta in cui il corrente arriva al punto di passaggio.
    private func schedule(from outgoing: Deck, to incoming: Deck, outgoing outItem: EngineItem, incoming inItem: EngineItem) {
        scheduleGeneration += 1
        let generation = scheduleGeneration
        let mine = epoch
        schedulingID = generation
        armedFromIndex = decks.firstIndex { $0 === outgoing }
        schedulingTask = Task { @MainActor in
            // Solo il compito ancora in carica libera il posto: uno annullato non tocca quello di un altro.
            defer {
                if self.schedulingID == generation {
                    self.schedulingID = nil
                    self.schedulingTask = nil
                }
            }
            var plan = TransitionPlanner.plan(settings: self.storedSettings, outgoing: outItem, outgoingTiming: self.timing(for: outItem, deck: outgoing),
                                              incoming: inItem, incomingTiming: self.timing(for: inItem, deck: incoming),
                                              earliestOutgoingStart: outgoing.currentTime + Self.minimumScheduleLead)
            self.arm(plan, outgoing: outgoing, incoming: incoming, incomingItem: inItem)
            incoming.pauseNow()
            incoming.setRamp(1)
            await incoming.seek(to: plan.incomingStart)
            // Annullato mentre aspettava: i deck forse li sta già usando qualcun altro, non si tocca più niente.
            guard generation == self.scheduleGeneration else { return }
            if plan.kind == .gapless, !self.storedSettings.eq.isFlat {
                // I blocchi del deck entrante cominciano a cadere da quando lo si avvia. Avviandolo subito dopo
                // una chiamata del tap uscente, il suo tap gira ogni volta poco dopo quell'altro: così, nel
                // blocco del cambio, chi esce ha già lasciato la memoria dei filtri quando chi entra la cerca.
                await self.waitForTapCallback(of: outgoing)
                guard generation == self.scheduleGeneration else { return }
            }
            await incoming.preroll()
            guard generation == self.scheduleGeneration else { return }

            let valid = generation == self.scheduleGeneration && mine == self.epoch && self.state == .playing
                && outgoing.isStarted && !outgoing.hasEnded && incoming.isReady && self.preparedItem == inItem
            guard valid else {
                self.disarm(outgoing: outgoing, incoming: incoming)
                return
            }
            var host = outgoing.hostTime(forMediaTime: plan.outgoingStart)
            guard host != nil else {
                // L'orologio del brano uscente è fermo (subito dopo un salto il lettore si rimette in moto):
                // non è tardi, non si sa ancora quando. Si riprova al prossimo giro.
                self.disarm(outgoing: outgoing, incoming: incoming)
                return
            }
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
            // Un tap che non sa sfumare: l'entrante parte muto e sale col volume del lettore (in `beginOverlap`).
            if plan.overlap > 0, incoming.needsVolumeFades { incoming.setRamp(0) }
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
        guard deck.context != nil else { return }
        deck.refreshStats()
        let started = Date()
        while Date().timeIntervalSince(started) < 0.12, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000)
            if deck.refreshStats() { return }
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
        armedFromIndex = nil
        outgoing.control.fadeOutLength = 0
        outgoing.control.endTime = outgoing.duration > 0 ? outgoing.duration : -1
        incoming.control.fadeInLength = 0
        outgoing.publishControl()
        incoming.publishControl()
    }

    /// Annulla un passaggio non ancora avvenuto (pausa, salto, cambio di impostazioni), anche se lo si sta
    /// ancora armando: le dissolvenze tornano via e il battito può rifarlo subito.
    private func cancelScheduled() {
        scheduleGeneration += 1
        lateForSchedule = false
        schedulingTask?.cancel()
        schedulingTask = nil
        schedulingID = nil
        let from = scheduled?.fromIndex ?? armedFromIndex
        scheduled = nil
        armedFromIndex = nil
        guard let from else { return }
        let outgoing = decks[from]
        let incoming = decks[1 - from]
        if incoming.isStarted { incoming.pauseNow() }
        disarm(outgoing: outgoing, incoming: incoming)
    }

    /// L'ora del passaggio è arrivata: il brano successivo diventa quello corrente.
    private func beginOverlap() {
        guard let scheduled, let next = preparedItem else {
            // Il seguito non c'è più: niente passaggio, e il deck entrante non resta acceso.
            cancelScheduled()
            return
        }
        self.scheduled = nil
        // Da qui le dissolvenze armate sono quelle vere della sovrapposizione.
        armedFromIndex = nil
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
        let length = scheduled.plan.overlap
        if length > 0 {
            // Dove il tap non sa sfumare lo fa il volume del lettore, con la stessa curva e da adesso, che è
            // quando la sovrapposizione si sente.
            if incoming.needsVolumeFades { Task { await incoming.rampVolume(to: 1, seconds: length, curve: scheduled.plan.curve) } }
            if outgoing.needsVolumeFades { Task { await outgoing.rampVolume(to: 0, seconds: length, curve: scheduled.plan.curve) } }
        }
        if let from {
            overlap = Overlap(plan: scheduled.plan, outgoingIndex: scheduled.fromIndex, outgoingItem: from)
        } else {
            outgoing.unload()
        }
        // Si avvisa a sovrapposizione già registrata: un `prepareNext` chiesto dall'avviso va in coda invece di
        // scaricare il deck uscente mentre suona.
        emit(.transition(from: from, to: next))
        if from != nil, length <= 0 { finishOverlap() }
    }

    /// Il brano uscente ha finito di sentirsi: arrivato in fondo, oppure (`early`) fermo o rotto prima della fine.
    /// Prima si sistema tutto e solo alla fine si avvisa: chi riceve l'evento trova i deck già liberi.
    private func finishOverlap(early: Bool = false, failure: String? = nil) {
        guard let overlap else { return }
        self.overlap = nil
        outgoingWatch = nil
        let outgoing = decks[overlap.outgoingIndex]
        if early {
            if failure != nil { outgoing.noteFailure() }
            if outgoing.isStarted { retire(outgoing, fade: 0.012) } else { outgoing.unload() }
            // L'entrante era a metà salita: ci arriva in fretta, senza gradino.
            releaseFadeIn(active)
        } else {
            outgoing.pauseNow()
            outgoing.unload()
            active.control.fadeInLength = 0
            active.publishControl()
        }
        if let queued = queuedPrepare {
            queuedPrepare = nil
            prepareNext(queued)
        }
        if let failure { emit(.failed(overlap.outgoingItem, failure)) }
        emit(.itemEnded(overlap.outgoingItem))
    }

    /// Chiude subito una dissolvenza in corso (salto, nuovo brano): resta solo il brano entrante.
    /// Con `rampIn` l'entrante sale in 150 ms invece di saltare al pieno; l'uscente scende negli stessi 150 ms,
    /// ma solo quando quella salita si sente (il tap lavora in anticipo, il volume del lettore no).
    private func endOverlapNow(rampIn: Bool = false) {
        guard let overlap else { return }
        self.overlap = nil
        outgoingWatch = nil
        let outgoing = decks[overlap.outgoingIndex]
        if rampIn {
            let lead = active.tapLead ?? 0
            if outgoing.isStarted { retire(outgoing, fade: Self.fadeInRelease, delay: lead) } else { outgoing.unload() }
            releaseFadeIn(active)
        } else {
            if outgoing.isStarted { retire(outgoing, fade: 0.012) } else { outgoing.unload() }
            clearFadeIn(active)
        }
        if let queued = queuedPrepare {
            queuedPrepare = nil
            prepareNext(queued)
        }
    }

    private func clearFadeIn(_ deck: Deck) {
        guard deck.control.fadeInLength != 0 else { return }
        deck.control.fadeInLength = 0
        deck.publishControl()
    }

    /// Chiede al tap di chiudere l'entrata in corso in `fadeInRelease`. Poco dopo, a salita finita, l'entrata
    /// si toglie del tutto: così un salto indietro o una ripresa non la ritrovano.
    private func releaseFadeIn(_ deck: Deck) {
        if deck.needsVolumeFades, deck.rampFactor < 1 {
            // L'entrata la stava facendo il volume del lettore: la si chiude lì.
            Task { await deck.rampVolume(to: 1, seconds: Self.fadeInRelease) }
        }
        guard deck.control.fadeInLength > 0 else { return }
        deck.control.fadeInReleaseToken &+= 1
        deck.control.fadeInReleaseSeconds = Self.fadeInRelease
        deck.publishControl()
        let token = deck.control.fadeInReleaseToken
        let start = deck.control.fadeInStart, length = deck.control.fadeInLength
        let item = deck.item
        Task { @MainActor [weak deck] in
            // Il tap lavora al più un quarto di secondo avanti: dopo un secondo la salita è finita da un pezzo.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let deck, deck.item == item, deck.control.fadeInReleaseToken == token,
                  deck.control.fadeInStart == start, deck.control.fadeInLength == length else { return }
            deck.control.fadeInLength = 0
            deck.publishControl()
        }
    }

    /// Vero se durante una dissolvenza che sta suonando il brano uscente non va avanti da troppo.
    private func isOutgoingStuck(_ outgoing: Deck) -> Bool {
        guard state == .playing, outgoing.isStarted else {
            outgoingWatch = nil
            return false
        }
        let time = outgoing.currentTime
        let now = Date()
        guard let watch = outgoingWatch, time <= watch.time + 0.001 else {
            outgoingWatch = (time, now)
            return false
        }
        return now.timeIntervalSince(watch.since) > Self.outgoingStuckLimit
    }

    /// Se si sta aspettando la rete senza progressi da più di `bufferingTimeout`, il perché dell'errore.
    /// Progresso vuol dire: suonando, la posizione che avanza; in attesa, il tratto scaricato che cresce.
    private func waitedTooLong(_ deck: Deck) -> String? {
        // Solo la rete: un file locale fermo non aspetta niente (se l'ha fermato il sistema, riparte).
        let remote = deck.item.map { !$0.url.isFileURL } ?? false
        guard bufferingTimeout > 0, remote, state == .buffering || (state == .playing && deck.isStarted) else {
            waiting = nil
            return nil
        }
        let mark = state == .buffering ? (deck.bufferedRanges.map(\.upperBound).max() ?? 0) : deck.currentTime
        let now = Date()
        // Ogni cambio conta, anche all'indietro: dopo un passaggio o un salto il tempo riparte più in basso.
        guard var current = waiting, current.state == state, abs(mark - current.mark) <= 0.001 else {
            waiting = (state, mark, 0, now)
            return nil
        }
        // Si sommano i giri, al più mezzo secondo l'uno: col Mac addormentato il primo giro al risveglio non
        // deve contare tutta la notte.
        current.waited += min(max(now.timeIntervalSince(current.last), 0), 0.5)
        current.last = now
        waiting = current
        guard current.waited > bufferingTimeout else { return nil }
        var why = "stopped waiting for the network after \(Int(current.waited.rounded())) s"
        if let status = deck.lastHTTPStatus { why += " (HTTP \(status))" }
        return why
    }

    /// Il brano corrente non si può più suonare: tutto fermo, stato e avviso.
    private func failActive(_ why: String) {
        guard let item = currentItem else { return }
        cancelScheduled()
        endOverlapNow()
        active.pauseNow()
        active.noteFailure()
        waiting = nil
        state = .failed(why)
        wantsToPlay = false
        emit(.failed(item, why))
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
                endedWaitingForNext = true
                state = .loading
            }
        } else {
            wantsToPlay = false
            state = .ended
        }
    }

    private func deckStalled(_ deck: Deck) {
        if let overlap, deck === decks[overlap.outgoingIndex] {
            // L'uscente si è fermato (rete): la dissolvenza finisce qui e l'entrante sale in fretta.
            finishOverlap(early: true)
            return
        }
        guard deck === active, state == .playing, !deck.hasEnded else { return }
        // La rete non tiene il passo. Si ferma l'orologio: appena c'è di nuovo abbastanza audio si riparte.
        cancelScheduled()
        deck.pauseNow()
        state = .buffering
    }

    private func deckFailed(_ deck: Deck) {
        if let overlap, deck === decks[overlap.outgoingIndex] {
            finishOverlap(early: true, failure: deck.failureDescription)
            return
        }
        // Il deck corrente: se ne occupa il battito, con lo stesso percorso di ogni altro errore.
        if deck === active, currentItem != nil { tick() }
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
        case .failed(let item, let message): onFailed?(item, message)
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
            // Anche per i brani già misurati: lì si rilegge la stima d'album (serve appena si accende il modo album).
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
        guard analyses[item.id]?.duration ?? 0 <= 0 else {
            // Misura già nota: può mancare (o essere vecchia) solo la stima del suo album.
            refreshAlbumLoudness(for: item)
            return
        }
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
            // Scoperto a brano già partito: ci si arriva piano, in cinque secondi.
            self.reapplyGain(glide: 5)
            // Un brano misurato in più cambia la stima del suo album.
            self.refreshAlbumLoudness(for: item)
        }
    }

    /// Rilegge la stima del volume dell'album di un brano dalle misure ricordate (cambia a ogni brano misurato in
    /// più). Solo col modo album acceso; un volume d'album dato a mano resta quello.
    private func refreshAlbumLoudness(for item: EngineItem) {
        guard storedSettings.albumMode, storedSettings.normalization != .off, let album = item.albumID,
              !manualAlbums.contains(album) else { return }
        Task { @MainActor in
            guard let estimate = await self.analyzer.albumLoudness(albumID: album), !self.manualAlbums.contains(album) else { return }
            if let known = self.albumLoudness[album], known.lufs == estimate.lufs, known.peak == estimate.truePeakDB { return }
            self.albumLoudness[album] = (estimate.lufs, estimate.truePeakDB)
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
