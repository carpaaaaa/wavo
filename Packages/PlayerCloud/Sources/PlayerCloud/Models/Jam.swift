import Foundation
import PlayerModels

/// Cosa possono fare gli ospiti di una stanza. Chi la ospita può sempre tutto.
public struct JamSettings: Codable, Hashable, Sendable {
    /// Gli ospiti possono proporre brani (di base sì).
    public var guestsCanAdd: Bool
    /// Gli ospiti possono comandare la riproduzione (di base no).
    public var guestsCanControl: Bool

    public init(guestsCanAdd: Bool = true, guestsCanControl: Bool = false) {
        self.guestsCanAdd = guestsCanAdd; self.guestsCanControl = guestsCanControl
    }

    enum CodingKeys: String, CodingKey {
        case guestsCanAdd = "guests_can_add"
        case guestsCanControl = "guests_can_control"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guestsCanAdd = try c.decodeIfPresent(Bool.self, forKey: .guestsCanAdd) ?? true
        guestsCanControl = try c.decodeIfPresent(Bool.self, forKey: .guestsCanControl) ?? false
    }
}

/// Il titolo, la riga e se una stanza sta fra le pubbliche («Rooms for you»). Sceglierli è dei membri; toglierli si
/// può sempre. Una stanza pubblica ha sempre un titolo.
public struct JamListing: Codable, Hashable, Sendable {
    public static let maxTitle = 40
    public static let maxDescription = 80

    /// Da 1 a 40 caratteri; nullo se la stanza non ha titolo.
    public var title: String?
    /// Da 0 a 80 caratteri; vuota se non c'è.
    public var description: String
    public var isPublic: Bool

    public init(title: String? = nil, description: String = "", isPublic: Bool = false) {
        self.title = title; self.description = description; self.isPublic = isPublic
    }

    enum CodingKeys: String, CodingKey {
        case title, description
        case isPublic = "public"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title).flatMap { $0.isEmpty ? nil : $0 }
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        isPublic = try c.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
    }

    /// Vero se non c'è niente da dire: niente titolo, niente riga, non pubblica.
    public var isEmpty: Bool { title == nil && description.isEmpty && !isPublic }

    /// `text` tagliato perché il server lo accetti: `charLength` del server (src/http.js) conta i code point, cioè gli
    /// scalari Unicode, non i caratteri che si vedono (un'emoji con la pelle o una bandiera ne valgono più di uno).
    /// Il taglio cade fra un carattere e l'altro, così niente resta a metà: al massimo `max` scalari, anche meno.
    /// Il server conta dopo aver tolto gli spazi ai bordi: chi chiama li toglie prima.
    public static func clipped(_ text: String, to max: Int) -> String {
        var scalari = 0
        var fine = text.startIndex
        while fine < text.endIndex {
            let dopo = text.index(after: fine)
            let quanti = text[fine..<dopo].unicodeScalars.count
            if scalari + quanti > max { break }
            scalari += quanti
            fine = dopo
        }
        return String(text[..<fine])
    }
}

/// `POST /v1/jams`: la stanza appena aperta.
public struct JamCreated: Codable, Hashable, Sendable {
    /// 6 caratteri senza quelli che si confondono; si accetta anche in minuscolo.
    public var code: String
    public var host: CompactUser
    public var settings: JamSettings
    /// Titolo, riga e pubblica (un server di prima non li manda: stanza senza titolo).
    public var listing: JamListing

    enum CodingKeys: String, CodingKey { case code, host, settings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        host = try c.decode(CompactUser.self, forKey: .host)
        settings = try c.decodeIfPresent(JamSettings.self, forKey: .settings) ?? JamSettings()
        listing = try JamListing(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        try c.encode(host, forKey: .host)
        try c.encode(settings, forKey: .settings)
        try listing.encode(to: encoder)
    }
}

/// Una stanza pubblica nei consigliati (`GET /v1/jams`): chi la ospita, quante persone ci sono e cosa suona.
public struct PublicRoom: Codable, Hashable, Sendable, Identifiable {
    /// Cosa suona: titolo, primo artista e copertina se c'è.
    public struct NowPlaying: Codable, Hashable, Sendable {
        public var title: String
        public var artist: String
        public var artwork: String?

