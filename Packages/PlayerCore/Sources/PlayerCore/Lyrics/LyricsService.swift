import Foundation
import PlayerModels

/// Il testo trovato per un brano, e da dove viene.
public struct LyricsAnswer: Sendable, Equatable, Codable {
    public var result: LyricsResult
    public var provenance: LyricsProvenance?

    public init(result: LyricsResult, provenance: LyricsProvenance? = nil) {
        self.result = result; self.provenance = provenance
    }

    public static let none = LyricsAnswer(result: .none)

    /// Il testo a tempo, se c'è.
    public var lyrics: Lyrics? {
        if case .synced(let lyrics) = result { return lyrics }
        return nil
    }
}

/// La memoria su disco dei testi già cercati: un file per brano, nella cartella data da chi usa il pacchetto.
public struct LyricsCache: Sendable {
    /// Cambia quando cambia la forma di quello che si salva: i file di prima si ignorano.
    public static let schema = 1
    /// Un «niente» si ricorda per una settimana: i testi arrivano col tempo, e chiedere a ogni ascolto sarebbe troppo.
    public static let negativeLifetime: TimeInterval = 7 * 24 * 3600
    /// Un testo coi tempi delle parole stimati si richiede dopo un mese: le fonti stanno aggiungendo i tempi veri.
    public static let estimatedLifetime: TimeInterval = 30 * 24 * 3600
    /// Una risposta data mentre una fonte non rispondeva si richiede il giorno dopo.
    public static let incompleteLifetime: TimeInterval = 24 * 3600

    struct Entry: Codable {
        var schema: Int
        var key: String
        var savedAt: Date
        var expires: Date?
        var answer: LyricsAnswer
    }

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    func file(_ key: String) -> URL {
        directory.appendingPathComponent(StableHash.fnv1a(key) + ".json")
    }

    /// La risposta salvata, e se vale ancora. Una scaduta si dà lo stesso: serve quando la rete non c'è.
    func read(_ key: String, now: Date) -> (answer: LyricsAnswer, fresh: Bool)? {
        guard let entry = DiskJSON.read(Entry.self, at: file(key)), entry.schema == Self.schema, entry.key == key else { return nil }
        return (entry.answer, entry.expires.map { $0 > now } ?? true)
    }

    func write(_ key: String, answer: LyricsAnswer, lifetime: TimeInterval?, now: Date) {
        let entry = Entry(schema: Self.schema, key: key, savedAt: now, expires: lifetime.map { now.addingTimeInterval($0) }, answer: answer)
        DiskJSON.write(entry, to: file(key))
    }

    func remove(_ key: String) {
        DiskJSON.remove(file(key))
    }
}

