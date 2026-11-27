import Foundation
import PlayerModels

// Amicizie e blocchi; cosa ascoltano gli amici e cosa ascolto io.

extension APIClient {
    private struct HandleBody: Encodable, Sendable {
        var handle: String
    }

    private struct UserIDBody: Encodable, Sendable {
        var user_id: String
    }

    /// `GET /v1/friends`: amici, richieste ricevute, richieste mandate.
    public func friends() async throws -> FriendsOverview {
        try await json("GET", ["friends"])
    }

    /// `POST /v1/friends/requests`: chiede l'amicizia. Se l'altro aveva già chiesto, si diventa amici subito.
    /// `.forbidden` con codice `requests_closed` se quella persona non accetta richieste.
    @discardableResult
    public func requestFriend(handle: String) async throws -> FriendRequestOutcome {
        try await json("POST", ["friends", "requests"], body: HandleBody(handle: handle))
    }

    /// `POST /v1/friends/requests/:id/accept`.
    @discardableResult
    public func acceptFriendRequest(id: String) async throws -> Friend {
        try await json("POST", ["friends", "requests", id, "accept"], as: FriendEnvelope.self).friend
    }

    /// `POST /v1/friends/requests/:id/decline`: la richiesta sparisce, nessuno viene avvisato.
    public func declineFriendRequest(id: String) async throws {
        try await send("POST", ["friends", "requests", id, "decline"])
    }

    /// `DELETE /v1/friends/requests/:id`: ritira una richiesta mandata.
    public func withdrawFriendRequest(id: String) async throws {
        try await send("DELETE", ["friends", "requests", id])
    }

    /// `DELETE /v1/friends/:user_id`: toglie un amico (e le collaborazioni alle playlist fra i due).
    public func removeFriend(userID: String) async throws {
        try await send("DELETE", ["friends", userID])
    }

    /// `GET /v1/blocks`.
    public func blocks() async throws -> [BlockedUser] {
        try await json("GET", ["blocks"], as: ItemList<BlockedUser>.self).items
    }

    /// `POST /v1/blocks`: blocca. Toglie l'amicizia e nasconde tutto nei due versi.
    public func block(userID: String) async throws {
        try await send("POST", ["blocks"], body: UserIDBody(user_id: userID))
    }

    /// `DELETE /v1/blocks/:user_id`: l'amicizia non torna da sola.
    public func unblock(userID: String) async throws {
        try await send("DELETE", ["blocks", userID])
    }
}

extension APIClient {
    private struct PresenceBody: Encodable, Sendable {
        var track: Track
        var position_ms: Int
        var playing: Bool
        var context: PresenceContext?
    }

    /// `PUT /v1/me/presence`: dice cosa sta suonando. Da chiamare ai cambi e ogni 30 secondi circa mentre suona:
    /// da queste chiamate il server conta il tempo di ascolto (lo fa `PresenceReporter`).
    @discardableResult
    public func putPresence(track: Track, positionMs: Int, playing: Bool, context: PresenceContext? = nil) async throws -> PresenceResult {
        try await json("PUT", ["me", "presence"],
                       body: PresenceBody(track: Snapshot.fitting(track), position_ms: max(0, positionMs), playing: playing, context: context))
    }

    /// `DELETE /v1/me/presence`: smette di condividere adesso e ferma l'orologio dell'ascolto.
    public func clearPresence() async throws {
        try await send("DELETE", ["me", "presence"])
    }

    /// `GET /v1/friends/activity`: cosa ascoltano (o hanno ascoltato per ultimo) gli amici che condividono.
    public func friendsActivity() async throws -> [ActivityEntry] {
        try await json("GET", ["friends", "activity"], as: ItemList<ActivityEntry>.self).items
    }
}
