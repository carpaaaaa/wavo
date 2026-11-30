import Foundation

// «Year in music» condiviso sul profilo (docs/API.md, «Year in music, shared»).

extension APIClient {
    private struct RecapEnvelope: Decodable, Sendable { var recap: Recap? }

    private struct ShareBody: Encodable, Sendable {
        var recap: Recap
        var visibility: RecapVisibility
        var tellFriends: Bool

        enum CodingKeys: String, CodingKey {
            case recap, visibility
            case tellFriends = "tell_friends"
        }
    }

    /// `GET /v1/me/recap`: la mia scheda condivisa, o nil.
    public func myRecap() async throws -> Recap? {
        try await json("GET", ["me", "recap"], as: RecapEnvelope.self).recap
    }

    /// `PUT /v1/me/recap`: condivide la scheda (o la sostituisce: Update). Mandare solo le parti accese nel foglio.
    /// `tellFriends`: avvisa gli amici, al massimo una volta ogni 7 giorni (lo dice `toldFriends`).
    public func shareRecap(_ recap: Recap, visibility: RecapVisibility, tellFriends: Bool) async throws -> SharedRecap {
        try await json("PUT", ["me", "recap"], body: ShareBody(recap: recap, visibility: visibility, tellFriends: tellFriends))
    }

    /// `DELETE /v1/me/recap`: toglie la scheda, l'immagine dell'anteprima e gli avvisi mandati.
    public func removeRecap() async throws {
        try await send("DELETE", ["me", "recap"])
    }

    /// `PUT /v1/me/recap/image`: la scheda come immagine (PNG), per l'anteprima del link. Solo con `everyone`.
    @discardableResult
    public func uploadRecapImage(png data: Data) async throws -> MediaImage {
        let (body, response) = try await perform("PUT", ["me", "recap", "image"], body: .raw(data, contentType: "image/png"))
        struct Envelope: Decodable, Sendable { var image: MediaImage }
        return try Self.decode(Envelope.self, from: body, status: response.statusCode).image
    }

    /// `GET /v1/users/:handle/recap`: la scheda di qualcuno, se la posso vedere; nil se non c'è o non è per me.
    public func recap(of handle: String) async throws -> Recap? {
        try await json("GET", ["users", HandleRules.normalize(handle), "recap"], as: RecapEnvelope.self).recap
    }
}
