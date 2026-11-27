import Foundation

/// Le regole contro il silenzio, sul tempo. Pura: niente Core Audio e niente orologio suo, così si prova tutta.
///
/// Il pericolo da evitare: l'originale zittito e da noi niente. Succede se il tap porta zeri (permesso negato,
/// bersaglio sbagliato, tap bloccato) o se il nostro IOProc smette di girare. Quindi:
/// - ogni percorso nuovo parte in ascolto: tap non muto, nostra uscita spenta, l'originale si sente com'è;
/// - si passa a "muto ed elaborato" solo se chi chiama dice che il lettore sta suonando (suono vero, non zero)
///   e il tap porta davvero suono;
/// - in ascolto, chiamate che arrivano ma solo zeri per 2 s mentre il lettore suona: se in questa sessione il tap
///   non ha mai portato suono manca il permesso (o il bersaglio è sbagliato); se l'ha portato, il tap può essersi
///   bloccato e si rifà un paio di volte, poi si resta in ascolto;
/// - "nessuna chiamata" è un altro caso (il guardiano): da muti si smonta subito, in ascolto è innocuo e non dice
///   niente sul permesso;
/// - da muti, se il tap tace troppo (2 s mentre si suona, 30 s a lettore fermo) si torna in ascolto.
public struct TapPolicy: Sendable {
    public struct Config: Sendable, Equatable {
        /// Quanto si aspetta la prima chiamata dopo l'avvio (i dispositivi Bluetooth ci mettono di più).
        public var firstCallbackGrace = 3.0
        /// Senza chiamate per questo tempo il percorso è fermo.
        public var watchdog = 0.5
        /// Zeri per questo tempo mentre il lettore suona: permesso mancante o tap bloccato.
        public var permissionSilence = 2.0
        /// Da muti: tap zitto per questo tempo mentre si suona, si torna in ascolto.
        public var mutedSilenceWhilePlaying = 2.0
        /// Da muti: tap zitto per questo tempo a lettore fermo, si torna in ascolto lo stesso.
        public var mutedSilenceWhileIdle = 30.0
        /// In ascolto e senza chiamate mentre il lettore suona: dopo questo tempo si rifà il percorso.
        public var stallRebuildAfter = 5.0
        /// Quante volte di fila si rifà un percorso che non porta suono (poi si resta in ascolto, o ci si arrende
        /// se le chiamate proprio non arrivano).
        public var rebuildLimit = 2
        /// Solo per il ripiego opzionale (tap creato già muto): entro quanto, mentre si suona, deve arrivare suono.
        public var proofWindow = 0.5

        public init() {}
    }

    public enum Mode: Sendable, Equatable {
        /// Nessun percorso.
        case idle
        /// Tap non muto, nostra uscita spenta.
        case listening
        /// Originale zittito (finché leggiamo il tap), nostra uscita accesa.
        case engaged
    }

    public enum RebuildReason: Sendable, Equatable {
        /// Il tap ha portato suono prima, ora solo zeri mentre il lettore suona.
        case silentTap
        /// In ascolto, nessuna chiamata per troppo tempo mentre il lettore suona.
        case stalled
        /// Un tap creato già muto non ha dimostrato di portare suono.
        case unprovenMutedTap
    }

    public enum Verdict: Sendable, Equatable {
        case none
        /// Zittire l'originale e accendere la nostra uscita.
        case engage
        /// Ridare voce all'originale e spegnere la nostra uscita.
        case release
        /// Smontare tutto e dire che manca il permesso.
        case needsPermission
        /// Da muti, il nostro IOProc non gira più: smontare subito.
        case stalledWhileMuted
        case rebuild(RebuildReason)
        /// Smontare e smettere di provare.
        case giveUp(String)
    }

    public let config: Config
    public private(set) var mode = Mode.idle
    /// Vero se in questa sessione (da `beginSession`) il tap ha portato suono almeno una volta: il permesso c'è.
    public private(set) var sessionHadSignal = false

