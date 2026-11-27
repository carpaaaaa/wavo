import CoreAudio
import Foundation
import PlayerDSP

/// Lo stato del motore, più fine di quello che vede l'app.
public enum EngineState: Sendable, Equatable {
    case off
    /// Nessun aiutante nostro con l'audio aperto: si aspetta che il lettore web parta.
    case waitingForPlayer
    /// Tap acceso in ascolto: l'originale si sente com'è, si aspetta suono vero.
    case listening
    /// Un tentativo è fallito, se ne farà un altro fra poco. L'originale si sente com'è.
    case retrying(String)
    /// L'originale è zittito e si sente la nostra uscita elaborata.
    case active
    case needsPermission
    case unavailable(String)
}

/// Come si zittisce l'originale.
public enum MuteStrategy: Sendable, Equatable {
    /// Cambiando il tap vivo (il modo normale).
    case live
    /// Rifacendo il tap già muto (ripiego opzionale, solo se il cambio dal vivo non funziona).
    case rebuild
}

/// Da dove leggere livelli e spettro: il nastro del renderer in uso.
public struct MeterSource: Sendable {
    public let ring: TapeRing
    public let sampleRate: Double
}

/// Quello che il motore racconta a chi lo usa, a ogni cambio.
public struct EngineReport: Sendable {
    public var state: EngineState
    /// Secondi aggiunti dal percorso rispetto all'audio diretto (stima, vedi NOTES).
    public var latency: Double
    public var meter: MeterSource?
    public var muteStrategy: MuteStrategy
    public var targets: TargetSet
    public var output: OutputDevice?
    public var pathInfo: PathInfo?
}

public struct TapEngineConfig: Sendable {
    public var policy = TapPolicy.Config()
    public var rampSeconds = 0.025
    /// Ripiego: se zittire il tap vivo non funziona, rifarlo già muto. Spento di serie: un tap creato muto è muto
    /// prima di aver dimostrato di portare suono, e questo va contro la regola "mai l'originale zitto e noi niente".
    public var allowMutedRebuild = false
    /// I cambi arrivano a raffica (un dispositivo che cambia ne manda diversi): si aspetta che si calmino.
    public var changeDebounce = 0.2
    /// Le attese fra un tentativo fallito e il successivo; finite queste, `unavailable`.
    public var retryDelays: [Double] = [1, 2, 4]

    public init() {}
}

/// Un percorso vivo: tap, aggregato, IOProc e renderer. Chi lo tiene ne è il padrone: se lo lascia andare senza
/// smontarlo, lo smonta il `deinit`, così l'originale non resta mai zittito da un oggetto dimenticato.
final class LivePath: @unchecked Sendable {
    let backend: any TapBackend
    let tap: TapHandle
    let aggregate: AudioObjectID
    let io: IOProcHandle
    let renderer: TapRenderer
    let info: PathInfo
    let output: OutputDevice
    var mute: TapMute
    var observation: (any TapObservation)?
    private(set) var isTornDown = false

    init(backend: any TapBackend, tap: TapHandle, aggregate: AudioObjectID, io: IOProcHandle, renderer: TapRenderer,
         info: PathInfo, output: OutputDevice, mute: TapMute) {
        self.backend = backend
        self.tap = tap
        self.aggregate = aggregate
        self.io = io
        self.renderer = renderer
        self.info = info
        self.output = output
        self.mute = mute
    }

    /// Smonta nell'ordine giusto: prima si ridà voce all'originale, poi si spegne la nostra uscita (con la rampa,
    /// se c'è tempo), poi IOProc, aggregato, tap. Ogni passo si tenta anche se il precedente è fallito:
    /// distruggere il tap ridà voce all'originale in ogni caso.
    func teardown(control: RenderControl, wait: ((Double) -> Void)?) {
        guard !isTornDown else { return }
        isTornDown = true
        observation?.cancel()
        observation = nil
        // meglio un istante doppio (originale e nostra coda) che un istante vuoto
        let unmuted = mute == .unmuted || backend.setMute(.unmuted, tap: tap)
        mute = .unmuted
        if unmuted {
            var off = control
            off.outputOn = false
            renderer.send(off)
            wait?(renderer.rampSeconds + 0.01)
        }
        // Se ridargli voce dal vivo non è riuscito, niente rampa: fermare l'IOProc smette di leggere il tap,
        // e un tap "muto quando letto" che nessuno legge lascia passare l'originale. Prima si ferma, meglio è.
        _ = backend.stopIO(io)
        _ = backend.destroyIOProc(io)
        _ = backend.destroyAggregate(aggregate)
        _ = backend.destroyTap(tap)
    }

