import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// La prova PKCE (RFC 7636): chi chiede il codice dimostra dopo di essere lo stesso che l'ha chiesto, senza segreti nell'app.
public enum PKCE {
    /// Un verificatore casuale di 64 caratteri, dall'alfabeto ammesso.
    public static func makeVerifier() -> String {
        base64URL(randomBytes(48))
    }

    /// Il valore che torna indietro col codice: serve a riconoscere la propria richiesta.
    public static func makeState() -> String {
        base64URL(randomBytes(16))
    }

    /// La sfida S256: SHA-256 del verificatore, in base64 per indirizzi e senza riempimento.
    public static func challenge(for verifier: String) -> String {
        base64URL(ImportDigest.sha256(Data(verifier.utf8)))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}

/// Il permesso che la persona ha dato alla propria app.
public struct SpotifyToken: Codable, Hashable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var scope: String?

    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date, scope: String? = nil) {
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.expiresAt = expiresAt; self.scope = scope
    }

    /// Scaduto, o a meno di un minuto dalla scadenza.
    public func isExpired(at now: Date = Date()) -> Bool {
        expiresAt.timeIntervalSince(now) < 60
    }
}

/// L'accesso ufficiale di Spotify con il codice di autorizzazione e PKCE. L'identificativo dell'app è quello che
/// la persona ha creato per sé nel pannello degli sviluppatori: qui non ce n'è nessuno, e nessun segreto.
public struct SpotifyAuth: Sendable, Hashable {
    /// Solo leggere: playlist (anche private e condivise), brani e album salvati, artisti seguiti.
    public static let readScopes = ["playlist-read-private", "playlist-read-collaborative", "user-library-read", "user-follow-read"]
    static let authorizeEndpoint = "https://accounts.spotify.com/authorize"
    static let tokenEndpoint = "https://accounts.spotify.com/api/token"

    public var clientID: String
    public var redirectURI: String
    public var scopes: [String]

    public init(clientID: String, redirectURI: String, scopes: [String] = SpotifyAuth.readScopes) {
        self.clientID = clientID; self.redirectURI = redirectURI; self.scopes = scopes
    }

    /// Quello che serve per aprire la pagina di consenso e, al ritorno, chiudere il giro.
    public struct Request: Sendable, Hashable {
        public var url: URL
        public var verifier: String
        public var state: String
    }

    public func makeRequest(verifier: String = PKCE.makeVerifier(), state: String = PKCE.makeState()) -> Request? {
        // i valori si codificano per intero: l'indirizzo di ritorno ha dentro «:» e «/»
        let query = Self.formEncode([
            ("client_id", clientID), ("response_type", "code"), ("redirect_uri", redirectURI),
            ("code_challenge_method", "S256"), ("code_challenge", PKCE.challenge(for: verifier)),
            ("scope", scopes.joined(separator: " ")), ("state", state),
        ])
        guard let url = URL(string: Self.authorizeEndpoint + "?" + query) else { return nil }
        return Request(url: url, verifier: verifier, state: state)
    }

    /// Il codice dentro l'indirizzo di ritorno. Un `state` diverso da quello mandato vuol dire che non è la nostra richiesta.
    public func code(fromCallback url: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let failure = value("error") { throw ImportError.oauth(failure == "access_denied" ? "access was not granted" : failure) }
        guard value("state") == expectedState else { throw ImportError.oauth("the answer does not belong to this request") }
        guard let code = value("code"), !code.isEmpty else { throw ImportError.oauth("the answer carries no code") }
        return code
    }