/// Trova il testo di un brano chiedendo alle fonti nell'ordine dato, e si ferma al primo coi tempi veri delle parole.
///
/// Con le fonti di serie (`lrclib`, poi `ttml`) l'ordine è:
/// 1. la voce di lrclib col file delle parole, se passa il controllo delle versioni rotte;
/// 2. il TTML, se ha i tempi delle parole;
/// 3. la migliore versione riga per riga di lrclib (parole stimate);
/// 4. il TTML con le sole righe;
/// 5. il testo senza tempi (`.plain`);
/// 6. `.instrumental`, o `.none`.
///
/// Le fonti si chiedono una dopo l'altra, non insieme: la seconda serve solo quando la prima non ha i tempi delle
/// parole, e chiederla sempre consumerebbe per niente richieste che il servizio conta. Dentro lrclib invece le
/// richieste partono insieme, perché servono tutte.
public actor LyricsService {
    private let providers: [any LyricsProvider]
    private let cache: LyricsCache?
    private let now: @Sendable () -> Date
    private var memory: [String: LyricsAnswer] = [:]
    private var running: [String: Task<LyricsAnswer, Never>] = [:]

    public init(providers: [any LyricsProvider], cacheDirectory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.providers = providers
        self.cache = cacheDirectory.map(LyricsCache.init(directory:))
        self.now = now
    }

    /// Le fonti di serie sulla rete data, con le buone maniere (`PoliteHTTPClient`).
    public init(http: any HTTPClient, identity: ClientIdentity, cacheDirectory: URL? = nil, ttmlAPIKey: String? = nil) {
        let polite = PoliteHTTPClient(http)
        self.init(providers: [LRCLIBProvider(http: polite, identity: identity),
                              TTMLLyricsProvider(http: polite, identity: identity, apiKey: ttmlAPIKey)],
                  cacheDirectory: cacheDirectory)
    }

    /// Il testo di un brano. Non lancia mai: senza rete e senza memoria risponde `.none`.
    /// - Parameter refresh: vero per chiedere di nuovo alle fonti anche se c'è una risposta salvata.
    public func lyrics(for track: Track, refresh: Bool = false) async -> LyricsAnswer {
        await lyrics(for: LyricsQuery(track), refresh: refresh)
    }

    public func lyrics(for query: LyricsQuery, refresh: Bool = false) async -> LyricsAnswer {
        let key = query.cacheKey
        var stale: LyricsAnswer?
        if !refresh {
            if let known = memory[key] { return known }
            if let saved = cache?.read(key, now: now()) {
                if saved.fresh { memory[key] = saved.answer; return saved.answer }
                stale = saved.answer
            }
        }
        // due richieste per lo stesso brano (lo schermo e la finestra piccola, per esempio) aspettano la stessa ricerca
        if let task = running[key] { return await task.value }
        let task = Task { await self.fetch(query, key: key, stale: stale) }
        running[key] = task
        let answer = await task.value
        running[key] = nil
        return answer
    }

    /// Dimentica quello che si sa di un brano: la prossima volta si chiede di nuovo alle fonti.
    public func forget(_ track: Track) {
        let key = LyricsQuery(track).cacheKey
        memory[key] = nil
        cache?.remove(key)
    }

    private func fetch(_ query: LyricsQuery, key: String, stale: LyricsAnswer?) async -> LyricsAnswer {
        var found: [ProvidedLyrics] = []
        var unavailable = false
        for provider in providers {
            switch await provider.lookup(query) {
            case .found(let provided):
                found.append(provided)
            case .notFound:
                break
            case .unavailable:
                unavailable = true
            }
            // i tempi veri delle parole: non serve chiedere ad altri
            if found.last?.lyrics?.wordTimingIsReal == true { break }
        }
        var answer = Self.pick(found)
        let real = answer.lyrics?.wordTimingIsReal == true

        if answer.result == .none, unavailable {
            // nessuno ha potuto rispondere: meglio la risposta di prima, anche scaduta, e non si ricorda niente
            return stale ?? answer
        }
        if !real, unavailable, let stale, Self.rank(stale) < Self.rank(answer) { answer = stale }

        let lifetime: TimeInterval?
        if real { lifetime = nil }
        else if unavailable { lifetime = LyricsCache.incompleteLifetime }
        else if answer.result == .none { lifetime = LyricsCache.negativeLifetime }
        else { lifetime = LyricsCache.estimatedLifetime }
        memory[key] = answer
        if memory.count > 200 { memory.removeAll(); memory[key] = answer }
        cache?.write(key, answer: answer, lifetime: lifetime, now: now())
        return answer
    }

    /// Il meglio fra quello che le fonti hanno dato, nell'ordine in cui sono state chieste: prima chi ha i tempi veri
    /// delle parole, poi chi ha le righe a tempo, poi il testo da leggere, poi «strumentale».
    static func pick(_ found: [ProvidedLyrics]) -> LyricsAnswer {
        if let best = found.first(where: { $0.lyrics?.wordTimingIsReal == true }), let lyrics = best.lyrics {
            return LyricsAnswer(result: .synced(lyrics), provenance: best.provenance)
        }
        if let best = found.first(where: { $0.lyrics?.isEmpty == false }), let lyrics = best.lyrics {
            return LyricsAnswer(result: .synced(lyrics), provenance: best.provenance)
        }
        if let best = found.first(where: { $0.plain?.isEmpty == false }), let plain = best.plain {
            return LyricsAnswer(result: .plain(plain), provenance: best.provenance)
        }
        if let best = found.first(where: \.instrumental) {
            return LyricsAnswer(result: .instrumental, provenance: best.provenance)
        }
        return .none
    }

    /// Quanto vale una risposta: più basso è meglio.
    private static func rank(_ answer: LyricsAnswer) -> Int {
        switch answer.result {
        case .synced(let lyrics): lyrics.wordTimingIsReal ? 0 : 1
        case .plain: 2
        case .instrumental: 3
        case .none: 4
        }
    }
}