    deinit {
        teardown(control: RenderControl(), wait: nil)
    }
}

/// Il motore: esegue le regole di `TapPolicy` sopra un `TapBackend`.
///
/// Tutti i metodi vanno chiamati da una coda sola (quella che gli dà `TapController`, o il filo di una prova):
/// lo stato non ha lucchetti. Gli avvisi del sistema arrivano su altre code e passano per `post`, che li rimette
/// sulla coda giusta. Le chiamate a Core Audio possono durare: per questo la coda non è il thread principale.
public final class TapEngine: @unchecked Sendable {
    public let config: TapEngineConfig
    let backend: any TapBackend
    let targets: TapTargets
    private let clock: @Sendable () -> Double
    private let wait: @Sendable (Double) -> Void
    private let post: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let onReport: @Sendable (EngineReport) -> Void

    private(set) var policy: TapPolicy
    private(set) var path: LivePath?
    public private(set) var state = EngineState.off
    public private(set) var muteStrategy = MuteStrategy.live
    public private(set) var isEnabled = false
    private var playing = false
    private var settings = EQSettings()
    private var control = RenderControl()
    private var pendingRebuildAt: Double?
    private var retryAt: Double?
    private var retryCount = 0
    private var mutedRebuildAllowed = true
    private var systemObservation: (any TapObservation)?
    private var listObservation: (any TapObservation)?

    /// - Parameters:
    ///   - select: una scelta dei bersagli al posto di quella di serie (solo per la prova a mano).
    ///   - clock: secondi monotoni.
    ///   - wait: aspetta (sulla coda del motore) la fine di una rampa prima di smontare.
    ///   - post: rimette un avviso del sistema sulla coda del motore.
    ///   - report: chiamato sulla coda del motore a ogni cambio.
    public init(backend: any TapBackend, listing: any AudioProcessListing, lineage: any ProcessLineage,
                config: TapEngineConfig = TapEngineConfig(),
                select: (@Sendable ([AudioProcess]) -> TargetSet)? = nil,
                clock: @escaping @Sendable () -> Double,
                wait: @escaping @Sendable (Double) -> Void,
                post: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
                report: @escaping @Sendable (EngineReport) -> Void) {
        self.backend = backend
        targets = select.map { TapTargets(listing: listing, select: $0) } ?? TapTargets(listing: listing, lineage: lineage)
        self.config = config
        self.clock = clock
        self.wait = wait
        self.post = post
        onReport = report
        policy = TapPolicy(config: config.policy)
    }

    deinit {
        systemObservation?.cancel()
        listObservation?.cancel()
        // il percorso, se c'è, si smonta da sé nel suo deinit
    }

    // MARK: Comandi

    /// Parte (o riparte da capo dopo `needsPermission` o `unavailable`).
    public func start() {
        isEnabled = true
        teardown(graceful: true)
        policy.beginSession()
        retryCount = 0
        retryAt = nil
        pendingRebuildAt = nil
        mutedRebuildAllowed = true
        if systemObservation == nil {
            systemObservation = backend.observeSystem { [weak self] change in
                self?.post { [weak self] in self?.handle(change) }
            }
        }
        if listObservation == nil {
            listObservation = targets.observe { [weak self] in
                self?.post { [weak self] in self?.processListChanged() }
            }
        }
        targets.refresh()
        build(mute: .unmuted)
    }

