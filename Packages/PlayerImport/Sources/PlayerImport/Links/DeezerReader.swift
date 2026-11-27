import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Deezer dalle sue API pubbliche e ufficiali: playlist, album, artisti e profili pubblici si leggono senza chiavi.
/// Quello che è privato risponde con un errore, e lì ci si ferma.
public struct DeezerReader: Sendable {
    /// Una playlist nell'elenco di un profilo, prima di leggerne i brani.
    public struct PlaylistSummary: Sendable, Hashable {
        public var id: String
        public var title: String
        public var trackCount: Int?
        /// La playlist dei brani preferiti della persona.
        public var isLovedTracks: Bool
        public var creator: String?
        public var artworkURL: URL?
    }

    static let base = "https://api.deezer.com"
    static let host = "api.deezer.com"
    /// Il servizio concede cinquanta richieste ogni cinque secondi: otto al secondo restano sotto.
    static let requestsPerSecond = 8.0
    /// Quanto si aspetta quando dice che la quota è finita.
    static let quotaWait: TimeInterval = 5
    /// Un tetto alle pagine, perché una risposta sbagliata non faccia girare in tondo.
    static let maxPages = 500

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let clock: ImportClock
    private let pacer: RequestPacer
    private let pageSize: Int

    public init(http: any HTTPClient, identity: ClientIdentity, clock: ImportClock = .system, pageSize: Int = 100) {
        self.http = http; self.identity = identity; self.clock = clock
        self.pageSize = max(1, min(pageSize, 100))
        pacer = RequestPacer(perSecond: Self.requestsPerSecond, clock: clock)
    }

    // MARK: Letture

    public func playlist(id: String) async throws -> ImportedCollection {
        let id = try Self.numeric(id)
        let meta = try await object(try url("/playlist/\(id)"))
        let declared = JSON.int(meta["nb_tracks"])
        var raw = JSON.dicts(JSON.dict(meta["tracks"])?["data"])
        // la risposta porta già i brani, ma non tutti quando sono tanti: allora si sfogliano le pagine
        if raw.count < (declared ?? 0) || (declared == nil && raw.isEmpty) {
            raw = try await pages(try url("/playlist/\(id)/tracks", query: [("index", "0"), ("limit", String(pageSize))]))
        }
        let items = raw.compactMap { Self.track($0) }
        var collection = ImportedCollection(name: JSON.text(meta["title"]) ?? "Playlist",
                                            kind: JSON.bool(meta["is_loved_track"]) == true ? .liked : .playlist,
                                            description: JSON.text(meta["description"]), items: items, origin: ImportOrigin.deezerAPI,
                                            declaredCount: declared, sourceURL: URL(string: "https://www.deezer.com/playlist/\(id)"),
                                            artworkURL: Self.artwork(meta, "picture"))
        if let declared, items.count < declared { collection.completeness = .partial }
        return collection
    }

    /// Un album: la voce dell'album e, accanto, i suoi brani.
    public func album(id: String) async throws -> ImportedCollection {
        let id = try Self.numeric(id)
        let meta = try await object(try url("/album/\(id)"))
        let title = JSON.text(meta["title"]) ?? "Album"
        let artist = JSON.text(JSON.dict(meta["artist"])?["name"]) ?? ""
        let declared = JSON.int(meta["nb_tracks"])
        var raw = JSON.dicts(JSON.dict(meta["tracks"])?["data"])
        if raw.count < (declared ?? 0) {
            raw = try await pages(try url("/album/\(id)/tracks", query: [("index", "0"), ("limit", String(pageSize))]))
        }
        let link = URL(string: "https://www.deezer.com/album/\(id)")
        let entry = ImportedAlbum(title: title, artist: artist, trackCount: declared, releaseDate: JSON.text(meta["release_date"]),
                                  upc: JSON.text(meta["upc"]), sourceService: ImportService.deezer, sourceID: id, sourceURL: link)
        let items = raw.compactMap { Self.track($0, album: title) }
        var collection = ImportedCollection(name: title, kind: .albums, items: items, albums: [entry], origin: ImportOrigin.deezerAPI,
                                            declaredCount: declared, sourceURL: link, artworkURL: Self.artwork(meta, "cover"))
        if let declared, items.count < declared { collection.completeness = .partial }
        return collection
    }

    public func artist(id: String) async throws -> ImportedCollection {
        let id = try Self.numeric(id)
        let meta = try await object(try url("/artist/\(id)"))
        guard let name = JSON.text(meta["name"]) else { throw ImportError.shapeChanged("artist without a name") }
        let link = URL(string: "https://www.deezer.com/artist/\(id)")
        let entry = ImportedArtist(name: name, sourceService: ImportService.deezer, sourceID: id, sourceURL: link)
        return ImportedCollection(name: name, kind: .artists, artists: [entry], origin: ImportOrigin.deezerAPI, sourceURL: link)
    }

    /// Un brano solo, con tutto quello che la scheda completa porta (codice ISRC e tutti gli artisti).
    public func track(id: String) async throws -> ImportedTrack {
        let id = try Self.numeric(id)
        let meta = try await object(try url("/track/\(id)"))
        guard let track = Self.track(meta) else { throw ImportError.shapeChanged("track without a title") }
        return track
    }

