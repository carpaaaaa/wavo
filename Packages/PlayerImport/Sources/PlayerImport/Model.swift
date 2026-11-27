import Foundation

/// Un brano come lo racconta il servizio di partenza: quello che c'era scritto, senza aggiungere niente.
public struct ImportedTrack: Hashable, Sendable {
    public var title: String
    /// Gli artisti in una riga, separati da virgola e spazio quando sono più di uno.
    public var artist: String
    /// I nomi uno per uno, solo quando la sorgente li dà già separati: una virgola dentro un nome non si indovina.
    public var artistNames: [String]?
    public var album: String?
    public var durationMs: Int?
    public var isrc: String?
    public var addedAt: Date?
    /// Il servizio a cui appartiene `sourceID`: vedi `ImportService`.
    public var sourceService: String?
    public var sourceID: String?
    public var sourceURL: URL?

    public init(title: String, artist: String, artistNames: [String]? = nil, album: String? = nil, durationMs: Int? = nil,
                isrc: String? = nil, addedAt: Date? = nil, sourceService: String? = nil, sourceID: String? = nil, sourceURL: URL? = nil) {
        self.title = title; self.artist = artist; self.artistNames = artistNames; self.album = album
        self.durationMs = durationMs; self.isrc = isrc; self.addedAt = addedAt
        self.sourceService = sourceService; self.sourceID = sourceID; self.sourceURL = sourceURL
    }

    /// Da una lista di nomi già separati: la riga si compone da sola.
    public init(title: String, artists: [String], album: String? = nil, durationMs: Int? = nil, isrc: String? = nil,
                addedAt: Date? = nil, sourceService: String? = nil, sourceID: String? = nil, sourceURL: URL? = nil) {
        let names = artists.map(\.trimmed).filter { !$0.isEmpty }
        self.init(title: title, artist: names.joined(separator: ", "), artistNames: names.count > 1 ? names : nil, album: album,
                  durationMs: durationMs, isrc: isrc, addedAt: addedAt, sourceService: sourceService, sourceID: sourceID, sourceURL: sourceURL)
    }

    /// Il primo artista, per le ricerche e per l'impronta.
    public var firstArtist: String {
        if let first = artistNames?.first { return first }
        return ImportText.firstArtist(artist)
    }
}

/// Un album salvato in libreria.
public struct ImportedAlbum: Hashable, Sendable {
    public var title: String
    public var artist: String
    public var trackCount: Int?
    /// La data di uscita come la scrive la sorgente: `2001-03-07` o solo l'anno.
    public var releaseDate: String?
    public var upc: String?
    public var addedAt: Date?
    public var sourceService: String?
    public var sourceID: String?
    public var sourceURL: URL?

    public init(title: String, artist: String, trackCount: Int? = nil, releaseDate: String? = nil, upc: String? = nil,
                addedAt: Date? = nil, sourceService: String? = nil, sourceID: String? = nil, sourceURL: URL? = nil) {
        self.title = title; self.artist = artist; self.trackCount = trackCount; self.releaseDate = releaseDate; self.upc = upc
        self.addedAt = addedAt; self.sourceService = sourceService; self.sourceID = sourceID; self.sourceURL = sourceURL
    }
}

/// Un artista seguito.
public struct ImportedArtist: Hashable, Sendable {
    public var name: String
    public var addedAt: Date?
    public var sourceService: String?
    public var sourceID: String?
    public var sourceURL: URL?

    public init(name: String, addedAt: Date? = nil, sourceService: String? = nil, sourceID: String? = nil, sourceURL: URL? = nil) {
        self.name = name; self.addedAt = addedAt; self.sourceService = sourceService; self.sourceID = sourceID; self.sourceURL = sourceURL
    }
}

public enum CollectionKind: String, Codable, Sendable, CaseIterable {
    case playlist, liked, albums, artists
}

/// Quanto ci si può fidare che la raccolta sia intera.
public enum ImportCompleteness: String, Codable, Sendable {
    /// Tutto quello che la sorgente aveva.
    case complete
    /// Si sa che manca qualcosa (la pagina pubblica mostra solo l'inizio, per esempio).
    case partial
    /// Letta da una pagina fatta per le persone: va riguardata.
    case bestEffort = "best_effort"
}

/// Una playlist, i brani preferiti, gli album salvati o gli artisti seguiti.
public struct ImportedCollection: Hashable, Sendable {
    public var name: String
    public var kind: CollectionKind
    public var description: String?
    /// I brani, nell'ordine della sorgente. Per un album letto da un link sono i suoi brani.
    public var items: [ImportedTrack]
    /// Le voci di una raccolta di album.
    public var albums: [ImportedAlbum]
    /// Le voci di una raccolta di artisti.
    public var artists: [ImportedArtist]
    /// Da dove arriva: vedi `ImportOrigin`.
    public var origin: String
    public var completeness: ImportCompleteness
    /// Quante voci la sorgente dice di avere, quando lo dice.
    public var declaredCount: Int?
    public var sourceURL: URL?
    /// La copertina, quando la sorgente la dà (le API sì, i file esportati quasi mai). Solo indirizzi https.
    public var artworkURL: URL?

