import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlayerModels

/// Il catalogo pubblico di api.deezer.com: ricerca, album, artisti, classifiche, anteprime di trenta secondi.
///
/// Tre cose da sapere:
/// - gli errori arrivano con stato 200, dentro `{"error": {...}}`: vanno cercati nel corpo;
/// - l'errore 4 è «troppe richieste» (cinquanta ogni cinque secondi): si aspetta e si riprova una volta, e per non
///   arrivarci ci si tiene a otto al secondo;
/// - le anteprime scadono dopo un quarto d'ora (`exp=` nell'indirizzo): un brano salvato ieri ne ha una morta, e si
///   rilegge con `refresh`.
public struct DeezerCatalog: CatalogProvider {
    public static let host = "https://api.deezer.com"
    // Deezer accetta 50 richieste ogni 5 secondi per rete: 45 lascia margine e permette una piccola raffica all'inizio
    // (un import cerca un brano dopo l'altro e va al passo di questo limite)
    public static let rateLimit = RateLimit(requests: 45, per: 5)

    public let id = "deezer"
    public let idPrefix = "dz"

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let sleep: Sleeper
    private let quotaWait: TimeInterval
    private let cache: CatalogDiskCache?

    /// - Parameters:
    ///   - limiter: il contatore delle richieste; chi ha più cataloghi sullo stesso servizio ne passa uno solo.
    ///   - quotaWait: quanto aspettare prima di riprovare dopo «troppe richieste».
    ///   - cache: dove tenere le risposte su disco (`freshness` dice per quanto valgono); senza, si chiede sempre.
    public init(http: any HTTPClient, identity: ClientIdentity, limiter: HostRateLimiter = HostRateLimiter(),
                quotaWait: TimeInterval = 1.5, sleep: @escaping Sleeper = Pause.sleep, cache: CatalogDiskCache? = nil) {
        self.http = PoliteHTTPClient(http, limiter: limiter, limit: Self.rateLimit, sleep: sleep)
        self.identity = identity
        self.sleep = sleep
        self.quotaWait = quotaWait
        self.cache = cache
    }

    /// Per quanto una risposta salvata vale ancora, secondo cosa si è chiesto; nulla se non si salva mai.
    /// I brani da soli (`/track/`) non si salvano: servono a `refresh`, che va a prendere l'anteprima nuova (gli
    /// indirizzi delle anteprime scadono dopo un quarto d'ora). Per lo stesso motivo la ricerca, ultima riserva delle
    /// anteprime, vale solo dieci minuti. Dischi, artisti ed elenco dei generi cambiano di rado; classifiche e radio
    /// più spesso. Senza rete una risposta salvata si usa a qualunque età.
    static func freshness(of path: String) -> TimeInterval? {
        if path.hasPrefix("/track/") { return nil }
        if path.hasPrefix("/search") { return 600 }
        if path.hasPrefix("/chart") { return 1800 }
        if path.hasPrefix("/radio/") { return 1200 }
        if path.hasPrefix("/artist/"), path.hasSuffix("/radio") { return 3600 }
        if path == "/genre" || path.hasPrefix("/album/") { return 7 * 86_400 }
        if path.hasPrefix("/artist/") { return 86_400 }
        return 3600
    }

    // MARK: Domande

    public func search(_ query: String, limit: Int) async throws -> SearchResults {
        async let tracks = searchTracks(query, limit: limit)
        async let albums: DZList<DZAlbum> = fetch("/search/album", [("q", query), ("limit", String(limit))])
        async let artists: DZList<DZArtist> = fetch("/search/artist", [("q", query), ("limit", String(limit))])
        return try await SearchResults(tracks: tracks,
                                       albums: (albums.data ?? []).compactMap { Self.album($0) },
                                       artists: (artists.data ?? []).compactMap(Self.artist))
    }

    public func searchTracks(_ query: String, limit: Int) async throws -> [Track] {
        let list: DZList<DZTrack> = try await fetch("/search", [("q", query), ("limit", String(limit))])
        return (list.data ?? []).compactMap { Self.track($0) }
    }

