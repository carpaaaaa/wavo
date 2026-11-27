import Foundation
import Network

/// Un server HTTP sull'indirizzo locale che serve un file solo fino a un certo byte: oltre risponde con uno
/// stato d'errore (o chiude). Serve a far mancare la rete a metà brano senza uscire dal Mac.
final class CuttingServer: @unchecked Sendable {
    enum Refusal: Sendable {
        case status(String)
        case drop
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "cutting.server")
    private let lock = NSLock()
    private var body = Data()
    private var cap: Int?
    private var refusal: Refusal = .status("403 Forbidden")
    private var freeTail = 0
    private var log: [String] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(on: connection, buffer: Data())
        }
    }

    func start() async throws -> UInt16 {
        let state = AsyncStream<NWListener.State> { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: queue)
        for await value in state {
            if case .ready = value { break }
            if case .failed(let error) = value { throw error }
        }
        return listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }

    func set(data: Data) { lock.lock(); body = data; lock.unlock() }

    /// I byte da `cap` in poi non vengono più dati. `nil`: tutto il file.
    /// `freeTail`: gli ultimi byte si danno comunque (il lettore li chiede all'apertura).
    func set(cap: Int?, refusal: Refusal = .status("403 Forbidden"), freeTail: Int = 1_048_576) {
        lock.lock(); self.cap = cap; self.refusal = refusal; self.freeTail = freeTail; lock.unlock()
    }

    var requests: [String] { lock.lock(); defer { lock.unlock() }; return log }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(to: String(decoding: buffer[..<end.lowerBound], as: UTF8.self), on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        lock.lock()
        let data = body, limit = cap, how = refusal, tail = freeTail
        log.append("\(method) \(headers["range"] ?? "-")")
        lock.unlock()

        let total = data.count
        var lower = 0, upper = total
        var status = "200 OK", extra = ""
        if let spec = headers["range"], spec.hasPrefix("bytes=") {
            let bounds = spec.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            let first = Int(bounds.first ?? "") ?? 0
            let last = bounds.count > 1 ? (Int(bounds[1]) ?? total - 1) : total - 1
            lower = min(max(first, 0), total)
            upper = min(max(last + 1, lower), total)
            status = "206 Partial Content"
            extra = "Content-Range: bytes \(lower)-\(max(upper - 1, lower))/\(total)\r\n"
        }
        if let limit, lower >= limit, lower < total - tail {
            switch how {
            case .status(let line):
                send("HTTP/1.1 \(line)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", body: Data(), on: connection)
            case .drop:
                connection.cancel()
            }
            return
        }
        // Sotto il limite si manda solo fino al limite: la risposta resta a metà e la connessione si chiude.
        let sent = limit.map { lower < $0 ? min(upper, $0) : upper } ?? upper
        let payload = method == "HEAD" ? Data() : data.subdata(in: lower..<sent)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: audio/wav\r\nAccept-Ranges: bytes\r\n\(extra)Content-Length: \(upper - lower)\r\nConnection: close\r\n\r\n"
        send(header, body: payload, on: connection)
    }

    private func send(_ header: String, body: Data, on connection: NWConnection) {
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
    }
}
