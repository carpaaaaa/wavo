import Foundation

// Account: registrazione col codice per email, accesso, sessioni, password dimenticata, eliminazione.

extension APIClient {
    private struct SignupBody: Encodable, Sendable {
        var email: String
        var password: String
        var handle: String
        var display_name: String?
        var language: AccountLanguage?
    }

    private struct VerifyBody: Encodable, Sendable {
        var email: String
        var code: String
        var device: String
    }

    private struct LoginBody: Encodable, Sendable {
        var login: String
        var password: String
        var device: String
    }

    private struct EmailBody: Encodable, Sendable {
        var email: String
    }

    private struct ResetBody: Encodable, Sendable {
        var email: String
        var code: String
        var password: String
    }

    private struct DeleteBody: Encodable, Sendable {
        var password: String?
        var handle: String?
    }

    /// `POST /v1/auth/signup`: crea l'account in attesa e fa partire il codice per email. Non apre una sessione:
    /// quella arriva da `verify`.
    public func signUp(email: String, password: String, handle: String, displayName: String? = nil,
                       language: AccountLanguage? = nil) async throws -> PendingSignup {
        try await json("POST", ["auth", "signup"],
                       body: SignupBody(email: email, password: password, handle: handle, display_name: displayName, language: language),
                       authenticated: false)
    }

    /// `POST /v1/auth/verify`: il codice di 6 cifre conferma l'email e apre la sessione.
    @discardableResult
    public func verify(email: String, code: String) async throws -> PrivateUser {
        let opened: OpenedSession = try await json("POST", ["auth", "verify"],
                                                   body: VerifyBody(email: email, code: code, device: identity.device), authenticated: false)
        try adopt(token: opened.sessionToken, user: opened.user)
        return opened.user
    }

    /// `POST /v1/auth/resend`: un altro codice, al massimo uno al minuto. La risposta è sempre la stessa, che
    /// l'indirizzo abbia un account in attesa o no. Restituisce il codice solo su un server di sviluppo.
    @discardableResult
    public func resendCode(email: String) async throws -> String? {
        try await json("POST", ["auth", "resend"], body: EmailBody(email: email), authenticated: false, as: DevCode.self).devCode
    }

    /// `POST /v1/auth/login`: con l'email o con l'handle. Lancia `.emailNotVerified(email:)` se l'indirizzo non è
    /// mai stato confermato (un codice nuovo è già partito), `.invalidCredentials` se qualcosa non torna.
    @discardableResult
    public func login(_ login: String, password: String) async throws -> PrivateUser {
        let opened: OpenedSession = try await json("POST", ["auth", "login"],
                                                   body: LoginBody(login: login, password: password, device: identity.device), authenticated: false)
        try adopt(token: opened.sessionToken, user: opened.user)
        return opened.user
    }

    /// `POST /v1/auth/logout`: chiude questa sessione. Qui si esce comunque, anche se il server non risponde
    /// (in quel caso la sessione sul server scade da sola).
    public func logout() async {
        if sessionToken() != nil {
            // Se il server dice che il token non vale già più, resta un'uscita voluta e non una sessione scaduta.
            _ = try? await perform("POST", ["auth", "logout"], expiresSession: false)
        }
        dropSession(.signedOut)
    }

    /// `POST /v1/auth/password/forgot`: un codice per scegliere una password nuova. La risposta è sempre la
    /// stessa. Restituisce il codice solo su un server di sviluppo.
    @discardableResult
    public func forgotPassword(email: String) async throws -> String? {
        try await json("POST", ["auth", "password", "forgot"], body: EmailBody(email: email), authenticated: false, as: DevCode.self).devCode
    }

    /// `POST /v1/auth/password/reset`: password nuova col codice. Il server chiude tutte le sessioni: se qui ce
    /// n'era una, si esce. Si rientra con `login`.
    public func resetPassword(email: String, code: String, newPassword: String) async throws {
        try await send("POST", ["auth", "password", "reset"], body: ResetBody(email: email, code: code, password: newPassword), authenticated: false)
        dropSession(.signedOut)
    }

    /// `GET /v1/auth/sessions`: i dispositivi entrati.
    public func sessions() async throws -> [DeviceSession] {
        try await json("GET", ["auth", "sessions"], as: DeviceSessionList.self).sessions
    }

    /// `DELETE /v1/auth/sessions/:id`: chiude un'altra sessione (o questa: allora la prossima richiesta la trova scaduta).
    public func revokeSession(id: String) async throws {
        try await send("DELETE", ["auth", "sessions", id])
    }

    /// `DELETE /v1/me`: elimina l'account e tutti i suoi dati. Serve la password.
    public func deleteAccount(password: String) async throws {
        try await send("DELETE", ["me"], body: DeleteBody(password: password, handle: nil))
        dropSession(.signedOut)
    }

    /// `DELETE /v1/me` per un account senza password (nato da Discord): si conferma scrivendo il proprio handle.
    public func deleteAccount(confirmingHandle handle: String) async throws {
        try await send("DELETE", ["me"], body: DeleteBody(password: nil, handle: handle))
        dropSession(.signedOut)
    }

    /// All'avvio: se nel deposito c'è un token, chiede il profilo e riapre la sessione. Restituisce nullo se non
    /// c'era niente o se il token non vale più; lancia se la rete non c'è (il token resta dov'è).
    @discardableResult
    public func restoreSession() async throws -> PrivateUser? {
        guard sessionToken() != nil else { return nil }
        do {
            let me: Me = try await json("GET", ["me"])
            remember(me.user)
            emit(.signedIn(me.user))
            return me.user
        } catch APIError.unauthorized {
            return nil
        }
    }
}

extension APIClient {
    /// `GET /v1/handles/check`: se un handle è libero, e se no perché. Non serve una sessione.
    public func checkHandle(_ handle: String) async throws -> HandleAvailability {
        try await json("GET", ["handles", "check"], query: [URLQueryItem(name: "handle", value: handle)], authenticated: false)
    }
}