    public func album(id: String) async throws -> Album {
        let raw: DZAlbum = try await fetch("/album/\(try number(id))")
        guard let album = Self.album(raw, withTracks: true) else { throw CatalogError.badResponse }
        return album
    }

    public func artist(id: String) async throws -> Artist {
        let raw: DZArtist = try await fetch("/artist/\(try number(id))")
        guard let artist = Self.artist(raw) else { throw CatalogError.badResponse }
        return artist
    }

    public func artistTopTracks(id: String, limit: Int) async throws -> [Track] {
        let list: DZList<DZTrack> = try await fetch("/artist/\(try number(id))/top", [("limit", String(limit))])
        return (list.data ?? []).compactMap { Self.track($0) }
    }

    /// Gli album di un artista. L'elenco non ripete l'artista: `artists` resta vuoto, chi chiede sa già di chi sono.
    public func artistAlbums(id: String) async throws -> [Album] {
        let artistID = try number(id)
        let list: DZList<DZAlbum> = try await fetch("/artist/\(artistID)/albums", [("limit", "100")])
        return (list.data ?? []).compactMap { Self.album($0) }
    }

    public func relatedArtists(id: String) async throws -> [Artist] {
        let list: DZList<DZArtist> = try await fetch("/artist/\(try number(id))/related")
        return (list.data ?? []).compactMap(Self.artist)
    }

    public func track(isrc: String) async throws -> Track? {
        let code = isrc.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard code.count == 12 else { return nil }
        do {
            let raw: DZTrack = try await fetch("/track/isrc:\(code)")
            return Self.track(raw)
        } catch CatalogError.notFound {
            return nil
        }
    }

    /// Il brano col suo identificativo, completo di codice ISRC.
    public func track(id: String) async throws -> Track? {
        do {
            let raw: DZTrack = try await fetch("/track/\(try number(id))")
            return Self.track(raw)
        } catch CatalogError.notFound {
            return nil
        }
    }

    public func charts() async throws -> Charts {
        Self.charts(try await fetch("/chart"))
    }

    private static func charts(_ raw: DZChart) -> Charts {
        Charts(tracks: (raw.tracks?.data ?? []).compactMap { Self.track($0) },
               albums: (raw.albums?.data ?? []).compactMap { Self.album($0) },
               artists: (raw.artists?.data ?? []).compactMap(Self.artist))
    }

    public func genres() async throws -> [Genre] {
        let list: DZList<DZGenre> = try await fetch("/genre")
        // il genere 0 è «tutti»: non è un genere
        return (list.data ?? []).compactMap(Self.genre).filter { $0.id != 0 }
    }

    public func genreCharts(id: Int, limit: Int) async throws -> Charts {
        Self.charts(try await fetch("/chart/\(id)", [("limit", String(max(1, min(limit, 100))))]))
    }

    public func genres(ofAlbum id: String) async throws -> [Genre] {
        let raw: DZAlbum = try await fetch("/album/\(try number(id))")
        return (raw.genres?.data ?? []).compactMap(Self.genre).filter { $0.id > 0 }
    }

    public func artistRadio(id: String, limit: Int) async throws -> [Track] {
        let list: DZList<DZTrack> = try await fetch("/artist/\(try number(id))/radio", [("limit", String(max(1, min(limit, 100))))])
        return (list.data ?? []).compactMap { Self.track($0) }
    }

    public func stationTracks(id: Int, limit: Int) async throws -> [Track] {
        let list: DZList<DZTrack> = try await fetch("/radio/\(id)/tracks", [("limit", String(max(1, min(limit, 100))))])
        return (list.data ?? []).compactMap { Self.track($0) }
    }

    public func refresh(_ track: Track) async throws -> Track? {
        if let ref = track.refs[id] ?? (track.key.hasPrefix("dz:") ? String(track.key.dropFirst(3)) : nil),
           let fresh = try await self.track(id: ref) { return fresh }
        if let isrc = track.isrc { return try await self.track(isrc: isrc) }
        return nil
    }

