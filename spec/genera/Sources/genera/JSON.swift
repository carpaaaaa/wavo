import Foundation

/// Un valore JSON scritto a mano: così si decide noi la forma dei file, senza le chiavi strane che darebbero i tipi
/// dei pacchetti codificati da soli. Le chiavi escono in ordine alfabetico, quindi il file è sempre lo stesso.
indirect enum J: Encodable, Sendable {
    case null
    case b(Bool)
    case i(Int)
    case d(Double)
    case s(String)
    case a([J])
    case o([String: J])

    private struct Chiave: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var c = encoder.singleValueContainer(); try c.encodeNil()
        case .b(let v):
            var c = encoder.singleValueContainer(); try c.encode(v)
        case .i(let v):
            var c = encoder.singleValueContainer(); try c.encode(v)
        case .d(let v):
            var c = encoder.singleValueContainer(); try c.encode(v)
        case .s(let v):
            var c = encoder.singleValueContainer(); try c.encode(v)
        case .a(let v):
            var c = encoder.unkeyedContainer()
            for x in v { try c.encode(x) }
        case .o(let v):
            var c = encoder.container(keyedBy: Chiave.self)
            for (k, x) in v { try c.encode(x, forKey: Chiave(k)) }
        }
    }
}

extension J: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral,
             ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .s(value) }
    init(integerLiteral value: Int) { self = .i(value) }
    init(floatLiteral value: Double) { self = .d(value) }
    init(booleanLiteral value: Bool) { self = .b(value) }
    init(arrayLiteral elements: J...) { self = .a(elements) }
    init(dictionaryLiteral elements: (String, J)...) {
        var o: [String: J] = [:]
        for (k, v) in elements { o[k] = v }
        self = .o(o)
    }
    init(nilLiteral: ()) { self = .null }
}

/// Le conversioni che servono più spesso.
func j(_ v: String?) -> J { v.map(J.s) ?? .null }
func j(_ v: Int?) -> J { v.map(J.i) ?? .null }
func j(_ v: Double?) -> J { v.map(J.d) ?? .null }
/// Un numero a precisione singola diventa il double con lo stesso valore esatto.
func j(_ v: Float) -> J { .d(Double(v)) }
func j(_ v: Bool?) -> J { v.map(J.b) ?? .null }
func j(_ v: [String]) -> J { .a(v.map(J.s)) }
func j(_ v: [Double]) -> J { .a(v.map(J.d)) }
func j(_ v: [Float]) -> J { .a(v.map { .d(Double($0)) }) }
func j(_ v: [Int]) -> J { .a(v.map(J.i)) }
/// Un insieme esce ordinato: l'ordine di un `Set` cambia a ogni avvio.
func j(_ v: Set<String>) -> J { .a(v.sorted().map(J.s)) }

/// Scrive un file di `spec/fixtures`. I trattini lungo e medio, che le regole di casa non vogliono vedere scritti in
/// nessun file, escono come sequenze di escape JSON (barra, u, 2014 e 2013): per chi legge il JSON sono lo stesso carattere.
func scrivi(_ nome: String, _ valore: J, in cartella: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
    var testo = String(decoding: try encoder.encode(valore), as: UTF8.self)
    testo = testo.replacingOccurrences(of: "\u{2014}", with: "\\u2014").replacingOccurrences(of: "\u{2013}", with: "\\u2013")
    let file = cartella.appendingPathComponent(nome)
    try (testo + "\n").write(to: file, atomically: true, encoding: .utf8)
    print("scritto \(nome)")
}

/// L'intestazione di ogni file: da dove viene e che tolleranza usare nel confronto.
func intestazione(_ cosa: String, tolleranza: String) -> J {
    ["generator": "spec/genera (swift run --package-path spec/genera)", "about": .s(cosa), "tolerance": .s(tolleranza)]
}
