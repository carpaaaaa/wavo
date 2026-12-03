import Foundation
import PlayerModels

/// Un confronto avviato: il progresso da ascoltare, il risultato da aspettare, e il modo di fermarlo.
public struct ImportRun: Sendable {
    public let progress: AsyncStream<ImportProgress>
    private let task: Task<[MatchedCollection], Error>

    init(progress: AsyncStream<ImportProgress>, task: Task<[MatchedCollection], Error>) {
        self.progress = progress; self.task = task
    }

    /// Le raccolte confrontate, nello stesso ordine. Lancia `CancellationError` se è stato fermato.
    public func result() async throws -> [MatchedCollection] {
        try await task.value
    }

    public func cancel() {
        task.cancel()
    }
}

/// Cerca nel catalogo dell'app ogni brano importato.
///
/// Per ognuno: prima il codice ISRC; se manca, lo chiede al servizio di partenza; poi la ricerca per titolo e
/// primo artista, e infine per solo titolo. I candidati si pesano con `TrackMatcher`: sopra la soglia alta è lui,
/// fra le due soglie decide la persona, sotto non c'è. Un matcher vale per una sessione di importazione: le
/// ricerche uguali si fanno una volta sola.
public actor ImportMatcher {
    public struct Options: Sendable {
        /// Quante ricerche al catalogo possono andare insieme.
        public var concurrency = 4
        /// Quanti candidati chiedere al catalogo per ogni ricerca.
        public var searchLimit = 10
        public var removeDuplicates = true
        /// Chiedere al servizio di partenza quello che manca (il codice ISRC) prima di cercare.
        public var enrich = true
        public var accept = TrackMatcher.accept
        public var ask = TrackMatcher.ask
        /// Le attese prima di rifare una chiamata al catalogo andata male (troppe richieste, rete): una per ogni nuovo
        /// tentativo. Un catalogo che per un attimo dice di no non deve far finire un brano fra i mancanti.
        public var retryDelays: [TimeInterval] = [2, 6, 15]
        /// Come si aspetta: le prove lo cambiano per non aspettare davvero.
        public var pause: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

        public init() {}
    }

    private let catalog: any ImportCatalog
    private let options: Options
    private let memory: (any MatchMemory)?
    // le chiamate in corso o già finite, per chiave: chi arriva dopo aspetta la stessa
    private var isrcLookups: [String: Task<Track?, Error>] = [:]
    private var searches: [String: Task<[Track], Error>] = [:]
    private var enrichments: [String: Task<ImportedTrack?, Error>] = [:]

    /// - Parameter memory: le corrispondenze sicure delle importazioni passate; quelle nuove ci finiscono dentro.
    public init(catalog: any ImportCatalog, options: Options = Options(), memory: (any MatchMemory)? = nil) {
        self.catalog = catalog; self.options = options; self.memory = memory
    }

    // MARK: Avviare

    /// Avvia il confronto di tutte le raccolte e torna subito: il progresso arriva dal flusso.
    public nonisolated func start(_ bundle: ImportBundle) -> ImportRun {
        let (stream, continuation) = AsyncStream<ImportProgress>.makeStream(bufferingPolicy: .unbounded)
        let task = Task {
            defer { continuation.finish() }
            return try await self.match(bundle.collections, progress: continuation)
        }
        return ImportRun(progress: stream, task: task)
    }

    public func match(_ collection: ImportedCollection, progress: AsyncStream<ImportProgress>.Continuation? = nil) async throws -> MatchedCollection {
        try await match([collection], progress: progress)[0]
    }

    /// Confronta più raccolte; il progresso conta i brani di tutte insieme.
    public func match(_ collections: [ImportedCollection], progress: AsyncStream<ImportProgress>.Continuation? = nil) async throws -> [MatchedCollection] {
        // prima i doppioni, così il totale è quello vero
        let prepared: [(tracks: [ImportedTrack], removed: Int)] = collections.map { collection in
            guard options.removeDuplicates else { return (collection.items, 0) }
            let (kept, removed) = ImportDeduplicator.deduplicate(collection.items)
            return (kept, removed)
        }
        let total = prepared.reduce(0) { $0 + $1.tracks.count }
        // una finestra sola per tutte le raccolte: finita una playlist non si aspetta che si svuoti prima di
        // cominciare la dopo (con tante playlist piccole la finestra restava mezza vuota a ogni passaggio)
        let work: [(collection: Int, index: Int, track: ImportedTrack)] = prepared.enumerated().flatMap { c, entry in
            entry.tracks.enumerated().map { (c, $0.offset, $0.element) }
        }
        var outcomes: [[(ImportedTrack, MatchOutcome)?]] = prepared.map { [(ImportedTrack, MatchOutcome)?](repeating: nil, count: $0.tracks.count) }
        var done = 0
        try await withThrowingTaskGroup(of: (Int, ImportedTrack, MatchOutcome).self) { group in
            var next = 0
            func add(_ position: Int) {
                let track = work[position].track
                group.addTask { let (enriched, outcome) = try await self.outcome(for: track); return (position, enriched, outcome) }
            }
            // una finestra che scorre: mai più di `concurrency` brani in lavorazione
            while next < min(max(1, options.concurrency), work.count) { add(next); next += 1 }
            if let first = work.first { progress?.yield(ImportProgress(done: done, total: total, currentTitle: first.track.title)) }
            while let (position, enriched, outcome) = try await group.next() {
                let item = work[position]
                outcomes[item.collection][item.index] = (enriched, outcome)
                done += 1
                var current = item.track.title
                if next < work.count {
                    add(next)
                    current = work[next].track.title
                    next += 1
                }
                progress?.yield(ImportProgress(done: done, total: total, currentTitle: current))
            }
        }
        return zip(collections, prepared).enumerated().map { c, pair in
            assemble(pair.0, outcomes: outcomes[c].compactMap { $0 }, removedBefore: pair.1.removed)
        }
    }

    /// Riprova i brani ancora senza corrispondente (non quelli su cui la persona ha già deciso), per esempio
    /// quando il catalogo è cresciuto o era irraggiungibile. L'ordine non cambia.
    public func rematch(_ collection: MatchedCollection) async throws -> MatchedCollection {
        var updated = collection
        for index in updated.items.indices where !updated.items[index].isMatched && !updated.items[index].chosenByPerson {
            let (enriched, outcome) = try await outcome(for: updated.items[index].imported)
            updated.items[index].imported = enriched
            updated.items[index].outcome = outcome
            if case .matched(let track, _) = outcome { updated.items[index].track = track } else { updated.items[index].track = enriched.snapshot() }
        }
        return updated
    }

    // MARK: Un brano

    private func outcome(for original: ImportedTrack) async throws -> (ImportedTrack, MatchOutcome) {
        try Task.checkCancellation()
        var track = original
        guard !track.title.trimmed.isEmpty else { return (track, .missing(reason: .noTitle)) }
        // già confrontato in un'importazione passata: nessuna chiamata al catalogo
        let key = original.memoryKey
        if let memory, let key, let known = await memory.recall(key) { return (track, .matched(known.track, score: known.score)) }
        let (enriched, outcome) = try await lookUp(track)
        if let memory, let key, case .matched(let found, let score) = outcome {
            await memory.remember(key, RememberedMatch(track: found, score: score))
        }
        return (enriched, outcome)
    }

    private func lookUp(_ original: ImportedTrack) async throws -> (ImportedTrack, MatchOutcome) {
        var track = original

        // 1. il codice ISRC: se il catalogo lo conosce, è lui senza discussioni
        if ImportText.isrc(track.isrc) == nil, options.enrich, let service = track.sourceService, let id = track.sourceID {
            if let extra = try? await enrichment(service: service, id: id) {
                track.isrc = track.isrc ?? extra.isrc
                track.durationMs = track.durationMs ?? extra.durationMs
                track.album = track.album ?? extra.album
            }
            try Task.checkCancellation()
        }
        if let code = ImportText.isrc(track.isrc) {
            if let hit = try? await lookup(isrc: code) { return (track, .matched(hit, score: 1)) }
            try Task.checkCancellation()
        }

        // 2. la ricerca: titolo ripulito e primo artista, poi solo il titolo
        let wanted = TrackMatcher.Candidate(title: track.title, artist: track.artist, album: track.album, durationMs: track.durationMs,
                                            isrc: ImportText.isrc(track.isrc))
        let title = Normalize.cleanTitle(track.title).nilIfEmpty ?? track.title
        let artist = track.firstArtist.trimmed
        var failure: String?
        var candidates: [Track] = []
        do {
            candidates = try await search(title: title, artist: artist)
        } catch {
            try Task.checkCancellation()
            failure = error.localizedDescription
        }
        var scored = score(candidates, against: wanted)
        if (scored.first?.score ?? 0) < options.accept, !artist.isEmpty {
            do {
                let known = Set(candidates.map(\.key))
                candidates += try await search(title: title, artist: "").filter { !known.contains($0.key) }
                scored = score(candidates, against: wanted)
            } catch {
                try Task.checkCancellation()
                failure = failure ?? error.localizedDescription
            }
        }

        guard let best = scored.first else {
            return (track, .missing(reason: failure.map { .lookupFailed($0) } ?? .noResults))
        }
        if best.score >= options.accept { return (track, .matched(best.track, score: best.score)) }
        // senza artista il punteggio non può salire: si lascia scegliere alla persona fra i titoli uguali
        let titleOnly = artist.isEmpty && best.score >= 0.45
        if best.score >= options.ask || titleOnly {
            let floor = titleOnly ? 0.45 : 0.4
            let shortlist = scored.prefix(3).enumerated().filter { $0.offset == 0 || $0.element.score >= floor }.map(\.element)
            return (track, .uncertain(shortlist))
        }
        // la ricerca giusta (titolo e artista) non ha risposto: un candidato scarso del solo titolo non dice che il
        // brano manca, dice che non si è potuto controllare
        if let failure { return (track, .missing(reason: .lookupFailed(failure))) }
        return (track, .missing(reason: .lowScore(best: best.score)))
    }

    /// I candidati col loro punteggio, dal più simile; a parità resta l'ordine del catalogo.
    private func score(_ candidates: [Track], against wanted: TrackMatcher.Candidate) -> [ScoredTrack] {
        candidates.enumerated()
            .map { (offset: $0.offset, scored: ScoredTrack(track: $0.element, score: TrackMatcher.score(wanted, TrackMatcher.Candidate($0.element)))) }
            .sorted { $0.scored.score != $1.scored.score ? $0.scored.score > $1.scored.score : $0.offset < $1.offset }
            .map(\.scored)
    }

    // MARK: Chiamate al catalogo, una sola per chiave

    private func lookup(isrc code: String) async throws -> Track? {
        if let running = isrcLookups[code] { return try await value(of: running) }
        let catalog = catalog
        let task = Task { try await Self.retrying(options) { try await catalog.track(isrc: code) } }
        isrcLookups[code] = task
        do { return try await value(of: task) } catch { isrcLookups[code] = nil; throw error }
    }

    private func search(title: String, artist: String) async throws -> [Track] {
        let key = Normalize.fold(title) + "|" + Normalize.fold(artist) + "|" + title.lowercased()
        if let running = searches[key] { return try await value(of: running) }
        let catalog = catalog, limit = options.searchLimit, options = options
        let task = Task { try await Self.retrying(options) { try await catalog.search(title: title, artist: artist, limit: limit) } }
        searches[key] = task
        do { return try await value(of: task) } catch { searches[key] = nil; throw error }
    }

    private func enrichment(service: String, id: String) async throws -> ImportedTrack? {
        let key = service + ":" + id
        if let running = enrichments[key] { return try await value(of: running) }
        let catalog = catalog, options = options
        let task = Task { try await Self.retrying(options) { try await catalog.enrich(sourceService: service, sourceID: id) } }
        enrichments[key] = task
        do { return try await value(of: task) } catch { enrichments[key] = nil; throw error }
    }

    /// Una chiamata al catalogo, rifatta dopo le attese di `retryDelays` finché riesce. Fermarsi resta fermarsi.
    private static func retrying<T: Sendable>(_ options: Options, _ call: @Sendable () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do { return try await call() } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                guard attempt < options.retryDelays.count else { throw error }
                // il catalogo può dire quanto aspettare: non meno di quello
                var wait = options.retryDelays[attempt]
                if case ImportError.rateLimited(let after?) = error { wait = max(wait, min(after, 60)) }
                attempt += 1
                try await options.pause(wait)
            }
        }
    }

    /// Aspetta una chiamata condivisa; se chi aspetta viene fermato, si ferma anche lei.
    private func value<T: Sendable>(of task: Task<T, Error>) async throws -> T {
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: Comporre

    private func assemble(_ collection: ImportedCollection, outcomes: [(ImportedTrack, MatchOutcome)], removedBefore: Int) -> MatchedCollection {
        var items: [MatchedItem] = []
        var keys: Set<String> = []
        var removed = removedBefore
        for (imported, outcome) in outcomes {
            let track: Track
            if case .matched(let found, _) = outcome {
                // due voci diverse nella sorgente che nel catalogo sono lo stesso brano
                if options.removeDuplicates, !keys.insert(found.key).inserted { removed += 1; continue }
                track = found
            } else {
                track = imported.snapshot()
            }
            items.append(MatchedItem(id: items.count, imported: imported, outcome: outcome, track: track))
        }
        return MatchedCollection(name: collection.name, kind: collection.kind, description: collection.description, origin: collection.origin,
                                 completeness: collection.completeness, sourceURL: collection.sourceURL, items: items,
                                 albums: collection.albums, artists: collection.artists, duplicatesRemoved: removed)
    }
}
