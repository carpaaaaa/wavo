import Foundation

// Accesso con Discord. Il giro passa dal browser e finisce con un biglietto monouso che vale solo per chi conosce
// il segreto con cui il giro è partito. Qui non si apre nessun browser: il pacchetto dà l'indirizzo da aprire e
// riceve l'indirizzo con cui la pagina di ritorno riapre l'app.

/// Il segreto dell'app e la sua impronta, come in PKCE: al server va solo l'impronta (`challenge`), il segreto
/// (`verifier`) si presenta alla fine insieme al biglietto.
public struct PKCE: Sendable, Hashable {
    /// Da 43 a 128 caratteri fra lettere, cifre e `-._~`.
    public let verifier: String

    /// Un segreto nuovo: 32 byte a caso, 43 caratteri.
    public init() {
        var generator = SystemRandomNumberGenerator()
        self.init(using: &generator)
    }

    public init<G: RandomNumberGenerator>(using generator: inout G) {
        verifier = Base64URL.encode((0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    public init(verifier: String) {
        self.verifier = verifier
    }

    /// Lo SHA-256 del segreto in base64 per indirizzi, senza riempimento: 43 caratteri.
    public var challenge: String { Self.challenge(for: verifier) }

    public static func challenge(for verifier: String) -> String {
        Base64URL.encode(SHA256.digest(Data(verifier.utf8)))
    }
}

/// Un giro cominciato: l'indirizzo da aprire nel browser e il segreto da tenere finché l'app non viene riaperta.
public struct DiscordAttempt: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// Entrare (o creare l'account) con Discord.
        case signIn
        /// Collegare Discord all'account già aperto.
        case link
    }

    public let kind: Kind
    public let url: URL
    public let verifier: String
}

/// L'indirizzo con cui la pagina di ritorno riapre l'app: `<schema>://accesso?ticket=…` dopo un accesso,
/// `<schema>://discord?ticket=…` dopo un collegamento.
public enum DiscordCallback: Sendable, Hashable {
    case signIn(ticket: String)
    case link(ticket: String)

    public enum ParseError: Error, Sendable, Equatable {
        /// Non è un indirizzo di ritorno di questo giro (schema o destinazione diversi).
        case notACallback
        /// Manca il biglietto, o non ha la forma di un biglietto.
        case missingTicket
        /// È il ritorno dell'altro giro: un accesso dove si aspettava un collegamento, o viceversa.
        case unexpectedKind
    }

    /// - Parameter scheme: se dato, l'indirizzo deve avere questo schema (quello dell'app).
    public static func parse(_ url: URL, scheme: String? = nil) throws -> DiscordCallback {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw ParseError.notACallback }
        if let scheme, components.scheme?.lowercased() != scheme.lowercased() { throw ParseError.notACallback }
        // `schema://accesso?…` di norma; qualche sistema consegna `schema:accesso?…` o `schema:///accesso?…`.
        let destination = (components.host?.isEmpty == false ? components.host : nil)
            ?? components.path.split(separator: "/").first.map(String.init) ?? ""
        let make: (String) -> DiscordCallback
        switch destination.lowercased() {
        case "accesso": make = { .signIn(ticket: $0) }
        case "discord": make = { .link(ticket: $0) }
        default: throw ParseError.notACallback
        }
        guard let ticket = components.queryItems?.first(where: { $0.name == "ticket" })?.value, isTicket(ticket) else {
            throw ParseError.missingTicket
        }
        return make(ticket)
    }

    /// `atk_` più 32 caratteri base32, come li fa il server.
    static func isTicket(_ text: String) -> Bool {
        guard text.hasPrefix("atk_") else { return false }
        let body = text.dropFirst(4).unicodeScalars
        return body.count == 32 && body.allSatisfy { ("a"..."z").contains($0) || ("2"..."7").contains($0) }
    }
}

/// Com'è andato l'accesso dal browser.
public struct DiscordSignIn: Sendable, Equatable {
    public var user: PrivateUser
    /// Vero per un account appena nato: l'handle l'ha proposto il server, e la persona lo sceglie (o lo conferma)
    /// con `updateProfile(ProfilePatch(handle:))` senza che conti fra i cambi.
    public var needsHandleReview: Bool
}

extension APIClient {
    private struct ChallengeBody: Encodable, Sendable {
        var challenge: String
        var return_port: UInt16?
    }

    private struct ExchangeBody: Encodable, Sendable {
        var ticket: String
        var verifier: String
        var device: String?
    }

    private struct LinkURL: Decodable, Sendable {
        var url: URL
    }

    private struct ExchangeResult: Decodable, Sendable {
        var sessionToken: String
        var user: PrivateUser
        var needsHandleReview: Bool?