        public init(title: String, artist: String, artwork: String? = nil) {
            self.title = title; self.artist = artist; self.artwork = artwork
        }

        enum CodingKeys: String, CodingKey { case title, artist, artwork }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
            artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
            artwork = try c.decodeIfPresent(String.self, forKey: .artwork)
        }
    }

    public var code: String
    public var title: String
    public var description: String
    public var host: CompactUser
    public var listeners: Int
    public var nowPlaying: NowPlaying?
    public var createdAt: ServerTime

    public var id: String { code }

    public init(code: String, title: String, description: String = "", host: CompactUser, listeners: Int, nowPlaying: NowPlaying? = nil,
                createdAt: ServerTime) {
        self.code = code; self.title = title; self.description = description; self.host = host
        self.listeners = listeners; self.nowPlaying = nowPlaying; self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case code, title, description, host, listeners
        case nowPlaying = "now_playing"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        host = try c.decode(CompactUser.self, forKey: .host)
        listeners = try c.decodeIfPresent(Int.self, forKey: .listeners) ?? 0
        nowPlaying = try c.decodeIfPresent(NowPlaying.self, forKey: .nowPlaying)
        createdAt = try c.decode(ServerTime.self, forKey: .createdAt)
    }
}

struct PublicRoomList: Decodable, Sendable {
    var rooms: [PublicRoom]

    enum CodingKeys: String, CodingKey { case rooms }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rooms = try c.decodeIfPresent([PublicRoom].self, forKey: .rooms) ?? []
    }
}

/// Una persona presente in una stanza.
public struct JamPerson: Codable, Hashable, Sendable, Identifiable {
    public var userID: String
    public var handle: String
    public var displayName: String
    public var avatar: MediaImage?
    public var accent: String?
    public var joinedAt: ServerTime

    public var id: String { userID }

    enum CodingKeys: String, CodingKey {
        case handle, avatar, accent
        case userID = "user_id"
        case displayName = "display_name"
        case joinedAt = "joined_at"
    }

    public var compact: CompactUser {
        CompactUser(id: userID, handle: handle, displayName: displayName, avatar: avatar, accent: accent)
    }
}

/// `GET /v1/jams/:code`: chi ospita, chi c'è e cosa suona. Basta avere il codice.
public struct JamInfo: Codable, Hashable, Sendable {
    public var code: String
    public var host: CompactUser?
    public var settings: JamSettings
    public var people: [JamPerson]
    public var track: Track?
    public var playing: Bool
    /// Titolo, riga e pubblica: il WebSocket non li porta, si leggono da qui (e da `PATCH`).
    public var listing: JamListing

    enum CodingKeys: String, CodingKey { case code, host, settings, people, track, playing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        host = try c.decodeIfPresent(CompactUser.self, forKey: .host)
        settings = try c.decodeIfPresent(JamSettings.self, forKey: .settings) ?? JamSettings()
        people = try c.decodeIfPresent([JamPerson].self, forKey: .people) ?? []
        track = try c.trackIfPresent(forKey: .track)
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
        listing = try JamListing(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code, forKey: .code)
        try c.encodeIfPresent(host, forKey: .host)
        try c.encode(settings, forKey: .settings)
        try c.encode(people, forKey: .people)
        try c.encodeIfPresent(track, forKey: .track)
        try c.encode(playing, forKey: .playing)
        try listing.encode(to: encoder)
    }
}

/// Il biglietto monouso che apre il WebSocket di una stanza: vale 30 secondi.
public struct JamTicket: Codable, Hashable, Sendable {
    public var ticket: String
    public var expiresAt: ServerTime

    enum CodingKeys: String, CodingKey {
        case ticket
        case expiresAt = "expires_at"
    }
}

