import Foundation

/// Le risposte del catalogo tenute su disco: il catalogo non dice per quanto valgono (niente `Cache-Control`), quindi
/// senza questa ogni avvio richiedeva tutto da capo, e senza rete non c'era niente.
///
/// Un file per indirizzo, col nome fatto dall'indirizzo stesso (FNV-1a a 64 bit) e l'indirizzo scritto nella prima riga,
/// così due indirizzi con lo stesso nome non si scambiano mai le risposte. L'età è la data del file. Quando la cartella
/// passa `maxBytes` si tolgono le risposte più vecchie.
///
/// Chi decide per quanto vale una risposta è chi chiede (`DeezerCatalog.freshness`): qui si legge e si scrive e basta.
public actor CatalogDiskCache {
    public struct Hit: Sendable {
        public let data: Data
        /// Secondi da quando la risposta è arrivata.
        public let age: TimeInterval
    }

    private let directory: URL
    private let maxBytes: Int
    private var writesSincePrune = 0

    public init(directory: URL, maxBytes: Int = 60 * 1024 * 1024) {
        self.directory = directory
        self.maxBytes = maxBytes
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// La risposta salvata per l'indirizzo, di qualunque età (chi chiede decide se è ancora buona).
    public func read(_ url: URL) -> Hit? {
        let file = path(for: url)
        guard let raw = try? Data(contentsOf: file), let newline = raw.firstIndex(of: 0x0A),
              String(decoding: raw[raw.startIndex..<newline], as: UTF8.self) == url.absoluteString else { return nil }
        let written = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) ?? .distantPast
        return Hit(data: Data(raw[raw.index(after: newline)...]), age: max(0, Date().timeIntervalSince(written)))
    }

    public func write(_ data: Data, for url: URL) {
        var raw = Data(url.absoluteString.utf8)
        raw.append(0x0A)
        raw.append(data)
        try? raw.write(to: path(for: url), options: .atomic)
        writesSincePrune += 1
        if writesSincePrune >= 100 { prune() }
    }

    /// Toglie tutto: chi esce dall'account non lascia i suoi giri nel catalogo (le risposte non sono personali, ma
    /// dicono cosa si è cercato).
    public func clear() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        writesSincePrune = 0
    }

    /// Oltre la misura: via le più vecchie finché si torna sotto i tre quarti.
    func prune() {
        writesSincePrune = 0
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { file -> (URL, Date, Int)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        guard total > maxBytes else { return }
        entries.sort { $0.1 < $1.1 }
        for (file, _, size) in entries where total > maxBytes * 3 / 4 {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }

    private func path(for url: URL) -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return directory.appending(path: String(hash, radix: 16))
    }
}
