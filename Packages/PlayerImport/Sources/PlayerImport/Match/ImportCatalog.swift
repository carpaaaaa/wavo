import Foundation
import PlayerModels

/// Il catalogo dell'app visto da chi importa. L'app adatta qui il suo catalogo vero.
public protocol ImportCatalog: Sendable {
    /// Il brano con questo codice ISRC, se il catalogo lo conosce.
    func track(isrc: String) async throws -> Track?
    /// I candidati per un titolo e un artista. L'artista può essere vuoto: allora si cerca solo per titolo.
    func search(title: String, artist: String, limit: Int) async throws -> [Track]
    /// Quello che il servizio di partenza sa in più di un suo brano (di solito il codice ISRC), dal suo identificativo.
    /// Chi non lo sa fare torna `nil`.
    func enrich(sourceService: String, sourceID: String) async throws -> ImportedTrack?
}

/// Un catalogo finto, tutto in memoria: per i test e per le anteprime dell'interfaccia.
public actor InMemoryImportCatalog: ImportCatalog {
    private let tracks: [Track]
    private let enrichments: [String: ImportedTrack]
    private let delay: TimeInterval
    private let failing: Bool
    /// Quante ricerche ancora falliscono prima che il catalogo torni a rispondere (vedi `failingFirst`).
    private var failuresLeft: Int

    /// Quante volte è stato chiamato, e quante ricerche ha avuto in corso insieme.
    public private(set) var isrcLookups = 0
    public private(set) var searches = 0
    public private(set) var enrichCalls = 0
    public private(set) var maxInFlight = 0
    private var inFlight = 0

    /// - Parameters:
    ///   - enrichments: con chiave `servizio:identificativo`.
    ///   - delay: quanto dura ogni chiamata, per provare progresso e interruzione.
    ///   - failing: se vero ogni ricerca fallisce, come un catalogo irraggiungibile.
    ///   - failingFirst: le prime ricerche che falliscono, come un catalogo che per un po' dice «troppe richieste».
    public init(tracks: [Track], enrichments: [String: ImportedTrack] = [:], delay: TimeInterval = 0, failing: Bool = false,
                failingFirst: Int = 0) {
        self.tracks = tracks; self.enrichments = enrichments; self.delay = delay; self.failing = failing
        self.failuresLeft = failingFirst
    }

    public func track(isrc: String) async throws -> Track? {
        isrcLookups += 1
        try await work()
        let wanted = isrc.uppercased()
        return tracks.first { $0.isrc?.uppercased() == wanted }
    }

    public func search(title: String, artist: String, limit: Int) async throws -> [Track] {
        searches += 1
        try await work()
        if failing { throw ImportError.transport("catalogue unreachable") }
        if failuresLeft > 0 { failuresLeft -= 1; throw ImportError.rateLimited(retryAfter: nil) }
        let wantedTitle = Set(Normalize.tokens(title)), wantedArtist = Set(Normalize.tokens(artist))
        let ranked = tracks.compactMap { track -> (Track, Double)? in
            let titleWords = Set(Normalize.tokens(track.title))
            let shared = titleWords.intersection(wantedTitle).count
            guard shared > 0 else { return nil }
            var score = Double(shared) / Double(max(titleWords.count, wantedTitle.count))
            if !wantedArtist.isEmpty {
                let artistWords = Set(Normalize.tokens(track.artistLine))
                guard !artistWords.isDisjoint(with: wantedArtist) else { return nil }
                score += 1
            }
            return (track, score)
        }
        return ranked.enumerated().sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .prefix(max(0, limit)).map(\.element.0)
    }

    public func enrich(sourceService: String, sourceID: String) async throws -> ImportedTrack? {
        enrichCalls += 1
        try await work()
        return enrichments["\(sourceService):\(sourceID)"]
    }

    private func work() async throws {
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    }
}
