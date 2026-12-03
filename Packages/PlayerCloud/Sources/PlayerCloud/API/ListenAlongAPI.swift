import Foundation

extension APIClient {
    /// `GET /v1/users/:handle/session`: la sessione di chi voglio ascoltare. Ogni chiamata mi tiene fra chi lo ascolta
    /// (va ripetuta ogni 10-15 secondi). `404` se non posso o se non sta ascoltando niente adesso.
    public func listeningSession(handle: String) async throws -> ListeningSession {
        try await json("GET", ["users", HandleRules.normalize(handle), "session"])
    }

    /// `DELETE /v1/users/:handle/session`: smetto di ascoltarlo (se non lo stavo ascoltando, non fa niente).
    public func leaveListeningSession(handle: String) async throws {
        try await send("DELETE", ["users", HandleRules.normalize(handle), "session"])
    }

    /// `GET /v1/me/listeners`: chi sta ascoltando la mia sessione adesso.
    public func myListeners() async throws -> Listeners {
        try await json("GET", ["me", "listeners"])
    }
}
