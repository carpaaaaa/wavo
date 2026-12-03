import Foundation

/// Chi legge la libreria di Spotify per l'importazione: con le API pubbliche (`SpotifyWebAPI`, app registrata) o
/// dalla pagina del lettore web con l'accesso fatto lì (`SpotifyWebLibrary`). L'importazione non sa quale ha davanti.
public protocol SpotifyLibraryReading: Sendable {
    func overview() async throws -> SpotifyWebAPI.Overview
    func playlist(_ summary: SpotifyWebAPI.PlaylistSummary) async throws -> ImportBundle
    func likedSongs() async throws -> ImportBundle
    func savedAlbums() async throws -> ImportBundle
    func followedArtists() async throws -> ImportBundle
}

extension SpotifyWebAPI: SpotifyLibraryReading {}

/// Chi sa rifare, dentro la pagina del lettore web di Spotify e con il suo permesso, una delle richieste che il
/// lettore fa da sé (`libraryV3`, `fetchPlaylist`, `fetchLibraryTracks`). Qui non si sa niente di viste web.
public protocol SpotifyWebQuerying: Sendable {
    /// `patch` sono le variabili da cambiare rispetto alla richiesta vista (`uri`, `offset`, `limit`…), in JSON.
    /// `teach` è la pagina del lettore da aprire se quella richiesta non si è ancora vista (il lettore la fa aprendola).
    /// Torna il JSON com'è. Un accesso mancante è `ImportError.unauthorized`.
    func query(operation: String, patch: String, teach: String?) async throws -> Data
}

