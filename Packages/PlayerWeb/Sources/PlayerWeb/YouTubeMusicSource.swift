import Foundation
import PlayerModels

/// Tiene il passo delle ricerche: al massimo due al secondo, e dopo un errore si aspetta sempre di più.
public actor WebSearchThrottle {
    private let minInterval: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var nextSlot: TimeInterval = 0
    private var blockedUntil: TimeInterval = 0
    private var failures = 0

    /// Oltre questa attesa non si resta in coda: si dice subito che è presto.
    static let patience: TimeInterval = 3

    public init(minInterval: TimeInterval = 0.5, now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }) {
        self.minInterval = minInterval; self.now = now; self.sleep = sleep
    }

    /// Aspetta il proprio turno; lancia `backingOff` se dopo gli errori c'è ancora troppo da aspettare.
    public func turn() async throws {
        let t = now()
        if blockedUntil - t > Self.patience { throw WebSearchError.backingOff(blockedUntil - t) }
        // il posto si prenota subito, così due richieste insieme non partono insieme
        let slot = max(t, nextSlot, blockedUntil)
        nextSlot = slot + minInterval
        if slot > t { await sleep(slot - t) }
    }

    public func succeeded() { failures = 0; blockedUntil = 0 }

    /// Un errore: uno, due, quattro secondi… fino a un minuto.
    public func failed() {
        failures += 1
        blockedUntil = now() + min(60, pow(2, Double(failures - 1)))
    }

    public var currentBackoff: TimeInterval { max(0, blockedUntil - now()) }
}

/// La sorgente che trova un brano su YouTube Music e lo fa suonare al motore web.
///
/// Non dà un file audio: dà l'indirizzo della pagina del brano sul sito, che il motore web apre nel lettore del
/// sito stesso. Ha la forma del protocollo delle sorgenti dell'app (`id`, `displayName`, `resolve`, `search`,
/// `reference(for:)`, `playable(reference:track:)`): per adottarlo basta un'estensione vuota.
///
/// La ricerca la fa la pagina del sito, in una piastra ferma, come la farebbe il sito: qui arriva il JSON,
/// si leggono le righe dei brani e si tiene solo quello che `TrackMatcher` dice essere la stessa registrazione.
public struct YouTubeMusicSource: Sendable {
    public static let sourceID = "youtube"

    public let id = YouTubeMusicSource.sourceID
    public let displayName: String

    private let transport: any WebSearchTransport
    private let cache: WebResolutionCache
    private let throttle: WebSearchThrottle
    private let filter = FilterMemory()

    public init(transport: any WebSearchTransport, cacheDirectory: URL, displayName: String = "YouTube Music",
                throttle: WebSearchThrottle = WebSearchThrottle()) {
        self.transport = transport
        self.cache = WebResolutionCache(directory: cacheDirectory)
        self.throttle = throttle
        self.displayName = displayName
    }

    /// I brani del sito per quelle parole: chiave `yt:<video>` e `refs["youtube"]`.
    public func search(_ query: String, limit: Int) async throws -> [Track] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, limit > 0 else { return [] }
        return try await rows(for: words).prefix(limit).map(\.track)
    }

    /// Il video di quel brano, o `nil` se il sito non ha la stessa registrazione.
    public func resolve(_ track: Track) async throws -> Playable? {
        // un brano che viene da qui porta già il suo video: non serve cercarlo
        if let own = Self.ownVideoID(of: track) { return Self.playable(videoID: own, durationMs: track.durationMs) }
        switch await cache.lookup(track.key) {
        case .found(let videoID, let durationMs): return Self.playable(videoID: videoID, durationMs: durationMs ?? track.durationMs)
        case .missing: return nil
        case .unknown: break
        }
        let found = try await rows(for: Self.query(for: track))
        guard let match = Self.pick(for: track, among: found) else {
            await cache.storeMissing(track.key)
            return nil
        }
        await cache.store(track.key, videoID: match.videoID, durationMs: match.durationMs)
        return Self.playable(videoID: match.videoID, durationMs: match.durationMs ?? track.durationMs)
    }

    /// Quello che basta per ritrovare l'audio senza cercare di nuovo: l'identificativo del video.
    public func reference(for playable: Playable) -> String? {
        guard playable.sourceID == id else { return nil }
        return WebSite.videoID(from: playable.url)
    }

    public func playable(reference: String, track: Track) async throws -> Playable? {
        guard WebSite.isVideoID(reference) else { return nil }
        return Self.playable(videoID: reference, durationMs: track.durationMs)
    }

    /// Dimentica quello che si era trovato per un brano (il video non va più, per esempio): la prossima volta si ricerca.
    public func forget(_ track: Track) async {
        await cache.forget(track.key)
    }

    // MARK: I pezzi, usabili da soli

    public static func playable(videoID: String, durationMs: Int?) -> Playable {
        Playable(url: WebSite.watch(videoID), sourceID: sourceID, durationMs: durationMs)
    }

    static func ownVideoID(of track: Track) -> String? {
        if let ref = track.refs[sourceID], WebSite.isVideoID(ref) { return ref }
        if track.key.hasPrefix("yt:") {
            let id = String(track.key.dropFirst(3))
            if WebSite.isVideoID(id) { return id }
        }
        return nil
    }

    /// Le parole con cui cercare: titolo senza code e primo artista, come li scriverebbe una persona.
    public static func query(for track: Track) -> String {
        let title = Normalize.cleanTitle(track.title)
        let artist = Normalize.firstArtist(track.primaryArtist)
        return artist.isEmpty ? title : "\(title) \(artist)"
    }

    /// Fra le righe, quella che è la stessa registrazione; fra più d'una la più somigliante, e a parità la traccia audio.
    public static func pick(for track: Track, among rows: [WebSongRow]) -> WebSongRow? {
        let wanted = TrackMatcher.Candidate(track)
        var best: (row: WebSongRow, score: Double)?
        for row in rows {
            let candidate = TrackMatcher.Candidate(title: row.title, artist: row.artistLine, album: row.album?.title, durationMs: row.durationMs)
            guard TrackMatcher.verdict(wanted, candidate) == .same else { continue }
            let score = TrackMatcher.score(wanted, candidate) + (row.isAudioTrack ? 0.001 : 0)
            if score > (best?.score ?? 0) { best = (row, score) }
        }
        return best?.row
    }

    // MARK: La ricerca

    private func rows(for query: String) async throws -> [WebSongRow] {
        let params = await filter.params
        let data = try await ask(query, params: params)
        let rows = WebSearchParser.songs(from: data)
        if !rows.isEmpty { return rows }
        // niente righe: forse il sito ha cambiato il suo filtro. Se la risposta ne propone un altro, si riprova una volta con quello.
        if let fresh = WebSearchParser.songsFilterParams(from: data), fresh != params {
            await filter.set(fresh)
            return WebSearchParser.songs(from: try await ask(query, params: fresh))
        }
        return rows
    }

    private func ask(_ query: String, params: String) async throws -> Data {
        try await throttle.turn()
        do {
            let data = try await transport.searchJSON(query: query, params: params)
            await throttle.succeeded()
            return data
        } catch {
            await throttle.failed()
            throw error
        }
    }

    private actor FilterMemory {
        var params = WebSearchParser.knownSongsParams
        func set(_ value: String) { params = value }
    }
}
