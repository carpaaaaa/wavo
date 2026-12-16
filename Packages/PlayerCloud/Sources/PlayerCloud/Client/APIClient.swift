import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Cosa è successo alla sessione: l'app lo osserva per mostrare l'accesso o il resto.
public enum SessionEvent: Sendable, Equatable {
    /// Entrati (registrazione verificata, accesso, accesso dal browser, sessione ritrovata all'avvio).
    case signedIn(PrivateUser)
    /// Usciti per scelta: logout, password cambiata, account eliminato.
    case signedOut
    /// Il server non riconosce più il token: la sessione è stata tolta da qui.
    case expired
}

/// Chi vuole sapere dei cambi di sessione senza osservare il flusso.
public protocol APIClientDelegate: AnyObject, Sendable {
    func apiClient(_ client: APIClient, sessionDidChange event: SessionEvent)
}

/// Il client del server. Una richiesta per metodo, raggruppate per area nei file accanto. Tiene il token della
/// sessione (nel deposito che gli si dà) e l'ultimo profilo conosciuto di chi è entrato.
public actor APIClient {
    public nonisolated let baseURL: URL
    public nonisolated let identity: ClientIdentity
    nonisolated let transport: any HTTPTransport
    nonisolated let store: any SessionStore
    nonisolated let retry: RetryPolicy

    private var token: String?
    private var tokenLoaded = false
    private var user: PrivateUser?
    private weak var delegate: (any APIClientDelegate)?
    private var observers: [UUID: AsyncStream<SessionEvent>.Continuation] = [:]
    /// Quando sono partite (o partiranno) le ultime richieste, per il passo di `retry.budget`.
    private var sent: [TimeInterval] = []

    /// - Parameters:
    ///   - baseURL: l'indirizzo del server senza `/v1` (per esempio `https://api.example.com`).
    ///   - store: dove resta il token fra un avvio e l'altro; di base solo in memoria.
    ///   - retry: quando riprovare da solo una richiesta respinta per un motivo che passa; di base mai.
    public init(baseURL: URL, identity: ClientIdentity, transport: any HTTPTransport = URLSessionTransport(),
                store: any SessionStore = InMemorySessionStore(), retry: RetryPolicy = .none) {
        self.baseURL = baseURL; self.identity = identity; self.transport = transport; self.store = store; self.retry = retry
    }

    // MARK: - Sessione

    /// L'ultimo profilo conosciuto di chi è entrato; nullo se non c'è una sessione o non è ancora stata letta.
    public var currentUser: PrivateUser? { user }

    /// Vero se c'è un token (anche prima di aver chiesto il profilo).
    public var isSignedIn: Bool { sessionToken() != nil }

    public func setDelegate(_ delegate: (any APIClientDelegate)?) {
        self.delegate = delegate
    }

    /// I cambi di sessione, da quando si chiama in poi. Ogni chiamata dà un flusso suo.
    public func sessionEvents() -> AsyncStream<SessionEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<SessionEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }

    func emit(_ event: SessionEvent) {
        for continuation in observers.values { continuation.yield(event) }
        delegate?.apiClient(self, sessionDidChange: event)
    }

    /// Vero se c'è una sessione salvata (non dice se vale ancora: lo dice `restoreSession`). Senza rete l'app la usa per
    /// riaprirsi con quello che ha già, invece di chiedere di entrare.
    public var hasStoredSession: Bool { sessionToken() != nil }

    func sessionToken() -> String? {
        if !tokenLoaded {
            token = (try? store.load()) ?? nil
            tokenLoaded = true
        }
        return token
    }

    /// Una sessione appena aperta: il token va nel deposito, il profilo in memoria, e chi osserva lo viene a sapere.
    func adopt(token newToken: String, user newUser: PrivateUser) throws {
        try store.save(newToken)
        token = newToken
        tokenLoaded = true
        user = newUser
        emit(.signedIn(newUser))
    }

    /// Toglie la sessione da qui. `event` nullo: senza avvisare (non c'era niente da togliere).
    func dropSession(_ event: SessionEvent?) {
        let had = sessionToken() != nil
        try? store.clear()
        token = nil
        tokenLoaded = true
        user = nil
        if had, let event { emit(event) }
    }

    func remember(_ newUser: PrivateUser) {
        user = newUser
    }

    // MARK: - Richieste

    enum Body: Sendable {
        case none
        case json(Data)
        case raw(Data, contentType: String)
    }

    /// Manda una richiesta e restituisce la risposta se è andata bene; se no lancia l'errore col suo caso.
    /// `authenticated`: serve il token (se manca non parte niente). `expiresSession`: un 401 toglie la sessione.
    func perform(_ method: String, _ segments: [String], query: [URLQueryItem] = [], body: Body = .none,
                 authenticated: Bool = true, expiresSession: Bool = true) async throws -> (Data, HTTPURLResponse) {
        var tentativo = 0
        while true {
            try await waitForTurn()
            do {
                return try await performOnce(method, segments, query: query, body: body, authenticated: authenticated, expiresSession: expiresSession)
            } catch let error as APIError {
                guard let attesa = retry.wait(after: error, method: method, attempt: tentativo) else { throw error }
                tentativo += 1
                try await Task.sleep(nanoseconds: UInt64(attesa * 1_000_000_000))
            }
        }
    }

    /// Il posto si prenota subito, prima di dormire: chi arriva insieme si mette in fila invece di partire tutto insieme
    /// alla fine dell'attesa.
    private func waitForTurn() async throws {
        guard retry.budget > 0, retry.budgetWindow > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        sent.removeAll { $0 <= now - retry.budgetWindow }
        var slot = now
        if sent.count >= retry.budget { slot = max(now, sent[sent.count - retry.budget] + retry.budgetWindow) }
        sent.append(slot)
        if slot > now { try await Task.sleep(nanoseconds: UInt64((slot - now) * 1_000_000_000)) }
    }

    private func performOnce(_ method: String, _ segments: [String], query: [URLQueryItem], body: Body,
                             authenticated: Bool, expiresSession: Bool) async throws -> (Data, HTTPURLResponse) {
        var used: String?
        if authenticated {
            guard let current = sessionToken() else { throw APIError.notSignedIn }
            used = current
        }
        let request = Self.request(baseURL: baseURL, identity: identity, method: method, segments: segments, query: query, body: body, token: used)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            throw APIError.from(transport: error)
        }
        guard (200..<300).contains(response.statusCode) else {
            let error = APIError.from(data: data, response: response)
            // Il token non vale più: via la sessione, ma solo se nel frattempo non ne è arrivata un'altra.
            if case .unauthorized = error, expiresSession, let used, used == token {
                dropSession(.expired)
            }
            throw error
        }
        return (data, response)
    }

    func json<Response: Decodable & Sendable>(_ method: String, _ segments: [String], query: [URLQueryItem] = [],
                                              body: (any Encodable & Sendable)? = nil, authenticated: Bool = true,
                                              as type: Response.Type = Response.self) async throws -> Response {
        let (data, response) = try await perform(method, segments, query: query, body: try Self.jsonBody(body), authenticated: authenticated)
        return try Self.decode(type, from: data, status: response.statusCode)
    }

    /// Per le rotte che rispondono senza corpo (204) o con un corpo che non serve.
    func send(_ method: String, _ segments: [String], query: [URLQueryItem] = [], body: (any Encodable & Sendable)? = nil,
              authenticated: Bool = true) async throws {
        _ = try await perform(method, segments, query: query, body: try Self.jsonBody(body), authenticated: authenticated)
    }

    static func jsonBody(_ body: (any Encodable & Sendable)?) throws -> Body {
        guard let body else { return .none }
        return .json(try Coding.encoder().encode(body))
    }

    static func decode<Response: Decodable>(_ type: Response.Type, from data: Data, status: Int) throws -> Response {
        do {
            return try Coding.decoder().decode(type, from: data)
        } catch {
            throw APIError.invalidResponse(status: status, reason: String(describing: error))
        }
    }

    // MARK: - Indirizzi

    /// Solo lettere, cifre e `-._~`: tutto il resto di un pezzo di percorso si codifica (una chiave come
    /// `isrc:ABC/1` deve restare un pezzo solo).
    private static let segmentAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let queryAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encodeSegment(_ segment: String) -> String {
        // Un pezzo fatto solo di punti cambierebbe il percorso: si codifica anche quello.
        if segment == "." { return "%2E" }
        if segment == ".." { return "%2E%2E" }
        return segment.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? segment
    }

    /// L'indirizzo di una rotta: la base, `/v1`, i pezzi codificati e i parametri.
    nonisolated static func url(baseURL: URL, segments: [String], query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path + "/v1" + segments.map { "/" + encodeSegment($0) }.joined()
        let present = query.filter { $0.value != nil }
        if present.isEmpty {
            components.percentEncodedQuery = nil
        } else {
            components.percentEncodedQuery = present.map { item in
                let name = item.name.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? item.name
                let value = (item.value ?? "").addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? ""
                return "\(name)=\(value)"
            }.joined(separator: "&")
        }
        return components.url ?? baseURL
    }

    nonisolated static func request(baseURL: URL, identity: ClientIdentity, method: String, segments: [String], query: [URLQueryItem],
                                    body: Body, token: String?) -> URLRequest {
        var request = URLRequest(url: url(baseURL: baseURL, segments: segments, query: query))
        request.httpMethod = method
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(identity.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        switch body {
        case .none:
            break
        case .json(let data):
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        case .raw(let data, let contentType):
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            // Un'immagine grande su una rete lenta ha bisogno di più tempo.
            request.timeoutInterval = 120
        }
        return request
    }

    /// L'indirizzo intero di un'immagine del server (`GET /v1/media/:key`): pubblico, senza token, in cache per un anno.
    public nonisolated func mediaURL(_ image: MediaImage) -> URL {
        if let absolute = URL(string: image.url), absolute.scheme != nil { return absolute }
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path + (image.url.hasPrefix("/") ? image.url : "/" + image.url)
        return components.url ?? baseURL
    }

    /// `GET /v1/health`: vero se il server risponde.
    public func health() async throws -> Bool {
        struct Health: Decodable, Sendable { var ok: Bool }
        return try await json("GET", ["health"], authenticated: false, as: Health.self).ok
    }
}

/// Parametri facoltativi di un indirizzo: quelli nulli non partono.
func queryItems(_ pairs: KeyValuePairs<String, String?>) -> [URLQueryItem] {
    pairs.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
}