    // MARK: Rete

    struct DZEnvelope: Decodable { var error: DZError? }

    /// L'identificativo come numero: va in un percorso, quindi niente che non sia una cifra.
    private func number(_ id: String) throws -> String {
        let raw = bare(id)
        guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw CatalogError.notFound }
        return raw
    }

    private func fetch<T: Decodable>(_ path: String, _ query: [(String, String?)] = []) async throws -> T {
        guard let url = Web.url(Self.host + path, query: query) else { throw HTTPError.badURL }
        let cache = Self.freshness(of: path) == nil ? nil : self.cache
        if let cache, let validFor = Self.freshness(of: path), let hit = await cache.read(url), hit.age < validFor,
           let value = try? JSONDecoder().decode(T.self, from: hit.data) {
            return value
        }
        do {
            let (value, data): (T, Data) = try await download(url)
            // si salva solo una risposta buona: gli errori del catalogo arrivano con stato 200, e `download` li ha già tolti.
            // Un elenco vuoto non si salva (un intoppo del catalogo resterebbe per ore o giorni)
            if !Self.emptyList(data) { await cache?.write(data, for: url) }
            return value
        } catch let error where Self.transient(error) {
            // senza rete (o col catalogo che non risponde): meglio una risposta di ieri che niente
            if let cache, let hit = await cache.read(url), let value = try? JSONDecoder().decode(T.self, from: hit.data) { return value }
            throw error
        }
    }

    /// Un guasto che passa (rete, catalogo che non risponde, troppe richieste), non una risposta vera come «non c'è».
    static func transient(_ error: Error) -> Bool {
        // annullata da chi chiedeva: non è un guasto, e non si risponde con una copia
        if let error = error as? URLError { return error.code != .cancelled }
        if case HTTPError.status(let code) = error { return code >= 500 || code == 429 }
        if case CatalogError.quota = error { return true }
        return false
    }

    /// Un elenco senza niente dentro (`{"data":[]…}`).
    static func emptyList(_ data: Data) -> Bool {
        data.count < 256 && String(decoding: data, as: UTF8.self).replacingOccurrences(of: " ", with: "").contains("\"data\":[]")
    }

    private func download<T: Decodable>(_ url: URL) async throws -> (T, Data) {
        var attempt = 0
        while true {
            let (data, response) = try await http.get(url, identity: identity)
            guard (200..<300).contains(response.statusCode) else { throw HTTPError.status(response.statusCode) }
            if let error = (try? JSONDecoder().decode(DZEnvelope.self, from: data))?.error {
                if error.code == 4, attempt == 0 {
                    attempt += 1
                    try await sleep(quotaWait + Double.random(in: 0...0.5))
                    continue
                }
                switch error.code {
                case 4: throw CatalogError.quota
                case 800: throw CatalogError.notFound
                default: throw CatalogError.provider(code: error.code ?? 0, message: error.message ?? "")
                }
            }
            do { return (try JSONDecoder().decode(T.self, from: data), data) } catch { throw CatalogError.badResponse }
        }
    }

    // MARK: Dalle risposte ai modelli

    struct DZError: Decodable {
        var type: String?
        var message: String?
        var code: Int?
    }

    struct DZList<T: Decodable>: Decodable {
        var data: [T]?
        var total: Int?
    }

    struct DZArtist: Decodable {
        var id: Loose?
        var name: String?
        var picture: String?
        var picture_medium: String?
        var picture_big: String?
        var picture_xl: String?
        var nb_fan: Int?
    }

    struct DZAlbum: Decodable {
        var id: Loose?
        var title: String?
        var cover: String?
        var cover_medium: String?
        var cover_big: String?
        var cover_xl: String?
        var nb_tracks: Int?
        var release_date: String?
        var record_type: String?
        var artist: DZArtist?
        var contributors: [DZArtist]?
        var tracks: DZList<DZTrack>?
        /// Solo nella risposta di un album intero, non nelle liste.
        var genres: DZList<DZGenre>?
    }

    struct DZGenre: Decodable {
        var id: Loose?
        var name: String?
    }

    struct DZTrack: Decodable {
        var id: Loose?
        var title: String?
        var isrc: String?
        var duration: Loose?
        var explicit_lyrics: Bool?
        var preview: String?
        var artist: DZArtist?
        var contributors: [DZArtist]?
        var album: DZAlbum?
    }

    struct DZChart: Decodable {
        var tracks: DZList<DZTrack>?
        var albums: DZList<DZAlbum>?
        var artists: DZList<DZArtist>?
    }

    /// Un indirizzo, se la stringa ne contiene uno.
    private static func link(_ candidates: String?...) -> URL? {
        for case let candidate? in candidates where !candidate.isEmpty {
            if let url = URL(string: candidate) { return url }
        }
        return nil
    }

    private static func refs(_ artists: [DZArtist]) -> [ArtistRef] {
        artists.compactMap { a in
            guard let name = a.name, !name.isEmpty else { return nil }
            return ArtistRef(name: name, id: a.id.map { "dz:\($0.string)" })
        }
    }

    static func track(_ t: DZTrack, in parent: DZAlbum? = nil) -> Track? {
        guard let id = t.id?.string, let title = t.title, !title.isEmpty else { return nil }
        // i brani dentro un album non sempre ripetono l'album: allora vale quello che li contiene
        let album = t.album ?? parent
        let artists = refs(t.contributors ?? []).isEmpty ? refs([t.artist].compactMap { $0 }) : refs(t.contributors ?? [])
        let durationMs = t.duration?.int.map { $0 * 1000 }
        let isrc = t.isrc.flatMap { $0.isEmpty ? nil : $0 }
        return Track(key: TrackKey.best(isrc: isrc, provider: ("dz", id), title: title, artist: artists.first?.name ?? "", durationMs: durationMs),
                     title: title,
                     artists: artists,
                     album: album.flatMap { a in a.title.map { AlbumRef(title: $0, id: a.id.map { "dz:\($0.string)" }) } },
                     durationMs: durationMs,
                     isrc: isrc,
                     artwork: link(album?.cover_xl, album?.cover_big, album?.cover_medium, album?.cover,
                                   parent?.cover_xl, parent?.cover_big, parent?.cover_medium, parent?.cover),
                     explicit: t.explicit_lyrics,
                     refs: ["deezer": id],
                     preview: link(t.preview))
    }

    static func album(_ a: DZAlbum, withTracks: Bool = false) -> Album? {
        guard let id = a.id?.string, let title = a.title else { return nil }
        let artists = refs(a.contributors ?? []).isEmpty ? refs([a.artist].compactMap { $0 }) : refs(a.contributors ?? [])
        return Album(id: "dz:\(id)",
                     title: title,
                     artists: artists,
                     artwork: link(a.cover_xl, a.cover_big, a.cover_medium, a.cover),
                     year: a.release_date.flatMap { Int($0.prefix(4)) },
                     trackCount: a.nb_tracks,
                     kind: kind(a.record_type),
                     tracks: withTracks ? (a.tracks?.data ?? []).compactMap { track($0, in: a) } : nil,
                     refs: ["deezer": id])
    }

    /// Il tipo dell'album coi nomi che usa il resto del lettore: qui le raccolte si chiamano «compile».
    static func kind(_ recordType: String?) -> String? {
        recordType == "compile" ? "compilation" : recordType
    }

    static func genre(_ g: DZGenre) -> Genre? {
        guard let id = g.id?.int, let name = g.name, !name.isEmpty else { return nil }
        return Genre(id: id, name: name)
    }

    static func artist(_ a: DZArtist) -> Artist? {
        guard let id = a.id?.string, let name = a.name else { return nil }
        return Artist(id: "dz:\(id)", name: name, image: link(a.picture_xl, a.picture_big, a.picture_medium, a.picture),
                      fans: a.nb_fan, refs: ["deezer": id])
    }
}
