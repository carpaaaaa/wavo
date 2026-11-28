import Foundation

// Seguire senza essere amici, reagire al brano di un amico, il registro di una playlist a più mani.

extension APIClient {
    private struct EmojiBody: Encodable, Sendable {
        var emoji: String
    }

    // MARK: Follower

    /// `PUT /v1/users/:handle/follow`. Già seguita: non succede niente. `.forbidden` con `follows_closed` se non accetta
    /// follower, `.conflict` con `following_full` oltre 1.000 persone seguite.
    public func follow(handle: String) async throws {
        try await send("PUT", ["users", HandleRules.normalize(handle), "follow"])
    }

    /// `DELETE /v1/users/:handle/follow`.
    public func unfollow(handle: String) async throws {
        try await send("DELETE", ["users", HandleRules.normalize(handle), "follow"])
    }

    /// `GET /v1/users/:handle/followers`: chi la segue, dal più recente, a pagine. Con il proprio handle: i propri
    /// follower. Vuoto per chi nasconde i numeri.
    public func followers(handle: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<FollowEntry> {
        try await json("GET", ["users", HandleRules.normalize(handle), "followers"],
                       query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// `GET /v1/users/:handle/following`: chi segue lei.
    public func following(handle: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<FollowEntry> {
        try await json("GET", ["users", HandleRules.normalize(handle), "following"],
                       query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// `DELETE /v1/me/followers/:user_id`: toglie uno dai miei follower, senza avvisarlo.
    public func removeFollower(userID: String) async throws {
        try await send("DELETE", ["me", "followers", userID])
    }

    // MARK: Reazioni

    /// `PUT /v1/users/:handle/reactions/:track_key`: reagisce al brano che la persona ha adesso sulla riga di ascolto.
    /// Una per persona e per brano: un altro segno cambia quella di prima. `.notFound` per ogni caso non permesso
    /// (non è un amico, il brano non è più quello, reazioni spente, niente condivisione): il server non dice quale.
    @discardableResult
    public func react(handle: String, trackKey: String, with reaction: SongReaction) async throws -> SongReaction {
        try await json("PUT", ["users", HandleRules.normalize(handle), "reactions", trackKey],
                       body: EmojiBody(emoji: reaction.rawValue), as: ReactionAnswer.self).emoji
    }

    /// `DELETE /v1/users/:handle/reactions/:track_key`: toglie la mia reazione (se non c'è, non fa niente).
    public func removeReaction(handle: String, trackKey: String) async throws {
        try await send("DELETE", ["users", HandleRules.normalize(handle), "reactions", trackKey])
    }

    // MARK: Registro di una playlist

    /// `GET /v1/playlists/:id/activity`: chi ha aggiunto, tolto o spostato brani e chi è entrato o uscito, dal più
    /// recente, a pagine. Solo per il proprietario e i collaboratori (`.forbidden` per gli altri).
    public func playlistActivity(id: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<PlaylistActivity> {
        try await json("GET", ["playlists", id, "activity"], query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }
}
