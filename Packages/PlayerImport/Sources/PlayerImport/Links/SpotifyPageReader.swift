import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// La pagina pubblica di incorporamento di una playlist o di un album di Spotify: quella che chiunque apre senza
/// accedere. Porta il nome e al massimo cento brani. Si legge solo quello che la pagina mostra.
public struct SpotifyPageReader: Sendable {
    /// Oltre questo numero la pagina tace: una playlist più lunga arriva monca, e lo si dice.
    public static let pageLimit = 100

    private let http: any HTTPClient
    private let identity: ClientIdentity

    public init(http: any HTTPClient, identity: ClientIdentity) {
        self.http = http; self.identity = identity
    }

    public func playlist(id: String) async throws -> ImportBundle {
        try await read(.playlist, id: id)
    }

    public func album(id: String) async throws -> ImportBundle {
        try await read(.album, id: id)
    }

    private func read(_ kind: LinkKind, id: String) async throws -> ImportBundle {
        let id = try SpotifyWebAPI.checked(id)
        guard let url = URL(string: "https://open.spotify.com/embed/\(kind.rawValue)/\(id)") else { throw ImportError.invalidID(id) }
        let (data, response) = try await http.get(url, identity: identity, accept: "text/html")
        switch response.statusCode {
        case 200..<300: return Self.parse(html: String(decoding: data, as: UTF8.self), kind: kind, id: id)
        case 404: throw ImportError.notFound
        case 429: throw ImportError.rateLimited(retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmed) })
        default: throw ImportError.http(status: response.statusCode, url: url.absoluteString)
        }
    }

    /// Legge la pagina. Non lancia: se la forma è cambiata torna un avviso e nessuna raccolta.
    public static func parse(html: String, kind: LinkKind, id: String) -> ImportBundle {
        let changed = ImportBundle(warnings: ["The public page of this \(kind.rawValue) could not be read: its shape has changed. Import a file instead."])
        guard let body = HTMLScripts.body(id: "__NEXT_DATA__", in: html), let root = JSON.parse(Data(body.utf8)) else { return changed }

        // I dati stanno in un punto preciso; se si sono spostati li si cerca lì attorno. La pagina porta anche
        // impostazioni e dati di sessione del suo lettore: quel ramo non si apre e non si usa.
        let page = JSON.path(root, "props", "pageProps")
        let entity = JSON.dict(JSON.path(page, "state", "data", "entity"))
            ?? JSON.firstDict(in: page, skipping: ["settings", "session", "config"]) { JSON.array($0["trackList"]) != nil }
        guard let entity, let list = JSON.array(entity["trackList"]) else {
            if let status = JSON.int(JSON.dict(page)?["status"]), status == 404 || status == 403 {
                return ImportBundle(warnings: ["This \(kind.rawValue) is not public or does not exist."])
            }
            return changed
        }

        let name = JSON.text(entity["name"]) ?? JSON.text(entity["title"]) ?? (kind == .album ? "Album" : "Playlist")
        let owner = JSON.text(entity["subtitle"])
        var items: [ImportedTrack] = []
        var notSongs = 0
        for entry in JSON.dicts(list) {
            let uri = JSON.text(entry["uri"]) ?? ""
            guard (JSON.text(entry["entityType"]) ?? "track") == "track", !uri.hasPrefix("spotify:episode:"),
                  let title = JSON.text(entry["title"]) else { notSongs += 1; continue }
            var track = ImportedTrack(title: title, artists: artistNames(JSON.text(entry["subtitle"]) ?? ""))
            track.durationMs = ImportText.plausibleMs(JSON.int(entry["duration"]))
            if kind == .album { track.album = name }
            if let ref = SourceRef.track(from: uri) {
                track.sourceService = ref.service; track.sourceID = ref.id; track.sourceURL = ref.url
            }
            items.append(track)
        }

        let link = URL(string: "https://open.spotify.com/\(kind.rawValue)/\(id)")
        var collection = ImportedCollection(name: name, kind: kind == .album ? .albums : .playlist, items: items,
                                            origin: ImportOrigin.spotifyPage, completeness: .bestEffort, sourceURL: link)
        if kind == .album {
            collection.albums = [ImportedAlbum(title: name, artist: owner ?? "", trackCount: items.count, sourceService: ImportService.spotify,
                                               sourceID: id, sourceURL: link)]
        }
        var bundle = ImportBundle()
        if list.count >= pageLimit {
            collection.completeness = .partial
            bundle.warnings.append("\(name): the public page shows only the first \(pageLimit) tracks, so this import may be incomplete. Connect your own account or import a file to get everything.")
        }
        if notSongs > 0 { bundle.warnings.append("\(name): \(notSongs) entries that are not songs were skipped.") }
        if items.isEmpty { bundle.warnings.append("\(name): the public page lists no songs.") }
        bundle.collections.append(collection)
        return bundle
    }

    /// La pagina separa gli artisti con virgola e spazio non divisibile: così una virgola dentro un nome resta al suo posto.
    static func artistNames(_ subtitle: String) -> [String] {
        subtitle.components(separatedBy: ",\u{00A0}")
            .map { $0.replacingOccurrences(of: "\u{00A0}", with: " ").trimmed }
            .filter { !$0.isEmpty }
    }
}
