import AppKit
import Foundation
import Observation
import PlayerDSP

/// L'equalizzatore sull'audio delle viste web, come lo usa l'app.
///
/// Cosa fa: aggancia con un tap di Core Audio l'aiutante di WebKit che rende l'audio delle nostre viste web,
/// zittisce l'originale mentre lo legge, passa l'audio per la catena di PlayerDSP (equalizzatore, limitatore)
/// e lo suona sul dispositivo d'uscita. Serve il permesso "Registrazione audio di sistema" e la chiave
/// `NSAudioCaptureUsageDescription` nell'Info.plist (vedi NOTES).
///
/// Cosa deve fare l'app:
/// - tenere `isEnabled` (lo salva lei; di serie spento) e impostare `settings`, `limiterEnabled`, `preampDB`;
/// - chiamare `audioIsPlaying(true)` quando il lettore web comincia a produrre suono udibile e `false` quando
///   smette (pausa, fine, caricamento, volume a zero o muto: un lettore muto dà zeri, e zeri mentre "suona"
///   per 2 s vengono presi per un permesso mancante);
/// - mostrare `state`: con `needsPermission` offrire `openPrivacySettings()` e poi `start()`. La prima volta la
///   richiesta del sistema arriva quando l'IOProc parte col tap, e finché nessuno risponde il tap dà zeri: quasi
///   sempre la prima volta finisce in `needsPermission`. Per questo, tornando in primo piano in quello stato, il
///   controllore riprova da solo una volta (dopo aver dato il permesso macOS 27, a quanto riportato, lo applica
///   solo all'app riaperta);
/// - spostare i testi sincronizzati di `latency` secondi;
/// - chiamare `stop()` quando l'app si chiude.
///
/// Mai l'originale zittito con niente al suo posto: vedi `TapPolicy`.
@MainActor
@Observable
public final class TapController {
    public enum State: Sendable, Equatable {
        case off
        /// Acceso ma non ancora in azione: l'originale si sente com'è (si aspetta il lettore o il primo suono).
        case starting
        /// L'originale è zittito e si sente l'audio elaborato.
        case active
        /// Il tap dà solo silenzio mentre il lettore suona: manca il permesso (o il bersaglio è sbagliato).
        case needsPermission
        case unavailable(String)
    }