    /// Smonta tutto. L'originale torna come prima.
    public func stop() {
        isEnabled = false
        systemObservation?.cancel()
        systemObservation = nil
        listObservation?.cancel()
        listObservation = nil
        pendingRebuildAt = nil
        retryAt = nil
        teardown(graceful: true)
        policy.pathEnded()
        setState(.off)
    }

    /// Chi chiama dice se il lettore web sta producendo suono udibile (non muto, volume sopra zero).
    public func setPlaying(_ value: Bool) {
        playing = value
        if value, state == .waitingForPlayer { processListChanged() }
    }

    public func setParameters(settings: EQSettings, limiterEnabled: Bool, preampDB: Float) {
        self.settings = settings
        control.limiterEnabled = limiterEnabled
        control.preampDB = preampDB
        guard let path else { return }
        path.renderer.setEQ(settings)
        var c = control
        c.outputOn = path.mute != .unmuted
        path.renderer.send(c)
    }

    /// Un giro di controllo: lavori rimandati e regole contro il silenzio. Circa venti al secondo.
    public func tick() {
        let now = clock()
        if let at = pendingRebuildAt, now >= at {
            pendingRebuildAt = nil
            rebuild()
        }
        if let at = retryAt, now >= at {
            retryAt = nil
            build(mute: .unmuted)
        }
        guard let path else { return }
        let stats = path.renderer.latestStats()
        switch policy.observe(now: now, playing: playing, callbacks: stats.callbacks, signalCallbacks: stats.signalCallbacks) {
        case .none:
            break
        case .engage:
            engage(now: now)
        case .release:
            release(now: now)
        case .needsPermission:
            teardown(graceful: true)
            setState(.needsPermission)
        case .stalledWhileMuted:
            // il nostro IOProc non gira: niente rampa da aspettare, via subito
            teardown(graceful: false)
            fail("the audio output stopped", permanent: false)
        case .rebuild(let reason):
            if reason == .unprovenMutedTap { mutedRebuildAllowed = false }
            rebuild()
        case .giveUp(let reason):
            teardown(graceful: true)
            setState(.unavailable(reason))
        }
    }

    /// Un cambio sotto i piedi: il percorso si rifà, dopo una breve calma.
    public func handle(_ change: PathChange) {
        guard isEnabled, path != nil else { return }
        pendingRebuildAt = clock() + config.changeDebounce
    }

    /// La lista dei processi audio è cambiata: forse gli aiutanti sono altri.
    public func processListChanged() {
        guard isEnabled, let changed = targets.refresh() else { return }
        if changed.isEmpty {
            // l'aiutante non c'è più: niente da zittire, si aspetta il prossimo
            teardown(graceful: true)
            pendingRebuildAt = nil
            setState(.waitingForPlayer)
        } else if path != nil {
            pendingRebuildAt = clock() + config.changeDebounce
        } else if state == .waitingForPlayer {
            build(mute: .unmuted)
        }
    }

    /// Le ultime statistiche del renderer in uso (per la prova a mano).
    public func currentStats() -> RenderStats? {
        path?.renderer.latestStats()
    }

    // MARK: Dentro

