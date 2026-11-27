import Foundation

/// Chi siamo per i servizi che chiamiamo: nome, versione e sito. Arriva da fuori (dall'app), così il nome del
/// prodotto non sta scritto in questo pacchetto e chi lo riusa si presenta col suo.
public struct ClientIdentity: Sendable, Hashable, Codable {
    public var name: String
    public var version: String
    public var homepage: URL?

    public init(name: String, version: String, homepage: URL? = nil) {
        self.name = name; self.version = version; self.homepage = homepage
    }

    /// `Nome/1.0 (https://sito)`: la forma che i servizi liberi chiedono per sapere chi li chiama e dove scrivergli.
    public var userAgent: String {
        let base = "\(Self.token(name))/\(Self.token(version))"
        guard let homepage else { return base }
        return "\(base) (\(homepage.absoluteString))"
    }

    /// Senza a capo né caratteri di controllo: finirebbero dentro un'intestazione.
    static func token(_ s: String) -> String {
        let clean = s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        return String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespaces)
    }
}