    public init(name: String, kind: CollectionKind, description: String? = nil, items: [ImportedTrack] = [], albums: [ImportedAlbum] = [],
                artists: [ImportedArtist] = [], origin: String, completeness: ImportCompleteness = .complete, declaredCount: Int? = nil,
                sourceURL: URL? = nil, artworkURL: URL? = nil) {
        self.name = name; self.kind = kind; self.description = description; self.items = items; self.albums = albums
        self.artists = artists; self.origin = origin; self.completeness = completeness; self.declaredCount = declaredCount
        self.sourceURL = sourceURL; self.artworkURL = artworkURL
    }

    /// Quante voci del suo genere contiene.
    public var count: Int {
        switch kind {
        case .albums: albums.count
        case .artists: artists.count
        case .playlist, .liked: items.count
        }
    }
}

/// Le copertine: si tengono solo gli indirizzi https, gli altri non si mostrano.
public enum ImportArtwork {
    public static func checked(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    static func checked(text: String?) -> URL? {
        checked(text.flatMap { URL(string: $0) })
    }
}

/// Il risultato di una lettura: le raccolte e quello che non è andato liscio, detto in chiaro.
public struct ImportBundle: Hashable, Sendable {
    public var collections: [ImportedCollection]
    public var warnings: [String]

    public init(collections: [ImportedCollection] = [], warnings: [String] = []) {
        self.collections = collections; self.warnings = warnings
    }

    public var isEmpty: Bool { collections.isEmpty }
    public var trackCount: Int { collections.reduce(0) { $0 + $1.items.count } }

