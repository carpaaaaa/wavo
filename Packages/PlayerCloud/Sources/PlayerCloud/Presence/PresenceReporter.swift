import Foundation
import PlayerModels

/// Dice al server cosa sta suonando, quando serve e non di più.
///
/// L'app lo aggiorna ogni volta che vuole (`update`), anche a ogni secondo; lui chiama `PUT /v1/me/presence`:
/// - subito quando qualcosa cambia davvero: un altro brano, play o pausa, un altro contesto, un salto;
/// - poi ogni 30 secondi circa finché suona. Il server conta il tempo di ascolto da queste chiamate: a ognuna
///   accredita il tempo passato dalla precedente, se quella diceva che stava suonando, al massimo 90 secondi;
/// - in pausa una volta sola, per fermare l'orologio; poi tace finché non cambia qualcosa;
/// - mai due chiamate a meno di 5 secondi: i cambi vicini si fondono e parte solo l'ultimo stato.
///
/// Se la rete cade riprova con attese che raddoppiano fino a un minuto (oltre i 90 secondi il server non accredita
/// più, quindi non serve aspettare di meno né ha senso aspettare di più).
public actor PresenceReporter {
    public struct Configuration: Sendable, Equatable {
        /// Ogni quanto si ripete la chiamata mentre suona.
        public var heartbeat: TimeInterval
        /// La distanza minima fra due chiamate.
        public var minimumGap: TimeInterval
        /// Una posizione più lontana di così da dove sarebbe arrivata da sola è un salto, e parte subito.
        public var seekThreshold: TimeInterval
        public var backoff: Backoff

        public init(heartbeat: TimeInterval = 30, minimumGap: TimeInterval = 5, seekThreshold: TimeInterval = 3,
                    backoff: Backoff = Backoff(base: 5, maximum: 60)) {
            self.heartbeat = max(heartbeat, minimumGap); self.minimumGap = minimumGap; self.seekThreshold = seekThreshold; self.backoff = backoff
        }
    }

    /// Quello che l'app ha detto per ultimo.
    private struct Report {
        var track: Track
        var positionMs: Int
        var playing: Bool
        var context: PresenceContext?
        var at: Date

        /// Dove è arrivata adesso: se suona, la posizione detta più il tempo passato da allora.
        func position(at now: Date) -> Int {
            guard playing else { return positionMs }
            let moved = positionMs + max(0, Int((now.timeIntervalSince(at) * 1000).rounded()))
            if let duration = track.durationMs, duration > 0 { return min(moved, duration) }
            return moved
        }
    }

    /// Perché non si chiama più finché non cambia qualcosa.
    private enum Halt {
        /// La sessione non c'è più: si riparte al prossimo aggiornamento, qualunque sia.
        case session
        /// Il server ha rifiutato proprio questo stato (un'istantanea che non va): si riparte quando cambia.
        case rejected
    }

    public nonisolated let configuration: Configuration
    private let client: APIClient
    private let clock: any CloudClock

    private var desired: Report?
    /// L'intervallo deciso dal server (`Pulse.presenceSeconds`), al posto di quello della configurazione.
    private var heartbeatOverride: TimeInterval?
    private var dirty = false
    private var sending = false
    private var lastCall: Date?
    private var retryAt: Date?
    private var serverPlaying = false
    private var failures = 0
    private var halt: Halt?
    private var timer: Task<Void, Never>?
    /// Cambia a ogni azzeramento: una risposta partita prima non tocca lo stato di dopo.
    private var epoch = 0

    /// L'ultima risposta del server: falso se la condivisione è spenta o c'è una sessione privata (il tempo si
    /// conta lo stesso). Nullo finché non ha risposto.
    public private(set) var isShared: Bool?
    /// L'errore dell'ultima chiamata, se è andata male.
    public private(set) var lastError: APIError?
    /// Quante chiamate sono partite da quando esiste.
    public private(set) var callCount = 0

    public init(client: APIClient, clock: any CloudClock = SystemCloudClock(), configuration: Configuration = Configuration()) {
        self.client = client; self.clock = clock; self.configuration = configuration
    }

    deinit {
        timer?.cancel()
    }

    /// Cosa sta suonando adesso. `track` nullo: non c'è più niente (vale come una pausa sull'ultimo brano).
    public func update(track: Track?, positionMs: Int, playing: Bool, context: PresenceContext? = nil) {
        let now = clock.now()
        guard let track else {
            // Niente in riproduzione: se l'orologio del server sta andando va fermato, col brano di prima.
            guard var last = desired, last.playing else { return }
            last.positionMs = last.position(at: now)
            last.playing = false
            last.at = now
            desired = last
            dirty = true
            schedule()
            return
        }
        let next = Report(track: track, positionMs: max(0, positionMs), playing: playing, context: context, at: now)
        var changed = true
        if let old = desired {
            let jump = abs(next.positionMs - old.position(at: now))
            changed = old.track.key != track.key || old.playing != playing || old.context != context
                || Double(jump) > configuration.seekThreshold * 1000
        }
        desired = next
        if changed {
            dirty = true
            halt = nil
        } else if halt == .session {
            // Dopo un nuovo accesso si riparte anche senza un cambio.
            dirty = true
            halt = nil
        }
        schedule()
    }

    /// Come sopra, con la posizione in secondi.
    public func update(track: Track?, position: TimeInterval, playing: Bool, context: PresenceContext? = nil) {
        update(track: track, positionMs: Int((position * 1000).rounded()), playing: playing, context: context)
    }

    /// Smette di condividere adesso (`DELETE /v1/me/presence`): il server toglie quello che mostrava agli amici e
    /// ferma l'orologio. Parte subito: è l'unica chiamata che non aspetta i 5 secondi.
    public func clear() async {
        reset()
        let mine = epoch
        do {
            try await client.clearPresence()
            if mine == epoch { lastError = nil; isShared = nil }
        } catch {
            if mine == epoch { lastError = error as? APIError }
        }
    }

    /// Dimentica tutto senza chiamare il server: per quando si esce dall'account.
    public func reset() {
        epoch += 1
        timer?.cancel()
        timer = nil
        desired = nil
        dirty = false
        sending = false
        serverPlaying = false
        failures = 0
        retryAt = nil
        halt = nil
    }

    // MARK: - Tempi

    /// L'intervallo fra due chiamate quando suona e non cambia niente.
    public var heartbeat: TimeInterval { heartbeatOverride ?? configuration.heartbeat }

    /// Il server chiede un altro intervallo (`Pulse.presenceSeconds`): vale dalla prossima chiamata.
    public func setHeartbeat(_ seconds: TimeInterval) {
        let nuovo = max(seconds, configuration.minimumGap)
        guard nuovo != heartbeat else { return }
        heartbeatOverride = nuovo
        schedule()
    }

    /// Quando deve partire la prossima chiamata, o nullo se non c'è niente da dire.
    private func nextDeadline(now: Date) -> Date? {
        guard let report = desired, halt == nil else { return nil }
        let gapEnd = lastCall.map { $0.addingTimeInterval(configuration.minimumGap) } ?? now
        if dirty { return max(now, gapEnd, retryAt ?? now) }
        if serverPlaying, report.playing { return max(now, (lastCall ?? now).addingTimeInterval(heartbeat)) }
        return nil
    }

    private func schedule() {
        guard !sending else { return }
        timer?.cancel()
        timer = nil
        let now = clock.now()
        guard let deadline = nextDeadline(now: now) else { return }
        let wait = deadline.timeIntervalSince(now)
        let mine = epoch
        timer = Task { [weak self, clock] in
            if wait > 0 {
                do { try await clock.sleep(for: wait) } catch { return }
            }
            await self?.fire(epoch: mine)
        }
    }

    private func fire(epoch mine: Int) async {
        guard mine == epoch, !Task.isCancelled, !sending, let report = desired, halt == nil else { return }
        let now = clock.now()
        // Un orologio che sveglia un attimo prima non deve far passare due chiamate in meno di 5 secondi.
        if let lastCall, now.timeIntervalSince(lastCall) < configuration.minimumGap - 0.001 {
            schedule()
            return
        }
        sending = true
        dirty = false
        lastCall = now
        callCount += 1
        let outcome: Result<PresenceResult, Error>
        do {
            outcome = .success(try await client.putPresence(track: report.track, positionMs: report.position(at: now), playing: report.playing, context: report.context))
        } catch {
            outcome = .failure(error)
        }
        guard mine == epoch else { return }
        sending = false
        switch outcome {
        case .success(let result):
            failures = 0
            retryAt = nil
            serverPlaying = report.playing
            isShared = result.shared
            // il server può allungare o accorciare l'intervallo anche per chi non fa mai il controllo periodico
            if let seconds = result.presenceSeconds { heartbeatOverride = max(TimeInterval(seconds), configuration.minimumGap) }
            lastError = nil
        case .failure(let error):
            failed(error)
        }
        schedule()
    }

    private func failed(_ error: Error) {
        guard let api = error as? APIError else {
            // Lavoro annullato o altro di passaggio: si riprova.
            dirty = true
            return
        }
        lastError = api
        switch api {
        case .unauthorized, .notSignedIn:
            halt = .session
            serverPlaying = false
        case .rateLimited(let retryAfter, _):
            failures += 1
            dirty = true
            retryAt = clock.now().addingTimeInterval(max(retryAfter ?? 0, configuration.backoff.delay(afterFailures: failures)))
        default:
            if api.isTransient {
                failures += 1
                dirty = true
                retryAt = clock.now().addingTimeInterval(configuration.backoff.delay(afterFailures: failures))
            } else {
                // Rifiutato per quello che dice (un'istantanea che non va): ripeterlo uguale non serve.
                halt = .rejected
            }
        }
    }
}
