import Foundation

/// Chi siamo per il server: il nome e la versione dell'app. Il nome del prodotto arriva da qui e da nessun'altra parte.
public struct ClientIdentity: Sendable, Hashable {
    public var name: String
    public var version: String
    /// Come si chiama questo dispositivo nell'elenco delle sessioni. Se manca: nome, versione e sistema.
    public var deviceName: String?

    public init(name: String, version: String, deviceName: String? = nil) {
        self.name = name; self.version = version; self.deviceName = deviceName
    }

    /// Il sistema su cui gira, deciso alla compilazione.
    public static var platform: String {
        #if os(macOS)
        "macOS"
        #elseif os(iOS)
        "iOS"
        #elseif os(tvOS)
        "tvOS"
        #elseif os(watchOS)
        "watchOS"
        #elseif os(visionOS)
        "visionOS"
        #elseif os(Windows)
        "Windows"
        #elseif os(Linux)
        "Linux"
        #else
        "altro"
        #endif
    }

    /// `Nome/1.0 (macOS)`.
    public var userAgent: String {
        "\(Self.token(name))/\(Self.token(version)) (\(Self.platform))"
    }

    /// Il campo `device` delle sessioni: testo libero, al massimo 100 caratteri (il limite del server).
    public var device: String {
        let custom = Self.clean(deviceName ?? "")
        let text = custom.isEmpty ? "\(Self.clean(name)) \(Self.clean(version)) (\(Self.platform))" : custom
        return String(text.prefix(100))
    }

    /// Senza a capo né caratteri di controllo: finirebbero dentro un'intestazione.
    static func clean(_ s: String) -> String {
        let kept = s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
    }

    /// Come `clean`, e senza spazi né barre: il nome e la versione sono un pezzo solo dell'intestazione.
    static func token(_ s: String) -> String {
        let ascii = clean(s).unicodeScalars.map { scalar -> Character in
            scalar.isASCII && scalar != " " && scalar != "/" && scalar != "(" && scalar != ")" ? Character(scalar) : "-"
        }
        return String(ascii)
    }
}
