import Foundation

/// Un valore JSON qualunque. Serve dove il server conserva quello che riceve senza guardarci dentro (la vetrina del
/// profilo, i dati di una notifica, le istantanee di album e artisti) e per non perdere i campi che un client più
/// nuovo potrebbe aver aggiunto.
public enum JSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .number(let value):
            // I numeri interi escono senza virgola: il server li confronta e li ristampa così.
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 { try c.encode(Int64(value)) } else { try c.encode(value) }
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }

    public var stringValue: String? { if case .string(let value) = self { return value } else { return nil } }
    public var boolValue: Bool? { if case .bool(let value) = self { return value } else { return nil } }
    public var doubleValue: Double? { if case .number(let value) = self { return value } else { return nil } }
    public var intValue: Int? {
        guard case .number(let value) = self, value.rounded() == value, abs(value) < 9_007_199_254_740_992 else { return nil }
        return Int(value)
    }
    public var arrayValue: [JSONValue]? { if case .array(let value) = self { return value } else { return nil } }
    public var objectValue: [String: JSONValue]? { if case .object(let value) = self { return value } else { return nil } }
    public var isNull: Bool { self == .null }

    public subscript(key: String) -> JSONValue? { objectValue?[key] }

    /// Qualunque valore codificabile visto come JSON generico (per esempio un brano dentro la vetrina del profilo).
    public init<T: Encodable>(encoding value: T) throws {
        self = try Coding.decoder().decode(JSONValue.self, from: Coding.encoder().encode(value))
    }

    /// Il percorso inverso: il JSON generico letto come un tipo preciso.
    public func decoded<T: Decodable>(as type: T.Type = T.self) throws -> T {
        try Coding.decoder().decode(type, from: Coding.encoder().encode(self))
    }
}

/// Codificatori già impostati come serve al server: chiavi in ordine (le richieste si ripetono uguali, e le prove le
/// confrontano) e barre non raddoppiate (un'istantanea ha al massimo 2 kB: ogni byte conta).
enum Coding {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func decoder() -> JSONDecoder { JSONDecoder() }
}
