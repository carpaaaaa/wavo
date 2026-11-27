import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// L'altra parte ha chiuso il socket (o lo abbiamo chiuso noi) con questo codice.
public struct SocketClose: Error, Sendable, Equatable {
    public var code: Int
    public var reason: String?

    public init(code: Int, reason: String? = nil) {
        self.code = code; self.reason = reason
    }
}

/// Il server non ha aperto il socket: ha risposto con uno stato HTTP (401 biglietto non valido, 403 tolto dalla
/// stanza, 404 stanza che non c'è, 409 stanza piena).
public struct SocketRefused: Error, Sendable, Equatable {
    public var status: Int

    public init(status: Int) {
        self.status = status
    }
}

/// Un WebSocket aperto, visto da chi lo usa: testo che va, testo che viene.
public protocol SocketConnection: Sendable {
    func send(_ text: String) async throws
    /// Il prossimo messaggio. Lancia `SocketClose` quando il socket si chiude, o l'errore della rete se cade.
    func receive() async throws -> String
    func close(code: Int, reason: String?) async
}

/// Chi apre i WebSocket. Le prove ne mettono uno finto.
public protocol SocketTransport: Sendable {
    /// Restituisce il socket solo dopo che il server l'ha aperto; lancia `SocketRefused` se ha risposto altro.
    func connect(to url: URL, userAgent: String) async throws -> any SocketConnection
}

/// I WebSocket veri, con `URLSessionWebSocketTask`.
public struct URLSessionSocketTransport: SocketTransport {
    public init() {}

    public func connect(to url: URL, userAgent: String) async throws -> any SocketConnection {
        let socket = URLSessionSocket(url: url, userAgent: userAgent)
        try await socket.open()
        return socket
    }
}

/// Un socket e la sua sessione: una sessione per socket, perché è il delegato a dire quando si apre e come si chiude.
final class URLSessionSocket: NSObject, SocketConnection, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let request: URLRequest
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var opening: CheckedContinuation<Void, Error>?
    private var closed: SocketClose?

    init(url: URL, userAgent: String) {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        self.request = request
        super.init()
    }

    func open() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        keep(session: session, task: task)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            keep(opening: continuation)
            task.resume()
        }
    }

    private func keep(session: URLSession, task: URLSessionWebSocketTask) {
        lock.lock()
        self.session = session
        self.task = task
        lock.unlock()
    }

    private func keep(opening continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        opening = continuation
        lock.unlock()
    }

    private func finishOpening(_ result: Result<Void, Error>) {
        lock.lock()
        let continuation = opening
        opening = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    private var currentTask: URLSessionWebSocketTask? {
        lock.lock()
        defer { lock.unlock() }
        return task
    }

    // MARK: Delegato

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        finishOpening(.success(()))
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        lock.lock()
        closed = SocketClose(code: closeCode.rawValue, reason: reason.flatMap { String(data: $0, encoding: .utf8) })
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Se non si era ancora aperto, è il server che ha detto di no: conta lo stato della sua risposta.
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            finishOpening(.failure(SocketRefused(status: http.statusCode)))
        } else {
            finishOpening(.failure(error ?? URLError(.networkConnectionLost)))
        }
        // La sessione tiene il suo delegato finché non viene chiusa: senza questo il socket non si libererebbe mai.
        session.finishTasksAndInvalidate()
    }

    // MARK: SocketConnection

    func send(_ text: String) async throws {
        guard let task = currentTask else { throw SocketClose(code: 1006) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.send(.string(text)) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func receive() async throws -> String {
        guard let task = currentTask else { throw SocketClose(code: 1006) }
        do {
            let message: URLSessionWebSocketTask.Message = try await withCheckedThrowingContinuation { continuation in
                task.receive { result in continuation.resume(with: result) }
            }
            switch message {
            case .string(let text): return text
            case .data(let data): return String(decoding: data, as: UTF8.self)
            @unknown default: return ""
            }
        } catch {
            throw closure(of: task) ?? error
        }
    }

    /// Con quale codice si è chiuso, se si è chiuso: dal delegato o dal socket stesso.
    private func closure(of task: URLSessionWebSocketTask) -> SocketClose? {
        lock.lock()
        let known = closed
        lock.unlock()
        if let known { return known }
        if task.closeCode != .invalid {
            return SocketClose(code: task.closeCode.rawValue, reason: task.closeReason.flatMap { String(data: $0, encoding: .utf8) })
        }
        return nil
    }

    func close(code: Int, reason: String?) async {
        guard let task = currentTask else { return }
        task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: reason.map { Data($0.utf8) })
    }
}
