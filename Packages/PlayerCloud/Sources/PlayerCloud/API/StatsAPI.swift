import Foundation

// Tempo di ascolto, classifica e stagioni; notifiche; badge dati a mano.

extension APIClient {
    /// `GET /v1/me/stats`: i propri numeri, sempre, anche per chi non sta in classifica.
    public func myStats() async throws -> MyStats {
        try await json("GET", ["me", "stats"])
    }

    /// `GET /v1/users/:handle/stats`: la parte pubblica dei numeri di un altro.
    public func userStats(handle: String) async throws -> UserStats {
        try await json("GET", ["users", HandleRules.normalize(handle), "stats"])
    }

    /// `GET /v1/leaderboard`: la classifica di una stagione. `season` nullo: quella in corso; se no un mese passato
    /// `YYYY-MM`. `limit` da 1 a 100 (di base 50).
    public func leaderboard(season: String? = nil, scope: LeaderboardScope = .global, limit: Int? = nil) async throws -> Leaderboard {
        try await json("GET", ["leaderboard"], query: queryItems([
            "season": season ?? "current", "scope": scope.rawValue, "limit": limit.map(String.init),
        ]))
    }

    /// `GET /v1/seasons`: le stagioni chiuse, dalla più recente, ognuna col campione e i primi dieci. A pagine.
    public func seasons(cursor: String? = nil, limit: Int? = nil) async throws -> Page<ClosedSeason> {
        try await json("GET", ["seasons"], query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }
}

extension APIClient {
    private struct ReadBody: Encodable, Sendable {
        var up_to: ServerTime?
    }

    /// `GET /v1/notifications`: le più recenti per prime. `since`: solo quelle nate dopo quel momento.
    public func notifications(since: ServerTime? = nil, cursor: String? = nil, limit: Int? = nil) async throws -> NotificationsPage {
        try await json("GET", ["notifications"], query: queryItems([
            "since": since.map { String($0.milliseconds) }, "cursor": cursor, "limit": limit.map(String.init),
        ]))
    }

    /// `POST /v1/notifications/read`: segna come lette tutte quelle fino a `upTo` (di base: fino a ora).
    public func markNotificationsRead(upTo: ServerTime? = nil) async throws {
        try await send("POST", ["notifications", "read"], body: ReadBody(up_to: upTo))
    }
}

extension APIClient {
    private struct BadgeBody: Encodable, Sendable {
        var handle: String
        var badge: BadgeID
        var tier: Int?
    }

    /// `POST /v1/admin/badges`: dà un badge a mano. Solo gli amministratori (`.forbidden` per gli altri) e solo
    /// `founder`, `founder_friend`, `contributor`, `supporter` e `member` (che vuole `tier` 1, 2 o 3).
    @discardableResult
    public func grantBadge(handle: String, badge: BadgeID, tier: Int? = nil) async throws -> [Badge] {
        try await json("POST", ["admin", "badges"], body: BadgeBody(handle: handle, badge: badge, tier: tier), as: BadgeList.self).badges
    }

    /// `DELETE /v1/admin/badges`.
    public func revokeBadge(handle: String, badge: BadgeID) async throws {
        try await send("DELETE", ["admin", "badges"], body: BadgeBody(handle: handle, badge: badge, tier: nil))
    }
}
