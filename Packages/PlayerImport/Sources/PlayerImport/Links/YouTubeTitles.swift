import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// I titoli dei brani delle playlist di Takeout, che portano solo le sigle dei video. Niente pagine lette di nascosto:
/// prima i brani della libreria dello stesso archivio (lì il titolo c'è), poi le API documentate di YouTube con una
/// chiave della persona (`videos.list`, cinquanta sigle per richiesta), e senza chiave l'oEmbed pubblico (nel registro
/// di oembed.com, non nella documentazione delle API di Google), un video alla volta.
/// Un video privato o tolto resta senza titolo: il confronto lo conta fra i mancanti.
public actor YouTubeTitles {
    static let dataHost = "www.googleapis.com"
    static let oembedHost = "www.youtube.com"
    static let batch = 50

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let apiKey: String?
    private let pacer: RequestPacer
    private let clock: ImportClock

    /// - Parameter apiKey: una chiave delle YouTube Data API v3 (facoltativa). Senza, una richiesta oEmbed per video.
    public init(http: any HTTPClient = URLSessionHTTPClient(), identity: ClientIdentity, apiKey: String? = nil, clock: ImportClock = .system) {
        self.http = http; self.identity = identity
        self.apiKey = apiKey?.trimmed.nilIfEmpty
        self.clock = clock
        pacer = RequestPacer(perSecond: apiKey == nil ? 4 : 5, clock: clock)
    }

    /// Le sigle dei brani della libreria di Takeout, con il loro titolo: valgono anche per le playlist.
    public static func library(in bundle: ImportBundle) -> [String: ImportedTrack] {
        var known: [String: ImportedTrack] = [:]
        for collection in bundle.collections where collection.origin == ImportOrigin.youtubeTakeout {
            for track in collection.items where track.sourceService == ImportService.youtube && !track.title.trimmed.isEmpty {
                if let id = track.sourceID, known[id] == nil { known[id] = track }
            }
        }
        return known
    }

    /// Quante voci senza titolo ha il pacco.
    public static func untitledCount(in bundle: ImportBundle) -> Int {
        bundle.collections.reduce(0) { $0 + $1.items.filter(Self.needsTitle).count }
    }

    static func needsTitle(_ track: ImportedTrack) -> Bool {
        track.title.trimmed.isEmpty && track.sourceService == ImportService.youtube && track.sourceID != nil
    }

    /// Mette i titoli dove mancano. `progress` riceve quanti video sono stati cercati e quanti in tutto.
    public func fill(_ bundle: ImportBundle, library: [String: ImportedTrack] = [:],
                     progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> ImportBundle {
        var out = bundle
        // prima la libreria, poi la rete per quello che resta, ogni sigla una volta sola
        var wanted: [String] = []
        var seen: Set<String> = []
        for collection in bundle.collections {
            for track in collection.items where Self.needsTitle(track) {
                let id = track.sourceID!
                if library[id] == nil, seen.insert(id).inserted { wanted.append(id) }
            }
        }
        var found = library
        var unresolved = 0
        var stoppedAt: Int?
        progress?(0, wanted.count)
        if let apiKey {
            var done = 0
            for start in stride(from: 0, to: wanted.count, by: Self.batch) {
                try Task.checkCancellation()
                let ids = Array(wanted[start..<min(start + Self.batch, wanted.count)])
                for (id, track) in try await videos(ids, key: apiKey) { found[id] = track }
                done += ids.count
                progress?(done, wanted.count)
            }
        } else {
            for (index, id) in wanted.enumerated() {
                try Task.checkCancellation()
                do {
                    if let track = try await oembed(id) { found[id] = track }
                } catch ImportError.rateLimited {
                    // YouTube ha smesso di rispondere: si tiene quello che c'è e lo si dice
                    stoppedAt = index
                    break
                }
                progress?(index + 1, wanted.count)
            }
        }
        for c in out.collections.indices {
            for i in out.collections[c].items.indices where Self.needsTitle(out.collections[c].items[i]) {
                let original = out.collections[c].items[i]
                guard var known = found[original.sourceID!] else { unresolved += 1; continue }
                known.addedAt = original.addedAt ?? known.addedAt
                known.sourceService = original.sourceService; known.sourceID = original.sourceID; known.sourceURL = original.sourceURL
                out.collections[c].items[i] = known
            }
        }
        if let stoppedAt {
            out.warnings.append("YouTube stopped answering after \(stoppedAt) of \(wanted.count) videos, so the rest were left out. Import again later to add them.")
        } else if unresolved > 0 {
            out.warnings.append(unresolved == 1 ? "1 YouTube video is private or was removed, so its title couldn't be found."
                                                : "\(unresolved) YouTube videos are private or were removed, so their titles couldn't be found.")
        }
        return out
    }

    // MARK: Rete

    /// `videos.list` con la chiave: titolo, canale e durata, fino a cinquanta per volta.
    private func videos(_ ids: [String], key: String) async throws -> [String: ImportedTrack] {
        var components = URLComponents(string: "https://\(Self.dataHost)/youtube/v3/videos")!
        components.queryItems = [.init(name: "part", value: "snippet,contentDetails"), .init(name: "id", value: ids.joined(separator: ",")),
                                 .init(name: "maxResults", value: String(Self.batch)), .init(name: "key", value: key)]
        guard let url = components.url else { throw ImportError.invalidID(ids.joined(separator: ",")) }
        try await pacer.wait()
        let (data, response) = try await http.get(url, identity: identity)
        switch response.statusCode {
        case 200..<300: break
        case 400, 401, 403:
            let message = JSON.text(JSON.dict(JSON.dict(JSON.parse(data))?["error"])?["message"]) ?? "The YouTube API key was refused."
            throw ImportError.forbidden(message)
        case 429: throw ImportError.rateLimited(retryAfter: nil)
        default: throw ImportError.http(status: response.statusCode, url: "https://\(Self.dataHost)/youtube/v3/videos")
        }
        var out: [String: ImportedTrack] = [:]
        for entry in JSON.dicts(JSON.dict(JSON.parse(data))?["items"]) {
            guard let id = JSON.text(entry["id"]), let snippet = JSON.dict(entry["snippet"]),
                  var track = Self.track(title: JSON.text(snippet["title"]), channel: JSON.text(snippet["channelTitle"])) else { continue }
            track.durationMs = JSON.text(JSON.dict(entry["contentDetails"])?["duration"]).flatMap(Self.isoDurationMs)
            out[id] = track
        }
        return out
    }

    /// L'oEmbed pubblico di YouTube: titolo e nome del canale. 401 e 404 vogliono dire privato o tolto.
    private func oembed(_ id: String) async throws -> ImportedTrack? {
        var components = URLComponents(string: "https://\(Self.oembedHost)/oembed")!
        components.queryItems = [.init(name: "url", value: "https://www.youtube.com/watch?v=\(id)"), .init(name: "format", value: "json")]
        guard let url = components.url else { return nil }
        var waits = 0
        while true {
            try await pacer.wait()
            let (data, response) = try await http.get(url, identity: identity)
            switch response.statusCode {
            case 200..<300:
                let object = JSON.dict(JSON.parse(data))
                return Self.track(title: JSON.text(object?["title"]), channel: JSON.text(object?["author_name"]))
            case 400, 401, 403, 404:
                return nil
            case 429 where waits < 3:
                waits += 1
                try await clock.sleep(TimeInterval(2 * waits))
            case 429:
                throw ImportError.rateLimited(retryAfter: nil)
            default:
                throw ImportError.http(status: response.statusCode, url: "https://\(Self.oembedHost)/oembed")
            }
        }
    }

    // MARK: Forme

    /// Dal titolo del video e dal canale, titolo e artista. I canali «Artista - Topic» di YouTube Music danno il
    /// titolo pulito; per i video ufficiali si separa «Artista - Titolo» e si tolgono le etichette del video.
    static func track(title rawTitle: String?, channel rawChannel: String?) -> ImportedTrack? {
        guard let rawTitle = rawTitle?.trimmed.nilIfEmpty else { return nil }
        var channel = (rawChannel ?? "").trimmed
        let topic = channel.hasSuffix(" - Topic")
        if topic { channel = String(channel.dropLast(" - Topic".count)).trimmed }
        var title = rawTitle
        var artist = channel
        if !topic, let split = ImportText.splitDash(rawTitle) {
            artist = split.artist; title = split.title
        }
        if !topic {
            if artist.hasSuffix("VEVO") { artist = String(artist.dropLast(4)).trimmed }
            title = videoLabelsRemoved(title)
        }
        return ImportedTrack(title: title, artist: artist)
    }

    private static let videoLabels = ["official music video", "official video", "official audio", "official lyric video", "lyric video",
                                      "lyrics", "audio", "visualizer", "official visualizer", "hd", "4k", "video oficial", "videoclip"]

    static func videoLabelsRemoved(_ title: String) -> String {
        var out = title
        for (open, close) in [("(", ")"), ("[", "]")] {
            var search = out.startIndex
            while let start = out.range(of: open, range: search..<out.endIndex), let end = out.range(of: close, range: start.upperBound..<out.endIndex) {
                let inside = String(out[start.upperBound..<end.lowerBound]).trimmed.lowercased()
                if videoLabels.contains(inside) || (inside.contains("official") && ["video", "audio", "visualizer"].contains { inside.contains($0) }) {
                    out.removeSubrange(start.lowerBound..<end.upperBound)
                    search = start.lowerBound < out.endIndex ? start.lowerBound : out.endIndex
                } else {
                    search = end.upperBound
                }
            }
        }
        return out.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// `PT3M45S` in millisecondi.
    static func isoDurationMs(_ text: String) -> Int? {
        guard text.hasPrefix("PT") else { return nil }
        var total = 0.0, number = ""
        for char in text.dropFirst(2) {
            if char.isNumber || char == "." { number.append(char); continue }
            guard let value = Double(number) else { return nil }
            switch char {
            case "H": total += value * 3600
            case "M": total += value * 60
            case "S": total += value
            default: return nil
            }
            number = ""
        }
        return ImportText.plausibleMs(total * 1000)
    }
}
