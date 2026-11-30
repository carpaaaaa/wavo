import Foundation

// «Year in music» condiviso: la scheda che una persona mette sul profilo. Si calcola sul Mac; al server va solo quello
// che sta sulla scheda, e solo le parti lasciate accese (una parte spenta semplicemente non c'è). Contratto in
// docs/API.md, «Year in music, shared».

/// Il periodo della scheda.
public enum RecapPeriod: String, Codable, Hashable, Sendable {
    case year
    case last30Days = "last_30_days"
    case allTime = "all_time"
}

/// Chi vede la scheda: solo gli amici, o tutti (anche una pagina pubblica con un indirizzo).
public enum RecapVisibility: String, Codable, Hashable, Sendable {
    case friends
    case everyone
}

/// Una canzone della scheda: titolo e artista, niente di più.
public struct RecapSong: Codable, Hashable, Sendable {
    public var title: String
    public var artist: String

    public init(title: String, artist: String) {
        self.title = title; self.artist = artist
    }
}

/// La scheda come si manda e come torna. Tutto facoltativo tranne il periodo.
public struct Recap: Codable, Hashable, Sendable {
    public var period: RecapPeriod
    /// L'anno, per il periodo `year`.
    public var year: Int?
    /// `YYYY-MM-DD`: da dove comincia la storia, quando comincia dopo il periodo.
    public var since: String?
    public var totalSeconds: Int?
    /// Il tipo di ascoltatore, un identificativo (`night-owl`, `explorer`, ...): mai una frase.
    public var listener: String?
    public var topArtists: [String]?
    public var topSongs: [RecapSong]?
    public var topGenres: [String]?
    public var longestStreak: Int?
    /// `YYYY-MM-DD`.
    public var busiestDay: String?

    // Solo in risposta.
    public var visibility: RecapVisibility?
    public var updatedAt: ServerTime?
    /// Solo per chi l'ha condivisa, e solo con `everyone`.
    public var publicURL: String?
    /// L'immagine dell'anteprima del link, solo per chi l'ha condivisa.
    public var image: MediaImage?

    public init(period: RecapPeriod, year: Int? = nil, since: String? = nil, totalSeconds: Int? = nil, listener: String? = nil,
                topArtists: [String]? = nil, topSongs: [RecapSong]? = nil, topGenres: [String]? = nil, longestStreak: Int? = nil,
                busiestDay: String? = nil) {
        self.period = period; self.year = year; self.since = since; self.totalSeconds = totalSeconds; self.listener = listener
        self.topArtists = topArtists; self.topSongs = topSongs; self.topGenres = topGenres; self.longestStreak = longestStreak
        self.busiestDay = busiestDay
    }

    enum CodingKeys: String, CodingKey {
        case period, year, since, listener, visibility, image
        case totalSeconds = "total_seconds"
        case topArtists = "top_artists"
        case topSongs = "top_songs"
        case topGenres = "top_genres"
        case longestStreak = "longest_streak"
        case busiestDay = "busiest_day"
        case updatedAt = "updated_at"
        case publicURL = "public_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // un periodo che questo client non conosce vale «sempre»: la scheda si mostra lo stesso
        period = (try? c.decode(RecapPeriod.self, forKey: .period)) ?? .allTime
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        since = try c.decodeIfPresent(String.self, forKey: .since)
        totalSeconds = try c.decodeIfPresent(Int.self, forKey: .totalSeconds)
        listener = try c.decodeIfPresent(String.self, forKey: .listener)
        topArtists = try c.decodeIfPresent([String].self, forKey: .topArtists)
        topSongs = try c.decodeIfPresent([RecapSong].self, forKey: .topSongs)
        topGenres = try c.decodeIfPresent([String].self, forKey: .topGenres)
        longestStreak = try c.decodeIfPresent(Int.self, forKey: .longestStreak)
        busiestDay = try c.decodeIfPresent(String.self, forKey: .busiestDay)
        visibility = try? c.decodeIfPresent(RecapVisibility.self, forKey: .visibility)
        updatedAt = try c.decodeIfPresent(ServerTime.self, forKey: .updatedAt)
        publicURL = try c.decodeIfPresent(String.self, forKey: .publicURL)
        image = try c.decodeIfPresent(MediaImage.self, forKey: .image)
    }

    /// Si mandano solo i campi della scheda; quelli che arrivano solo in risposta restano fuori.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(period, forKey: .period)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(since, forKey: .since)
        try c.encodeIfPresent(totalSeconds, forKey: .totalSeconds)
        try c.encodeIfPresent(listener, forKey: .listener)
        try c.encodeIfPresent(topArtists, forKey: .topArtists)
        try c.encodeIfPresent(topSongs, forKey: .topSongs)
        try c.encodeIfPresent(topGenres, forKey: .topGenres)
        try c.encodeIfPresent(longestStreak, forKey: .longestStreak)
        try c.encodeIfPresent(busiestDay, forKey: .busiestDay)
    }
}

/// La risposta di `PUT /v1/me/recap`.
public struct SharedRecap: Decodable, Hashable, Sendable {
    public var recap: Recap
    /// Vero se questa volta gli amici sono stati avvisati (al massimo una volta ogni 7 giorni).
    public var toldFriends: Bool

    enum CodingKeys: String, CodingKey {
        case recap
        case toldFriends = "told_friends"
    }

    public init(recap: Recap, toldFriends: Bool) {
        self.recap = recap; self.toldFriends = toldFriends
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recap = try c.decode(Recap.self, forKey: .recap)
        toldFriends = try c.decodeIfPresent(Bool.self, forKey: .toldFriends) ?? false
    }
}

extension NotificationKind {
    /// Un amico ha condiviso il suo Year in music (`data` vuoto, `from` è chi l'ha condiviso).
    public static let recapShared = NotificationKind(rawValue: "recap_shared")
}
