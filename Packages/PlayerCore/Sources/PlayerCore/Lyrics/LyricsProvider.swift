import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlayerModels

/// Il brano di cui si cerca il testo, come lo si chiede alle fonti.
public struct LyricsQuery: Sendable, Hashable {
    public var title: String
    public var artist: String
    public var album: String?
    public var duration: Double?
    public var isrc: String?

    public init(title: String, artist: String, album: String? = nil, duration: Double? = nil, isrc: String? = nil) {
        self.title = title; self.artist = artist; self.album = album; self.duration = duration; self.isrc = isrc
    }

    public init(_ track: Track) {
        self.init(title: track.title, artist: track.artistLine, album: track.album?.title, duration: track.duration, isrc: track.isrc)
    }

    /// La chiave del brano nella memoria dei testi già cercati.
    public var cacheKey: String { LRCLIB.cacheKey(title: title, artist: artist, duration: duration) }
}

/// Da dove viene un testo.
public struct LyricsProvenance: Sendable, Equatable, Codable {
    /// La fonte: `lrclib`, `ttml`…
    public var provider: String
    /// Vero se i tempi delle parole vengono dalla fonte; falso se sono stimati.
    public var wordTimingIsReal: Bool
    /// Quale versione, fra quelle che la fonte ha: il numero della voce, o un'impronta del testo.
    public var version: String?
    /// Quanto dura il brano secondo la fonte: se l'audio che suona dura diverso, è un'altra edizione (`DurationOffset`).
    public var recordDuration: Double?

    public init(provider: String, wordTimingIsReal: Bool, version: String? = nil, recordDuration: Double? = nil) {
        self.provider = provider; self.wordTimingIsReal = wordTimingIsReal; self.version = version; self.recordDuration = recordDuration
    }
}

/// Quello che una fonte ha per un brano.
public struct ProvidedLyrics: Sendable, Equatable {
    /// Il testo a tempo, se c'è.
    public var lyrics: Lyrics?
    /// Il testo senza tempi, se c'è.
    public var plain: String?
    /// Vero se la fonte dice che il brano è strumentale.
    public var instrumental: Bool
    public var provenance: LyricsProvenance

    public init(lyrics: Lyrics?, plain: String? = nil, instrumental: Bool = false, provenance: LyricsProvenance) {
        self.lyrics = lyrics; self.plain = plain; self.instrumental = instrumental; self.provenance = provenance
    }
}

/// La risposta di una fonte. «Non ce l'ha» e «non ha potuto rispondere» sono cose diverse: la prima si ricorda per
/// giorni, la seconda no, se no una sera senza rete lascerebbe i brani senza testo per una settimana.
public enum LyricsLookup: Sendable, Equatable {
    case found(ProvidedLyrics)
    case notFound
    case unavailable
}

/// Una fonte di testi. Non lancia mai errori: risponde sempre con una delle tre cose sopra.
public protocol LyricsProvider: Sendable {
    var id: String { get }
    func lookup(_ query: LyricsQuery) async -> LyricsLookup
}

// MARK: - lrclib.net

/// lrclib.net: prima la domanda precisa (titolo, artista, album, durata), insieme le ricerche larghe, poi la scelta
/// della versione (`LRCVersions.choose`): parole a tempo se la voce le ha e non è rotta, se no la migliore riga per riga.
/// Le richieste partono insieme perché servono tutte: le ricerche danno le altre versioni con cui si controlla la prima.
public struct LRCLIBProvider: LyricsProvider {
    public let id = "lrclib"
    private let http: any HTTPClient
    private let identity: ClientIdentity

    public init(http: any HTTPClient, identity: ClientIdentity) {
        self.http = http; self.identity = identity
    }

    public func lookup(_ query: LyricsQuery) async -> LyricsLookup {
        async let exactAnswer = exact(query)
        async let wideAnswer = wide(query)
        let (first, exactFailed) = await exactAnswer
        let (records, wideFailed) = await wideAnswer

        let candidates = LRCLIB.candidates(records, title: query.title, artist: query.artist, duration: query.duration)
        var primary = first
        if primary?.instrumental != true, primary?.syncedLyrics?.isEmpty != false {
            // la risposta precisa manca o non ha i tempi: si parte dalla migliore della ricerca
            primary = LRCLIB.best(records, title: query.title, artist: query.artist, duration: query.duration) ?? primary
        }
        let chosen = LRCVersions.choose(primary: primary, others: candidates, duration: query.duration)
        let same = records.filter { LRCLIB.matches($0, title: query.title, artist: query.artist, duration: query.duration) }
        let plain = ([chosen, first].compactMap { $0 } + same).lazy.compactMap(\.plainLyrics)
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        if let chosen, chosen.instrumental != true, case .synced(let lyrics) = LRCLIB.result(from: chosen, trackDuration: query.duration) {
            let provenance = LyricsProvenance(provider: id, wordTimingIsReal: lyrics.wordTimingIsReal,
                                              version: chosen.id.map(String.init), recordDuration: chosen.duration)
            return .found(ProvidedLyrics(lyrics: lyrics, plain: plain, provenance: provenance))
        }
        let source = chosen ?? first ?? same.first
        let provenance = LyricsProvenance(provider: id, wordTimingIsReal: false, version: source?.id.map(String.init), recordDuration: source?.duration)
        if let plain { return .found(ProvidedLyrics(lyrics: nil, plain: plain, provenance: provenance)) }
        if chosen?.instrumental == true || first?.instrumental == true || same.contains(where: { $0.instrumental == true }) {
            return .found(ProvidedLyrics(lyrics: nil, instrumental: true, provenance: provenance))
        }
        // se una delle due domande non ha avuto risposta, «niente» non è una risposta sicura
        return exactFailed || wideFailed ? .unavailable : .notFound
    }