    public private(set) var state = State.off
    /// L'interruttore, salvato da chi chiama (di serie spento). Acceso chiama `start()`, spento `stop()`.
    public var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled { startEngine() } else { stopEngine() }
        }
    }
    public var settings = EQSettings() {
        didSet { if settings != oldValue { pushParameters() } }
    }
    public var limiterEnabled = true {
        didSet { if limiterEnabled != oldValue { pushParameters() } }
    }
    /// Guadagno prima dell'equalizzatore, in dB (separato da quello dentro `settings`): per pareggiare il volume.
    public var preampDB: Float = 0 {
        didSet { if preampDB != oldValue { pushParameters() } }
    }
    public private(set) var levels = Levels.silent
    public private(set) var spectrum = [Float](repeating: Decibels.floor, count: 32)
    /// Secondi che il percorso aggiunge rispetto all'audio diretto (stima): di tanto vanno ritardati i testi.
    public private(set) var latency: TimeInterval = 0
    /// Lo stato fine del motore, per la diagnostica.
    public private(set) var engineState = EngineState.off

    @ObservationIgnored private let runner: EngineRunner
    @ObservationIgnored private let openURL: @MainActor (URL) -> Bool
    @ObservationIgnored private var meterSource: MeterSource?
    @ObservationIgnored private var meter: TapMeter?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var lastMeterTime = 0.0
    // scritto una volta nell'inizializzatore, letto solo nel deinit: nessun accesso in contemporanea
    @ObservationIgnored nonisolated(unsafe) private var activation: (any NSObjectProtocol)?

    /// Il controllore vero, col Core Audio vero.
    public convenience init() {
        self.init(backend: SystemTapBackend(), listing: SystemAudioProcesses(), lineage: SystemProcessLineage(),
                  config: TapEngineConfig(), synchronous: false, clock: nil, retryOnActivation: true,
                  openURL: { NSWorkspace.shared.open($0) })
    }

    /// `synchronous`: il motore gira sul thread di chi chiama (solo per le prove, con un Core Audio finto).
    init(backend: any TapBackend, listing: any AudioProcessListing, lineage: any ProcessLineage, config: TapEngineConfig,
         synchronous: Bool, clock: (@Sendable () -> Double)?, retryOnActivation: Bool = false,
         openURL: @escaping @MainActor (URL) -> Bool) {
        let box = ControllerBox()
        runner = EngineRunner(backend: backend, listing: listing, lineage: lineage, config: config, synchronous: synchronous,
                              clock: clock) { report in
            // i resoconti arrivano sulla coda del motore: si torna sul thread principale, in ordine
            if Thread.isMainThread {
                MainActor.assumeIsolated { box.controller?.apply(report) }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { box.controller?.apply(report) } }
            }
        }
        self.openURL = openURL
        box.controller = self
        if retryOnActivation {
            activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { _ in
                MainActor.assumeIsolated { box.controller?.appDidBecomeActive() }
            }
        }
    }

    deinit {
        if let activation { NotificationCenter.default.removeObserver(activation) }
    }

    // MARK: Comandi

    /// Parte, o riparte da capo dopo `needsPermission` o `unavailable`. Accende l'interruttore se era spento.
    /// Se sta già lavorando (`starting`, `active`) non fa niente: rifare il percorso si sentirebbe.
    public func start() {
        if !isEnabled {
            isEnabled = true        // il didSet fa partire
            return
        }
        switch state {
        case .off, .needsPermission, .unavailable: startEngine()
        case .starting, .active: break
        }
    }

    /// L'app è tornata in primo piano. Se mancava il permesso si riprova una volta: chiudere la richiesta di
    /// permesso del sistema, o tornare dalle impostazioni, riporta l'app in primo piano.
    func appDidBecomeActive() {
        guard isEnabled, state == .needsPermission else { return }
        startEngine()
    }

    /// Smonta tutto adesso; l'originale torna com'era. L'interruttore resta com'è (per l'uscita dall'app).
    public func stop() {
        stopEngine()
    }

    /// Il lettore web ha cominciato (`true`) o smesso (`false`) di produrre suono udibile.
    public func audioIsPlaying(_ playing: Bool) {
        runner.perform { $0.setPlaying(playing) }
    }

    /// Apre le impostazioni di sistema dove si dà il permesso di registrare l'audio di sistema.
    @discardableResult
    public func openPrivacySettings() -> Bool {
        openURL(Self.privacySettingsURL)
    }

    /// Il pannello giusto per il permesso. Su macOS 27.3 il pannello Privacy e sicurezza ha l'ancora
    /// `Privacy_AudioCapture` ("Allow applications to record your system audio"), letta nel sistema; prima
    /// di macOS 26 non verificata: si apre "Registrazione schermo e audio di sistema", che contiene la lista.
    public static var privacySettingsURL: URL {
        if #available(macOS 26, *) {
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    }

    // MARK: Dentro

    private func startEngine() {
        state = .starting
        pushParameters()
        runner.perform { $0.start() }
        runner.startTicking()
    }

    private func stopEngine() {
        runner.stopTicking()
        runner.perform { $0.stop() }
        state = .off
    }

    private func pushParameters() {
        let settings = settings, limiter = limiterEnabled, preamp = preampDB
        runner.perform { $0.setParameters(settings: settings, limiterEnabled: limiter, preampDB: preamp) }
    }

    func apply(_ report: EngineReport) {
        engineState = report.state
        latency = report.latency
        switch report.state {
        case .off: state = .off
        case .waitingForPlayer, .listening, .retrying: state = .starting
        case .active: state = .active
        case .needsPermission: state = .needsPermission
        case .unavailable(let reason): state = .unavailable(reason)
        }
        if report.meter?.ring !== meterSource?.ring {
            meterSource = report.meter
            meter = report.meter.map { TapMeter(sampleRate: $0.sampleRate) }
        }
        updateMeterTask()
    }

    private func updateMeterTask() {
        let wanted = state != .off && meterSource != nil
        if wanted, meterTask == nil {
            lastMeterTime = ProcessInfo.processInfo.systemUptime
            meterTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 33_000_000)
                    // controllore sparito: il giro finisce
                    guard let self else { return }
                    self.refreshMeters(now: ProcessInfo.processInfo.systemUptime)
                }
            }
        } else if !wanted {
            meterTask?.cancel()
            meterTask = nil
            levels = .silent
            spectrum = [Float](repeating: Decibels.floor, count: spectrum.count)
        }
    }

    /// Un giro delle lancette. Si mostrano solo quando si sente davvero l'audio elaborato.
    func refreshMeters(now: Double) {
        let elapsed = min(max(now - lastMeterTime, 0.001), 0.2)
        lastMeterTime = now
        guard let meter else { return }
        if state == .active, let source = meterSource {
            meter.update(from: source.ring, elapsed: elapsed)
        } else {
            meter.decay(elapsed: elapsed)
        }
        levels = meter.levels
        spectrum = meter.bands
    }

    /// Solo per le prove: un giro del motore.
    func tickForTesting() {
        runner.perform { $0.tick() }
    }
}

/// Il riferimento debole al controllore, per i resoconti del motore. Si tocca solo sul thread principale.
private final class ControllerBox: @unchecked Sendable {
    weak var controller: TapController?
}

/// Il motore con la sua coda e il suo giro di controllo.
final class EngineRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "player-tap.engine", qos: .userInitiated)
    private let synchronous: Bool
    private var engine: TapEngine!
    // si tocca solo sul thread principale (start/stop del controllore)
    private var timer: DispatchSourceTimer?

    init(backend: any TapBackend, listing: any AudioProcessListing, lineage: any ProcessLineage, config: TapEngineConfig,
         synchronous: Bool, clock: (@Sendable () -> Double)?, report: @escaping @Sendable (EngineReport) -> Void) {
        self.synchronous = synchronous
        let queue = queue
        let monotonic: @Sendable () -> Double = { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }
        engine = TapEngine(backend: backend, listing: listing, lineage: lineage, config: config,
                           clock: clock ?? monotonic,
                           wait: { seconds in if !synchronous { usleep(useconds_t(seconds * 1_000_000)) } },
                           post: { work in if synchronous { work() } else { queue.async(execute: work) } },
                           report: report)
    }

    deinit {
        timer?.cancel()
    }


    func perform(_ work: @escaping @Sendable (TapEngine) -> Void) {
        if synchronous {
            work(engine)
        } else {
            queue.async { work(self.engine) }
        }
    }

    func startTicking() {
        guard !synchronous, timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.engine.tick() }
        timer.resume()
        self.timer = timer
    }

    func stopTicking() {
        timer?.cancel()
        timer = nil
    }
}
