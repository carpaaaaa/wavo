import Foundation

/// Un istante come lo scrive il server: millisecondi dall'epoch Unix. Tiene il numero esatto (serve uguale per i
/// parametri `since`) e lo dà anche come `Date`.
public struct ServerTime: Hashable, Sendable, Comparable, Codable, CustomStringConvertible {
    public var milliseconds: Int64

    public init(milliseconds: Int64) {
        self.milliseconds = milliseconds
    }

    public init(_ date: Date) {
        milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    public var date: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let whole = try? c.decode(Int64.self) {
            milliseconds = whole
        } else {
            // Un numero con la virgola (un client che codifica le date con le frazioni): si arrotonda come fa il server.
            milliseconds = Int64(try c.decode(Double.self).rounded())
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(milliseconds)
    }

    public static func < (a: ServerTime, b: ServerTime) -> Bool { a.milliseconds < b.milliseconds }

    public var description: String { String(milliseconds) }
}

/// Un valore scelto da un elenco che il server può allungare: quello che non si conosce ancora resta com'è scritto,
/// invece di far fallire la lettura di tutta la risposta.
public protocol OpenValue: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible where RawValue == String {
    init(rawValue: String)
}

extension OpenValue {
    public var description: String { rawValue }
}
