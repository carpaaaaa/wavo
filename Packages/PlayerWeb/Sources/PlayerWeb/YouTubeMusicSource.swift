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

/// Una versione di un brano che il sito ha, anche caricata da altri: si fa scegliere a chi ascolta.
public struct WebVersion: Sendable, Equatable, Identifiable {
    public var videoID: String
    public var title: String
    /// L'artista, o chi ha caricato il video.
    public var artistLine: String
    public var durationMs: Int?
    public var artwork: URL?
    /// Vero per la traccia audio, il video ufficiale e la fonte ufficiale; falso per i caricamenti di chiunque.
    public var isOfficial: Bool

    public var id: String { videoID }

    public init(videoID: String, title: String, artistLine: String, durationMs: Int? = nil, artwork: URL? = nil, isOfficial: Bool) {
        self.videoID = videoID; self.title = title; self.artistLine = artistLine
        self.durationMs = durationMs; self.artwork = artwork; self.isOfficial = isOfficial
    }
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
        if let match = Self.pick(for: track, among: found) {
            await cache.store(track.key, videoID: match.videoID, durationMs: match.durationMs)
            return Self.playable(videoID: match.videoID, durationMs: match.durationMs ?? track.durationMs)
        }
        // niente della stessa registrazione: prima di dire «non c'è» (e lasciare il posto all'anteprima) si guarda come fa
        // «Other versions», e se una versione intera è quasi certamente quella si suona quella
        let (version, failed) = try await alternate(for: track, among: found)
        if let version {
            await cache.store(track.key, videoID: version.videoID, durationMs: version.durationMs, alternate: true)
            return Self.playable(videoID: version.videoID, durationMs: version.durationMs ?? track.durationMs)
        }
        // se una delle ricerche in più non ha risposto non si sa: la prossima volta si riprova
        if !failed { await cache.storeMissing(track.key) }
        return nil
    }

    /// Vero se per quel brano suona una versione scelta (da chi ascolta o da sola), non la stessa registrazione trovata.
    public func isAlternate(_ track: Track) async -> Bool {
        guard Self.ownVideoID(of: track) == nil else { return false }
        return await cache.isAlternate(track.key)
    }

    /// La versione intera da suonare quando la ricerca stretta non ha trovato la stessa registrazione: prima fra le righe
    /// già arrivate, poi con la stessa ricerca senza filtro (dove stanno i video) e col solo titolo. Ridà anche se una
    /// delle ricerche è fallita.
    private func alternate(for track: Track, among songs: [WebSongRow]) async throws -> (version: WebVersion?, failed: Bool) {
        if let ready = Self.pickAlternate(songs, for: track) { return (ready, false) }
        let kinds = WebSearchParser.playableKinds.union([Self.uploadKind])
        let query = Self.query(for: track)
        let title = Normalize.cleanTitle(track.title)
        var asks: [(words: String, params: String)] = [(query, "")]
        if !title.isEmpty, title != query { asks.append((title, await filter.params)) }
        var rows = songs
        var failed = false
        for (words, params) in asks {
            do {
                let data = try await ask(words, params: params)
                rows += WebSearchParser.songs(from: data, keeping: kinds)
            } catch {
                if error is CancellationError { throw error }
                failed = true
                continue
            }
            if let found = Self.pickAlternate(rows, for: track) { return (found, false) }
        }
        return (nil, failed)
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

    // MARK: Altre versioni

    /// I tipi di video che la ricerca normale scarta e che qui si mostrano: i caricamenti di chiunque.
    static let uploadKind = "MUSIC_VIDEO_TYPE_UGC"

    /// Le versioni che il sito ha di un brano, le più somiglianti per prime. Comprende i video caricati da chiunque,
    /// che la ricerca normale scarta perché spesso sono un'altra versione (rallentata, strumentale): qui li sceglie
    /// chi ascolta. Si cerca anche senza filtro, perché il filtro dei brani non li mostra.
    public func versions(of track: Track, limit: Int = 8) async throws -> [WebVersion] {
        let title = Normalize.cleanTitle(track.title)
        var queries = [Self.query(for: track)]
        if !title.isEmpty, !queries.contains(title) { queries.append(title) }
        let songsFilter = await filter.params
        var rows: [WebSongRow] = []
        var failure: (any Error)?
        var answered = false
        for query in queries {
            for params in [songsFilter, ""] {
                do {
                    let data = try await ask(query, params: params)
                    answered = true
                    rows += WebSearchParser.songs(from: data, keeping: WebSearchParser.playableKinds.union([Self.uploadKind]))
                } catch {
                    if error is CancellationError { throw error }
                    if failure == nil { failure = error }
                }
            }
        }
        // se il sito non ha risposto mai si dice com'è andata; se ha risposto poco, è poco
        if !answered, let failure { throw failure }
        return Self.rankVersions(rows, for: track, limit: limit)
    }

    /// Ricorda che per questo brano si suona quel video: da adesso `resolve` lo dà senza cercare.
    public func choose(_ version: WebVersion, for track: Track) async {
        await cache.store(track.key, videoID: version.videoID, durationMs: version.durationMs, alternate: true)
    }

    /// Dalle righe di una ricerca le versioni di quel brano: stesso titolo e stesso artista (nel titolo o in chi ha
    /// caricato), le ufficiali prima, e fra queste quelle senza parole di un'altra versione («slowed», «instrumental»…).
    static func rankVersions(_ rows: [WebSongRow], for track: Track, limit: Int) -> [WebVersion] {
        scoreVersions(rows, for: track).prefix(limit).map(\.version)
    }

    /// Fra le versioni, quella che si può suonare senza chiedere: ufficiale e senza parole di un'altra versione, con la
    /// durata vicina (entro il 12% o 15 secondi) quando si sa; un caricamento di chiunque solo con la durata nota e quasi
    /// identica (entro il 4% o 4 secondi). `nil` se nessuna è abbastanza sicura: allora sceglie chi ascolta.
    static func pickAlternate(_ rows: [WebSongRow], for track: Track) -> WebVersion? {
        for scored in scoreVersions(rows, for: track) where scored.penalty == 0 {
            let want = track.durationMs
            let have = scored.version.durationMs
            if scored.official {
                if let want, let have, Double(abs(have - want)) > max(15_000, Double(want) * 0.12) { continue }
                return scored.version
            }
            if let want, let have, Double(abs(have - want)) <= max(4_000, Double(want) * 0.04) { return scored.version }
        }
        return nil
    }

    /// Le versioni di quel brano fra le righe, con il loro peso, nell'ordine in cui si mostrano.
    private static func scoreVersions(_ rows: [WebSongRow], for track: Track) -> [(version: WebVersion, official: Bool, penalty: Int, order: Int)] {
        let wantedTitle = Set(Normalize.tokens(Normalize.cleanTitle(track.title)))
        let wantedArtist = Normalize.tokens(Normalize.firstArtist(track.primaryArtist))
        guard !wantedTitle.isEmpty else { return [] }
        // le parole che dicono «un'altra versione», oltre a quelle che già conosce il confronto
        let altered: Set<String> = ["slowed", "reverb", "nightcore", "sped", "8d", "bass", "boosted", "mashup", "lyrics", "loop", "hour", "hours"]
        // senza la voce o con un'altra: non è più quella canzone; un'altra esecuzione: lo è a metà; il resto, ritoccata
        let notTheSong: Set<String> = ["instrumental", "karaoke", "cover", "mashup", "loop", "hour", "hours"]
        let differentTake: Set<String> = ["remix", "live", "acoustic", "demo", "unplugged", "reprise", "edit", "extended", "lyrics"]
        let wantedFlags = Normalize.versionFlags(track.title)
        let wantedWords = Set(Normalize.tokens(track.title))

        var seen = Set<String>()
        var scored: [(version: WebVersion, official: Bool, penalty: Int, order: Int)] = []
        for (order, row) in rows.enumerated() where row.kind != nil && seen.insert(row.videoID).inserted {
            let words = Set(Normalize.tokens(row.title))
            let overlap = Double(wantedTitle.intersection(words).count) / Double(wantedTitle.count)
            guard overlap >= 0.8 else { continue }
            let artistWords = words.union(Normalize.tokens(row.artistLine))
            guard wantedArtist.allSatisfy(artistWords.contains) else { continue }
            // un mix o un giro di ore non è questo brano: la durata, quando si sa, deve somigliare
            if let want = track.durationMs, let have = row.durationMs, Double(have) > Double(want) * 1.6 || Double(have) < Double(want) * 0.6 { continue }
            let official = WebSearchParser.playableKinds.contains(row.kind ?? "")
            // le parole di un'altra versione che ha il titolo, una volta sola anche se le due liste la conoscono; pesano
            // diverso: «instrumental» non è più la canzone, «slowed» è la stessa canzone cambiata
            let marks = Normalize.versionFlags(row.title).union(altered.intersection(words)).subtracting(wantedFlags).subtracting(wantedWords)
            let penalty = marks.reduce(0) { $0 + (notTheSong.contains($1) ? 3 : differentTake.contains($1) ? 2 : 1) }
            let version = WebVersion(videoID: row.videoID, title: row.title, artistLine: row.artistLine, durationMs: row.durationMs,
                                     artwork: row.artwork, isOfficial: official)
            scored.append((version, official, penalty, order))
        }
        return scored
            .sorted { a, b in
                if a.official != b.official { return a.official }
                if a.penalty != b.penalty { return a.penalty < b.penalty }
                return a.order < b.order
            }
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

    /// Il filtro «brani» noto, per le prove che vogliono confrontare con la ricerca senza filtro.
    public static var songsParamsForProofs: String { WebSearchParser.knownSongsParams }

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
