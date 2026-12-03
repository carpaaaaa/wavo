import Foundation
import PlayerModels

/// Cosa possono fare gli ospiti di una stanza. Chi la ospita può sempre tutto.
public struct JamSettings: Codable, Hashable, Sendable {
    /// Gli ospiti possono proporre brani (di base sì).
    public var guestsCanAdd: Bool
    /// Gli ospiti possono comandare la riproduzione (di base no).
    public var guestsCanControl: Bool
    /// Con `guestsCanAdd`, aggiungono solo gli amici di chi ospita; gli altri entrano e ascoltano (di base no; manca
    /// da un server di prima: no).
    public var onlyFriendsAdd: Bool

    public init(guestsCanAdd: Bool = true, guestsCanControl: Bool = false, onlyFriendsAdd: Bool = false) {
        self.guestsCanAdd = guestsCanAdd; self.guestsCanControl = guestsCanControl; self.onlyFriendsAdd = onlyFriendsAdd
    }

    enum CodingKeys: String, CodingKey {
        case guestsCanAdd = "guests_can_add"
        case guestsCanControl = "guests_can_control"
        case onlyFriendsAdd = "only_friends_add"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guestsCanAdd = try c.decodeIfPresent(Bool.self, forKey: .guestsCanAdd) ?? true
        guestsCanControl = try c.decodeIfPresent(Bool.self, forKey: .guestsCanControl) ?? false
        onlyFriendsAdd = try c.decodeIfPresent(Bool.self, forKey: .onlyFriendsAdd) ?? false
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

    /// La musica della stanza, in breve: gli artisti del brano in corso e dei successivi (12 brani in tutto), contati, e
    /// gli album da cui vengono. Il server li conta e basta: il confronto coi gusti lo fa il client.
    public struct Music: Codable, Hashable, Sendable {
        public struct Artist: Codable, Hashable, Sendable {
            public var name: String
            /// Quanti di quei brani sono suoi (il primo artista del brano).
            public var tracks: Int

            public init(name: String, tracks: Int) { self.name = name; self.tracks = tracks }

            enum CodingKeys: String, CodingKey { case name, tracks }

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
                tracks = try c.decodeIfPresent(Int.self, forKey: .tracks) ?? 1
            }
        }

        /// Il più presente prima, al massimo 10.
        public var artists: [Artist]
        /// Gli `album.id` delle istantanee, al massimo 6: per cercare i generi nel catalogo (le istantanee non li hanno).
        public var albumIDs: [String]

        public init(artists: [Artist] = [], albumIDs: [String] = []) { self.artists = artists; self.albumIDs = albumIDs }

        public var isEmpty: Bool { artists.isEmpty && albumIDs.isEmpty }

        enum CodingKeys: String, CodingKey {
            case artists
            case albumIDs = "album_ids"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            artists = (try c.decodeIfPresent([Artist].self, forKey: .artists) ?? []).filter { !$0.name.isEmpty }
            albumIDs = try c.decodeIfPresent([String].self, forKey: .albumIDs) ?? []
        }
    }

    public var code: String
    public var title: String
    public var description: String
    public var host: CompactUser
    public var listeners: Int
    public var nowPlaying: NowPlaying?
    /// Vuota da un server di prima del 30 novembre 2026 (allora c'era solo `now_playing`).
    public var music: Music
    public var createdAt: ServerTime

    public var id: String { code }

    public init(code: String, title: String, description: String = "", host: CompactUser, listeners: Int, nowPlaying: NowPlaying? = nil,
                music: Music = Music(), createdAt: ServerTime) {
        self.code = code; self.title = title; self.description = description; self.host = host
        self.listeners = listeners; self.nowPlaying = nowPlaying; self.music = music; self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case code, title, description, host, listeners, music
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
        music = try c.decodeIfPresent(Music.self, forKey: .music) ?? Music()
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
    /// L'anello della foto com'è sul profilo, già con le regole del server: la decorazione solo se i badge la aprono, uno
    /// stile dei membri solo a chi ha i bonus. Letto quando la persona è entrata; nullo senza anello o da un server di prima.
    public var avatarRing: AvatarRing?
    public var joinedAt: ServerTime

    public var id: String { userID }

    public init(userID: String, handle: String, displayName: String, avatar: MediaImage? = nil, accent: String? = nil,
                avatarRing: AvatarRing? = nil, joinedAt: ServerTime) {
        self.userID = userID; self.handle = handle; self.displayName = displayName; self.avatar = avatar; self.accent = accent
        self.avatarRing = avatarRing; self.joinedAt = joinedAt
    }

    enum CodingKeys: String, CodingKey {
        case handle, avatar, accent
        case userID = "user_id"
        case displayName = "display_name"
        case avatarRing = "avatar_ring"
        case joinedAt = "joined_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = try c.decode(String.self, forKey: .userID)
        handle = try c.decode(String.self, forKey: .handle)
        displayName = try c.decode(String.self, forKey: .displayName)
        avatar = try c.decodeIfPresent(MediaImage.self, forKey: .avatar)
        accent = try c.decodeIfPresent(String.self, forKey: .accent)
        // un anello che questo client non sa leggere vale come nessun anello: la persona entra lo stesso
        avatarRing = try? c.decodeIfPresent(AvatarRing.self, forKey: .avatarRing)
        joinedAt = try c.decode(ServerTime.self, forKey: .joinedAt)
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

    /// Vero se questa persona può aggiungere brani. `friendOfHost`: se è amica di chi ospita (conta solo con
    /// `onlyFriendsAdd`; chi non lo sa passa falso e sbaglia per difetto, mai lasciando provare chi verrebbe rifiutato).
    public func canAdd(_ userID: String, friendOfHost: Bool = false) -> Bool {
        isHost(userID) || (settings.guestsCanAdd && (!settings.onlyFriendsAdd || friendOfHost))
    }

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
