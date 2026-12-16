import Foundation
import PlayerModels

/// Trova l'audio di un brano chiedendo alle sorgenti accese, nell'ordine scelto dall'utente.
///
/// - Ogni sorgente ha un tempo massimo (sei secondi di serie): una lenta non ferma le altre.
/// - Chi ha risposto si ricorda su disco per trenta giorni (chiave del brano → sorgente e suo riferimento), così la
///   volta dopo si va dritti lì. Un «non ce l'ho» si ricorda per sei ore; un errore o un ritardo solo per due minuti
///   e solo in memoria, perché di solito è la rete, non la sorgente.
/// - Le sorgenti di sole anteprime vanno sempre in fondo, qualunque ordine si scelga, e la risposta lo dice.
///
/// Le sorgenti si registrano anche da fuori di questo pacchetto: qualunque tipo che rispetta `PlaybackSource`.
public actor SourceResolver {
    /// Le scelte dell'utente, da salvare dove l'app tiene le sue impostazioni.
    public struct Settings: Sendable, Codable, Equatable {
        /// Gli identificativi delle sorgenti, nell'ordine in cui chiedere.
        public var order: [String]
        /// Le sorgenti spente.
        public var disabled: Set<String>

        public init(order: [String] = [], disabled: Set<String> = []) {
            self.order = order; self.disabled = disabled
        }
    }

    public struct SourceInfo: Sendable, Equatable, Identifiable {
        public var id: String
        public var displayName: String
        public var isEnabled: Bool
        public var isPreviewOnly: Bool
    }

    public enum Outcome: Sendable, Equatable {
        case found
        case notFound
        case timedOut
        case failed
        /// Non chiesta: aveva già detto di no, o aveva appena dato errore.
        case skipped
    }

    public struct Attempt: Sendable, Equatable {
        public var sourceID: String
        public var outcome: Outcome
    }

    public struct Resolution: Sendable, Equatable {
        /// L'audio, o `nil` se nessuna sorgente ce l'ha.
        public var playable: Playable?
        /// Chi ha risposto.
        public var sourceID: String?
        public var sourceName: String?
        /// Vero se è solo un'anteprima: chi mostra lo deve dire.
        public var isPreview: Bool
        /// Vero se si è andati dritti alla sorgente ricordata.
        public var fromMemory: Bool
        /// Le sorgenti provate, in ordine, e com'è andata con ognuna.
        public var attempts: [Attempt]
    }

    struct Memory: Codable {
        struct Success: Codable {
            var source: String
            var reference: String?
            var savedAt: Date
        }
        var schema = 1
        var successes: [String: Success] = [:]
        /// Chiave del brano → sorgente → quando ha detto di no.
        var misses: [String: [String: Date]] = [:]
    }

    public static let successLifetime: TimeInterval = 30 * 24 * 3600
    public static let missLifetime: TimeInterval = 6 * 3600
    static let errorLifetime: TimeInterval = 120
    static let memoryLimit = 5000

    private var sources: [any PlaybackSource] = []
    private var disabled: Set<String> = []
    private let timeout: TimeInterval
    private let timeouts: [String: TimeInterval]
    private let file: URL?
    private let now: @Sendable () -> Date
    private let sleep: Sleeper
    private var memory: Memory
    private var errors: [String: Date] = [:]
    private var running: [String: Task<Resolution, Never>] = [:]

    /// - Parameters:
    ///   - sources: le sorgenti, nell'ordine in cui chiedere.
    ///   - cacheDirectory: dove ricordare chi ha risposto; senza, si ricorda solo finché l'app è aperta.
    ///   - timeout: il tempo massimo per ogni sorgente.
    ///   - timeouts: tempi diversi per alcune sorgenti (per identificativo): una che la prima volta deve aprire una
    ///     pagina, per esempio, ha bisogno di più tempo delle altre.
    public init(sources: [any PlaybackSource] = [], cacheDirectory: URL? = nil, timeout: TimeInterval = 6,
                timeouts: [String: TimeInterval] = [:],
                now: @escaping @Sendable () -> Date = { Date() }, sleep: @escaping Sleeper = Pause.sleep) {
        self.sources = sources
        self.timeout = timeout
        self.timeouts = timeouts
        self.now = now
        self.sleep = sleep
        file = cacheDirectory?.appendingPathComponent("sources-memory.json")
        let saved = file.flatMap { DiskJSON.read(Memory.self, at: $0) }
        memory = saved?.schema == 1 ? (saved ?? Memory()) : Memory()
    }

    // MARK: Le sorgenti

    /// Aggiunge una sorgente in fondo (o al posto dato). Una con lo stesso `id` prende il posto di quella di prima.
    public func register(_ source: any PlaybackSource, at index: Int? = nil) {
        if let existing = sources.firstIndex(where: { $0.id == source.id }) {
            sources[existing] = source
        } else if let index, sources.indices.contains(index) {
            sources.insert(source, at: index)
        } else {
            sources.append(source)
        }
    }

    public func unregister(id: String) {
        sources.removeAll { $0.id == id }
    }

    public func setEnabled(_ enabled: Bool, id: String) {
        if enabled { disabled.remove(id) } else { disabled.insert(id) }
    }

    /// Mette le sorgenti nell'ordine dato; quelle non nominate restano in fondo, nell'ordine che avevano.
    public func setOrder(_ ids: [String]) {
        let named = ids.compactMap { id in sources.first { $0.id == id } }
        let rest = sources.filter { source in !ids.contains(source.id) }
        sources = named + rest
    }

    public var settings: Settings {
        Settings(order: sources.map(\.id), disabled: disabled)
    }

    public func apply(_ settings: Settings) {
        setOrder(settings.order)
        disabled = settings.disabled
    }

    /// Le sorgenti nell'ordine in cui si chiederanno davvero: le anteprime in fondo.
    public func list() -> [SourceInfo] {
        let all = sources.filter { !$0.isPreviewOnly } + sources.filter(\.isPreviewOnly)
        return all.map { SourceInfo(id: $0.id, displayName: $0.displayName, isEnabled: !disabled.contains($0.id), isPreviewOnly: $0.isPreviewOnly) }
    }

    private func enabledInOrder() -> [any PlaybackSource] {
        let on = sources.filter { !disabled.contains($0.id) }
        return on.filter { !$0.isPreviewOnly } + on.filter(\.isPreviewOnly)
    }

    // MARK: Trovare l'audio

    /// L'audio di un brano. Non lancia mai: se nessuna sorgente ce l'ha, `playable` è `nil` e `attempts` dice perché.
    public func resolve(_ track: Track) async -> Resolution {
        // il brano dopo si cerca in anticipo, e intanto può chiederlo anche lo schermo: una ricerca sola
        if let task = running[track.key] { return await task.value }
        let task = Task { await self.work(track) }
        running[track.key] = task
        let resolution = await task.value
        running[track.key] = nil
        return resolution
    }

    /// Dimentica chi aveva (o non aveva) un brano: la prossima volta si chiede a tutte.
    public func forget(_ track: Track) {
        memory.successes[track.key] = nil
        memory.misses[track.key] = nil
        for source in sources { errors[track.key + "|" + source.id] = nil }
        persist()
    }

    /// La ricerca nei cataloghi propri delle sorgenti accese, una dopo l'altra; chi dà errore si salta.
    public func search(_ query: String, limit: Int) async -> [(source: SourceInfo, tracks: [Track])] {
        var out: [(source: SourceInfo, tracks: [Track])] = []
        for source in enabledInOrder() where !source.isPreviewOnly {
            let timeout = timeout, sleep = sleep
            let tracks = (try? await Deadline.run(seconds: timeout, sleep: sleep) { try await source.search(query, limit: limit) }) ?? []
            guard !tracks.isEmpty else { continue }
            out.append((SourceInfo(id: source.id, displayName: source.displayName, isEnabled: true, isPreviewOnly: false), tracks))
        }
        return out
    }

    private func work(_ track: Track) async -> Resolution {
        let key = track.key
        // un brano che una sorgente dice suo si chiede solo a lei (se è accesa): le altre lo cercherebbero per titolo e
        // al massimo troverebbero un'altra canzone
        if let owner = sources.first(where: { $0.claims(track) }) {
            guard !disabled.contains(owner.id) else {
                return Resolution(playable: nil, sourceID: nil, sourceName: nil, isPreview: false, fromMemory: false,
                                  attempts: [Attempt(sourceID: owner.id, outcome: .skipped)])
            }
            let (outcome, playable) = await ask(owner, track, reference: nil)
            let attempts = [Attempt(sourceID: owner.id, outcome: outcome)]
            if let playable { return found(playable, by: owner, track: track, fromMemory: false, attempts: attempts) }
            return Resolution(playable: nil, sourceID: nil, sourceName: nil, isPreview: false, fromMemory: false, attempts: attempts)
        }
        let order = enabledInOrder()
        var attempts: [Attempt] = []
        var tried = Set<String>()

        // chi aveva risposto l'altra volta, se è ancora accesa e non è un'anteprima: un'anteprima ricordata non deve
        // passare davanti a una sorgente che nel frattempo potrebbe avere il brano intero
        if let hit = memory.successes[key], now().timeIntervalSince(hit.savedAt) < Self.successLifetime,
           let source = order.first(where: { $0.id == hit.source }), !source.isPreviewOnly {
            tried.insert(source.id)
            let (outcome, playable) = await ask(source, track, reference: hit.reference)
            attempts.append(Attempt(sourceID: source.id, outcome: outcome))
            if let playable { return found(playable, by: source, track: track, fromMemory: true, attempts: attempts) }
            memory.successes[key] = nil
            note(outcome, key: key, source: source.id)
        }

        for source in order where !tried.contains(source.id) {
            if let missed = memory.misses[key]?[source.id], now().timeIntervalSince(missed) < Self.missLifetime {
                attempts.append(Attempt(sourceID: source.id, outcome: .skipped)); continue
            }
            if let failed = errors[key + "|" + source.id], now().timeIntervalSince(failed) < Self.errorLifetime {
                attempts.append(Attempt(sourceID: source.id, outcome: .skipped)); continue
            }
            let (outcome, playable) = await ask(source, track, reference: nil)
            attempts.append(Attempt(sourceID: source.id, outcome: outcome))
            if let playable { return found(playable, by: source, track: track, fromMemory: false, attempts: attempts) }
            note(outcome, key: key, source: source.id)
        }
        persist()
        return Resolution(playable: nil, sourceID: nil, sourceName: nil, isPreview: false, fromMemory: false, attempts: attempts)
    }

    /// Chiede a una sorgente, col suo tempo massimo. Col riferimento ricordato prova prima quello, che non costa ricerche.
    private func ask(_ source: any PlaybackSource, _ track: Track, reference: String?) async -> (Outcome, Playable?) {
        do {
            let playable = try await Deadline.run(seconds: timeouts[source.id] ?? timeout, sleep: sleep) { () -> Playable? in
                if let reference, let direct = try await source.playable(reference: reference, track: track) { return direct }
                return try await source.resolve(track)
            }
            return (playable == nil ? .notFound : .found, playable)
        } catch is TimeoutError {
            return (.timedOut, nil)
        } catch {
            return (.failed, nil)
        }
    }

    private func note(_ outcome: Outcome, key: String, source: String) {
        switch outcome {
        case .notFound: memory.misses[key, default: [:]][source] = now()
        case .timedOut, .failed: errors[key + "|" + source] = now()
        case .found, .skipped: break
        }
    }

    private func found(_ playable: Playable, by source: any PlaybackSource, track: Track, fromMemory: Bool, attempts: [Attempt]) -> Resolution {
        var playable = playable
        if source.isPreviewOnly { playable.isPreview = true }
        memory.successes[track.key] = Memory.Success(source: source.id, reference: source.reference(for: playable), savedAt: now())
        memory.misses[track.key]?[source.id] = nil
        persist()
        return Resolution(playable: playable, sourceID: source.id, sourceName: source.displayName, isPreview: playable.isPreview,
                          fromMemory: fromMemory, attempts: attempts)
    }

    /// Scrive la memoria su disco, senza le voci scadute e senza lasciarla crescere all'infinito.
    private func persist() {
        let date = now()
        memory.successes = memory.successes.filter { date.timeIntervalSince($0.value.savedAt) < Self.successLifetime }
        for (key, bySource) in memory.misses {
            let live = bySource.filter { date.timeIntervalSince($0.value) < Self.missLifetime }
            memory.misses[key] = live.isEmpty ? nil : live
        }
        errors = errors.filter { date.timeIntervalSince($0.value) < Self.errorLifetime }
        if memory.successes.count > Self.memoryLimit {
            let oldest = memory.successes.sorted { $0.value.savedAt < $1.value.savedAt }.prefix(memory.successes.count - Self.memoryLimit)
            for (key, _) in oldest { memory.successes[key] = nil }
        }
        if memory.misses.count > Self.memoryLimit { memory.misses.removeAll() }
        if let file { DiskJSON.write(memory, to: file) }
    }
}