    /// La domanda precisa. `failed` vero se non si è potuto sapere (rete, errore del servizio): «non c'è» è un 404.
    private func exact(_ query: LyricsQuery) async -> (record: LRCLIBRecord?, failed: Bool) {
        guard let url = LRCLIB.getURL(title: query.title, artist: query.artist, album: query.album, duration: query.duration) else { return (nil, false) }
        do {
            let (data, response) = try await http.get(url, identity: identity)
            if response.statusCode == 404 { return (nil, false) }
            guard response.statusCode == 200 else { return (nil, true) }
            guard let record = try? JSONDecoder().decode(LRCLIBRecord.self, from: data) else { return (nil, true) }
            return (record, false)
        } catch {
            return (nil, true)
        }
    }

    /// Le ricerche larghe, insieme, senza doppioni. `failed` vero se nessuna ha risposto.
    private func wide(_ query: LyricsQuery) async -> (records: [LRCLIBRecord], failed: Bool) {
        let urls = LRCLIB.searchURLs(title: query.title, artist: query.artist)
        guard !urls.isEmpty else { return ([], false) }
        let answers = await withTaskGroup(of: (Int, [LRCLIBRecord]?).self) { group -> [[LRCLIBRecord]?] in
            for (i, url) in urls.enumerated() {
                group.addTask { (i, await self.search(url)) }
            }
            var out = [[LRCLIBRecord]?](repeating: nil, count: urls.count)
            for await (i, records) in group { out[i] = records }
            return out
        }
        var seen = Set<Int>(), merged: [LRCLIBRecord] = []
        for record in answers.compactMap({ $0 }).joined() {
            if let id = record.id, !seen.insert(id).inserted { continue }
            merged.append(record)
        }
        return (merged, answers.allSatisfy { $0 == nil })
    }

    private func search(_ url: URL) async -> [LRCLIBRecord]? {
        guard let (data, response) = try? await http.get(url, identity: identity), response.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode([LRCLIBRecord].self, from: data)
    }
}

// MARK: - TTML

/// Una fonte che risponde in TTML: `{ "ttml": "…" }` a una domanda con brano (`s`), artista (`a`), album (`al`) e
/// durata in secondi interi (`d`). Quasi sempre porta i tempi delle sillabe, e nei duetti chi canta.
///
/// Il servizio può rispondere 401 (vuole una chiave per i brani che non ha già in memoria), 404 o 429: per chi chiede
/// è «niente da qui», mai un errore. Visto il 27 novembre 2026: senza chiave risponde 401 con «Uncached queries
/// require a valid API key via X-API-Key header», e lascia 15 richieste per finestra.
public struct TTMLLyricsProvider: LyricsProvider {
    public static let defaultEndpoint = "https://api.betterlyrics.org/getLyrics"

    public let id = "ttml"
    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let endpoint: String
    private let apiKey: String?

    /// - Parameter apiKey: la chiave del servizio, se chi usa il pacchetto ne ha una; va in `X-API-Key`.
    public init(http: any HTTPClient, identity: ClientIdentity, endpoint: String = TTMLLyricsProvider.defaultEndpoint, apiKey: String? = nil) {
        self.http = http; self.identity = identity; self.endpoint = endpoint; self.apiKey = apiKey
    }

    struct Answer: Decodable { var ttml: String? }

    public func url(for query: LyricsQuery) -> URL? {
        Web.url(endpoint, query: [("s", query.title), ("a", query.artist),
                                  ("al", query.album.flatMap { $0.isEmpty ? nil : $0 }),
                                  ("d", query.duration.flatMap { $0 > 0 ? String(Int($0.rounded())) : nil })])
    }

    public func lookup(_ query: LyricsQuery) async -> LyricsLookup {
        guard let url = url(for: query) else { return .notFound }
        do {
            let headers = apiKey.map { ["X-API-Key": $0] } ?? [:]
            let (data, response) = try await http.get(url, identity: identity, headers: headers)
            switch response.statusCode {
            case 200:
                guard let text = (try? JSONDecoder().decode(Answer.self, from: data))?.ttml,
                      let document = TTML.document(text, trackDuration: query.duration) else { return .notFound }
                let provenance = LyricsProvenance(provider: id, wordTimingIsReal: document.lyrics.wordTimingIsReal,
                                                  version: StableHash.fnv1a(text), recordDuration: document.duration)
                return .found(ProvidedLyrics(lyrics: document.lyrics, provenance: provenance))
            case 429, 500...:
                return .unavailable
            default:
                return .notFound
            }
        } catch {
            return .unavailable
        }
    }
}