    private var pathStartedAt = 0.0
    private var lastCallbacks: UInt64 = 0
    private var lastSignalCallbacks: UInt64 = 0
    private var lastCallbackAt: Double?
    private var lastSignalAt: Double?
    private var engagedAt = 0.0
    private var silentPlayingSince: Double?
    private var stalledPlayingSince: Double?
    private var proofPending = false
    private var proofPlayingSince: Double?
    private var silentRebuilds = 0
    private var stalledRebuilds = 0

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Una sessione nuova (l'app ha chiesto di partire): si dimentica che il permesso c'era.
    public mutating func beginSession() {
        sessionHadSignal = false
        silentRebuilds = 0
        stalledRebuilds = 0
        mode = .idle
    }

    /// Un percorso nuovo è partito. I contatori del suo renderer partono da zero.
    /// `engaged` solo per il ripiego opzionale col tap creato già muto: allora serve la prova entro poco.
    public mutating func pathStarted(at now: Double, engaged: Bool = false) {
        mode = engaged ? .engaged : .listening
        pathStartedAt = now
        lastCallbacks = 0
        lastSignalCallbacks = 0
        lastCallbackAt = nil
        lastSignalAt = nil
        silentPlayingSince = nil
        stalledPlayingSince = nil
        engagedAt = now
        proofPending = engaged
        proofPlayingSince = nil
    }

    public mutating func pathEnded() {
        mode = .idle
    }

    public mutating func didEngage(at now: Double) {
        mode = .engaged
        engagedAt = now
        proofPending = false
    }

    public mutating func didRelease(at now: Double) {
        mode = .listening
        silentPlayingSince = nil
    }

    /// Un giro di controllo. `callbacks` e `signalCallbacks` sono i contatori del renderer (solo crescono).
    /// `playing`: chi chiama dice che il lettore sta producendo suono udibile.
    public mutating func observe(now: Double, playing: Bool, callbacks: UInt64, signalCallbacks: UInt64) -> Verdict {
        guard mode != .idle else { return .none }
        let advanced = callbacks != lastCallbacks
        let signal = signalCallbacks != lastSignalCallbacks
        lastCallbacks = callbacks
        lastSignalCallbacks = signalCallbacks
        if advanced { lastCallbackAt = now }
        if signal {
            lastSignalAt = now
            sessionHadSignal = true
            silentRebuilds = 0
            stalledRebuilds = 0
            proofPending = false
        }

        // Il guardiano: nessuna chiamata. Qui gli zeri non contano, e il permesso non c'entra.
        let reference = lastCallbackAt ?? pathStartedAt
        let limit = lastCallbackAt == nil ? config.firstCallbackGrace : config.watchdog
        if reached(now - reference, limit) {
            silentPlayingSince = nil
            if mode == .engaged { return .stalledWhileMuted }
            guard playing else {
                stalledPlayingSince = nil
                return .none
            }
            let since = stalledPlayingSince ?? now
            stalledPlayingSince = since
            guard reached(now - since, config.stallRebuildAfter) else { return .none }
            stalledPlayingSince = nil
            stalledRebuilds += 1
            return stalledRebuilds > config.rebuildLimit ? .giveUp("the audio path does not run") : .rebuild(.stalled)
        }
        stalledPlayingSince = nil

        switch mode {
        case .idle:
            return .none

        case .listening:
            guard playing else {
                silentPlayingSince = nil
                return .none
            }
            if signal {
                silentPlayingSince = nil
                return .engage
            }
            // Zeri con le chiamate che arrivano e il lettore che suona: il conto parte solo adesso.
            // Prima della prima chiamata (o in un giro senza chiamate) non parte: lì non si sa niente del tap.
            guard advanced || silentPlayingSince != nil, lastCallbackAt != nil else { return .none }
            let since = silentPlayingSince ?? now
            silentPlayingSince = since
            guard reached(now - since, config.permissionSilence) else { return .none }
            silentPlayingSince = nil
            if !sessionHadSignal { return .needsPermission }
            // Il permesso c'è: in ascolto non si fa danno. Si rifà il tap qualche volta (può essersi bloccato),
            // poi si resta in ascolto ad aspettare il suono: un lungo silenzio digitale (una traccia nascosta,
            // un'introduzione muta) non deve spegnere tutto.
            guard silentRebuilds < config.rebuildLimit else { return .none }
            silentRebuilds += 1
            return .rebuild(.silentTap)

        case .engaged:
            if proofPending {
                guard playing else {
                    proofPlayingSince = nil
                    return .none
                }
                let since = proofPlayingSince ?? now
                proofPlayingSince = since
                if reached(now - since, config.proofWindow) {
                    proofPending = false
                    return .rebuild(.unprovenMutedTap)
                }
                return .none
            }
            let last = lastSignalAt ?? engagedAt
            let allowed = playing ? config.mutedSilenceWhilePlaying : config.mutedSilenceWhileIdle
            return reached(now - last, allowed) ? .release : .none
        }
    }

    /// I tempi arrivano da somme di passi: un milionesimo di secondo di tolleranza evita il giro in più.
    private func reached(_ elapsed: Double, _ limit: Double) -> Bool {
        elapsed >= limit - 1e-6
    }
}