    private func build(mute: TapMute) {
        guard isEnabled, path == nil else { return }
        let set = targets.current
        guard !set.isEmpty else {
            if set.method == .unavailable {
                setState(.unavailable("cannot tell which web helper belongs to this app"))
            } else {
                setState(.waitingForPlayer)
            }
            return
        }
        guard let output = backend.defaultOutputDevice() else {
            fail("no output device", permanent: false)
            return
        }

        let tap: TapHandle
        do { tap = try backend.createTap(processes: set.objectIDs, mute: mute) } catch {
            fail(error.reason, permanent: error.permanent)
            return
        }
        let aggregate: AudioObjectID
        do { aggregate = try backend.createAggregate(tap: tap, output: output) } catch {
            _ = backend.destroyTap(tap)
            fail(error.reason, permanent: error.permanent)
            return
        }
        let info: PathInfo
        do { info = try backend.describePath(aggregate: aggregate, tap: tap, output: output) } catch {
            _ = backend.destroyAggregate(aggregate)
            _ = backend.destroyTap(tap)
            fail(error.reason, permanent: error.permanent)
            return
        }
        // il renderer nasce con tutti i parametri già dentro, prima che l'IOProc parta
        var initial = control
        initial.outputOn = mute != .unmuted
        let renderer = TapRenderer(layout: info.layout, rampSeconds: config.rampSeconds, initial: initial)
        renderer.setEQ(settings)
        let io: IOProcHandle
        do { io = try backend.createIOProc(aggregate: aggregate, renderer: renderer) } catch {
            _ = backend.destroyAggregate(aggregate)
            _ = backend.destroyTap(tap)
            fail(error.reason, permanent: error.permanent)
            return
        }
        do { try backend.startIO(io) } catch {
            _ = backend.destroyIOProc(io)
            _ = backend.destroyAggregate(aggregate)
            _ = backend.destroyTap(tap)
            fail(error.reason, permanent: error.permanent)
            return
        }
        let live = LivePath(backend: backend, tap: tap, aggregate: aggregate, io: io, renderer: renderer,
                            info: info, output: output, mute: mute)
        live.observation = backend.observePath(aggregate: aggregate, tap: tap, output: output) { [weak self] change in
            self?.post { [weak self] in self?.handle(change) }
        }
        path = live
        policy.pathStarted(at: clock(), engaged: mute != .unmuted)
        setState(mute != .unmuted ? .active : .listening, force: true)
    }

    private func engage(now: Double) {
        guard let path, path.mute == .unmuted else { return }
        // prima la nostra uscita, poi il muto: per qualche millisecondo si sente doppio, mai vuoto
        var on = control
        on.outputOn = true
        path.renderer.send(on)
        if backend.setMute(.mutedWhenTapped, tap: path.tap) {
            path.mute = .mutedWhenTapped
            policy.didEngage(at: now)
            retryCount = 0
            setState(.active)
            return
        }
        // Non si sa se il tap sia rimasto muto (la scrittura può essere riuscita e la rilettura no): lo si tratta
        // come muto, così lo smontaggio prova prima a ridargli voce e, se non ci riesce, non aspetta la rampa.
        path.mute = .mutedWhenTapped
        teardown(graceful: true)
        if config.allowMutedRebuild, mutedRebuildAllowed, policy.sessionHadSignal {
            muteStrategy = .rebuild
            build(mute: .mutedWhenTapped)
        } else {
            setState(.unavailable("could not mute the original audio"))
        }
    }

    private func release(now: Double) {
        guard let path, path.mute != .unmuted else { return }
        if backend.setMute(.unmuted, tap: path.tap) {
            path.mute = .unmuted
            var off = control
            off.outputOn = false
            path.renderer.send(off)
            policy.didRelease(at: now)
            setState(.listening)
        } else {
            // non si riesce a ridargli voce dal vivo: distruggere il tap lo fa di sicuro, poi si riparte in ascolto
            teardown(graceful: true)
            build(mute: .unmuted)
        }
    }

    private func rebuild() {
        teardown(graceful: true)
        build(mute: .unmuted)
    }

    private func teardown(graceful: Bool) {
        guard let live = path else { return }
        path = nil
        if graceful {
            live.teardown(control: control, wait: { [wait] seconds in wait(seconds) })
        } else {
            live.teardown(control: control, wait: nil)
        }
        policy.pathEnded()
    }

    private func fail(_ reason: String, permanent: Bool) {
        if permanent || retryCount >= config.retryDelays.count {
            setState(.unavailable(reason))
            return
        }
        retryAt = clock() + config.retryDelays[retryCount]
        retryCount += 1
        setState(.retrying(reason))
    }

    private func setState(_ value: EngineState, force: Bool = false) {
        guard force || value != state else { return }
        state = value
        let latency = path.map { $0.info.captureLatency + $0.renderer.latencySeconds } ?? 0
        onReport(EngineReport(state: value, latency: latency,
                              meter: path.map { MeterSource(ring: $0.renderer.meter, sampleRate: $0.info.layout.outputRate) },
                              muteStrategy: muteStrategy, targets: targets.current, output: path?.output, pathInfo: path?.info))
    }
}
