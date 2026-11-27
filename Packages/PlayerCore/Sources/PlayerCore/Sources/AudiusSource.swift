import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlayerModels

/// Musica pubblicata dagli artisti stessi su una rete aperta. Prima si chiede a api.audius.co quali nodi rispondono
/// (`data: [indirizzi]`), poi a uno di quelli si cerca e si chiede l'audio. Il nodo si ricorda per un'ora.
///
/// È anche un catalogo suo: `search` dà i suoi brani, con chiave `au:<id>`.
public struct AudiusSource: PlaybackSource {
    public static let discovery = "https://api.audius.co"

    public let id = "audius"
    public let displayName: String

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let hosts: HostMemory

    public init(http: any HTTPClient, identity: ClientIdentity, displayName: String = "Audius",
                now: @escaping @Sendable () -> TimeInterval = Pause.uptime) {
        self.http = PoliteHTTPClient(http)
        self.identity = identity
        self.displayName = displayName
        self.hosts = HostMemory(now: now)
    }

    public func search(_ query: String, limit: Int) async throws -> [Track] {
        try await find(query, limit: limit).compactMap(Self.track)
    }

    public func resolve(_ track: Track) async throws -> Playable? {
        // un brano che viene da qui porta già il suo identificativo: non serve cercarlo
        if let own = track.refs[id] ?? (track.key.hasPrefix("au:") ? String(track.key.dropFirst(3)) : nil) {
            return try await playable(reference: own, track: track)
        }
        let hits = try await find(SourceMatch.query(for: track), limit: 10)
        let match = SourceMatch.pick(for: track, among: hits.filter(\.isPlayable)) { item in
            TrackMatcher.Candidate(title: item.title ?? "", artist: item.user?.name ?? "", durationMs: item.duration?.int.map { $0 * 1000 },
                                   isrc: item.isrc)
        }
        guard let match, let own = match.id?.string else { return nil }
        guard let url = await streamURL(own) else { return nil }
        return Playable(url: url, sourceID: id, durationMs: match.duration?.int.map { $0 * 1000 }, mime: "audio/mpeg")
    }

    public func reference(for playable: Playable) -> String? {
        // …/v1/tracks/<id>/stream
        let parts = playable.url.pathComponents
        guard let i = parts.firstIndex(of: "tracks"), i + 2 < parts.count, parts[i + 2] == "stream" else { return nil }
        return parts[i + 1]
    }

    public func playable(reference: String, track: Track) async throws -> Playable? {
        guard let url = await streamURL(reference) else { return nil }
        return Playable(url: url, sourceID: id, durationMs: track.durationMs, mime: "audio/mpeg")
    }

    // MARK: Rete

    /// L'indirizzo dell'audio: il nodo risponde con un rimando al file vero, che il lettore segue da sé.
    private func streamURL(_ trackID: String) async -> URL? {
        guard !trackID.isEmpty, trackID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        let host = await hosts.current(http: http, identity: identity)
        return Web.url("\(host)/v1/tracks/\(trackID)/stream", query: [("app_name", identity.name)])
    }

    private func find(_ query: String, limit: Int) async throws -> [Item] {
        let host = await hosts.current(http: http, identity: identity)
        guard let url = Web.url("\(host)/v1/tracks/search", query: [("query", query), ("app_name", identity.name), ("limit", String(limit))]) else {
            throw HTTPError.badURL
        }
        do {
            return try await http.json(Answer.self, from: url, identity: identity).data ?? []
        } catch {
            // il nodo ricordato può essere caduto: la prossima volta se ne chiede un altro
            await hosts.forget()
            throw error
        }
    }

    /// Il nodo a cui parlare, ricordato per un'ora.
    actor HostMemory {
        private var host: String?
        private var since: TimeInterval = 0
        private let now: @Sendable () -> TimeInterval

        init(now: @escaping @Sendable () -> TimeInterval) { self.now = now }

        func current(http: any HTTPClient, identity: ClientIdentity) async -> String {
            if let host, now() - since < 3600 { return host }
            var found = AudiusSource.discovery
            if let url = URL(string: AudiusSource.discovery),
               let list = try? await http.json(Hosts.self, from: url, identity: identity).data,
               let first = list.first(where: { $0.hasPrefix("https://") }) {
                found = first.hasSuffix("/") ? String(first.dropLast()) : first
            }
            host = found
            since = now()
            return found
        }

        func forget() { host = nil }
    }

    // MARK: Dalle risposte ai modelli

    struct Hosts: Decodable { var data: [String]? }
    struct Answer: Decodable { var data: [Item]? }

    struct Item: Decodable {
        var id: Loose?
        var title: String?
        var duration: Loose?
        var isrc: String?
        var artwork: Artwork?
        var user: User?
        var is_streamable: Bool?
        var is_available: Bool?
        var is_delete: Bool?
        var is_stream_gated: Bool?

        /// Si può sentire: non cancellato, non a pagamento, e il nodo dice che l'audio c'è.
        var isPlayable: Bool {
            is_streamable != false && is_available != false && is_delete != true && is_stream_gated != true
        }
    }

    struct User: Decodable {
        var id: Loose?
        var name: String?
    }

    /// Le copertine per misura. Accanto alle misure c'è anche un elenco di nodi di riserva, che qui non serve.
    struct Artwork: Decodable {
        var small: String?
        var medium: String?
        var large: String?

        enum CodingKeys: String, CodingKey {
            case small = "150x150", medium = "480x480", large = "1000x1000"
        }
    }

    static func track(_ item: Item) -> Track? {
        guard item.isPlayable, let id = item.id?.string, let title = item.title, !title.isEmpty else { return nil }
        let artwork = [item.artwork?.large, item.artwork?.medium, item.artwork?.small].lazy.compactMap { $0 }.compactMap { URL(string: $0) }.first
        let artist = item.user?.name ?? ""
        return Track(key: TrackKey.provider("au", id),
                     title: title,
                     artists: artist.isEmpty ? [] : [ArtistRef(name: artist, id: item.user?.id.map { "au:\($0.string)" })],
                     durationMs: item.duration?.int.map { $0 * 1000 },
                     isrc: item.isrc.flatMap { $0.isEmpty ? nil : $0 },
                     artwork: artwork,
                     refs: ["audius": id])
    }
}
