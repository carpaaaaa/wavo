import Foundation

/// `GET /v1/me/stats`: il proprio tempo di ascolto. Lo accredita il server, il client non lo dichiara mai.
public struct MyStats: Codable, Hashable, Sendable {
    public struct SeasonStats: Codable, Hashable, Sendable {
        /// La stagione: un mese di calendario in UTC, `YYYY-MM`.
        public var id: String
        /// Il totale vero.
        public var seconds: Int
        /// Quello che conta in classifica: al massimo 12 ore per giorno UTC.
        public var countedSeconds: Int
        /// Nullo per chi è fuori dalla classifica o non ha tempo contato.
        public var rank: Int?

        enum CodingKeys: String, CodingKey {
            case id, seconds, rank
            case countedSeconds = "counted_seconds"
        }
    }

    public struct Day: Codable, Hashable, Sendable, Identifiable {
        /// Il giorno UTC, `YYYY-MM-DD`.
        public var day: String
        public var seconds: Int

        public var id: String { day }
    }

    public var totalSeconds: Int
    public var season: SeasonStats
    /// Giorni UTC di fila con almeno 10 minuti; 0 dopo un giorno intero saltato.
    public var streakDays: Int
    public var bestStreakDays: Int
    /// Gli ultimi 30 giorni UTC, dal più vecchio, zeri compresi.
    public var days: [Day]
    /// Le stanze ospitate in cui sono entrate almeno 3 persone (il badge host). Nullo da un server più vecchio.
    public var roomsHosted: Int?
    /// Le persone che seguono la mia playlist pubblica più seguita (i badge del curatore). Nullo da un server più vecchio.
    public var topPlaylistFollowers: Int?

    enum CodingKeys: String, CodingKey {
        case season, days
        case totalSeconds = "total_seconds"
        case streakDays = "streak_days"
        case bestStreakDays = "best_streak_days"
        case roomsHosted = "rooms_hosted"
        case topPlaylistFollowers = "top_playlist_followers"
    }
}

/// `GET /v1/users/:handle/stats`: i numeri pubblici di un altro. Tutti nulli se ha spento la classifica.
public struct UserStats: Codable, Hashable, Sendable {
    public struct SeasonRank: Codable, Hashable, Sendable {
        public var id: String
        public var rank: Int?
    }

    /// Ore intere ascoltate in tutto.
    public var totalHours: Int?
    public var season: SeasonRank

    enum CodingKeys: String, CodingKey {
        case season
        case totalHours = "total_hours"
    }
}

/// Una stagione: un mese di calendario in UTC.
public struct Season: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var startsAt: ServerTime
    /// La fine, esclusa.
    public var endsAt: ServerTime
    /// Vero per una stagione passata: il risultato è quello fermato alla chiusura.
    public var final: Bool

    enum CodingKeys: String, CodingKey {
        case id, final
        case startsAt = "starts_at"
        case endsAt = "ends_at"
    }
}

public struct LeaderboardEntry: Codable, Hashable, Sendable, Identifiable {
    public var rank: Int
    public var user: CompactUser
    /// I secondi che contano.
    public var seconds: Int

    public var id: String { user.id }
}

/// `GET /v1/leaderboard`.
public struct Leaderboard: Codable, Hashable, Sendable {
    public struct Mine: Codable, Hashable, Sendable {
        public var rank: Int
        public var seconds: Int
    }

    public var season: Season
    public var entries: [LeaderboardEntry]
    /// La propria posizione, anche fuori dai primi; nulla se non si è in classifica.
    public var me: Mine?
}

/// Fra chi si fa la classifica.
public enum LeaderboardScope: String, Sendable, Hashable {
    case global
    /// Chi chiede e i suoi amici, in ordine fra loro.
    case friends
}

/// Una stagione chiusa, col campione e i primi dieci (`GET /v1/seasons`).
public struct ClosedSeason: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var startsAt: ServerTime
    public var endsAt: ServerTime
    public var final: Bool
    public var closedAt: ServerTime
    public var champion: LeaderboardEntry?
    public var top: [LeaderboardEntry]

    enum CodingKeys: String, CodingKey {
        case id, final, champion, top
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case closedAt = "closed_at"
    }
}
