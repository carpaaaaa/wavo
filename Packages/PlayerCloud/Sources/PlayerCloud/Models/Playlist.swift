import Foundation
import PlayerModels

/// Chi può vedere una playlist: solo chi la fa (`private`), chi ha l'id (`link`), tutti dal profilo (`public`).
public struct PlaylistVisibility: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let `private` = PlaylistVisibility(rawValue: "private")
    public static let link = PlaylistVisibility(rawValue: "link")
    public static let `public` = PlaylistVisibility(rawValue: "public")
}

/// Cosa è chi guarda per questa playlist.
public struct PlaylistRole: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let owner = PlaylistRole(rawValue: "owner")
    public static let collaborator = PlaylistRole(rawValue: "collaborator")
    public static let follower = PlaylistRole(rawValue: "follower")
    public static let viewer = PlaylistRole(rawValue: "viewer")
}

public struct Playlist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var description: String
    public var visibility: PlaylistVisibility
    /// A più mani: i collaboratori possono aggiungere, togliere e spostare i brani.
    public var collaborative: Bool
    public var accent: String?
    public var cover: MediaImage?
    public var owner: CompactUser
    public var itemCount: Int
    public var followers: Int
    public var role: PlaylistRole
    /// Vale solo per il proprietario; gli altri vedono sempre falso.
    public var pinned: Bool
    public var createdAt: ServerTime
    public var updatedAt: ServerTime
    /// C'è solo nelle risposte su una playlist sola, non negli elenchi.
    public var collaborators: [CompactUser]?
    /// La figura del primo brano che ne ha una: c'è solo negli elenchi della scoperta (ricerca e più seguite), per le
    /// playlist senza copertina.
    public var artwork: URL?

    enum CodingKeys: String, CodingKey {
        case id, name, description, visibility, collaborative, accent, cover, owner, followers, role, pinned, collaborators, artwork
        case itemCount = "item_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        visibility = try c.decodeIfPresent(PlaylistVisibility.self, forKey: .visibility) ?? .private
        collaborative = try c.decodeIfPresent(Bool.self, forKey: .collaborative) ?? false
        accent = try c.decodeIfPresent(String.self, forKey: .accent)
        cover = try c.decodeIfPresent(MediaImage.self, forKey: .cover)
        owner = try c.decode(CompactUser.self, forKey: .owner)
        itemCount = try c.decodeIfPresent(Int.self, forKey: .itemCount) ?? 0
        followers = try c.decodeIfPresent(Int.self, forKey: .followers) ?? 0
        role = try c.decodeIfPresent(PlaylistRole.self, forKey: .role) ?? .viewer
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        createdAt = try c.decode(ServerTime.self, forKey: .createdAt)
        updatedAt = try c.decode(ServerTime.self, forKey: .updatedAt)
        collaborators = try c.decodeIfPresent([CompactUser].self, forKey: .collaborators)
        // l'indirizzo viene dall'istantanea di un brano: uno scritto male vale nessuna figura, non un errore dell'elenco
        artwork = (try? c.decodeIfPresent(String.self, forKey: .artwork)).flatMap { $0 }.flatMap { URL(string: $0) }
    }

    /// Vero se chi guarda può aggiungere, togliere e spostare i brani.
    public var canEditItems: Bool { role == .owner || (role == .collaborator && collaborative) }
}