/// La libreria di Spotify letta dalla pagina del lettore web, con l'accesso che la persona ha fatto lì.
///
/// Le API pubbliche rifiutano il permesso del lettore (rispondono «troppe richieste» anche alla prima): qui si
/// chiedono invece le stesse cose che chiede il lettore quando si apre la Libreria, una playlist o i brani piaciuti,
/// pagina dopo pagina. Le risposte si leggono cercando i pezzi per tipo (`__typename`: `Playlist`, `Track`,
/// `Album`, `Artist`) dovunque stiano, così un riordino dei contenitori non rompe la lettura.
public actor SpotifyWebLibrary: SpotifyLibraryReading {
    static let pageSize = 50
    static let maxPages = 400
    /// Quante richieste di conteggio insieme, per non mettere fretta al lettore.
    static let parallel = 4

    private let transport: any SpotifyWebQuerying
    private var library: Library?

    public init(transport: any SpotifyWebQuerying) {
        self.transport = transport
    }

    /// Quello che c'è nella Libreria, letto una volta.
    struct Library: Sendable {
        var playlists: [SpotifyWebAPI.PlaylistSummary] = []
        var likedCount = 0
        var albums: [ImportedAlbum] = []
        var artists: [ImportedArtist] = []
    }

    // MARK: Letture

    public func overview() async throws -> SpotifyWebAPI.Overview {
        let library = try await readLibrary()
        // la Libreria non dice quanti brani ha ogni playlist: lo si chiede, una pagina da un brano ciascuna
        var counted = library.playlists
        var start = 0
        // la prima da sola: insegna al lettore la richiesta (apre la pagina della playlist), poi le altre a gruppi
        if let first = counted.first {
            let data = try? await transport.query(operation: "fetchPlaylist", patch: Self.patch(["uri": "spotify:playlist:" + first.id, "offset": 0, "limit": 1]),
                                                  teach: "/playlist/" + first.id)
            counted[0].trackCount = data.flatMap { Self.totalCount(in: JSON.parse($0)) }
            start = 1
        }
        while start < counted.count {
            let end = min(start + Self.parallel, counted.count)
            let counts = try await withThrowingTaskGroup(of: (Int, Int?).self) { group in
                for index in start..<end {
                    let uri = "spotify:playlist:" + counted[index].id
                    let teach = "/playlist/" + counted[index].id
                    group.addTask { [transport] in
                        let data = try? await transport.query(operation: "fetchPlaylist", patch: Self.patch(["uri": uri, "offset": 0, "limit": 1]), teach: teach)
                        return (index, data.flatMap { Self.totalCount(in: JSON.parse($0)) })
                    }
                }
                var out: [(Int, Int?)] = []
                for try await pair in group { out.append(pair) }
                return out
            }
            for (index, count) in counts { counted[index].trackCount = count }
            start = end
        }
        return SpotifyWebAPI.Overview(likedCount: library.likedCount, playlists: counted, albumCount: library.albums.count,
                                      artistCount: library.artists.count, userID: nil, readsEveryPlaylist: true)
    }

    public func playlist(_ summary: SpotifyWebAPI.PlaylistSummary) async throws -> ImportBundle {
        let uri = "spotify:playlist:" + summary.id
        let (items, skipped) = try await pages(operation: "fetchPlaylist", base: ["uri": uri], teach: "/playlist/" + summary.id)
        var bundle = ImportBundle()
        bundle.collections.append(ImportedCollection(name: summary.name, kind: .playlist, description: summary.description, items: items,
                                                     origin: ImportOrigin.spotifyAPI, declaredCount: summary.trackCount,
                                                     sourceURL: URL(string: "https://open.spotify.com/playlist/\(summary.id)"),
                                                     artworkURL: summary.artworkURL))
        if skipped > 0 { bundle.warnings.append("\(summary.name): \(skipped) entries that are not songs (episodes or removed items) were skipped.") }
        return bundle
    }

    public func likedSongs() async throws -> ImportBundle {
        let (items, skipped) = try await pages(operation: "fetchLibraryTracks", base: [:], teach: "/collection/tracks")
        var bundle = ImportBundle()
        if !items.isEmpty {
            bundle.collections.append(ImportedCollection(name: "Liked Songs", kind: .liked, items: items, origin: ImportOrigin.spotifyAPI))
        }
        if skipped > 0 { bundle.warnings.append("Liked Songs: \(skipped) entries that are not songs were skipped.") }
        return bundle
    }

    public func savedAlbums() async throws -> ImportBundle {
        let albums = try await readLibrary().albums
        guard !albums.isEmpty else { return ImportBundle() }
        return ImportBundle(collections: [ImportedCollection(name: "Saved Albums", kind: .albums, albums: albums, origin: ImportOrigin.spotifyAPI)])
    }

    public func followedArtists() async throws -> ImportBundle {
        let artists = try await readLibrary().artists
        guard !artists.isEmpty else { return ImportBundle() }
        return ImportBundle(collections: [ImportedCollection(name: "Followed Artists", kind: .artists, artists: artists, origin: ImportOrigin.spotifyAPI)])
    }

    // MARK: Pagine

    private func readLibrary() async throws -> Library {
        if let library { return library }
        var read = Library()
        var seen: Set<String> = []
        var offset = 0
        for _ in 0..<Self.maxPages {
            let data = try await transport.query(operation: "libraryV3",
                                                 patch: Self.patch(["offset": offset, "limit": Self.pageSize, "flatten": true]), teach: "/")
            let page = JSON.parse(data)
            let entries = Self.libraryEntries(in: page)
            for entry in entries where seen.insert(entry.uri).inserted {
                switch entry.kind {
                case .playlist(let summary): read.playlists.append(summary)
                case .liked(let count): read.likedCount = count
                case .album(let album): read.albums.append(album)
                case .artist(let artist): read.artists.append(artist)
                }
            }
            let total = Self.totalCount(in: page) ?? 0
            offset += Self.pageSize
            if entries.isEmpty || offset >= total { break }
        }
        library = read
        return read
    }

    /// Tutte le pagine di brani di un'operazione, cinquanta per volta, fino al totale che dice la risposta.
    private func pages(operation: String, base: [String: Any], teach: String) async throws -> (items: [ImportedTrack], skipped: Int) {
        var items: [ImportedTrack] = []
        var skipped = 0
        var offset = 0
        var askedAgain = false
        for _ in 0..<Self.maxPages {
            var patch = base
            patch["offset"] = offset
            patch["limit"] = Self.pageSize
            let page = JSON.parse(try await transport.query(operation: operation, patch: Self.patch(patch), teach: teach))
            let read = Self.tracks(in: page)
            let total = Self.totalCount(in: page) ?? 0
            // una pagina vuota prima del totale è un intoppo del lettore, non la fine: la si chiede di nuovo una volta,
            // poi si va avanti. Prima la lettura si fermava lì e la playlist arrivava monca, senza dirlo.
            if read.items.isEmpty && read.skipped == 0 && offset < total && !askedAgain {
                askedAgain = true
                continue
            }
            askedAgain = false
            items += read.items
            skipped += read.skipped
            offset += Self.pageSize
            if offset >= total { break }
        }
        return (items, skipped)
    }

    // MARK: Forme (statiche, per le prove)

    enum EntryKind {
        case playlist(SpotifyWebAPI.PlaylistSummary)
        case liked(Int)
        case album(ImportedAlbum)
        case artist(ImportedArtist)
    }

    struct Entry {
        var uri: String
        var kind: EntryKind
    }

    /// Le voci della Libreria: playlist, «Liked Songs» (col numero), album e artisti. Le cartelle si aprono da sole
    /// chiedendo la Libreria «piatta»; se il lettore non lo sa fare, le playlist dentro le cartelle restano fuori.
    static func libraryEntries(in page: Any?) -> [Entry] {
        objects(ofType: ["Playlist", "PseudoPlaylist", "Album", "Artist"], in: page).compactMap { object in
            guard let uri = JSON.text(object["uri"]), let type = JSON.text(object["__typename"]) else { return nil }
            switch type {
            case "PseudoPlaylist":
                guard uri.hasSuffix(":collection:tracks") || uri.hasSuffix(":collection") else { return nil }
                return Entry(uri: uri, kind: .liked(JSON.int(object["count"]) ?? 0))
            case "Playlist":
                guard uri.hasPrefix("spotify:playlist:"), let name = JSON.text(object["name"])?.trimmed.nilIfEmpty else { return nil }
                let id = String(uri.dropFirst("spotify:playlist:".count))
                let owner = JSON.dict(JSON.dict(object["ownerV2"])?["data"])
                return Entry(uri: uri, kind: .playlist(SpotifyWebAPI.PlaylistSummary(
                    id: id, name: name, description: JSON.text(object["description"])?.trimmed.nilIfEmpty,
                    owner: JSON.text(owner?["name"]), trackCount: nil, isCollaborative: false, artworkURL: image(object["images"]))))
            case "Album":
                guard let title = JSON.text(object["name"])?.trimmed.nilIfEmpty else { return nil }
                let artist = names(object["artists"]).joined(separator: ", ")
                let id = uri.components(separatedBy: ":").last
                return Entry(uri: uri, kind: .album(ImportedAlbum(title: title, artist: artist, sourceService: ImportService.spotify, sourceID: id,
                                                                  sourceURL: id.flatMap { URL(string: "https://open.spotify.com/album/\($0)") })))
            case "Artist":
                guard let name = JSON.text(JSON.dict(object["profile"])?["name"])?.trimmed.nilIfEmpty else { return nil }
                let id = uri.components(separatedBy: ":").last
                return Entry(uri: uri, kind: .artist(ImportedArtist(name: name, sourceService: ImportService.spotify, sourceID: id,
                                                                    sourceURL: id.flatMap { URL(string: "https://open.spotify.com/artist/\($0)") })))
            default:
                return nil
            }
        }
    }

    /// I brani di una pagina (di playlist o dei piaciuti), e quante voci non erano brani (episodi, voci tolte).
    static func tracks(in page: Any?) -> (items: [ImportedTrack], skipped: Int) {
        var items: [ImportedTrack] = []
        var skipped = 0
        for wrapper in objects(ofType: ["TrackResponseWrapper", "EpisodeResponseWrapper", "NotFound", "RestrictedContent", "UnknownTypeResponseWrapper"], in: page) {
            guard JSON.text(wrapper["__typename"]) == "TrackResponseWrapper", let track = track(JSON.dict(wrapper["data"])) else { skipped += 1; continue }
            items.append(track)
        }
        // i piaciuti possono stare in un'altra busta: se non ce n'è, si prendono i brani direttamente
        if items.isEmpty, skipped == 0 {
            items = objects(ofType: ["Track"], in: page).compactMap(track)
        }
        return (items, skipped)
    }

    static func track(_ data: [String: Any]?) -> ImportedTrack? {
        guard let data, JSON.text(data["__typename"]) == "Track", let title = JSON.text(data["name"])?.trimmed.nilIfEmpty else { return nil }
        let artists = names(data["artists"])
        guard !artists.isEmpty else { return nil }
        let album = JSON.text(JSON.dict(data["albumOfTrack"])?["name"])?.trimmed.nilIfEmpty
        let duration = JSON.int(JSON.dict(data["trackDuration"])?["totalMilliseconds"]) ?? JSON.int(JSON.dict(data["duration"])?["totalMilliseconds"])
        let id = JSON.text(data["uri"])?.components(separatedBy: ":").last
        return ImportedTrack(title: title, artists: artists, album: album, durationMs: duration, sourceService: ImportService.spotify, sourceID: id,
                             sourceURL: id.flatMap { URL(string: "https://open.spotify.com/track/\($0)") })
    }

    /// Il totale che la risposta dichiara (`totalCount`), il primo che si incontra.
    static func totalCount(in page: Any?) -> Int? {
        if let dict = page as? [String: Any] {
            if let count = JSON.int(dict["totalCount"]) { return count }
            for key in dict.keys.sorted() { if let found = totalCount(in: dict[key]) { return found } }
        } else if let array = page as? [Any] {
            for value in array { if let found = totalCount(in: value) { return found } }
        }
        return nil
    }

    /// Gli oggetti con uno dei `__typename` dati, in ordine; dentro uno trovato non si scende.
    static func objects(ofType types: Set<String>, in node: Any?) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func visit(_ node: Any?) {
            if let dict = node as? [String: Any] {
                if let type = JSON.text(dict["__typename"]), types.contains(type) { out.append(dict); return }
                for key in dict.keys.sorted() { visit(dict[key]) }
            } else if let array = node as? [Any] {
                array.forEach(visit)
            }
        }
        visit(node)
        return out
    }

    /// I nomi in `{"items":[{"profile":{"name":…}}]}`.
    private static func names(_ list: Any?) -> [String] {
        ((JSON.dict(list)?["items"] as? [Any]) ?? []).compactMap { JSON.text(JSON.dict(JSON.dict($0)?["profile"])?["name"])?.trimmed.nilIfEmpty }
    }

    /// L'immagine più grande in `{"items":[{"sources":[{"url":…,"width":…}]}]}`.
    private static func image(_ images: Any?) -> URL? {
        let sources = ((JSON.dict(images)?["items"] as? [Any]) ?? []).flatMap { (JSON.dict($0)?["sources"] as? [Any]) ?? [] }
        let sorted = sources.compactMap(JSON.dict).sorted { (JSON.int($0["width"]) ?? 0) > (JSON.int($1["width"]) ?? 0) }
        for source in sorted { if let url = ImportArtwork.checked(text: JSON.text(source["url"])) { return url } }
        return nil
    }

    static func patch(_ values: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
