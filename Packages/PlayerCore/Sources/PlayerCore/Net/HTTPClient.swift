import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Tutta la rete passa da qui: così le prove girano su risposte finte, senza rete, e l'app può mettere la sua.
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public enum HTTPError: Error, Sendable, Equatable {
    /// La risposta non è HTTP.
    case notHTTP
    /// L'indirizzo non si è potuto costruire.
    case badURL
    /// Il server ha risposto, ma non con un successo.
    case status(Int)
}

/// La rete vera.
public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // `dataTask` con la chiusura è uguale su ogni piattaforma; la forma `async` di URLSession no
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error { continuation.resume(throwing: error); return }
                    guard let http = response as? HTTPURLResponse else { continuation.resume(throwing: HTTPError.notHTTP); return }
                    continuation.resume(returning: (data ?? Data(), http))
                }
                box.hold(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Tiene la richiesta in corso per poterla fermare se chi aspettava se ne va.
private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func hold(_ task: URLSessionTask) {
        lock.lock()
        self.task = task
        let stop = cancelled
        lock.unlock()
        if stop { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

extension HTTPClient {
    /// Una richiesta di lettura che si presenta con l'identità data.
    public func get(_ url: URL, identity: ClientIdentity?, headers: [String: String] = [:], timeout: TimeInterval = 15) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let identity { request.setValue(identity.userAgent, forHTTPHeaderField: "User-Agent") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try await send(request)
    }

    /// La risposta letta come JSON; uno stato che non è un successo diventa `HTTPError.status`.
    func json<T: Decodable>(_ type: T.Type, from url: URL, identity: ClientIdentity?, headers: [String: String] = [:]) async throws -> T {
        let (data, response) = try await get(url, identity: identity, headers: headers)
        guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode) }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// Come si costruiscono gli indirizzi: un posto solo, così la stessa svista non torna in ogni servizio.
enum Web {
    /// Un indirizzo con la sua domanda. I valori `nil` si saltano.
    static func url(_ base: String, query: [(String, String?)] = []) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        let items = query.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        if !items.isEmpty {
            components.queryItems = items
            // `URLComponents` lascia il «+» com'è, e i server lo leggono come uno spazio: «A + B» arrivava «A   B»
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }

    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Un pezzo di percorso: tutto quello che non è lettera, cifra o `-._~` si codifica, anche `/` e `%`.
    static func segment(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: plain) ?? s
    }

    /// Un percorso di più pezzi: le barre restano, il resto si codifica.
    static func path(_ s: String) -> String {
        s.split(separator: "/", omittingEmptySubsequences: false).map { segment(String($0)) }.joined(separator: "/")
    }
}

/// Numeri e sigle che i servizi scrivono ora come testo, ora come numero.
struct Loose: Decodable, Sendable, Hashable {
    var string: String

    init(_ string: String) { self.string = string }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { string = s }
        else if let i = try? c.decode(Int.self) { string = String(i) }
        else if let d = try? c.decode(Double.self) { string = d == d.rounded() ? String(Int(d)) : String(d) }
        else if let b = try? c.decode(Bool.self) { string = b ? "true" : "false" }
        else { throw DecodingError.typeMismatch(String.self, .init(codingPath: decoder.codingPath, debugDescription: "né testo né numero")) }
    }

    var int: Int? { Int(string) ?? Double(string).map { Int($0) } }
    var double: Double? { Double(string) }
    var bool: Bool { string == "true" || string == "1" }
}