        enum CodingKeys: String, CodingKey {
            case user
            case sessionToken = "session_token"
            case needsHandleReview = "needs_handle_review"
        }
    }

    private struct LinkResult: Decodable, Sendable {
        var discord: DiscordAccount
    }

    /// Comincia l'accesso con Discord: l'indirizzo da aprire nel browser (`GET /v1/auth/discord/start`) e il
    /// segreto da tenere. Nessuna richiesta parte da qui.
    /// Con `returnPort` il server riporta il browser su `http://127.0.0.1:<porta>/callback` (`LoopbackReceiver`).
    public nonisolated func startDiscordSignIn(pkce: PKCE = PKCE(), returnPort: UInt16? = nil) -> DiscordAttempt {
        let url = Self.url(baseURL: baseURL, segments: ["auth", "discord", "start"], query: [
            URLQueryItem(name: "challenge", value: pkce.challenge),
            URLQueryItem(name: "device", value: identity.device),
        ] + (returnPort.map { [URLQueryItem(name: "return_port", value: String($0))] } ?? []))
        return DiscordAttempt(kind: .signIn, url: url, verifier: pkce.verifier)
    }

    /// Finisce l'accesso: dall'indirizzo che ha riaperto l'app prende il biglietto e lo scambia con una sessione
    /// (`POST /v1/auth/exchange`). Il biglietto vale 60 secondi e una volta sola: `.invalidTicket` se non vale più.
    @discardableResult
    public func finishDiscordSignIn(callback: URL, attempt: DiscordAttempt, scheme: String? = nil) async throws -> DiscordSignIn {
        guard attempt.kind == .signIn, case .signIn(let ticket) = try DiscordCallback.parse(callback, scheme: scheme) else {
            throw DiscordCallback.ParseError.unexpectedKind
        }
        return try await exchangeDiscordTicket(ticket, verifier: attempt.verifier)
    }

    /// `POST /v1/auth/exchange`: il biglietto diventa una sessione.
    @discardableResult
    public func exchangeDiscordTicket(_ ticket: String, verifier: String) async throws -> DiscordSignIn {
        let result: ExchangeResult = try await json("POST", ["auth", "exchange"],
                                                    body: ExchangeBody(ticket: ticket, verifier: verifier, device: identity.device),
                                                    authenticated: false)
        try adopt(token: result.sessionToken, user: result.user)
        return DiscordSignIn(user: result.user, needsHandleReview: result.needsHandleReview ?? result.user.needsHandleReview)
    }

    /// Comincia il collegamento di Discord all'account già aperto (`POST /v1/me/discord/link/start`): l'indirizzo
    /// da aprire nel browser e il segreto da tenere. `.notConfigured` se il server non ha Discord.
    public func startDiscordLink(pkce: PKCE = PKCE(), returnPort: UInt16? = nil) async throws -> DiscordAttempt {
        let result: LinkURL = try await json("POST", ["me", "discord", "link", "start"], body: ChallengeBody(challenge: pkce.challenge, return_port: returnPort))
        return DiscordAttempt(kind: .link, url: result.url, verifier: pkce.verifier)
    }

    /// Finisce il collegamento: dall'indirizzo che ha riaperto l'app prende il biglietto e lo presenta con la
    /// sessione e il segreto (`POST /v1/me/discord/link/finish`). Vale solo per l'account che ha cominciato.
    /// `.invalidTicket` se il biglietto non vale più, codice `discord_taken` se quel Discord è di un altro account.
    @discardableResult
    public func finishDiscordLink(callback: URL, attempt: DiscordAttempt, scheme: String? = nil) async throws -> DiscordAccount {
        guard attempt.kind == .link, case .link(let ticket) = try DiscordCallback.parse(callback, scheme: scheme) else {
            throw DiscordCallback.ParseError.unexpectedKind
        }
        return try await finishDiscordLink(ticket: ticket, verifier: attempt.verifier)
    }

    /// `POST /v1/me/discord/link/finish`.
    @discardableResult
    public func finishDiscordLink(ticket: String, verifier: String) async throws -> DiscordAccount {
        let account = try await json("POST", ["me", "discord", "link", "finish"], body: ExchangeBody(ticket: ticket, verifier: verifier, device: nil),
                                     as: LinkResult.self).discord
        if var user = currentUser {
            user.discord = account
            remember(user)
        }
        return account
    }

    /// `DELETE /v1/me/discord`: scollega Discord. Codice `last_sign_in_method` se è l'unico modo per entrare.
    public func unlinkDiscord() async throws {
        try await send("DELETE", ["me", "discord"])
        if var user = currentUser {
            user.discord = nil
            user.privacy.showDiscord = false
            remember(user)
        }
    }
}
