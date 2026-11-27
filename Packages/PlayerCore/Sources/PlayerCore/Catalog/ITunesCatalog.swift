import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlayerModels

/// Il catalogo pubblico di itunes.apple.com: ricerca e schede (`/search`, `/lookup`), con anteprime che non scadono.
/// Non ha i codici ISRC, né classifiche, né artisti vicini, né le foto degli artisti. Tollera poche richieste: ci si
/// tiene a quindici al minuto.
public struct ITunesCatalog: CatalogProvider {
    public static let host = "https://itunes.apple.com"
    public static let rateLimit = RateLimit.perMinute(15)

    public let id = "itunes"
    public let idPrefix = "it"

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let country: String

    /// - Parameter country: il negozio in cui cercare, con la sigla di due lettere del paese.
    public init(http: any HTTPClient, identity: ClientIdentity, country: String = "US", limiter: HostRateLimiter = HostRateLimiter(),
                sleep: @escaping Sleeper = Pause.sleep) {
        self.http = PoliteHTTPClient(http, limiter: limiter, limit: Self.rateLimit, sleep: sleep)
        self.identity = identity
        self.country = country
    }

    // MARK: Domande

    public func search(_ query: String, limit: Int) async throws -> SearchResults {
        async let songs = find(query, entity: "song", limit: limit)
        async let albums = find(query, entity: "album", limit: limit)
        async let artists = find(query, entity: "musicArtist", limit: limit)
        return try await SearchResults(tracks: songs.compactMap(Self.track), albums: albums.compactMap { Self.album($0) },
                                       artists: artists.compactMap(Self.artist))
    }

    public func searchTracks(_ query: String, limit: Int) async throws -> [Track] {
        try await find(query, entity: "song", limit: limit).compactMap(Self.track)
    }

    public func album(id: String) async throws -> Album {
        let items = try await lookup(id, entity: "song", limit: 200)
        guard let head = items.first(where: { $0.wrapperType == "collection" }) else { throw CatalogError.notFound }
        let songs = items.filter { $0.wrapperType == "track" && ($0.kind ?? "song") == "song" }
            .sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
        guard let album = Self.album(head, tracks: songs.compactMap(Self.track)) else { throw CatalogError.badResponse }
        return album
    }

    public func artist(id: String) async throws -> Artist {
        let items = try await lookup(id, entity: nil, limit: nil)
        guard let artist = items.first(where: { $0.wrapperType == "artist" }).flatMap(Self.artist) else { throw CatalogError.notFound }
        return artist
    }

    public func artistTopTracks(id: String, limit: Int) async throws -> [Track] {
        try await lookup(id, entity: "song", limit: limit).filter { $0.wrapperType == "track" }.compactMap(Self.track)
    }

    public func artistAlbums(id: String) async throws -> [Album] {
        try await lookup(id, entity: "album", limit: 200).filter { $0.wrapperType == "collection" }.compactMap { Self.album($0) }
    }

    public func refresh(_ track: Track) async throws -> Track? {
        guard let ref = track.refs[id] ?? (track.key.hasPrefix("it:") ? String(track.key.dropFirst(3)) : nil) else { return nil }
        do {
            return try await lookup(ref, entity: nil, limit: nil).first { $0.wrapperType == "track" }.flatMap(Self.track)
        } catch CatalogError.notFound {
            return nil
        }
    }

    // MARK: Rete

    private func find(_ term: String, entity: String, limit: Int) async throws -> [Item] {
        try await fetch("/search", [("term", term), ("media", "music"), ("entity", entity), ("limit", String(limit)), ("country", country)])
    }

    private func lookup(_ id: String, entity: String?, limit: Int?) async throws -> [Item] {
        let raw = bare(id)
        guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw CatalogError.notFound }
        let items = try await fetch("/lookup", [("id", raw), ("media", "music"), ("entity", entity), ("limit", limit.map(String.init)), ("country", country)])
        guard !items.isEmpty else { throw CatalogError.notFound }
        return items
    }

    private func fetch(_ path: String, _ query: [(String, String?)]) async throws -> [Item] {
        guard let url = Web.url(Self.host + path, query: query) else { throw HTTPError.badURL }
        let (data, response) = try await http.get(url, identity: identity)
        if response.statusCode == 403 || response.statusCode == 429 { throw CatalogError.quota }
        guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode) }
        do { return try JSONDecoder().decode(Answer.self, from: data).results } catch { throw CatalogError.badResponse }
    }

    // MARK: Dalle risposte ai modelli

    struct Answer: Decodable {
        var results: [Item]
    }

    struct Item: Decodable {
        var wrapperType: String?
        var kind: String?
        var collectionType: String?
        var artistId: Loose?
        var collectionId: Loose?
        var trackId: Loose?
        var artistName: String?
        var collectionName: String?
        var trackName: String?
        var previewUrl: String?
        var artworkUrl100: String?
        var artworkUrl60: String?
        var trackTimeMillis: Int?
        var trackExplicitness: String?
        var releaseDate: String?
        var trackCount: Int?
        var trackNumber: Int?
        var discNumber: Int?
    }

    /// La copertina grande: l'indirizzo porta la misura nel nome, e il servizio la dà in qualunque misura si chieda.
    static func artwork(_ item: Item) -> URL? {
        guard let small = item.artworkUrl100 ?? item.artworkUrl60, !small.isEmpty else { return nil }
        let big = small.replacingOccurrences(of: "100x100bb", with: "600x600bb").replacingOccurrences(of: "60x60bb", with: "600x600bb")
        return URL(string: big)
    }

    static func track(_ item: Item) -> Track? {
        guard let id = item.trackId?.string, let title = item.trackName, !title.isEmpty else { return nil }
        let artist = item.artistName ?? ""
        return Track(key: TrackKey.best(isrc: nil, provider: ("it", id), title: title, artist: artist, durationMs: item.trackTimeMillis),
                     title: title,
                     artists: artist.isEmpty ? [] : [ArtistRef(name: artist, id: item.artistId.map { "it:\($0.string)" })],
                     album: item.collectionName.map { AlbumRef(title: $0, id: item.collectionId.map { "it:\($0.string)" }) },
                     durationMs: item.trackTimeMillis,
                     artwork: artwork(item),
                     explicit: item.trackExplicitness.map { $0 == "explicit" },
                     refs: ["itunes": id],
                     preview: item.previewUrl.flatMap { $0.isEmpty ? nil : URL(string: $0) })
    }

    static func album(_ item: Item, tracks: [Track]? = nil) -> Album? {
        guard let id = item.collectionId?.string, let title = item.collectionName else { return nil }
        let artist = item.artistName ?? ""
        // il tipo non c'è: i singoli e gli EP lo portano in coda al titolo
        let kind = title.hasSuffix(" - Single") ? "single" : (title.hasSuffix(" - EP") ? "ep" : "album")
        return Album(id: "it:\(id)", title: title,
                     artists: artist.isEmpty ? [] : [ArtistRef(name: artist, id: item.artistId.map { "it:\($0.string)" })],
                     artwork: artwork(item), year: item.releaseDate.flatMap { Int($0.prefix(4)) }, trackCount: item.trackCount,
                     kind: kind, tracks: tracks, refs: ["itunes": id])
    }

    static func artist(_ item: Item) -> Artist? {
        guard let id = item.artistId?.string, let name = item.artistName else { return nil }
        return Artist(id: "it:\(id)", name: name, refs: ["itunes": id])
    }
}