    /// Le playlist pubbliche di un profilo.
    public func playlists(ofUser id: String) async throws -> [PlaylistSummary] {
        let id = try Self.numeric(id)
        let raw = try await pages(try url("/user/\(id)/playlists", query: [("index", "0"), ("limit", String(pageSize))]))
        return raw.compactMap { entry in
            guard let id = JSON.id(entry["id"]), let title = JSON.text(entry["title"]) else { return nil }
            return PlaylistSummary(id: id, title: title, trackCount: JSON.int(entry["nb_tracks"]),
                                   isLovedTracks: JSON.bool(entry["is_loved_track"]) == true,
                                   creator: JSON.text(JSON.dict(entry["creator"])?["name"]), artworkURL: Self.artwork(entry, "picture"))
        }
    }

    /// Tutto quello che un profilo mostra in pubblico. Una playlist che non si legge diventa un avviso, non ferma le altre.
    public func user(id: String) async throws -> ImportBundle {
        var bundle = ImportBundle()
        for summary in try await playlists(ofUser: id) {
            do {
                let collection = try await playlist(id: summary.id)
                bundle.collections.append(collection)
                if collection.completeness == .partial {
                    bundle.warnings.append("\(collection.name): only \(collection.items.count) of \(collection.declaredCount ?? 0) tracks could be read.")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                bundle.warnings.append("\(summary.title): could not be read (\(error.localizedDescription))")
            }
        }
        if bundle.collections.isEmpty, bundle.warnings.isEmpty { bundle.warnings.append("This profile shows no public playlists.") }
        return bundle
    }

    // MARK: Rete

    private func url(_ path: String, query: [(String, String)] = []) throws -> URL {
        var components = URLComponents(string: Self.base + path)
        if !query.isEmpty { components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = components?.url else { throw ImportError.invalidID(path) }
        return url
    }

    /// Una risposta, già aperta. Il servizio scrive gli errori dentro una risposta 200: vanno cercati lì.
    private func object(_ url: URL) async throws -> [String: Any] {
        var retried = false
        while true {
            try await pacer.wait()
            let (data, response) = try await http.get(url, identity: identity)
            guard (200..<300).contains(response.statusCode) else {
                if response.statusCode == 404 { throw ImportError.notFound }
                if response.statusCode == 429 { throw ImportError.rateLimited(retryAfter: nil) }
                throw ImportError.http(status: response.statusCode, url: url.absoluteString)
            }
            guard let object = JSON.dict(JSON.parse(data)) else { throw ImportError.shapeChanged("the answer is not a JSON object") }
            guard let failure = JSON.dict(object["error"]) else { return object }
            let code = JSON.int(failure["code"])
            // quota finita o servizio occupato: si aspetta e si riprova una volta sola
            if code == 4 || code == 700, !retried {
                retried = true
                try await clock.sleep(Self.quotaWait)
                continue
            }
            switch code {
            case 4: throw ImportError.rateLimited(retryAfter: Self.quotaWait)
            case 800: throw ImportError.notFound
            case 200, 300: throw ImportError.notPublic
            default: throw ImportError.service(name: "Deezer", code: code, message: JSON.text(failure["message"]) ?? "unknown error")
            }
        }
    }

    /// Tutte le pagine di una lista, seguendo `next` finché c'è. Si segue solo se resta sullo stesso servizio.
    private func pages(_ first: URL) async throws -> [[String: Any]] {
        var all: [[String: Any]] = []
        var seen: Set<URL> = []
        var next: URL? = first
        while let url = next, seen.count < Self.maxPages, seen.insert(url).inserted {
            let page = try await object(url)
            all += JSON.dicts(page["data"])
            next = JSON.text(page["next"]).flatMap { URL(string: $0) }.flatMap { $0.scheme == "https" && $0.host == Self.host ? $0 : nil }
        }
        return all
    }

    // MARK: Forme

    /// La figura grande di una playlist (`picture_xl`) o di un album (`cover_xl`), poi le più piccole.
    static func artwork(_ entry: [String: Any], _ field: String) -> URL? {
        for size in ["_xl", "_big", "_medium", ""] {
            if let url = ImportArtwork.checked(text: JSON.text(entry[field + size])) { return url }
        }
        return nil
    }

    static func numeric(_ id: String) throws -> String {
        let value = id.trimmed
        guard !value.isEmpty, value.count <= 20, value.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw ImportError.invalidID(id) }
        return value
    }

    static func track(_ entry: [String: Any], album fallbackAlbum: String? = nil) -> ImportedTrack? {
        guard let id = JSON.id(entry["id"]), let title = JSON.text(entry["title"]) else { return nil }
        // la scheda completa elenca tutti gli artisti; nelle liste c'è solo il principale
        var names = JSON.dicts(entry["contributors"]).compactMap { JSON.text($0["name"]) }
        if names.isEmpty, let main = JSON.text(JSON.dict(entry["artist"])?["name"]) { names = [main] }
        var track = ImportedTrack(title: title, artists: names)
        track.album = JSON.text(JSON.dict(entry["album"])?["title"]) ?? fallbackAlbum
        track.durationMs = JSON.int(entry["duration"]).flatMap { ImportText.plausibleMs(Double($0) * 1000) }
        track.isrc = ImportText.isrc(JSON.text(entry["isrc"]))
        track.addedAt = JSON.int(entry["time_add"]).flatMap { $0 > 0 && $0 < 100_000_000_000 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
        track.sourceService = ImportService.deezer
        track.sourceID = id
        track.sourceURL = URL(string: "https://www.deezer.com/track/\(id)")
        return track
    }
}