struct JamInvited: Decodable, Sendable {
    var invited: [String]
}

/// Il tempo di una stanza: la posizione era `positionMs` all'istante `at` del server.
public struct JamCurrent: Codable, Hashable, Sendable {
    public var itemID: String
    public var positionMs: Int
    public var at: ServerTime
    public var playing: Bool

    public init(itemID: String, positionMs: Int, at: ServerTime, playing: Bool) {
        self.itemID = itemID; self.positionMs = positionMs; self.at = at; self.playing = playing
    }

    enum CodingKeys: String, CodingKey {
        case at, playing
        case itemID = "item_id"
        case positionMs = "position_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(String.self, forKey: .itemID)
        // La posizione può arrivare con la virgola (la fine esatta di un brano): qui vale al millisecondo.
        positionMs = Int(try c.decode(Double.self, forKey: .positionMs).rounded())
        at = try c.decode(ServerTime.self, forKey: .at)
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
    }
}

/// Lo stato intero di una stanza: il server lo manda a tutti a ogni cambiamento, con una revisione più alta.
public struct JamState: Codable, Hashable, Sendable {
    public var rev: Int
    public var serverTime: ServerTime
    public var hostID: String
    public var settings: JamSettings
    /// Da chi è nella stanza da più tempo.
    public var people: [JamPerson]
    public var queue: [PlaylistItem]
    /// Nullo finché non è partito niente.
    public var current: JamCurrent?

    public init(rev: Int, serverTime: ServerTime, hostID: String, settings: JamSettings, people: [JamPerson], queue: [PlaylistItem], current: JamCurrent?) {
        self.rev = rev; self.serverTime = serverTime; self.hostID = hostID; self.settings = settings
        self.people = people; self.queue = queue; self.current = current
    }

    enum CodingKeys: String, CodingKey {
        case rev, settings, people, queue, current
        case serverTime = "server_time"
        case hostID = "host_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rev = try c.decode(Int.self, forKey: .rev)
        serverTime = try c.decode(ServerTime.self, forKey: .serverTime)
        hostID = try c.decode(String.self, forKey: .hostID)
        settings = try c.decodeIfPresent(JamSettings.self, forKey: .settings) ?? JamSettings()
        people = try c.decodeIfPresent([JamPerson].self, forKey: .people) ?? []
        queue = try c.decodeIfPresent([PlaylistItem].self, forKey: .queue) ?? []
        current = try c.decodeIfPresent(JamCurrent.self, forKey: .current)
    }

    /// L'elemento della coda che sta suonando (o è fermo), se c'è.
    public var currentItem: PlaylistItem? {
        guard let current else { return nil }
        return queue.first { $0.id == current.itemID }
    }

    public func isHost(_ userID: String) -> Bool { hostID == userID }

    /// Vero se questa persona può comandare la riproduzione.
    public func canControl(_ userID: String) -> Bool { isHost(userID) || settings.guestsCanControl }

    /// Vero se questa persona può aggiungere brani.
    public func canAdd(_ userID: String) -> Bool { isHost(userID) || settings.guestsCanAdd }

    /// Quanti elementi vengono dopo quello in corso; nullo se non c'è niente in corso.
    public var upcomingCount: Int? {
        guard let current, let index = queue.firstIndex(where: { $0.id == current.itemID }) else { return nil }
        return queue.count - index - 1
    }

    /// Da dove continua la riproduzione automatica, se tocca a `userID`: l'ultimo elemento della coda, quando questa
    /// persona ospita la stanza, c'è un brano in corso e davanti ne restano meno di `JamCommand.autoplayLowWater`.
    /// È anche l'`after` da mandare con `queue.autoplay`. Nullo se non serve, o se non tocca a lei.
    public func autoplayAnchor(for userID: String) -> PlaylistItem? {
        guard isHost(userID), let upcomingCount, upcomingCount < JamCommand.autoplayLowWater else { return nil }
        return queue.last
    }
}
