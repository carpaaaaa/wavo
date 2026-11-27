import Foundation

/// Chiede ogni tanto al server se ci sono notifiche nuove (`GET /v1/notifications?since=`) e le dà una alla volta,
/// dalla più vecchia. Il server non spinge niente: finché non c'è un canale vivo, si chiede.
///
/// Di base una richiesta al minuto. Se va male aspetta il doppio ogni volta, fino a un quarto d'ora; se la sessione
/// non vale più si ferma.
public actor NotificationsPoller {
    public struct Configuration: Sendable, Equatable {
        /// Ogni quanto si chiede.
        public var interval: TimeInterval
        /// L'attesa più lunga dopo tanti errori di fila.
        public var maximumInterval: TimeInterval
        /// Raggiunto questo numero in un giro non si chiedono altre pagine: di un arretrato più lungo arrivano
        /// solo le più recenti.
        public var maximumPerPoll: Int

        public init(interval: TimeInterval = 60, maximumInterval: TimeInterval = 900, maximumPerPoll: Int = 300) {
            self.interval = interval; self.maximumInterval = max(maximumInterval, interval); self.maximumPerPoll = maximumPerPoll
        }
    }

    public nonisolated let configuration: Configuration
    private let client: APIClient
    private let clock: any CloudClock

    /// L'istante dell'ultima notifica vista: da lì si chiede la volta dopo.
    public private(set) var since: ServerTime?
    /// Quante notifiche sono ancora da leggere, dall'ultima risposta.
    public private(set) var unread = 0
    public private(set) var isRunning = false
    public private(set) var lastError: APIError?

    private var loop: Task<Void, Never>?
    private var failures = 0
    /// Le notifiche già date che il server può rimandare (quelle nate nello stesso millisecondo dell'ultima).
    private var seen: [String: ServerTime] = [:]
    private var itemObservers: [UUID: AsyncStream<AppNotification>.Continuation] = [:]
    private var unreadObservers: [UUID: AsyncStream<Int>.Continuation] = [:]

    public init(client: APIClient, clock: any CloudClock = SystemCloudClock(), configuration: Configuration = Configuration()) {
        self.client = client; self.clock = clock; self.configuration = configuration
    }

    deinit {
        loop?.cancel()
    }

    /// Le notifiche nuove, mentre arrivano. Ogni chiamata dà un flusso suo.
    public func notifications() -> AsyncStream<AppNotification> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AppNotification>.makeStream(bufferingPolicy: .bufferingNewest(256))
        itemObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(item: id) }
        }
        return stream
    }

    /// Il numero di notifiche da leggere, ogni volta che cambia (e subito quello di adesso).
    public func unreadCounts() -> AsyncStream<Int> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(unread)
        unreadObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(unread: id) }
        }
        return stream
    }

    private func forget(item id: UUID) { itemObservers[id] = nil }
    private func forget(unread id: UUID) { unreadObservers[id] = nil }

    /// Comincia a chiedere, subito. `since`: da quando (per esempio l'ultima notifica vista prima di chiudere l'app);
    /// se manca, il primo giro guarda solo a che punto si è, senza dare come nuove le notifiche che c'erano già.
    public func start(since: ServerTime? = nil) {
        if let since { self.since = since }
        guard loop == nil else { return }
        isRunning = true
        failures = 0
        loop = Task { [weak self, clock] in
            while !Task.isCancelled {
                guard let wait = await self?.pollAndWait() else { return }
                do { try await clock.sleep(for: wait) } catch { return }
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        isRunning = false
    }

    /// Dimentica a che punto si era: per quando si esce dall'account.
    public func reset() {
        stop()
        since = nil
        seen = [:]
        failures = 0
        lastError = nil
        setUnread(0)
    }

    /// Un giro subito, fuori dal ritmo (l'app è tornata in primo piano, per esempio).
    public func pollNow() async throws {
        try await poll()
    }

    /// Un giro e quanto aspettare prima del prossimo; nullo se bisogna smettere.
    private func pollAndWait() async -> TimeInterval? {
        do {
            try await poll()
            failures = 0
            lastError = nil
            return configuration.interval
        } catch let error as APIError {
            lastError = error
            switch error {
            case .unauthorized, .notSignedIn:
                // Senza sessione non c'è niente da chiedere: si riparte con `start` dopo un nuovo accesso.
                loop = nil
                isRunning = false
                return nil
            case .rateLimited(let retryAfter, _):
                failures += 1
                return max(retryAfter ?? 0, delayAfterFailures())
            default:
                failures += 1
                return delayAfterFailures()
            }
        } catch {
            return Task.isCancelled ? nil : configuration.interval
        }
    }

    private func delayAfterFailures() -> TimeInterval {
        Backoff(base: configuration.interval, maximum: configuration.maximumInterval).delay(afterFailures: failures + 1)
    }

    private func poll() async throws {
        guard let cursor = since else {
            // Primo giro senza un punto di partenza: si segna dove si è, e da lì in poi tutto è nuovo.
            let page = try await client.notifications(limit: 50)
            setUnread(page.unread)
            since = page.items.map(\.createdAt).max() ?? ServerTime(milliseconds: 0)
            for item in page.items { seen[item.id] = item.createdAt }
            trimSeen()
            return
        }
        // Il server dà quelle nate dopo `since`: si chiede da un millisecondo prima, così due notifiche nate nello
        // stesso millisecondo non si perdono, e quelle già date si scartano dall'id.
        let from = ServerTime(milliseconds: max(0, cursor.milliseconds - 1))
        var collected: [AppNotification] = []
        var pageCursor: String?
        repeat {
            let page = try await client.notifications(since: from, cursor: pageCursor, limit: 100)
            setUnread(page.unread)
            collected.append(contentsOf: page.items)
            pageCursor = page.nextCursor == pageCursor ? nil : page.nextCursor
        } while pageCursor != nil && collected.count < configuration.maximumPerPoll

        // Di un arretrato più lungo di `maximumPerPoll` si danno solo le più recenti: le altre restano nell'elenco
        // che l'app legge con `APIClient.notifications()`, ma non arrivano più come «nuove».
        var fresh = collected.filter { seen[$0.id] == nil }
        fresh.sort { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
        for item in fresh {
            seen[item.id] = item.createdAt
            for observer in itemObservers.values { observer.yield(item) }
        }
        if let newest = collected.map(\.createdAt).max(), newest > cursor { since = newest }
        trimSeen()
    }

    /// Restano solo gli id che il server può ancora rimandare: quelli nati all'istante di `since` o dopo.
    private func trimSeen() {
        guard let since else { return }
        seen = seen.filter { $0.value >= since }
    }

    private func setUnread(_ value: Int) {
        guard value != unread else { return }
        unread = value
        for observer in unreadObservers.values { observer.yield(value) }
    }
}
