import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Quante richieste, in quanto tempo.
public struct RateLimit: Sendable, Hashable {
    public var requests: Int
    public var per: TimeInterval

    public init(requests: Int, per seconds: TimeInterval) {
        self.requests = requests; self.per = seconds
    }

    public static func perSecond(_ requests: Int) -> RateLimit { RateLimit(requests: requests, per: 1) }
    public static func perMinute(_ requests: Int) -> RateLimit { RateLimit(requests: requests, per: 60) }
}

/// Come si aspetta: da fuori, così le prove non dormono davvero.
public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

public enum Pause {
    /// L'attesa vera. Si interrompe se il lavoro viene annullato.
    public static let sleep: Sleeper = { seconds in
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// Un orologio che non torna mai indietro (quello di sistema può, se l'utente cambia l'ora).
    public static let uptime: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
}

/// Un limite di richieste per ogni servizio, a finestra scorrevole: in qualunque intervallo lungo `per` non ne partono
/// più di `requests`. Le prime partono subito, le altre aspettano il loro turno.
public actor HostRateLimiter {
    private var limits: [String: RateLimit]
    private let fallback: RateLimit?
    private var slots: [String: [TimeInterval]] = [:]
    private let now: @Sendable () -> TimeInterval
    private let sleep: Sleeper

    public init(limits: [String: RateLimit] = [:], fallback: RateLimit? = nil,
                now: @escaping @Sendable () -> TimeInterval = Pause.uptime, sleep: @escaping Sleeper = Pause.sleep) {
        self.limits = limits; self.fallback = fallback; self.now = now; self.sleep = sleep
    }

    public func setLimit(_ limit: RateLimit?, for host: String) {
        limits[host] = limit
    }

    /// Aspetta il proprio turno per `host`. Il posto si prenota subito, prima di dormire: chi arriva insieme si mette
    /// in fila invece di partire insieme alla fine dell'attesa.
    public func acquire(_ host: String, limit override: RateLimit? = nil) async throws {
        guard let limit = override ?? limits[host] ?? fallback, limit.requests > 0, limit.per > 0 else { return }
        let t = now()
        var taken = slots[host, default: []]
        taken.removeAll { $0 <= t - limit.per }
        var slot = t
        if taken.count >= limit.requests { slot = max(t, taken[taken.count - limit.requests] + limit.per) }
        taken.append(slot)
        slots[host] = taken
        guard slot > t else { return }
        do {
            try await sleep(slot - t)
        } catch {
            // chi rinuncia mentre aspetta (una ricerca annullata perché l'utente ha scritto altro) libera il suo posto:
            // se no i posti di chi non parte più farebbero aspettare chi arriva dopo
            if var left = slots[host], let i = left.lastIndex(of: slot) {
                left.remove(at: i)
                slots[host] = left
            }
            throw error
        }
    }
}

/// La rete con le buone maniere: rispetta il limite di ogni servizio e, quando un servizio dice «troppe richieste»
/// (429), aspetta quanto chiede lui (`Retry-After`) più un tempo a caso, così i ritardatari non ripartono tutti insieme.
public struct PoliteHTTPClient: HTTPClient {
    private let base: any HTTPClient
    private let limiter: HostRateLimiter?
    private let limit: RateLimit?
    private let maxRetries: Int
    private let maxWait: TimeInterval
    private let sleep: Sleeper
    private let jitter: @Sendable () -> Double

    /// - Parameters:
    ///   - limit: il limite per i servizi chiamati da qui; `nil` lascia quelli già detti a `limiter`.
    ///   - maxRetries: quante volte riprovare dopo un 429.
    ///   - maxWait: oltre questa attesa non si riprova: la risposta 429 torna a chi ha chiesto.
    ///   - jitter: un numero fra 0 e 1, a caso.
    public init(_ base: any HTTPClient, limiter: HostRateLimiter? = nil, limit: RateLimit? = nil, maxRetries: Int = 1,
                maxWait: TimeInterval = 20, sleep: @escaping Sleeper = Pause.sleep,
                jitter: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        self.base = base; self.limiter = limiter; self.limit = limit; self.maxRetries = maxRetries
        self.maxWait = maxWait; self.sleep = sleep; self.jitter = jitter
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            if let limiter, let host = request.url?.host { try await limiter.acquire(host, limit: limit) }
            let (data, response) = try await base.send(request)
            guard response.statusCode == 429, attempt < maxRetries else { return (data, response) }
            let asked = Self.retryAfter(response, now: Date()) ?? pow(2, Double(attempt))
            guard asked <= maxWait else { return (data, response) }
            // sempre un po' di più di quanto chiesto, mai di meno
            try await sleep(asked + min(1, max(0, jitter())) * max(0.25, asked * 0.2))
            attempt += 1
        }
    }

    /// Quanto aspettare secondo il servizio: `Retry-After` in secondi oppure come data.
    static func retryAfter(_ response: HTTPURLResponse, now: Date) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = Double(raw) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: raw).map { max(0, $0.timeIntervalSince(now)) }
    }
}

public struct TimeoutError: Error, Sendable, Equatable {
    public init() {}
}

enum Deadline {
    /// Fa correre `work` contro l'orologio: se non finisce in tempo si va avanti con `TimeoutError`, anche se il
    /// lavoro non si lascia annullare (lo si annulla e lo si lascia finire per conto suo).
    static func run<T: Sendable>(seconds: TimeInterval, sleep: @escaping Sleeper = Pause.sleep,
                                 _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let race = Race<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                race.begin(continuation)
                let job = Task {
                    do { race.finish(.success(try await work())) } catch { race.finish(.failure(error)) }
                }
                let timer = Task {
                    do { try await sleep(seconds) } catch { return }
                    race.finish(.failure(TimeoutError()))
                }
                race.onFinish { job.cancel(); timer.cancel() }
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }
}

/// Chi arriva primo risponde, una volta sola.
private final class Race<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var cleanup: (@Sendable () -> Void)?
    private var done = false

    func begin(_ c: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early {
            lock.unlock()
            c.resume(with: early)
        } else {
            continuation = c
            lock.unlock()
        }
    }

    func onFinish(_ f: @escaping @Sendable () -> Void) {
        lock.lock()
        if done {
            lock.unlock()
            f()
        } else {
            cleanup = f
            lock.unlock()
        }
    }

    func finish(_ result: Result<T, Error>) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let c = continuation
        continuation = nil
        if c == nil { early = result }
        let f = cleanup
        cleanup = nil
        lock.unlock()
        c?.resume(with: result)
        f?()
    }
}
