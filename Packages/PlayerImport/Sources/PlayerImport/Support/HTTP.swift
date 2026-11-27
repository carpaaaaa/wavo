import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Chi fa le richieste: il nome non sta nel codice, lo passa l'app.
public struct ClientIdentity: Sendable, Hashable {
    public var name: String
    public var version: String
    public var homepage: URL?

    public init(name: String, version: String, homepage: URL? = nil) {
        self.name = name; self.version = version; self.homepage = homepage
    }

    /// La firma che accompagna ogni richiesta. Dice chi siamo: non si finge un browser né l'app di un altro.
    public var userAgent: String {
        func token(_ text: String) -> String {
            let cleaned = String(text.unicodeScalars.map { scalar -> Character in
                let ok = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-._".unicodeScalars.contains(scalar))
                return ok ? Character(scalar) : "-"
            })
            return cleaned.isEmpty ? "client" : cleaned
        }
        var agent = "\(token(name))/\(token(version))"
        if let homepage { agent += " (+\(homepage.absoluteString))" }
        return agent
    }
}

/// L'unica porta verso la rete: nei test la si sostituisce con risposte scritte.
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// La rete vera. La sessione è senza biscotti e senza credenziali salvate: di chi usa l'app non parte niente.
public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.makeSession()
    }

    public static func makeSession(timeout: TimeInterval = 30) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeout
        return URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let box = DataTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        let cancelled = (error as? URLError)?.code == .cancelled
                        continuation.resume(throwing: cancelled ? CancellationError() : ImportError.transport(error.localizedDescription))
                    } else if let http = response as? HTTPURLResponse {
                        continuation.resume(returning: (data ?? Data(), http))
                    } else {
                        continuation.resume(throwing: ImportError.transport("the answer is not HTTP"))
                    }
                }
                box.hold(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Tiene la richiesta in corso per poterla fermare da un altro filo.
private final class DataTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func hold(_ task: URLSessionDataTask) {
        let stop = lock.withLock { () -> Bool in
            self.task = task
            return cancelled
        }
        if stop { task.cancel() }
    }

    func cancel() {
        let current = lock.withLock { () -> URLSessionDataTask? in
            cancelled = true
            return task
        }
        current?.cancel()
    }
}

extension HTTPClient {
    func get(_ url: URL, identity: ClientIdentity, accept: String = "application/json", headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(identity.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await send(request)
    }
}

/// L'orologio e l'attesa, sostituibili nei test per non aspettare davvero.
public struct ImportClock: Sendable {
    /// Secondi da un punto qualunque, che non tornano mai indietro.
    public var now: @Sendable () -> TimeInterval
    public var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(now: @escaping @Sendable () -> TimeInterval, sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        self.now = now; self.sleep = sleep
    }

    public static let system = ImportClock(
        now: { ProcessInfo.processInfo.systemUptime },
        sleep: { seconds in
            // mai più di un giorno, qualunque cosa chieda un servizio
            if seconds > 0 { try await Task.sleep(nanoseconds: UInt64(min(seconds, 86_400) * 1_000_000_000)) }
        }
    )
}

/// Distanzia le richieste verso un servizio: tante al secondo e non di più, anche se partono insieme.
actor RequestPacer {
    private let interval: TimeInterval
    private let clock: ImportClock
    private var nextSlot: TimeInterval = 0

    init(perSecond: Double, clock: ImportClock) {
        interval = perSecond > 0 ? 1 / perSecond : 0
        self.clock = clock
    }

    func wait() async throws {
        let now = clock.now()
        let slot = max(now, nextSlot)
        // il posto si prenota prima di dormire: chi arriva nel frattempo si mette dietro
        nextSlot = slot + interval
        if slot > now { try await clock.sleep(slot - now) }
    }
}
