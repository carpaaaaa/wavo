import Foundation
// Usa Network di Apple: fuori da Apple (Linux, Windows) il ricevitore non c'è e l'app ne porta uno suo
// (il client Windows usa TcpListener in apps/windows).
#if canImport(Network)
import Network

/// Riceve il ritorno di un accesso fatto nel browser (Google, Discord) su 127.0.0.1, sul Mac stesso.
///
/// L'app apre l'accesso nel browser predefinito passando la porta (`return_port`); alla fine il server riporta il
/// browser su `http://127.0.0.1:<porta>/callback?ticket=…` (o `?error=…`). Così nessun browser chiede «Aprire
/// l'app?», e funziona con qualunque browser. Si ascolta solo su 127.0.0.1: niente arriva da fuori, e il firewall del
/// Mac non chiede niente. Il biglietto da solo non serve a nessuno: vale solo con il segreto dell'app (PKCE).
public final class LoopbackReceiver: @unchecked Sendable {
    /// Quello che il browser ha riportato: un biglietto, o il codice del motivo per cui non è andata.
    public struct Outcome: Sendable, Equatable {
        public var ticket: String?
        public var error: String?
    }

    public enum Failure: Error, Equatable {
        case timedOut
        case cancelled
        case listenerFailed(String)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "player.loopback")
    private let lock = NSLock()
    private let pageTitle: String
    private var ready: CheckedContinuation<UInt16, Error>?
    private var waiting: CheckedContinuation<Outcome, Error>?
    private var result: Result<Outcome, Error>?

    /// `appName` va nella paginetta che il browser mostra alla fine («Torna a …»).
    public init(appName: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        pageTitle = appName
    }

    deinit { listener.cancel() }

    /// Comincia ad ascoltare e restituisce la porta scelta dal sistema.
    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            lock.withLock { ready = continuation }
            listener.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    /// Aspetta il ritorno dal browser, al massimo `timeout` secondi. Annullare il compito che aspetta chiude tutto.
    public func wait(timeout: TimeInterval) async throws -> Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Outcome, Error>) in
                let already: Result<Outcome, Error>? = lock.withLock {
                    if let result { return result }
                    waiting = continuation
                    return nil
                }
                if let already { continuation.resume(with: already); return }
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(.failure(Failure.timedOut)) }
            }
        } onCancel: { [weak self] in
            self?.finish(.failure(Failure.cancelled))
        }
    }

    /// Smette di ascoltare. Chi aspetta riceve `.cancelled`.
    public func cancel() { finish(.failure(Failure.cancelled)) }

    // MARK: - Dentro

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            let port = listener.port?.rawValue ?? 0
            let continuation = lock.withLock { () -> CheckedContinuation<UInt16, Error>? in defer { ready = nil }; return ready }
            continuation?.resume(returning: port)
        case .failed(let error):
            let continuation = lock.withLock { () -> CheckedContinuation<UInt16, Error>? in defer { ready = nil }; return ready }
            continuation?.resume(throwing: Failure.listenerFailed(String(describing: error)))
            finish(.failure(Failure.listenerFailed(String(describing: error))))
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let outcome = Self.outcome(fromRequest: request)
            let body = outcome.map(self.page(for:)) ?? "Not found"
            let status = outcome == nil ? "404 Not Found" : "200 OK"
            let bytes = Data(body.utf8)
            let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\n"
                + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
            if let outcome { self.finish(.success(outcome)) }
        }
    }

    /// Dalla prima riga della richiesta (`GET /callback?ticket=… HTTP/1.1`) il biglietto o l'errore; nullo per
    /// tutto il resto (per esempio la favicon che il browser chiede da solo).
    static func outcome(fromRequest request: String) -> Outcome? {
        let firstLine = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://127.0.0.1" + parts[1]), components.path == "/callback" else { return nil }
        let items = components.queryItems ?? []
        let ticket = items.first { $0.name == "ticket" }?.value.flatMap { $0.range(of: #"^atk_[a-z2-7]{32}$"#, options: .regularExpression) != nil ? $0 : nil }
        let error = items.first { $0.name == "error" }?.value.flatMap { $0.range(of: #"^[a-z_]{1,40}$"#, options: .regularExpression) != nil ? $0 : nil }
        guard ticket != nil || error != nil else { return nil }
        return Outcome(ticket: ticket, error: error)
    }

    private func page(for outcome: Outcome) -> String {
        let name = pageTitle.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: "&", with: "")
        let (title, line) = outcome.ticket != nil
            ? ("You're in", "Go back to \(name). You can close this tab.")
            : ("Sign-in was not completed", "Go back to \(name) to try again. You can close this tab.")
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">\
        <title>\(title)</title><style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;\
        font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif}main{max-width:360px;\
        padding:32px 24px;text-align:center}h1{font-size:22px;margin:0 0 8px}p{font-size:15px;margin:0;opacity:.75}</style>\
        </head><body><main><h1>\(title)</h1><p>\(line)</p></main></body></html>
        """
    }

    private func finish(_ outcome: Result<Outcome, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<Outcome, Error>? in
            guard result == nil else { return nil }
            result = outcome
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: outcome)
        // un attimo, per lasciar partire la risposta al browser
        queue.asyncAfter(deadline: .now() + 0.5) { [listener] in listener.cancel() }
    }
}
#endif
