import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Le API ufficiali di Spotify, col permesso che la persona ha dato alla propria app: playlist, brani e album
/// salvati, artisti seguiti. Si legge soltanto.
public actor SpotifyWebAPI {
    /// Una playlist nell'elenco, prima di leggerne i brani.
    public struct PlaylistSummary: Sendable, Hashable {
        public var id: String
        public var name: String
        public var description: String?
        public var owner: String?
        public var trackCount: Int?
        public var isCollaborative: Bool
        /// La copertina più grande che il servizio dà.
        public var artworkURL: URL?
        /// L'identificativo di chi l'ha fatta.
        public var ownerID: String?

        public init(id: String, name: String, description: String? = nil, owner: String? = nil, trackCount: Int? = nil, isCollaborative: Bool = false,
                    artworkURL: URL? = nil) {
            self.id = id; self.name = name; self.description = description; self.owner = owner
            self.trackCount = trackCount; self.isCollaborative = isCollaborative; self.artworkURL = artworkURL
        }
    }

    static let host = "api.spotify.com"
    static let base = "https://api.spotify.com/v1"
    static let pageSize = 50
    /// Oltre questa attesa non si resta appesi: si dice alla persona di riprovare più tardi.
    static let maxRetryAfter: TimeInterval = 120
    static let maxPages = 2000

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let tokens: any SpotifyTokenSource
    private let clock: ImportClock
    private let pacer: RequestPacer
    /// Vero quando l'indirizzo nuovo dei brani di una playlist non esiste e si usa quello di prima.
    private var usesOlderItemsPath = false

    /// Vero con l'accesso fatto nella pagina di Spotify dentro l'app: lì si leggono anche le playlist seguite, che
    /// un'app in modalità sviluppo non vede.
    private let readsEveryPlaylist: Bool

    public init(http: any HTTPClient, identity: ClientIdentity, tokens: any SpotifyTokenSource, clock: ImportClock = .system,
                readsEveryPlaylist: Bool = false) {
        self.http = http; self.identity = identity; self.tokens = tokens; self.clock = clock
        self.readsEveryPlaylist = readsEveryPlaylist
        pacer = RequestPacer(perSecond: 5, clock: clock)
    }

    // MARK: Letture

    /// Le playlist della persona: le sue e quelle che segue.
    public func playlists() async throws -> [PlaylistSummary] {
        try await paged(try url("/me/playlists?limit=\(Self.pageSize)&offset=0")).compactMap(Self.summary)
    }

    public func playlist(_ summary: PlaylistSummary) async throws -> ImportBundle {
        let id = try Self.checked(summary.id)
        let (items, episodes) = Self.tracks(try await playlistEntries(id: id))
        var bundle = ImportBundle()
        bundle.collections.append(ImportedCollection(name: summary.name, kind: .playlist, description: summary.description, items: items,
                                                     origin: ImportOrigin.spotifyAPI, declaredCount: summary.trackCount,
                                                     sourceURL: URL(string: "https://open.spotify.com/playlist/\(id)"), artworkURL: summary.artworkURL))
        if episodes > 0 { bundle.warnings.append("\(summary.name): \(episodes) entries that are not songs (episodes or removed items) were skipped.") }
        return bundle
    }

    /// Una playlist dal suo identificativo, per esempio quello di un link.
    public func playlist(id: String) async throws -> ImportBundle {
        let id = try Self.checked(id)
        let meta = try await get(try url("/playlists/\(id)?fields=id,name,description,collaborative,owner(display_name),images"))
        return try await playlist(Self.summary(meta) ?? PlaylistSummary(id: id, name: "Playlist"))
    }

    public func likedSongs() async throws -> ImportBundle {
        let (items, episodes) = Self.tracks(try await paged(try url("/me/tracks?limit=\(Self.pageSize)&offset=0")))
        var bundle = ImportBundle()
        if !items.isEmpty {
            bundle.collections.append(ImportedCollection(name: "Liked Songs", kind: .liked, items: items, origin: ImportOrigin.spotifyAPI))
        }
        if episodes > 0 { bundle.warnings.append("Liked Songs: \(episodes) entries that are not songs were skipped.") }
        return bundle
    }

    public func savedAlbums() async throws -> ImportBundle {
        let albums = try await paged(try url("/me/albums?limit=\(Self.pageSize)&offset=0")).compactMap(Self.album)
        guard !albums.isEmpty else { return ImportBundle() }
        return ImportBundle(collections: [ImportedCollection(name: "Saved Albums", kind: .albums, albums: albums, origin: ImportOrigin.spotifyAPI)])
    }

    public func followedArtists() async throws -> ImportBundle {
        let entries = try await paged(try url("/me/following?type=artist&limit=\(Self.pageSize)"), inside: "artists")
        let artists = entries.compactMap { entry -> ImportedArtist? in
            guard let name = JSON.text(entry["name"]) else { return nil }
            let id = JSON.text(entry["id"])
            return ImportedArtist(name: name, sourceService: id == nil ? nil : ImportService.spotify, sourceID: id,
                                  sourceURL: id.flatMap { URL(string: "https://open.spotify.com/artist/\($0)") })
        }
        guard !artists.isEmpty else { return ImportBundle() }
        return ImportBundle(collections: [ImportedCollection(name: "Followed Artists", kind: .artists, artists: artists, origin: ImportOrigin.spotifyAPI)])
    }

    /// Quello che c'è nella libreria, senza leggere i brani: i totali di preferiti, album e artisti e l'elenco delle
    /// playlist con copertina e numero di brani. Poi si leggono solo le raccolte scelte.
    public struct Overview: Sendable, Hashable {
        public var likedCount: Int
        public var playlists: [PlaylistSummary]
        public var albumCount: Int
        public var artistCount: Int
        /// Chi ha dato il permesso.
        public var userID: String?
        /// Si leggono i brani di tutte le playlist, anche di quelle seguite (accesso dalla pagina di Spotify).
        public var readsEveryPlaylist: Bool

        public init(likedCount: Int, playlists: [PlaylistSummary], albumCount: Int, artistCount: Int, userID: String? = nil,
                    readsEveryPlaylist: Bool = false) {
            self.likedCount = likedCount; self.playlists = playlists; self.albumCount = albumCount; self.artistCount = artistCount
            self.userID = userID; self.readsEveryPlaylist = readsEveryPlaylist
        }

        /// Dal 2026 un'app in modalità sviluppo legge i brani solo delle playlist fatte dalla persona o a più mani:
        /// di quelle seguite dà solo il nome. Per quelle serve l'export dei dati. Con l'accesso dalla pagina si legge tutto.
        public func canReadTracks(of playlist: PlaylistSummary) -> Bool {
            readsEveryPlaylist || playlist.isCollaborative || playlist.ownerID == nil || playlist.ownerID == userID
        }
    }

    public func overview() async throws -> Overview {
        let me = JSON.text(try await get(try url("/me"))["id"])
        let liked = JSON.int(try await get(try url("/me/tracks?limit=1&offset=0"))["total"]) ?? 0
        let playlists = try await playlists()
        let albums = JSON.int(try await get(try url("/me/albums?limit=1&offset=0"))["total"]) ?? 0
        let artists = JSON.int(JSON.dict(try await get(try url("/me/following?type=artist&limit=1"))["artists"])?["total"]) ?? 0
        return Overview(likedCount: liked, playlists: playlists, albumCount: albums, artistCount: artists, userID: me,
                        readsEveryPlaylist: readsEveryPlaylist)
    }

    /// Tutta la libreria. Un pezzo che non si legge diventa un avviso e non ferma gli altri; il permesso scaduto invece ferma tutto.
    public func library(_ kinds: Set<CollectionKind> = Set(CollectionKind.allCases)) async throws -> ImportBundle {
        var bundle = ImportBundle()
        if kinds.contains(.liked) { bundle.append(try await softly("Liked Songs") { try await self.likedSongs() }) }
        if kinds.contains(.playlist) {
            for summary in try await playlists() {
                bundle.append(try await softly(summary.name) { try await self.playlist(summary) })
            }
        }
        if kinds.contains(.albums) { bundle.append(try await softly("Saved Albums") { try await self.savedAlbums() }) }
        if kinds.contains(.artists) { bundle.append(try await softly("Followed Artists") { try await self.followedArtists() }) }
        return bundle
    }

    private func softly(_ name: String, _ work: () async throws -> ImportBundle) async throws -> ImportBundle {
        do {
            return try await work()
        } catch is CancellationError {
            throw CancellationError()
        } catch ImportError.unauthorized {
            throw ImportError.unauthorized
        } catch {
            return ImportBundle(warnings: ["\(name): could not be read (\(error.localizedDescription))"])
        }
    }

    // MARK: Rete

    private func url(_ path: String) throws -> URL {
        guard let url = URL(string: Self.base + path) else { throw ImportError.invalidID(path) }
        return url
    }

    /// Una risposta aperta. Il permesso parte solo verso il servizio: un indirizzo che porta altrove non si segue.
    private func get(_ url: URL) async throws -> [String: Any] {
        guard url.scheme == "https", url.host == Self.host else { throw ImportError.shapeChanged("a page link points outside the service") }
        var refreshed = false, force = false
        var waits = 0
        while true {
            try await pacer.wait()
            let token = try await tokens.accessToken(forceRefresh: force)
            force = false
            let (data, response) = try await http.get(url, identity: identity, headers: ["Authorization": "Bearer \(token)"])
            let object = JSON.dict(JSON.parse(data))
            switch response.statusCode {
            case 200..<300:
                guard let object else { throw ImportError.shapeChanged("the answer is not a JSON object") }
                return object
            case 401:
                // il permesso è scaduto a metà: si rinnova una volta
                guard !refreshed else { throw ImportError.unauthorized }
                refreshed = true; force = true
            case 403:
                throw ImportError.forbidden(JSON.text(JSON.dict(object?["error"])?["message"]) ?? "The account or the app is not allowed to read this.")
            case 404:
                throw ImportError.notFound
            case 429:
                // il servizio dice quanti secondi aspettare
                let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmed) } ?? 2
                guard waits < 3, wait <= Self.maxRetryAfter else { throw ImportError.rateLimited(retryAfter: wait) }
                waits += 1
                try await clock.sleep(max(wait, 0))
            default:
                throw ImportError.http(status: response.statusCode, url: url.absoluteString)
            }
        }
    }

    /// Tutte le pagine di una lista, seguendo `next`.
    private func paged(_ first: URL, inside container: String? = nil) async throws -> [[String: Any]] {
        var all: [[String: Any]] = []
        var seen: Set<URL> = []
        var next: URL? = first
        while let url = next, seen.count < Self.maxPages, seen.insert(url).inserted {
            var page = try await get(url)
            if let container { page = JSON.dict(page[container]) ?? [:] }
            all += JSON.dicts(page["items"])
            next = JSON.text(page["next"]).flatMap { URL(string: $0) }
        }
        return all
    }

    /// I brani di una playlist. L'indirizzo è cambiato da `/tracks` a `/items`: si prova il nuovo, e se non c'è, il vecchio.
    private func playlistEntries(id: String) async throws -> [[String: Any]] {
        let query = "?limit=\(Self.pageSize)&offset=0"
        if !usesOlderItemsPath {
            do {
                return try await paged(try url("/playlists/\(id)/items" + query))
            } catch ImportError.notFound {
                let entries = try await paged(try url("/playlists/\(id)/tracks" + query))
                usesOlderItemsPath = true
                return entries
            }
        }
        return try await paged(try url("/playlists/\(id)/tracks" + query))
    }

    // MARK: Forme

    static func checked(_ id: String) throws -> String {
        let value = id.trimmed
        guard !value.isEmpty, value.count <= 64, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { throw ImportError.invalidID(id) }
        return value
    }

    static func summary(_ entry: [String: Any]) -> PlaylistSummary? {
        guard let id = JSON.text(entry["id"]), let name = JSON.text(entry["name"]) else { return nil }
        // il conteggio sta sotto `items` nella forma nuova e sotto `tracks` in quella di prima
        let count = JSON.int(JSON.dict(entry["items"])?["total"]) ?? JSON.int(JSON.dict(entry["tracks"])?["total"])
        return PlaylistSummary(id: id, name: name, description: JSON.text(entry["description"]),
                               owner: JSON.text(JSON.dict(entry["owner"])?["display_name"]), trackCount: count,
                               isCollaborative: JSON.bool(entry["collaborative"]) == true, artworkURL: artwork(entry["images"]))
            .with(ownerID: JSON.text(JSON.dict(entry["owner"])?["id"]))
    }

    /// La prima figura di un elenco `images` (il servizio mette la più grande per prima).
    static func artwork(_ images: Any?) -> URL? {
        JSON.dicts(images).lazy.compactMap { ImportArtwork.checked(text: JSON.text($0["url"])) }.first
    }

    /// I brani di una lista di voci, e quante non erano canzoni.
    static func tracks(_ entries: [[String: Any]]) -> (items: [ImportedTrack], skipped: Int) {
        var items: [ImportedTrack] = []
        var skipped = 0
        for entry in entries {
            if let track = track(entry) { items.append(track) } else { skipped += 1 }
        }
        return (items, skipped)
    }

    /// Una voce di playlist o di libreria. Il brano sta sotto `item` nella forma nuova e sotto `track` in quella di prima.
    static func track(_ entry: [String: Any]) -> ImportedTrack? {
        guard let raw = JSON.dict(entry["item"]) ?? JSON.dict(entry["track"]), (JSON.text(raw["type"]) ?? "track") == "track",
              let title = JSON.text(raw["name"]) else { return nil }
        let names = JSON.dicts(raw["artists"]).compactMap { JSON.text($0["name"]) }
        var track = ImportedTrack(title: title, artists: names)
        track.album = JSON.text(JSON.dict(raw["album"])?["name"])
        track.durationMs = ImportText.plausibleMs(JSON.int(raw["duration_ms"]))
        // il codice ISRC c'è solo se il servizio lo concede all'app: quando manca resta l'identificativo
        track.isrc = ImportText.isrc(JSON.text(JSON.dict(raw["external_ids"])?["isrc"]))
        track.addedAt = JSON.text(entry["added_at"]).flatMap(ImportDates.parse)
        // un file locale messo in playlist non ha identificativo
        if let id = JSON.text(raw["id"]), JSON.bool(raw["is_local"]) != true {
            track.sourceService = ImportService.spotify
            track.sourceID = id
            track.sourceURL = URL(string: "https://open.spotify.com/track/\(id)")
        }
        return track
    }

    static func album(_ entry: [String: Any]) -> ImportedAlbum? {
        guard let raw = JSON.dict(entry["album"]) ?? JSON.dict(entry["item"]), let title = JSON.text(raw["name"]) else { return nil }
        let id = JSON.text(raw["id"])
        return ImportedAlbum(title: title, artist: JSON.dicts(raw["artists"]).compactMap { JSON.text($0["name"]) }.joined(separator: ", "),
                             trackCount: JSON.int(raw["total_tracks"]), releaseDate: JSON.text(raw["release_date"]),
                             upc: JSON.text(JSON.dict(raw["external_ids"])?["upc"]),
                             addedAt: JSON.text(entry["added_at"]).flatMap(ImportDates.parse),
                             sourceService: id == nil ? nil : ImportService.spotify, sourceID: id,
                             sourceURL: id.flatMap { URL(string: "https://open.spotify.com/album/\($0)") })
    }
}

extension SpotifyWebAPI.PlaylistSummary {
    func with(ownerID: String?) -> Self {
        var copy = self
        copy.ownerID = ownerID
        return copy
    }
}
