import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// La pagina pubblica di una playlist o di un album di Apple Music. È una pagina fatta per le persone: dentro ha
/// due blocchi di dati (uno per i motori di ricerca, uno per la pagina stessa) e si prende il meglio dei due.
/// Il risultato va sempre riguardato.
public struct AppleMusicPageReader: Sendable {
    private let http: any HTTPClient
    private let identity: ClientIdentity

    public init(http: any HTTPClient, identity: ClientIdentity) {
        self.http = http; self.identity = identity
    }

    public func read(_ link: ParsedLink) async throws -> ImportBundle {
        guard link.service == .appleMusic, link.kind == .playlist || link.kind == .album else {
            throw ImportError.unsupportedLinkKind(service: link.service, kind: link.kind)
        }
        guard link.canonicalURL.host == "music.apple.com", link.canonicalURL.scheme == "https" else { throw ImportError.invalidID(link.id) }
        let (data, response) = try await http.get(link.canonicalURL, identity: identity, accept: "text/html")
        switch response.statusCode {
        case 200..<300: return Self.parse(html: String(decoding: data, as: UTF8.self), kind: link.kind, pageURL: link.canonicalURL)
        case 404: throw ImportError.notFound
        case 429: throw ImportError.rateLimited(retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmed) })
        default: throw ImportError.http(status: response.statusCode, url: link.canonicalURL.absoluteString)
        }
    }

    /// Quello che uno dei due blocchi sa dire.
    private struct Reading {
        var name: String?
        var artist: String?
        var declared: Int?
        var tracks: [ImportedTrack] = []
    }

    /// Legge la pagina. Non lancia: se non trova niente torna un avviso e nessuna raccolta.
    public static func parse(html: String, kind: LinkKind, pageURL: URL?) -> ImportBundle {
        let page = serverData(html, kind: kind)
        let search = linkedData(html, kind: kind)
        // il blocco della pagina ha gli artisti brano per brano; quello per i motori di ricerca no
        let best = !page.tracks.isEmpty ? page : search
        guard !best.tracks.isEmpty else {
            return ImportBundle(warnings: ["The public page of this \(kind.rawValue) could not be read: its shape has changed or it is not public. Import a file instead."])
        }

        let name = page.name ?? search.name ?? (kind == .album ? "Album" : "Playlist")
        let declared = page.declared ?? search.declared
        var collection = ImportedCollection(name: name, kind: kind == .album ? .albums : .playlist, items: best.tracks,
                                            origin: ImportOrigin.applePage, completeness: .bestEffort, declaredCount: declared, sourceURL: pageURL)
        if kind == .album {
            let id = pageURL?.lastPathComponent
            collection.albums = [ImportedAlbum(title: name, artist: page.artist ?? search.artist ?? "", trackCount: declared ?? best.tracks.count,
                                               sourceService: id == nil ? nil : ImportService.itunes, sourceID: id, sourceURL: pageURL)]
        }
        var bundle = ImportBundle()
        if let declared, best.tracks.count < declared {
            collection.completeness = .partial
            bundle.warnings.append("\(name): the public page shows \(best.tracks.count) of \(declared) tracks, so this import is incomplete.")
        }
        if best.tracks.contains(where: { $0.artist.isEmpty }) {
            bundle.warnings.append("\(name): the public page gave no artist for some tracks. They are kept, but will need to be confirmed by hand.")
        }
        bundle.collections.append(collection)
        return bundle
    }

    // MARK: Il blocco della pagina

    private static func serverData(_ html: String, kind: LinkKind) -> Reading {
        var reading = Reading()
        guard let body = HTMLScripts.body(id: "serialized-server-data", in: html), let root = JSON.parse(Data(body.utf8)),
              let holder = JSON.firstDict(in: root, where: { JSON.array($0["sections"]) != nil }) else { return reading }
        let sections = JSON.dicts(holder["sections"])

        // l'intestazione: titolo, quanti brani, e per un album l'artista
        if let header = sections.first(where: { (JSON.text($0["itemKind"]) ?? "").lowercased().contains("header") })
            .flatMap({ JSON.dicts($0["items"]).first }) {
            reading.name = JSON.text(header["title"])
            reading.declared = JSON.int(header["trackCount"])
            reading.artist = JSON.dicts(header["subtitleLinks"]).compactMap { JSON.text($0["title"]) }.joined(separator: ", ").nilIfEmpty
        }

        var lockups = sections.filter { JSON.text($0["itemKind"]) == "trackLockup" }.flatMap { JSON.dicts($0["items"]) }
        if lockups.isEmpty {
            // il nome della sezione è cambiato: si prendono le voci che dicono di essere canzoni
            lockups = sections.flatMap { JSON.dicts($0["items"]) }.filter { JSON.text(JSON.path($0, "contentDescriptor", "kind")) == "song" }
        }
        for entry in lockups {
            guard let title = JSON.text(entry["title"]) else { continue }
            let artist = JSON.text(entry["artistName"])
                ?? JSON.dicts(entry["subtitleLinks"]).compactMap { JSON.text($0["title"]) }.joined(separator: ", ").nilIfEmpty
                ?? (kind == .album ? reading.artist : nil) ?? ""
            var track = ImportedTrack(title: title, artist: artist)
            track.album = kind == .album ? reading.name : JSON.dicts(entry["tertiaryLinks"]).first.flatMap { JSON.text($0["title"]) }
            track.durationMs = ImportText.plausibleMs(JSON.int(entry["duration"]))
            if let id = JSON.id(JSON.path(entry, "contentDescriptor", "identifiers", "storeAdamID")), id.allSatisfy(\.isNumber) {
                track.sourceService = ImportService.itunes
                track.sourceID = id
            }
            track.sourceURL = JSON.text(JSON.path(entry, "contentDescriptor", "url")).flatMap { URL(string: $0) }
            reading.tracks.append(track)
        }
        return reading
    }

    // MARK: Il blocco per i motori di ricerca

    private static func linkedData(_ html: String, kind: LinkKind) -> Reading {
        var reading = Reading()
        let wanted = kind == .album ? "MusicAlbum" : "MusicPlaylist"
        let blocks = HTMLScripts.bodies(type: "application/ld+json", in: html).compactMap { JSON.parse(Data($0.utf8)) }
        guard let object = blocks.lazy.compactMap({ JSON.firstDict(in: $0, depth: 4, where: { JSON.text($0["@type"]) == wanted }) }).first else {
            return reading
        }
        reading.name = JSON.text(object["name"])
        reading.declared = JSON.int(object["numTracks"])
        reading.artist = (JSON.dicts(object["byArtist"]).first ?? JSON.dict(object["byArtist"])).flatMap { JSON.text($0["name"]) }
        for entry in JSON.dicts(object["track"] ?? object["tracks"]) {
            guard let title = JSON.text(entry["name"]) else { continue }
            let own = (JSON.dicts(entry["byArtist"]).first ?? JSON.dict(entry["byArtist"])).flatMap { JSON.text($0["name"]) }
            var track = ImportedTrack(title: title, artist: own ?? (kind == .album ? reading.artist : nil) ?? "")
            track.album = kind == .album ? reading.name : nil
            track.durationMs = JSON.text(entry["duration"]).flatMap(ImportDates.isoDurationMs)
            if let url = JSON.text(entry["url"]).flatMap({ URL(string: $0) }) {
                track.sourceURL = url
                // l'indirizzo di una canzone finisce col suo numero di catalogo
                let id = url.lastPathComponent
                if !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }), url.path.contains("/song/") {
                    track.sourceService = ImportService.itunes
                    track.sourceID = id
                }
            }
            reading.tracks.append(track)
        }
        return reading
    }
}