    public mutating func append(_ other: ImportBundle) {
        collections += other.collections
        warnings += other.warnings
    }
}

/// I nomi dei servizi negli identificativi di sorgente. Sono gli stessi dei `refs` di un brano del catalogo.
public enum ImportService {
    public static let spotify = "spotify"
    public static let deezer = "deezer"
    /// Gli identificativi dei brani di Apple Music sono quelli del catalogo iTunes.
    public static let itunes = "itunes"
    public static let youtube = "youtube"
}

/// Le provenienze di una raccolta: servizio, punto, strada.
public enum ImportOrigin {
    public static let spotifyExport = "spotify.export"
    public static let spotifyAPI = "spotify.api"
    public static let spotifyPage = "spotify.page"
    public static let deezerAPI = "deezer.api"
    public static let applePage = "apple.page"
    public static let appleLibrary = "apple.library"
    public static let youtubeTakeout = "youtube.takeout"
    public static let youtubeAPI = "youtube.api"
    /// La libreria di YouTube Music letta dalla pagina del sito, con l'accesso del lettore.
    public static let youtubeWeb = "youtube.web"
    /// La libreria di Apple Music sul Mac, col permesso di sistema.
    public static let appleMusicLibrary = "apple.musickit"
    public static let table = "file.csv"
    public static let m3u = "file.m3u"
    public static let text = "file.text"
    public static let json = "file.json"
}

// MARK: - JSON

// Le date si scrivono sempre come testo ISO 8601, qualunque sia la configurazione di chi codifica: il file resta leggibile.
extension KeyedDecodingContainer {
    func importDate(forKey key: Key) -> Date? {
        if let text = try? decodeIfPresent(String.self, forKey: key) { return ImportDates.parse(text) }
        if let seconds = try? decodeIfPresent(Double.self, forKey: key) { return Date(timeIntervalSince1970: seconds) }
        return nil
    }
}

extension ImportedTrack: Codable {
    enum CodingKeys: String, CodingKey {
        case title, artist, artists, album, isrc
        case durationMs = "duration_ms", addedAt = "added_at"
        case sourceService = "source_service", sourceID = "source_id", sourceURL = "source_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        artistNames = try? c.decodeIfPresent([String].self, forKey: .artists)
        artist = (try? c.decodeIfPresent(String.self, forKey: .artist)) ?? artistNames?.joined(separator: ", ") ?? ""
        album = try? c.decodeIfPresent(String.self, forKey: .album)
        durationMs = try? c.decodeIfPresent(Int.self, forKey: .durationMs)
        isrc = try? c.decodeIfPresent(String.self, forKey: .isrc)
        addedAt = c.importDate(forKey: .addedAt)
        sourceService = try? c.decodeIfPresent(String.self, forKey: .sourceService)
        sourceID = try? c.decodeIfPresent(String.self, forKey: .sourceID)
        sourceURL = try? c.decodeIfPresent(URL.self, forKey: .sourceURL)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encodeIfPresent(artistNames, forKey: .artists)
        try c.encodeIfPresent(album, forKey: .album)
        try c.encodeIfPresent(durationMs, forKey: .durationMs)
        try c.encodeIfPresent(isrc, forKey: .isrc)
        try c.encodeIfPresent(addedAt.map(ImportDates.format), forKey: .addedAt)
        try c.encodeIfPresent(sourceService, forKey: .sourceService)
        try c.encodeIfPresent(sourceID, forKey: .sourceID)
        try c.encodeIfPresent(sourceURL, forKey: .sourceURL)
    }
}

extension ImportedAlbum: Codable {
    enum CodingKeys: String, CodingKey {
        case title, artist, upc
        case trackCount = "track_count", releaseDate = "release_date", addedAt = "added_at"
        case sourceService = "source_service", sourceID = "source_id", sourceURL = "source_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        artist = (try? c.decodeIfPresent(String.self, forKey: .artist)) ?? ""
        trackCount = try? c.decodeIfPresent(Int.self, forKey: .trackCount)
        releaseDate = try? c.decodeIfPresent(String.self, forKey: .releaseDate)
        upc = try? c.decodeIfPresent(String.self, forKey: .upc)
        addedAt = c.importDate(forKey: .addedAt)
        sourceService = try? c.decodeIfPresent(String.self, forKey: .sourceService)
        sourceID = try? c.decodeIfPresent(String.self, forKey: .sourceID)
        sourceURL = try? c.decodeIfPresent(URL.self, forKey: .sourceURL)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encodeIfPresent(trackCount, forKey: .trackCount)
        try c.encodeIfPresent(releaseDate, forKey: .releaseDate)
        try c.encodeIfPresent(upc, forKey: .upc)
        try c.encodeIfPresent(addedAt.map(ImportDates.format), forKey: .addedAt)
        try c.encodeIfPresent(sourceService, forKey: .sourceService)
        try c.encodeIfPresent(sourceID, forKey: .sourceID)
        try c.encodeIfPresent(sourceURL, forKey: .sourceURL)
    }
}

extension ImportedArtist: Codable {
    enum CodingKeys: String, CodingKey {
        case name
        case addedAt = "added_at", sourceService = "source_service", sourceID = "source_id", sourceURL = "source_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        addedAt = c.importDate(forKey: .addedAt)
        sourceService = try? c.decodeIfPresent(String.self, forKey: .sourceService)
        sourceID = try? c.decodeIfPresent(String.self, forKey: .sourceID)
        sourceURL = try? c.decodeIfPresent(URL.self, forKey: .sourceURL)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(addedAt.map(ImportDates.format), forKey: .addedAt)
        try c.encodeIfPresent(sourceService, forKey: .sourceService)
        try c.encodeIfPresent(sourceID, forKey: .sourceID)
        try c.encodeIfPresent(sourceURL, forKey: .sourceURL)
    }
}

extension ImportedCollection: Codable {
    enum CodingKeys: String, CodingKey {
        case name, kind, description, items, albums, artists, origin, completeness
        case declaredCount = "declared_count", sourceURL = "source_url", artworkURL = "artwork_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        kind = (try? c.decodeIfPresent(CollectionKind.self, forKey: .kind)) ?? .playlist
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        items = try c.decodeIfPresent([ImportedTrack].self, forKey: .items) ?? []
        albums = try c.decodeIfPresent([ImportedAlbum].self, forKey: .albums) ?? []
        artists = try c.decodeIfPresent([ImportedArtist].self, forKey: .artists) ?? []
        origin = (try? c.decodeIfPresent(String.self, forKey: .origin)) ?? ImportOrigin.json
        completeness = (try? c.decodeIfPresent(ImportCompleteness.self, forKey: .completeness)) ?? .complete
        declaredCount = try? c.decodeIfPresent(Int.self, forKey: .declaredCount)
        sourceURL = try? c.decodeIfPresent(URL.self, forKey: .sourceURL)
        artworkURL = ImportArtwork.checked((try? c.decodeIfPresent(URL.self, forKey: .artworkURL)) ?? nil)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(origin, forKey: .origin)
        if completeness != .complete { try c.encode(completeness, forKey: .completeness) }
        try c.encodeIfPresent(declaredCount, forKey: .declaredCount)
        try c.encodeIfPresent(sourceURL, forKey: .sourceURL)
        try c.encodeIfPresent(artworkURL, forKey: .artworkURL)
        if !items.isEmpty { try c.encode(items, forKey: .items) }
        if !albums.isEmpty { try c.encode(albums, forKey: .albums) }
        if !artists.isEmpty { try c.encode(artists, forKey: .artists) }
    }
}

extension ImportBundle: Codable {
    enum CodingKeys: String, CodingKey { case collections, warnings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collections = try c.decodeIfPresent([ImportedCollection].self, forKey: .collections) ?? []
        warnings = (try? c.decodeIfPresent([String].self, forKey: .warnings)) ?? []
    }
}
