import Foundation
import PlayerModels

/// Un'immagine salvata sul server. `url` è un percorso su questo server (`/v1/media/<chiave>`): l'indirizzo intero
/// lo dà `APIClient.mediaURL(_:)`.
public struct MediaImage: Codable, Hashable, Sendable {
    public var url: String
    public var type: String
    /// Vero per un GIF con più di un'immagine e per un WebP animato.
    public var animated: Bool

    public init(url: String, type: String, animated: Bool = false) {
        self.url = url; self.type = type; self.animated = animated
    }

    /// La chiave dell'immagine, l'ultimo pezzo del percorso.
    public var key: String { url.split(separator: "/").last.map(String.init) ?? url }
}

/// Un utente dentro agli elenchi: amici, proprietario di una playlist, classifica, notifiche.
public struct CompactUser: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var displayName: String
    public var avatar: MediaImage?
    public var accent: String?

    public init(id: String, handle: String, displayName: String, avatar: MediaImage? = nil, accent: String? = nil) {
        self.id = id; self.handle = handle; self.displayName = displayName; self.avatar = avatar; self.accent = accent
    }

    enum CodingKeys: String, CodingKey {
        case id, handle, avatar, accent
        case displayName = "display_name"
    }
}

/// Una pagina di un elenco che può crescere. `nextCursor` è nullo sull'ultima.
public struct Page<Item: Sendable>: Sendable {
    public var items: [Item]
    public var nextCursor: String?

    public init(items: [Item], nextCursor: String? = nil) {
        self.items = items; self.nextCursor = nextCursor
    }
}

extension Page: Decodable where Item: Decodable {
    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
    }
}

extension Page: Equatable where Item: Equatable {}

/// Un elenco senza pagine: `{ items }`.
struct ItemList<Item: Decodable & Sendable>: Decodable, Sendable {
    var items: [Item]

    enum CodingKeys: String, CodingKey { case items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
    }
}

// MARK: - Istantanee

/// Un brano letto da una risposta senza farla cadere tutta: le istantanee le scrivono i client, e una scritta male
/// da un altro client (una copertina che non è un indirizzo, per esempio) non deve nascondere un elenco intero.
struct TolerantTrack: Decodable {
    let value: Track

    init(from decoder: Decoder) throws {
        if let track = try? Track(from: decoder) {
            value = track
            return
        }
        let raw = try JSONValue(from: decoder)
        guard let object = raw.objectValue else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A track snapshot must be an object."))
        }
        // Si tiene quello che si capisce: chiave, titolo, nomi degli artisti, album, durata.
        let artists = (object["artists"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }.map { ArtistRef(name: $0) }
        value = Track(key: object["key"]?.stringValue ?? "", title: object["title"]?.stringValue ?? "", artists: artists,
                      album: object["album"]?["title"]?.stringValue.map { AlbumRef(title: $0) },
                      durationMs: object["duration_ms"]?.doubleValue.map { Int($0.rounded()) },
                      isrc: object["isrc"]?.stringValue)
    }
}

extension KeyedDecodingContainer {
    func track(forKey key: Key) throws -> Track {
        try decode(TolerantTrack.self, forKey: key).value
    }

    func trackIfPresent(forKey key: Key) throws -> Track? {
        try decodeIfPresent(TolerantTrack.self, forKey: key)?.value
    }
}

/// Il peso delle istantanee: il server ne accetta al massimo 2 kB l'una.
public enum Snapshot {
    public static let maxBytes = 2048

    /// Quanti byte pesa un'istantanea com'è scritta nelle richieste.
    public static func byteCount<T: Encodable>(_ value: T) -> Int {
        (try? Coding.encoder().encode(value).count) ?? Int.max
    }

    /// Il brano com'è, se sta nel limite; se no senza le parti di cui il server e gli altri client possono fare a
    /// meno, tolte una alla volta: l'anteprima (scade), gli identificativi nei cataloghi, la copertina.
    public static func fitting(_ track: Track) -> Track {
        var copy = track
        if byteCount(copy) <= maxBytes { return copy }
        copy.preview = nil
        if byteCount(copy) <= maxBytes { return copy }
        copy.refs = [:]
        if byteCount(copy) <= maxBytes { return copy }
        copy.artwork = nil
        return copy
    }
}

/// L'istantanea di un album nella libreria: al server basta la chiave, il resto serve a chi la rilegge.
public struct AlbumSnapshot: Codable, Hashable, Sendable {
    public var key: String
    public var title: String
    public var artists: [ArtistRef]
    public var artwork: URL?
    public var year: Int?
    public var refs: [String: String]

    public init(key: String, title: String, artists: [ArtistRef] = [], artwork: URL? = nil, year: Int? = nil, refs: [String: String] = [:]) {
        self.key = key; self.title = title; self.artists = artists; self.artwork = artwork; self.year = year; self.refs = refs
    }

    /// Da un album del catalogo. `key` identifica l'album come le chiavi dei brani identificano i brani.
    public init(_ album: Album, key: String) {
        self.init(key: key, title: album.title, artists: album.artists, artwork: album.artwork, year: album.year, refs: album.refs)
    }

    enum CodingKeys: String, CodingKey { case key, title, artists, artwork, year, refs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artists = (try? c.decodeIfPresent([ArtistRef].self, forKey: .artists)) ?? []
        artwork = (try? c.decodeIfPresent(URL.self, forKey: .artwork)) ?? nil
        year = (try? c.decodeIfPresent(Int.self, forKey: .year)) ?? nil
        refs = (try? c.decodeIfPresent([String: String].self, forKey: .refs)) ?? [:]
    }
}

/// L'istantanea di un artista nella libreria.
public struct ArtistSnapshot: Codable, Hashable, Sendable {
    public var key: String
    public var name: String
    public var image: URL?
    public var refs: [String: String]

    public init(key: String, name: String, image: URL? = nil, refs: [String: String] = [:]) {
        self.key = key; self.name = name; self.image = image; self.refs = refs
    }

    public init(_ artist: Artist, key: String) {
        self.init(key: key, name: artist.name, image: artist.image, refs: artist.refs)
    }

    enum CodingKeys: String, CodingKey { case key, name, image, refs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        image = (try? c.decodeIfPresent(URL.self, forKey: .image)) ?? nil
        refs = (try? c.decodeIfPresent([String: String].self, forKey: .refs)) ?? [:]
    }
}