    /// Scambia il codice col permesso.
    public func exchange(code: String, verifier: String, http: any HTTPClient, identity: ClientIdentity, now: Date = Date()) async throws -> SpotifyToken {
        try await token(form: [("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirectURI),
                               ("client_id", clientID), ("code_verifier", verifier)],
                        previousRefresh: nil, http: http, identity: identity, now: now)
    }

    /// Rinnova il permesso scaduto. Se la risposta non porta un nuovo codice di rinnovo, resta buono quello vecchio.
    public func refresh(_ token: SpotifyToken, http: any HTTPClient, identity: ClientIdentity, now: Date = Date()) async throws -> SpotifyToken {
        guard let refreshToken = token.refreshToken else { throw ImportError.unauthorized }
        return try await self.token(form: [("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", clientID)],
                                    previousRefresh: refreshToken, http: http, identity: identity, now: now)
    }

    private func token(form: [(String, String)], previousRefresh: String?, http: any HTTPClient, identity: ClientIdentity, now: Date) async throws -> SpotifyToken {
        guard let url = URL(string: Self.tokenEndpoint) else { throw ImportError.oauth("bad endpoint") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(identity.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(Self.formEncode(form).utf8)

        let (data, response) = try await http.send(request)
        let object = JSON.dict(JSON.parse(data)) ?? [:]
        guard (200..<300).contains(response.statusCode) else {
            let reason = [JSON.text(object["error"]), JSON.text(object["error_description"])].compactMap { $0 }.joined(separator: ": ")
            throw ImportError.oauth(reason.isEmpty ? "HTTP \(response.statusCode)" : reason)
        }
        guard let access = JSON.text(object["access_token"]) else { throw ImportError.oauth("the answer carries no access token") }
        let lifetime = TimeInterval(min(max(JSON.int(object["expires_in"]) ?? 3600, 0), 31_536_000))
        return SpotifyToken(accessToken: access, refreshToken: JSON.text(object["refresh_token"]) ?? previousRefresh,
                            expiresAt: now.addingTimeInterval(lifetime), scope: JSON.text(object["scope"]))
    }

    /// Chiave=valore uniti da «&», con tutto codificato tranne lettere, cifre e «-._~».
    static func formEncode(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        return pairs.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }
}

/// Chi dà il permesso da mandare con le richieste, e lo rinnova quando serve.
public protocol SpotifyTokenSource: Sendable {
    func accessToken(forceRefresh: Bool) async throws -> String
}

/// Un permesso preso da una sessione aperta altrove (la pagina del servizio dentro l'app, con l'accesso fatto lì):
/// chi lo passa sa anche rinnovarlo, quando `forceRefresh` lo chiede dopo un rifiuto.
public struct SessionToken: SpotifyTokenSource {
    private let provide: @Sendable (Bool) async throws -> String
    public init(_ provide: @escaping @Sendable (_ forceRefresh: Bool) async throws -> String) { self.provide = provide }
    public func accessToken(forceRefresh: Bool) async throws -> String { try await provide(forceRefresh) }
}

/// Tiene il permesso, lo rinnova alla scadenza e avvisa quando cambia, così l'app lo può conservare al sicuro.
public actor SpotifySession: SpotifyTokenSource {
    private let auth: SpotifyAuth
    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let onChange: (@Sendable (SpotifyToken) async -> Void)?
    private var refreshing: Task<SpotifyToken, Error>?
    public private(set) var token: SpotifyToken

    public init(auth: SpotifyAuth, token: SpotifyToken, http: any HTTPClient, identity: ClientIdentity,
                onChange: (@Sendable (SpotifyToken) async -> Void)? = nil) {
        self.auth = auth; self.token = token; self.http = http; self.identity = identity; self.onChange = onChange
    }

    public func accessToken(forceRefresh: Bool) async throws -> String {
        guard forceRefresh || token.isExpired() else { return token.accessToken }
        // due richieste che arrivano insieme aspettano lo stesso rinnovo
        if let refreshing { return try await refreshing.value.accessToken }
        let current = token, auth = auth, http = http, identity = identity
        let task = Task { try await auth.refresh(current, http: http, identity: identity) }
        refreshing = task
        defer { refreshing = nil }
        let fresh = try await task.value
        token = fresh
        await onChange?(fresh)
        return fresh.accessToken
    }
}