/// Un brano in una playlist, con chi l'ha aggiunto e quando. È anche la forma di un elemento della coda di una stanza.
public struct PlaylistItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var track: Track
    /// L'id di chi l'ha aggiunto, o nullo se quell'account non esiste più (o se l'ha messo la riproduzione automatica).
    public var addedBy: String?
    public var addedAt: ServerTime
    /// Solo nelle stanze: l'ha messo la riproduzione automatica, a coda finita (`addedBy` allora è nullo).
    public var autoplay: Bool

    public init(id: String, track: Track, addedBy: String?, addedAt: ServerTime, autoplay: Bool = false) {
        self.id = id; self.track = track; self.addedBy = addedBy; self.addedAt = addedAt; self.autoplay = autoplay
    }

    enum CodingKeys: String, CodingKey {
        case id, track, autoplay
        case addedBy = "added_by"
        case addedAt = "added_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        track = try c.track(forKey: .track)
        addedBy = try c.decodeIfPresent(String.self, forKey: .addedBy)
        addedAt = try c.decode(ServerTime.self, forKey: .addedAt)
        autoplay = (try? c.decodeIfPresent(Bool.self, forKey: .autoplay)) ?? false
    }

    /// Come prima, e `autoplay` solo quando è vero (come lo scrive il server).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(track, forKey: .track)
        try c.encodeIfPresent(addedBy, forKey: .addedBy)
        try c.encode(addedAt, forKey: .addedAt)
        if autoplay { try c.encode(true, forKey: .autoplay) }
    }
}

/// `GET /v1/playlists/:id`: la playlist e una pagina dei suoi brani. Si scrive anche, con le stesse chiavi: le app la
/// tengono su disco per riaprirla senza rete.
public struct PlaylistPage: Codable, Hashable, Sendable {
    public var playlist: Playlist
    public var items: [PlaylistItem]
    public var nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case playlist, items
        case nextCursor = "next_cursor"
    }

    public init(playlist: Playlist, items: [PlaylistItem], nextCursor: String?) {
        self.playlist = playlist; self.items = items; self.nextCursor = nextCursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playlist = try c.decode(Playlist.self, forKey: .playlist)
        items = try c.decodeIfPresent([PlaylistItem].self, forKey: .items) ?? []
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(playlist, forKey: .playlist)
        try c.encode(items, forKey: .items)
        try c.encodeIfPresent(nextCursor, forKey: .nextCursor)
    }
}

struct PlaylistEnvelope: Decodable, Sendable {
    var playlist: Playlist
}

struct PlaylistItemsEnvelope: Decodable, Sendable {
    var items: [PlaylistItem]
}

/// Dove entrano i brani aggiunti a una playlist.
public enum PlaylistPosition: Sendable, Hashable {
    /// In fondo.
    case end
    /// In cima.
    case start
    /// Subito dopo un brano.
    case after(String)
}

/// Un valore che una modifica può lasciare com'è, svuotare o cambiare: nel JSON sono un campo assente, `null` e il valore.
public enum Field<Value: Sendable>: Sendable {
    case unchanged
    case clear
    case set(Value)

    var isUnchanged: Bool { if case .unchanged = self { return true } else { return false } }
}

extension Field: Equatable where Value: Equatable {}

extension KeyedEncodingContainer {
    /// Scrive il campo solo se cambia: `null` per svuotarlo.
    mutating func encode<T: Encodable>(_ field: Field<T>, forKey key: Key) throws {
        switch field {
        case .unchanged: break
        case .clear: try encodeNil(forKey: key)
        case .set(let value): try encode(value, forKey: key)
        }
    }
}

/// Le modifiche a una playlist: solo i campi messi partono.
public struct PlaylistPatch: Encodable, Sendable, Equatable {
    public var name: String?
    public var description: String?
    public var visibility: PlaylistVisibility?
    public var collaborative: Bool?
    public var accent: Field<String>
    public var pinned: Bool?

    public init(name: String? = nil, description: String? = nil, visibility: PlaylistVisibility? = nil, collaborative: Bool? = nil,
                accent: Field<String> = .unchanged, pinned: Bool? = nil) {
        self.name = name; self.description = description; self.visibility = visibility; self.collaborative = collaborative
        self.accent = accent; self.pinned = pinned
    }

    enum CodingKeys: String, CodingKey { case name, description, visibility, collaborative, accent, pinned }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(visibility, forKey: .visibility)
        try c.encodeIfPresent(collaborative, forKey: .collaborative)
        try c.encode(accent, forKey: .accent)
        try c.encodeIfPresent(pinned, forKey: .pinned)
    }
}
