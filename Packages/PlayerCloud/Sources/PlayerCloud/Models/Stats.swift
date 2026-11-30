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
    /// Com'è vestito il profilo di questa persona; nullo da un server di prima.
    public var look: LeaderboardLook?

    public var id: String { user.id }
}

/// L'aspetto di chi sta in classifica, come sul suo profilo (`look` di una voce): l'anello con la decorazione, l'effetto
/// e il carattere del nome, le tinte; per chi ha i bonus dei membri anche il bordo della scheda e il banner, che la
/// classifica disegna dietro la sua voce. Il server ha già applicato le regole del profilo sui badge di oggi: quello
/// che arriva si mostra così com'è.
public struct LeaderboardLook: Codable, Hashable, Sendable {
    public var avatarRing: AvatarRing?
    public var nameEffect: NameEffect
    /// Le tinte e il carattere del nome (`theme.font`).
    public var theme: ProfileTheme?
    /// Il bordo della scheda: solo per chi ha i bonus.
    public var plate: ProfilePlate?
    /// Il banner del profilo, anche animato: solo per chi ha i bonus. Negli elenchi se ne mostra un fotogramma fermo.
    public var banner: MediaImage?
    /// Vero se la persona ha i bonus dei membri (member o founder).
    public var member: Bool

    public init(avatarRing: AvatarRing? = nil, nameEffect: NameEffect = .none, theme: ProfileTheme? = nil, plate: ProfilePlate? = nil,
                banner: MediaImage? = nil, member: Bool = false) {
        self.avatarRing = avatarRing; self.nameEffect = nameEffect; self.theme = theme; self.plate = plate
        self.banner = banner; self.member = member
    }

    enum CodingKeys: String, CodingKey {
        case theme, plate, banner, member
        case avatarRing = "avatar_ring"
        case nameEffect = "name_effect"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        avatarRing = try c.decodeIfPresent(AvatarRing.self, forKey: .avatarRing)
        nameEffect = try c.decodeIfPresent(NameEffect.self, forKey: .nameEffect) ?? .none
        theme = try c.decodeIfPresent(ProfileTheme.self, forKey: .theme)
        plate = try c.decodeIfPresent(ProfilePlate.self, forKey: .plate)
        banner = try c.decodeIfPresent(MediaImage.self, forKey: .banner)
        member = try c.decodeIfPresent(Bool.self, forKey: .member) ?? false
    }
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
