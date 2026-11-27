import Foundation

/// Un artista come lo si cita accanto a un brano: il nome basta, l'identificativo serve solo per aprire la sua pagina.
public struct ArtistRef: Codable, Hashable, Sendable {
    public var name: String
    public var id: String?

    public init(name: String, id: String? = nil) {
        self.name = name; self.id = id
    }
}

/// L'album come lo si cita accanto a un brano.
public struct AlbumRef: Codable, Hashable, Sendable {
    public var title: String
    public var id: String?

    public init(title: String, id: String? = nil) {
        self.title = title; self.id = id
    }
}

/// Un brano. È la registrazione, non il posto da cui arriva l'audio: la stessa `key` vale qualunque sorgente la suoni.
/// È anche la fotografia che il server conserva nelle playlist, nei preferiti e in «cosa ascoltano gli amici»
/// (al massimo 2 KB in JSON).
public struct Track: Codable, Hashable, Sendable, Identifiable {
    /// `isrc:<codice>` quando si sa, se no l'identificativo di un catalogo (`dz:<id>`, `it:<id>`, `au:<id>`, `ia:<id>`,
    /// `file:<impronta>`) o `h:<impronta di titolo, artista e durata>`. Si costruisce con `TrackKey`.
    public var key: String
    public var title: String
    public var artists: [ArtistRef]
    public var album: AlbumRef?
    public var durationMs: Int?
    public var isrc: String?
    public var artwork: URL?
    public var explicit: Bool?
    /// Gli identificativi dello stesso brano nei cataloghi e nelle sorgenti: `deezer`, `itunes`, `musicbrainz`, `audius`…
    public var refs: [String: String]
    /// Un'anteprima di trenta secondi, quando il catalogo la dà.
    public var preview: URL?

    public var id: String { key }

    public init(key: String, title: String, artists: [ArtistRef], album: AlbumRef? = nil, durationMs: Int? = nil,
                isrc: String? = nil, artwork: URL? = nil, explicit: Bool? = nil, refs: [String: String] = [:], preview: URL? = nil) {
        self.key = key; self.title = title; self.artists = artists; self.album = album; self.durationMs = durationMs
        self.isrc = isrc; self.artwork = artwork; self.explicit = explicit; self.refs = refs; self.preview = preview
    }

    /// Gli artisti in una riga: «A, B e C».
    public var artistLine: String { artists.map(\.name).joined(separator: ", ") }
    public var primaryArtist: String { artists.first?.name ?? "" }
    public var duration: TimeInterval? { durationMs.map { Double($0) / 1000 } }

    enum CodingKeys: String, CodingKey {
        case key, title, artists, album, isrc, artwork, explicit, refs, preview
        case durationMs = "duration_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        title = try c.decode(String.self, forKey: .title)
        artists = try c.decodeIfPresent([ArtistRef].self, forKey: .artists) ?? []
        album = try c.decodeIfPresent(AlbumRef.self, forKey: .album)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        artwork = try c.decodeIfPresent(URL.self, forKey: .artwork)
        explicit = try c.decodeIfPresent(Bool.self, forKey: .explicit)
        refs = try c.decodeIfPresent([String: String].self, forKey: .refs) ?? [:]
        preview = try c.decodeIfPresent(URL.self, forKey: .preview)
    }
}

/// Come nasce la `key` di un brano.
public enum TrackKey {
    public static func isrc(_ code: String) -> String { "isrc:" + code.uppercased().filter { $0.isLetter || $0.isNumber } }
    public static func provider(_ prefix: String, _ id: String) -> String { "\(prefix):\(id)" }

    /// Senza codice né catalogo: un'impronta di titolo, primo artista e durata arrotondata a due secondi.
    public static func hashed(title: String, artist: String, durationMs: Int?) -> String {
        let seconds = durationMs.map { ($0 / 1000) / 2 * 2 } ?? 0
        return "h:" + fnv1a("\(Normalize.key(artist))|\(Normalize.key(title))|\(seconds)")
    }

    /// La chiave migliore che si può dare: il codice ISRC, se c'è; se no quella del catalogo; se no l'impronta.
    public static func best(isrc: String?, provider: (prefix: String, id: String)?, title: String, artist: String, durationMs: Int?) -> String {
        if let isrc, isrc.count >= 12 { return self.isrc(isrc) }
        if let provider { return self.provider(provider.prefix, provider.id) }
        return hashed(title: title, artist: artist, durationMs: durationMs)
    }

    /// FNV-1a a 64 bit, in esadecimale: uguale su ogni piattaforma, a differenza di `hashValue`.
    static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

/// Un album del catalogo, con i suoi brani quando sono stati chiesti.
public struct Album: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var artists: [ArtistRef]
    public var artwork: URL?
    public var year: Int?
    public var trackCount: Int?
    /// `album`, `single`, `ep`, `compilation`.
    public var kind: String?
    public var tracks: [Track]?
    public var refs: [String: String]

    public init(id: String, title: String, artists: [ArtistRef], artwork: URL? = nil, year: Int? = nil, trackCount: Int? = nil,
                kind: String? = nil, tracks: [Track]? = nil, refs: [String: String] = [:]) {
        self.id = id; self.title = title; self.artists = artists; self.artwork = artwork; self.year = year
        self.trackCount = trackCount; self.kind = kind; self.tracks = tracks; self.refs = refs
    }

    public var artistLine: String { artists.map(\.name).joined(separator: ", ") }
}

/// Un artista del catalogo.
public struct Artist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var image: URL?
    public var fans: Int?
    public var refs: [String: String]

    public init(id: String, name: String, image: URL? = nil, fans: Int? = nil, refs: [String: String] = [:]) {
        self.id = id; self.name = name; self.image = image; self.fans = fans; self.refs = refs
    }
}
