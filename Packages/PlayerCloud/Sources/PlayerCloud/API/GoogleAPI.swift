import Foundation

extension APIClient {
    /// Comincia l'accesso con Google: l'indirizzo da aprire nel foglio d'accesso del sistema
    /// (`GET /v1/auth/google/start`) e il segreto da tenere. Nessuna richiesta parte da qui.
    ///
    /// Il ritorno è lo stesso dell'accesso con Discord (`<schema>://accesso?ticket=…`): il biglietto si scambia con
    /// `exchangeDiscordTicket`, che chiama `POST /v1/auth/exchange`, comune ai due accessi.
    /// Con `returnPort` il server riporta il browser su `http://127.0.0.1:<porta>/callback` (`LoopbackReceiver`).
    public nonisolated func startGoogleSignIn(pkce: PKCE = PKCE(), returnPort: UInt16? = nil) -> DiscordAttempt {
        let url = Self.url(baseURL: baseURL, segments: ["auth", "google", "start"], query: [
            URLQueryItem(name: "challenge", value: pkce.challenge),
            URLQueryItem(name: "device", value: identity.device),
        ] + (returnPort.map { [URLQueryItem(name: "return_port", value: String($0))] } ?? []))
        return DiscordAttempt(kind: .signIn, url: url, verifier: pkce.verifier)
    }

    private struct GoogleLinkStart: Encodable, Sendable {
        var challenge: String
        var return_port: UInt16?
    }

    private struct GoogleLinkFinish: Encodable, Sendable {
        var ticket: String
        var verifier: String
    }

    private struct GoogleLinkURL: Decodable, Sendable { var url: URL }
    private struct GoogleLinked: Decodable, Sendable { var google: Bool }

    /// Comincia il collegamento di Google all'account già aperto (`POST /v1/me/google/link/start`): l'indirizzo da
    /// aprire nel browser e il segreto da tenere. Con `returnPort` il server riporta il biglietto all'app (`LoopbackReceiver`).
    public func startGoogleLink(pkce: PKCE = PKCE(), returnPort: UInt16? = nil) async throws -> DiscordAttempt {
        let result: GoogleLinkURL = try await json("POST", ["me", "google", "link", "start"],
                                                   body: GoogleLinkStart(challenge: pkce.challenge, return_port: returnPort))
        return DiscordAttempt(kind: .link, url: result.url, verifier: pkce.verifier)
    }

    /// Chiude il collegamento (`POST /v1/me/google/link/finish`). Codice `google_taken` se quel Google è di un altro account.
    public func finishGoogleLink(ticket: String, verifier: String) async throws {
        _ = try await json("POST", ["me", "google", "link", "finish"], body: GoogleLinkFinish(ticket: ticket, verifier: verifier),
                           as: GoogleLinked.self)
        if var user = currentUser {
            user.googleConnected = true
            remember(user)
        }
    }

    /// `DELETE /v1/me/google`: scollega Google. Codice `last_sign_in_method` se è l'unico modo per entrare.
    public func unlinkGoogle() async throws {
        try await send("DELETE", ["me", "google"])
        if var user = currentUser {
            user.googleConnected = false
            remember(user)
        }
    }
}
