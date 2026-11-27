import Foundation

/// Dove sta il token della sessione fra un avvio e l'altro. L'app ci mette il portachiavi; qui ci sono una versione
/// in memoria e una su file.
public protocol SessionStore: Sendable {
    func load() throws -> String?
    func save(_ token: String) throws
    func clear() throws
}

/// Solo in memoria: sparisce con il processo. Per le prove e per chi non vuole restare dentro.
public final class InMemorySessionStore: SessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(token: String? = nil) {
        self.token = token
    }

    public func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    public func save(_ token: String) {
        lock.lock()
        self.token = token
        lock.unlock()
    }

    public func clear() {
        lock.lock()
        token = nil
        lock.unlock()
    }
}

/// Su un file leggibile solo dal proprietario (permessi 0600), in una cartella scelta da chi lo crea.
public struct FileSessionStore: SessionStore {
    public enum StoreError: Error, Sendable, Equatable {
        case cannotWrite(String)
    }

    public let directory: URL
    public let fileName: String

    public init(directory: URL, fileName: String = "session") {
        self.directory = directory; self.fileName = fileName
    }

    public var fileURL: URL { directory.appendingPathComponent(fileName, isDirectory: false) }

    public func load() throws -> String? {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Se qualcuno ha allargato i permessi, tornano stretti alla prima lettura.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public func save(_ token: String) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: directory.path) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        // Il file nasce già chiuso agli altri e prende il posto di quello vecchio con un cambio di nome: il token non
        // sta mai, nemmeno per un momento, in un file che altri possono leggere, e non resta mai scritto a metà.
        let temporary = directory.appendingPathComponent(".\(fileName).\(UUID().uuidString)", isDirectory: false)
        guard manager.createFile(atPath: temporary.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw StoreError.cannotWrite(temporary.path)
        }
        do {
            if manager.fileExists(atPath: fileURL.path) {
                _ = try manager.replaceItemAt(fileURL, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: fileURL)
            }
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public func clear() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}
