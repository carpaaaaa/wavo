import Foundation

// Ascoltare insieme: la parte HTTP. Lo stato vivo passa dal WebSocket (JamClient).

extension APIClient {
    private struct CreateJamBody: Encodable, Sendable {
        var guests_can_add: Bool?
        var guests_can_control: Bool?
    }

    private struct InviteBody: Encodable, Sendable {
        var user_ids: [String]
    }

    /// `POST /v1/jams`: apre una stanza. Se ne ospiti già una il server risponde `already_hosting` col suo codice:
    /// lo si legge con `APIError.hostedJamCode`.
    public func createJam(guestsCanAdd: Bool? = nil, guestsCanControl: Bool? = nil) async throws -> JamCreated {
        try await json("POST", ["jams"], body: CreateJamBody(guests_can_add: guestsCanAdd, guests_can_control: guestsCanControl))
    }

    /// `GET /v1/jams/:code`: chi ospita, chi c'è e cosa suona.
    public func jam(code: String) async throws -> JamInfo {
        try await json("GET", ["jams", Self.jamCode(code)])
    }

    /// `POST /v1/jams/:code/invite`: invita degli amici (chi non è amico si salta in silenzio). Restituisce chi è
    /// stato invitato davvero. `.forbidden` con codice `not_in_room` se chi invita non è nella stanza.
    @discardableResult
    public func inviteToJam(code: String, userIDs: [String]) async throws -> [String] {
        try await json("POST", ["jams", Self.jamCode(code), "invite"], body: InviteBody(user_ids: userIDs), as: JamInvited.self).invited
    }

    /// `POST /v1/jams/:code/ticket`: un biglietto monouso, valido 30 secondi, per aprire il WebSocket.
    public func jamTicket(code: String) async throws -> JamTicket {
        try await json("POST", ["jams", Self.jamCode(code), "ticket"])
    }

    /// L'indirizzo del WebSocket di una stanza (`GET /v1/jams/:code/ws?ticket=`): `ws` o `wss` secondo il server.
    /// Senza token: la credenziale è il biglietto.
    public nonisolated func jamSocketURL(code: String, ticket: String) -> URL {
        let http = Self.url(baseURL: baseURL, segments: ["jams", Self.jamCode(code), "ws"], query: [URLQueryItem(name: "ticket", value: ticket)])
        var components = URLComponents(url: http, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        return components.url ?? http
    }

    /// Il codice come lo vuole il server: maiuscolo, senza spazi.
    nonisolated static func jamCode(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}

extension APIError {
    /// Il codice della stanza che si sta già ospitando, quando `createJam` risponde `already_hosting`.
    public var hostedJamCode: String? {
        guard code == "already_hosting" else { return nil }
        return failure?.details["code"]?.stringValue
    }
}
