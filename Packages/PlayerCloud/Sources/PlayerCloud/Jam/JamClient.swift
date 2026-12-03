import Foundation
import PlayerModels

/// Perché una stanza si è chiusa per questo client.
public enum JamClosure: Sendable, Equatable {
    /// Siamo usciti noi.
    case left
    /// La stanza è finita (l'ha chiusa chi la ospita, o è rimasta vuota).
    case ended
    /// Tolti da chi la ospita: in questa stanza non si rientra.
    case kicked
    /// L'account è stato eliminato.
    case accountRemoved
    /// La stanza è piena (32 persone).
    case roomFull
    /// La stanza non c'è, o non si può vedere.
    case notFound
    /// La sessione non vale più.
    case sessionExpired
    /// Non si è riusciti a entrare; il testo dice cosa è andato storto.
    case failed(String)
}

/// Gli errori di `JamClient` che non vengono dal server.
public enum JamError: Error, Sendable, Equatable {
    /// Non c'è un socket aperto: il messaggio non è partito.
    case notConnected
    /// Non si è entrati nella stanza.
    case closed(JamClosure)
}

/// Una stanza dove si ascolta insieme, vista da un client: apre la stanza (o ci entra), tiene il socket aperto,
/// conserva l'ultimo stato mandato dal server, stima lo scarto dell'orologio e dice dove deve essere la riproduzione.
///
/// Il server è l'unica fonte del tempo: qui non si decide niente, si segue. Se il socket cade ci si riconnette da
/// soli con un biglietto nuovo, aspettando ogni volta il doppio (fino a 30 secondi). Quando non serve più va
/// chiamato `leave()`: finché la stanza è aperta questo oggetto resta vivo.
public actor JamClient {
    public struct Configuration: Sendable, Equatable {
        /// Quanti ping subito dopo l'apertura, per avere presto uno scarto buono.
        public var initialPings: Int
        public var initialPingSpacing: TimeInterval
        /// Poi uno ogni tanto: gli orologi scivolano e la rete cambia. Ogni ping sveglia la stanza sul server (e si
        /// paga): 45 secondi bastano per lo scarto, e lasciano la stanza a riposo fra un messaggio e l'altro.
        public var pingInterval: TimeInterval
        /// Nessun messaggio da più di così (nemmeno i pong): il socket è morto senza dirlo, se ne apre un altro.
        public var staleAfter: TimeInterval
        public var backoff: Backoff

        public init(initialPings: Int = 5, initialPingSpacing: TimeInterval = 0.25, pingInterval: TimeInterval = 45,
                    staleAfter: TimeInterval = 120, backoff: Backoff = Backoff(base: 1, maximum: 30)) {
            self.initialPings = initialPings; self.initialPingSpacing = initialPingSpacing; self.pingInterval = pingInterval
            self.staleAfter = staleAfter; self.backoff = backoff
        }
    }

    public enum Status: Sendable, Equatable {
        case idle
        /// Il primo ingresso è in corso.
        case connecting
        case connected
        /// Il socket è caduto: `attempt` conta i tentativi di fila andati male.
        case reconnecting(attempt: Int)
        case closed(JamClosure)
    }

    public enum Event: Sendable, Equatable {
        case status(Status)
        case state(JamState)
        case reaction(userID: String, emoji: String)
        /// Il server ha rifiutato un messaggio mandato da qui.
        case error(JamErrorCode)
    }

    public nonisolated let configuration: Configuration
    private let client: APIClient
    private let socket: any SocketTransport
    private let clock: any CloudClock

    /// Il codice della stanza in cui si è (o si sta entrando).
    public private(set) var code: String?
    /// L'ultimo stato mandato dal server.
    public private(set) var state: JamState?
    public private(set) var status: Status = .idle
    /// I giri di ping fatti finora.
    public private(set) var clockSync = ClockSync()

    private var connection: (any SocketConnection)?
    private var runner: Task<Void, Never>?
    private var pinger: Task<Void, Never>?
    /// Cambia a ogni ingresso e a ogni uscita: quello che arriva da un giro vecchio non conta più.
    private var generation = 0
    private var pingCounter = 0
    private var pendingPings: [Int: Date] = [:]
    private var lastMessageAt: Date?
    /// Finché non è finito un giro di ping: l'ora dello stato meno l'ora in cui è arrivato (ignora il viaggio).
    private var roughOffset: TimeInterval?
    /// Il primo stato dopo ogni apertura si prende sempre, anche se la revisione non è più alta.
    private var awaitingFirstState = false
    private var joinWaiters: [CheckedContinuation<Void, Error>] = []
    private var eventObservers: [UUID: AsyncStream<Event>.Continuation] = [:]
    private var stateObservers: [UUID: AsyncStream<JamState>.Continuation] = [:]

    public init(client: APIClient, socket: any SocketTransport = URLSessionSocketTransport(), clock: any CloudClock = SystemCloudClock(),
                configuration: Configuration = Configuration()) {
        self.client = client; self.socket = socket; self.clock = clock; self.configuration = configuration
    }

    // MARK: - Entrare e uscire

    /// Apre una stanza nuova (`POST /v1/jams`) e ci entra. Se se ne ospita già una il server risponde
    /// `already_hosting`: il suo codice è in `APIError.hostedJamCode`, e ci si rientra con `join(code:)`.
    @discardableResult
    public func open(guestsCanAdd: Bool? = nil, guestsCanControl: Bool? = nil, onlyFriendsAdd: Bool? = nil, listing: JamListing? = nil) async throws -> JamCreated {
        let created = try await client.createJam(guestsCanAdd: guestsCanAdd, guestsCanControl: guestsCanControl, onlyFriendsAdd: onlyFriendsAdd, listing: listing)
        try await join(code: created.code)
        return created
    }

    /// Entra in una stanza: chiede il biglietto, apre il socket e torna quando è arrivato il primo stato. Se il
    /// primo ingresso non riesce lancia l'errore e non riprova; dopo, le cadute si riparano da sole.
    public func join(code raw: String) async throws {
        if code != nil { await leave() }
        let code = APIClient.jamCode(raw)
        generation += 1
        let mine = generation
        self.code = code
        state = nil
        clockSync = ClockSync()
        roughOffset = nil
        pendingPings = [:]
        setStatus(.connecting)
        runner = Task { [weak self] in
            await self?.run(code: code, generation: mine)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            joinWaiters.append(continuation)
        }
    }

    /// Esce dalla stanza: chiude il socket. Se chi esce la ospitava, la stanza passa a chi c'è da più tempo.
    public func leave() async {
        guard code != nil else { return }
        let open = connection
        close(.left, joinError: JamError.closed(.left))
        await open?.close(code: 1000, reason: "leave")
    }

    /// Chiude la stanza per tutti (solo chi la ospita). Il server risponde `ended` e chiude i socket.
    public func end() async throws {
        try await send(.end)
    }

    // MARK: - Osservare

    /// Gli stati della stanza: subito l'ultimo conosciuto, poi ogni nuovo. Finisce quando la stanza si chiude.
    /// Se chi legge resta indietro riceve solo il più recente.
    public func states() -> AsyncStream<JamState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<JamState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        if let state { continuation.yield(state) }
        stateObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(state: id) }
        }
        return stream
    }

    /// Tutto quello che succede: stati, reazioni, rifiuti del server, cambi di connessione.
    public func events() -> AsyncStream<Event> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(128))
        eventObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(event: id) }
        }
        return stream
    }

    private func forget(state id: UUID) { stateObservers[id] = nil }
    private func forget(event id: UUID) { eventObservers[id] = nil }

    private func emit(_ event: Event) {
        for observer in eventObservers.values { observer.yield(event) }
    }

    private func setStatus(_ new: Status) {
        guard new != status else { return }
        status = new
        emit(.status(new))
    }

    // MARK: - Il tempo

    /// Ora del server meno ora di qui, in secondi: dai giri di ping, o a occhio dal primo stato finché non ce ne sono.
    public var clockOffset: TimeInterval? { clockSync.offset ?? roughOffset }

    /// Dove deve essere la riproduzione all'istante `now` di qui (di base adesso): la posizione che il server ha
    /// detto, più il tempo passato da allora se sta suonando, senza uscire dal brano. Nullo se non c'è niente in corso.
    public func expectedPosition(now: Date? = nil) -> JamPlayhead? {
        guard let state, let current = state.current else { return nil }
        let local = now ?? clock.now()
        let serverNow = ServerTime(local.addingTimeInterval(clockOffset ?? 0))
        let position = JamTimeline.positionMs(of: current, durationMs: JamTimeline.duration(of: state.currentItem), serverNowMs: serverNow.milliseconds)
        return JamPlayhead(itemID: current.itemID, positionMs: position, playing: current.playing)
    }

    /// Cosa deve fare il lettore di qui, che è a `localPosition` secondi, per stare con la stanza.
    public func advice(localPosition: TimeInterval, now: Date? = nil) -> SyncAdvice? {
        guard let expected = expectedPosition(now: now) else { return nil }
        return SyncAdvice.advise(local: localPosition, expected: expected.position, playing: expected.playing)
    }

    // MARK: - Comandi

    /// Manda un messaggio alla stanza. Il server risponde con uno stato nuovo per tutti, o con un `error` che
    /// arriva fra gli eventi. Lancia `JamError.notConnected` se il socket non è aperto.
    public func send(_ command: JamCommand) async throws {
        guard let connection, status == .connected else { throw JamError.notConnected }
        try await connection.send(try command.text())
    }

    /// Mette dei brani in coda: in fondo, o subito dopo quello in corso con `next`. Non fa partire niente.
    public func add(tracks: [Track], next: Bool = false) async throws {
        let snapshots = tracks.map(Snapshot.fitting)
        var chunks: [[Track]] = []
        var start = 0
        while start < snapshots.count {
            let end = min(start + JamCommand.maxTracksPerAdd, snapshots.count)
            chunks.append(Array(snapshots[start..<end]))
            start = end
        }
        // Con `next` ogni pezzo entra subito dopo il brano in corso: mandati al contrario restano nell'ordine dato.
        for chunk in next ? chunks.reversed() : chunks {
            try await send(.queueAdd(tracks: chunk, next: next))
        }
    }

    /// Aggiunge i consigliati della riproduzione automatica dopo `after`, l'ultimo elemento della coda che si è visto
    /// (`JamState.autoplayAnchor`). Al massimo `JamCommand.maxAutoplayTracks`: gli altri si lasciano.
    public func autoplay(tracks: [Track], after: String) async throws {
        let snapshots = tracks.prefix(JamCommand.maxAutoplayTracks).map(Snapshot.fitting)
        guard !snapshots.isEmpty else { return }
        try await send(.queueAutoplay(tracks: Array(snapshots), after: after))
    }

    public func remove(id: String) async throws {
        try await send(.queueRemove(id: id))
    }

    /// Sposta un elemento dopo un altro, o in cima se `after` manca.
    public func move(id: String, after: String? = nil) async throws {
        try await send(.queueMove(id: id, after: after))
    }

    /// Fa partire o riprendere. `position` in secondi; senza, riprende da dov'era.
    public func play(position: TimeInterval? = nil) async throws {
        try await send(.play(positionMs: position.map { max(0, Int(($0 * 1000).rounded())) }))
    }

    public func pause() async throws {
        try await send(.pause)
    }

    /// Salta a `position` secondi nel brano in corso.
    public func seek(to position: TimeInterval) async throws {
        try await send(.seek(positionMs: max(0, Int((position * 1000).rounded()))))
    }

    public func skip(_ target: JamSkipTarget) async throws {
        try await send(.skip(target))
    }

    /// Cambia cosa possono fare gli ospiti (solo chi ospita). Quello che manca resta com'è.
    public func settings(guestsCanAdd: Bool? = nil, guestsCanControl: Bool? = nil, onlyFriendsAdd: Bool? = nil) async throws {
        try await send(.settings(guestsCanAdd: guestsCanAdd, guestsCanControl: guestsCanControl, onlyFriendsAdd: onlyFriendsAdd))
    }

    public func kick(userID: String) async throws {
        try await send(.kick(userID: userID))
    }

    public func transferHost(to userID: String) async throws {
        try await send(.host(userID: userID))
    }

    public func react(_ emoji: String) async throws {
        try await send(.react(emoji: emoji))
    }

    // MARK: - Il giro della connessione

    private func run(code: String, generation mine: Int) async {
        var failures = 0
        var everConnected = false
        while mine == generation, !Task.isCancelled {
            do {
                let ticket = try await client.jamTicket(code: code)
                let url = client.jamSocketURL(code: code, ticket: ticket.ticket)
                let opened = try await socket.connect(to: url, userAgent: client.identity.userAgent)
                guard mine == generation else {
                    await opened.close(code: 1000, reason: nil)
                    return
                }
                connection = opened
                awaitingFirstState = true
                lastMessageAt = clock.now()
                startPinger(generation: mine)
                while true {
                    let text = try await opened.receive()
                    guard mine == generation else { return }
                    lastMessageAt = clock.now()
                    if receive(text), awaitingFirstState {
                        // Il primo stato: da qui si è dentro davvero.
                        awaitingFirstState = false
                        everConnected = true
                        failures = 0
                        setStatus(.connected)
                        resumeJoin(.success(()))
                    }
                    guard mine == generation else { return }
                }
            } catch {
                guard mine == generation else { return }
                pinger?.cancel()
                connection = nil
                if error is CancellationError { return }
                if let closure = Self.closure(for: error, everConnected: everConnected) {
                    close(closure, joinError: Self.joinError(error, closure))
                    return
                }
                if !everConnected {
                    // Il primo ingresso non è riuscito: lo decide chi ha chiamato se riprovare.
                    close(.failed(Self.describe(error)), joinError: error)
                    return
                }
            }
            failures += 1
            setStatus(.reconnecting(attempt: failures))
            do { try await clock.sleep(for: configuration.backoff.delay(afterFailures: failures)) } catch { return }
        }
    }

    /// Legge un messaggio. Vero se era uno stato accettato.
    private func receive(_ text: String) -> Bool {
        guard let message = try? JamMessage(text: text) else { return false }
        switch message {
        case .pong(let counter, let serverTime):
            if let counter, let sentAt = pendingPings.removeValue(forKey: counter) {
                clockSync.record(sentAt: sentAt, receivedAt: clock.now(), serverTime: serverTime)
            }
            return false
        case .state(let new):
            // Una revisione più bassa di quella che si ha è un messaggio arrivato tardi; dopo una riapertura vale tutto.
            if !awaitingFirstState, let state, new.rev < state.rev { return false }
            state = new
            if clockSync.samples.isEmpty { roughOffset = new.serverTime.date.timeIntervalSince(clock.now()) }
            for observer in stateObservers.values { observer.yield(new) }
            emit(.state(new))
            return true
        case .reaction(let userID, let emoji):
            emit(.reaction(userID: userID, emoji: emoji))
            return false
        case .error(let code):
            emit(.error(code))
            // Questi due sono un congedo: subito dopo il server chiude il socket.
            if code == .kicked { close(.kicked, joinError: JamError.closed(.kicked)) }
            if code == .accountDeleted { close(.accountRemoved, joinError: JamError.closed(.accountRemoved)) }
            return false
        case .ended:
            close(.ended, joinError: JamError.closed(.ended))
            return false
        case .unknown:
            return false
        }
    }

    /// La stanza è chiusa per questo client: ferma tutto e lo dice a chi osserva.
    private func close(_ closure: JamClosure, joinError: Error) {
        generation += 1
        runner?.cancel()
        runner = nil
        pinger?.cancel()
        pinger = nil
        connection = nil
        code = nil
        state = nil
        pendingPings = [:]
        setStatus(.closed(closure))
        resumeJoin(.failure(joinError))
        for observer in stateObservers.values { observer.finish() }
        stateObservers = [:]
    }

    private func resumeJoin(_ result: Result<Void, Error>) {
        let waiting = joinWaiters
        joinWaiters = []
        for continuation in waiting { continuation.resume(with: result) }
    }

    /// Se l'errore chiude la stanza per sempre, con che esito; nullo se vale la pena riprovare.
    static func closure(for error: Error, everConnected: Bool) -> JamClosure? {
        if let closed = error as? SocketClose {
            switch closed.code {
            case JamCloseCode.ended: return .ended
            case JamCloseCode.kicked: return .kicked
            case JamCloseCode.removed: return .accountRemoved
            default: return nil
            }
        }
        if let refused = error as? SocketRefused {
            switch refused.status {
            case 403: return .kicked
            case 404: return everConnected ? .ended : .notFound
            case 409: return .roomFull
            case 426: return .failed("upgrade_required")
            default: return nil
            }
        }
        if let api = error as? APIError {
            switch api {
            case .notFound: return everConnected ? .ended : .notFound
            case .unauthorized, .notSignedIn: return .sessionExpired
            case .networkDown, .rateLimited, .invalidTicket: return nil
            default: return api.isTransient ? nil : .failed(api.code ?? api.message)
            }
        }
        return nil
    }

    private static func joinError(_ error: Error, _ closure: JamClosure) -> Error {
        error is APIError ? error : JamError.closed(closure)
    }

    private static func describe(_ error: Error) -> String {
        if let api = error as? APIError { return api.code ?? api.message }
        if let refused = error as? SocketRefused { return "http_\(refused.status)" }
        if let closed = error as? SocketClose { return "closed_\(closed.code)" }
        return String(describing: error)
    }

    // MARK: - Ping

    private func startPinger(generation mine: Int) {
        pinger?.cancel()
        pinger = Task { [weak self, clock, configuration] in
            var sent = 0
            while !Task.isCancelled {
                guard await self?.ping(generation: mine) == true else { return }
                sent += 1
                let wait = sent < configuration.initialPings ? configuration.initialPingSpacing : configuration.pingInterval
                do { try await clock.sleep(for: wait) } catch { return }
            }
        }
    }

    /// Manda un ping. Falso quando non ha più senso continuare con questo socket.
    private func ping(generation mine: Int) async -> Bool {
        guard mine == generation, let connection else { return false }
        let now = clock.now()
        if let lastMessageAt, now.timeIntervalSince(lastMessageAt) > configuration.staleAfter {
            // Muto da troppo: si chiude da qui, e il giro della connessione ne apre un altro.
            await connection.close(code: 1001, reason: "stale")
            return false
        }
        pingCounter += 1
        pendingPings[pingCounter] = now
        // I ping rimasti senza risposta non si accumulano.
        if pendingPings.count > 16, let oldest = pendingPings.keys.min() { pendingPings[oldest] = nil }
        guard let text = try? JamCommand.ping(pingCounter).text() else { return false }
        do {
            try await connection.send(text)
            return true
        } catch {
            // Se il socket è caduto se ne accorge chi sta leggendo.
            return false
        }
    }
}
