import Foundation

/// La memoria di quale video corrisponde a quale brano: un piccolo file JSON, così lo stesso brano non si cerca due volte.
/// Si ricorda anche «non c'è», per qualche giorno.
public actor WebResolutionCache {
    public struct Entry: Codable, Sendable, Equatable {
        public var videoID: String?
        public var durationMs: Int?
        public var savedAt: Date
        /// Vero se il video non è la stessa registrazione trovata dalla ricerca ma una versione scelta (da chi ascolta, o
        /// da sola quando la ricerca stretta non trovava niente): la barra offre di cambiarla. Manca nei file vecchi.
        public var alternate: Bool? = nil
    }

    public enum Lookup: Sendable, Equatable {
        /// Mai cercato, o la memoria è scaduta.
        case unknown
        /// Cercato e non trovato, di recente.
        case missing
        case found(videoID: String, durationMs: Int?)
    }

    public static let fileName = "youtube-resolutions.json"
    static let foundLifetime: TimeInterval = 180 * 86_400
    static let missingLifetime: TimeInterval = 7 * 86_400
    static let limit = 5_000
    /// I «non c'è» scritti prima del 3 dicembre 2026 non contano più: allora la ricerca non provava le altre versioni,
    /// e tanti brani finivano sull'anteprima di trenta secondi anche se il sito li aveva interi.
    static let missingValidSince = Date(timeIntervalSince1970: 1_796_256_000)

    private let file: URL
    private let now: @Sendable () -> Date
    private var entries: [String: Entry]?

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = directory.appendingPathComponent(Self.fileName)
        self.now = now
    }

    public func lookup(_ key: String) -> Lookup {
        guard let entry = load()[key] else { return .unknown }
        let age = now().timeIntervalSince(entry.savedAt)
        if let videoID = entry.videoID {
            return age < Self.foundLifetime ? .found(videoID: videoID, durationMs: entry.durationMs) : .unknown
        }
        return age < Self.missingLifetime && entry.savedAt >= Self.missingValidSince ? .missing : .unknown
    }

    public func store(_ key: String, videoID: String, durationMs: Int?, alternate: Bool = false) {
        write(key, Entry(videoID: videoID, durationMs: durationMs, savedAt: now(), alternate: alternate ? true : nil))
    }

    /// Vero se per quel brano si ricorda una versione scelta, non la stessa registrazione della ricerca.
    public func isAlternate(_ key: String) -> Bool {
        guard let entry = load()[key], entry.videoID != nil else { return false }
        return entry.alternate == true
    }

    public func storeMissing(_ key: String) {
        write(key, Entry(videoID: nil, durationMs: nil, savedAt: now()))
    }

    public func forget(_ key: String) {
        var all = load()
        guard all.removeValue(forKey: key) != nil else { return }
        entries = all
        save(all)
    }

    public var count: Int { load().count }

    private func write(_ key: String, _ entry: Entry) {
        var all = load()
        all[key] = entry
        // troppi: via i più vecchi
        if all.count > Self.limit {
            let oldest = all.sorted { $0.value.savedAt < $1.value.savedAt }.prefix(all.count - Self.limit)
            for (key, _) in oldest { all.removeValue(forKey: key) }
        }
        entries = all
        save(all)
    }

    private func load() -> [String: Entry] {
        if let entries { return entries }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        // un file rovinato non è un errore: si riparte da vuoto
        let loaded = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([String: Entry].self, from: $0) } ?? [:]
        entries = loaded
        return loaded
    }

    private func save(_ all: [String: Entry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(all) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
