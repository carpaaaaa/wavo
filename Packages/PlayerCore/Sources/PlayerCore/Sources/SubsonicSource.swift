import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlayerModels

/// Un server personale che parla il protocollo Subsonic (o OpenSubsonic): la propria musica, dal proprio computer.
///
/// Ci si presenta a ogni richiesta con nome utente, un sale a caso e `md5(password + sale)`: la password non
/// viaggia mai. Il sale e il suo codice però valgono come una chiave per quel server: gli indirizzi fatti qui non si
/// scrivono nei registri e non si mettono dentro un `Track`, che viene condiviso con altri (per questo le copertine
/// si chiedono a parte, con `coverArtURL`).
public struct SubsonicSource: PlaybackSource {
    public struct Config: Sendable, Equatable {
        public var baseURL: URL
        public var username: String
        public var password: String

        public init(baseURL: URL, username: String, password: String) {
            self.baseURL = baseURL; self.username = username; self.password = password
        }
    }

    public enum Failure: Error, Sendable, Equatable {
        /// Il server ha risposto con un errore suo (40: nome o password sbagliati).
        case server(code: Int, message: String)
        case badResponse
    }

    public static let apiVersion = "1.16.1"

    public let id = "subsonic"
    public let displayName: String

    private let config: Config
    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let salt: @Sendable () -> String

    /// - Parameter salt: da dove viene il sale; di serie dodici cifre esadecimali a caso, nuove a ogni richiesta.
    public init(config: Config, http: any HTTPClient, identity: ClientIdentity, displayName: String = "Subsonic",
                salt: @escaping @Sendable () -> String = SubsonicSource.randomSalt) {
        self.config = config; self.http = http; self.identity = identity; self.displayName = displayName; self.salt = salt
    }

    public static let randomSalt: @Sendable () -> String = {
        let digits = Array("0123456789abcdef")
        return String((0..<12).map { _ in digits[Int.random(in: 0..<16)] })
    }

    /// Vero se il server risponde e le credenziali sono giuste.
    public func ping() async throws -> Bool {
        let answer: Envelope = try await call("ping")
        return answer.response.status == "ok"
    }

    public func search(_ query: String, limit: Int) async throws -> [Track] {
        try await songs(query, limit: limit).compactMap(Self.track)
    }

    public func resolve(_ track: Track) async throws -> Playable? {
        if let own = track.refs[id] { return try await playable(reference: own, track: track) }
        let hits = try await songs(SourceMatch.query(for: track), limit: 10)
        let match = SourceMatch.pick(for: track, among: hits) { song in
            TrackMatcher.Candidate(title: song.title ?? "", artist: song.artist ?? "", album: song.album,
                                   durationMs: song.duration?.int.map { $0 * 1000 }, isrc: song.isrc?.first)
        }
        guard let match, let songID = match.id?.string, let url = address("stream", [("id", songID)]) else { return nil }
        return Playable(url: url, sourceID: id, durationMs: match.duration?.int.map { $0 * 1000 }, mime: match.contentType,
                        loudnessLUFS: nil)
    }

    public func reference(for playable: Playable) -> String? {
        URLComponents(url: playable.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
    }

    public func playable(reference: String, track: Track) async throws -> Playable? {
        guard !reference.isEmpty, let url = address("stream", [("id", reference)]) else { return nil }
        return Playable(url: url, sourceID: id, durationMs: track.durationMs)
    }

    /// L'indirizzo di una copertina, da usare solo qui sul dispositivo: porta le credenziali.
    public func coverArtURL(id coverID: String, size: Int? = nil) -> URL? {
        address("getCoverArt", [("id", coverID), ("size", size.map(String.init))])
    }

    // MARK: Rete

    /// Un indirizzo del server, con le credenziali di quella richiesta.
    func address(_ method: String, _ query: [(String, String?)] = []) -> URL? {
        let salt = salt()
        let auth: [(String, String?)] = [("u", config.username), ("t", MD5.hex(config.password + salt)), ("s", salt),
                                         ("v", Self.apiVersion), ("c", identity.name), ("f", "json")]
        var base = config.baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        return Web.url("\(base)/rest/\(method).view", query: auth + query)
    }

    private func call<T: Decodable>(_ method: String, _ query: [(String, String?)] = []) async throws -> T {
        guard let url = address(method, query) else { throw HTTPError.badURL }
        let (data, response) = try await http.get(url, identity: identity)
        guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode) }
        // gli errori arrivano con stato 200, dentro la busta
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.response.status != "ok" {
            throw Failure.server(code: envelope.response.error?.code ?? 0, message: envelope.response.error?.message ?? "")
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw Failure.badResponse }
    }

    private func songs(_ query: String, limit: Int) async throws -> [Song] {
        let answer: SearchEnvelope = try await call("search3", [("query", query), ("songCount", String(limit)), ("albumCount", "0"), ("artistCount", "0")])
        return answer.response.searchResult3?.song ?? []
    }

    // MARK: Dalle risposte ai modelli

    struct Envelope: Decodable {
        struct Response: Decodable {
            struct Problem: Decodable { var code: Int?; var message: String? }
            var status: String?
            var error: Problem?
        }
        var response: Response

        enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
    }

    struct SearchEnvelope: Decodable {
        struct Response: Decodable {
            struct Result: Decodable { var song: [Song]? }
            var searchResult3: Result?
        }
        var response: Response

        enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
    }

    /// Il codice ISRC: i server più nuovi danno un elenco, i più vecchi niente.
    struct Codes: Decodable {
        var values: [String]

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let one = try? c.decode(String.self) { values = [one] } else { values = (try? c.decode([String].self)) ?? [] }
        }

        var first: String? { values.first { !$0.isEmpty } }
    }

    struct Song: Decodable {
        var id: Loose?
        var title: String?
        var artist: String?
        var album: String?
        var duration: Loose?
        var coverArt: Loose?
        var contentType: String?
        var isrc: Codes?
    }

    static func track(_ song: Song) -> Track? {
        guard let id = song.id?.string, let title = song.title, !title.isEmpty else { return nil }
        let artist = song.artist ?? ""
        let durationMs = song.duration?.int.map { $0 * 1000 }
        let isrc = song.isrc?.first
        var refs = ["subsonic": id]
        if let cover = song.coverArt?.string { refs["subsonic.cover"] = cover }
        // l'identificativo vale solo su quel server: la chiave è il codice ISRC, o l'impronta di titolo e artista
        return Track(key: TrackKey.best(isrc: isrc, provider: nil, title: title, artist: artist, durationMs: durationMs),
                     title: title,
                     artists: artist.isEmpty ? [] : [ArtistRef(name: artist)],
                     album: song.album.map { AlbumRef(title: $0) },
                     durationMs: durationMs,
                     isrc: isrc,
                     refs: refs)
    }
}
