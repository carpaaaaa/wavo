import Foundation

/// L'id di un badge. Il server conosce solo gli id: nomi e descrizioni li mette il client. Un id che non si
/// conosce ancora resta com'è.
public struct BadgeID: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let founder = BadgeID(rawValue: "founder")
    public static let founderFriend = BadgeID(rawValue: "founder_friend")
    public static let contributor = BadgeID(rawValue: "contributor")
    public static let member = BadgeID(rawValue: "member")
    public static let supporter = BadgeID(rawValue: "supporter")
    public static let earlySupporter = BadgeID(rawValue: "early_supporter")
    public static let seasonChampion = BadgeID(rawValue: "season_champion")
    public static let seasonPodium = BadgeID(rawValue: "season_podium")
    public static let seasonTop10 = BadgeID(rawValue: "season_top10")
    public static let minutes100k = BadgeID(rawValue: "minutes_100k")
    public static let minutes10k = BadgeID(rawValue: "minutes_10k")
    public static let minutes1k = BadgeID(rawValue: "minutes_1k")
    public static let streak100 = BadgeID(rawValue: "streak_100")
    public static let streak30 = BadgeID(rawValue: "streak_30")
    public static let streak7 = BadgeID(rawValue: "streak_7")
    public static let curator = BadgeID(rawValue: "curator")
    public static let curator100 = BadgeID(rawValue: "curator_100")
    public static let curator1k = BadgeID(rawValue: "curator_1k")
    public static let host = BadgeID(rawValue: "host")
    public static let mover = BadgeID(rawValue: "mover")

    /// Il catalogo nell'ordine del server, dal più raro: è l'ordine in cui i profili li elencano.
    public static let catalogue: [BadgeID] = [
        .founder, .founderFriend, .contributor, .member, .supporter, .earlySupporter, .seasonChampion, .seasonPodium,
        .seasonTop10, .minutes100k, .minutes10k, .minutes1k, .streak100, .streak30, .streak7, .curator1k, .curator100, .curator, .host, .mover,
    ]

    /// Falso per un id arrivato da un server più nuovo di questo client.
    public var isKnown: Bool { Self.catalogue.contains(self) }

    /// I badge di stagione: portano la stagione e la posizione, e si possono avere più volte.
    public var isSeasonal: Bool { self == .seasonChampion || self == .seasonPodium || self == .seasonTop10 }
}

/// Un badge di un profilo. Quelli di stagione hanno `season` e `rank`; `member` ha `tier`.
public struct Badge: Codable, Hashable, Sendable {
    public var id: BadgeID
    public var awardedAt: ServerTime
    public var season: String?
    public var rank: Int?
    public var tier: Int?

    public init(id: BadgeID, awardedAt: ServerTime, season: String? = nil, rank: Int? = nil, tier: Int? = nil) {
        self.id = id; self.awardedAt = awardedAt; self.season = season; self.rank = rank; self.tier = tier
    }

    enum CodingKeys: String, CodingKey {
        case id, season, rank, tier
        case awardedAt = "awarded_at"
    }

    /// Lo stesso badge può tornare una volta per stagione: questa è la chiave che li distingue.
    public var featured: FeaturedBadge { FeaturedBadge(id: id, season: season) }
}

/// Un badge messo in evidenza sul profilo: l'id e, per quelli di stagione, la stagione.
public struct FeaturedBadge: Codable, Hashable, Sendable {
    public var id: BadgeID
    public var season: String?

    public init(id: BadgeID, season: String? = nil) {
        self.id = id; self.season = season
    }
}

struct BadgeList: Decodable, Sendable {
    var badges: [Badge]
}
