import Foundation

/// Letture prudenti da un JSON già aperto: ogni campo può mancare o essere di un altro tipo, e non deve far cadere niente.
enum JSON {
    static func parse(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func dict(_ value: Any?) -> [String: Any]? { value as? [String: Any] }
    static func array(_ value: Any?) -> [Any]? { value as? [Any] }

    /// Gli oggetti di una lista, scartando quello che oggetto non è.
    static func dicts(_ value: Any?) -> [[String: Any]] {
        (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    /// Una stringa non vuota, senza spazi ai bordi.
    static func text(_ value: Any?) -> String? {
        (value as? String)?.trimmed.nilIfEmpty
    }

    /// Un identificativo: i servizi lo scrivono a volte come numero e a volte come stringa.
    static func id(_ value: Any?) -> String? {
        if let text = text(value) { return text }
        if value is String { return nil }
        if let number = value as? Int { return String(number) }
        if let number = value as? Double, number.isFinite, abs(number) < 1e15, number == number.rounded() { return String(Int64(number)) }
        return nil
    }

    static func int(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text.trimmed) }
        if let number = value as? Int { return number }
        if let number = value as? Double, number.isFinite, abs(number) < 1e15 { return Int(number) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if value is String { return nil }
        return value as? Bool
    }

    /// Scende lungo un percorso di chiavi.
    static func path(_ value: Any?, _ keys: String...) -> Any? {
        var current = value
        for key in keys {
            guard let next = dict(current)?[key] else { return nil }
            current = next
        }
        return current
    }

    /// Cerca in profondità il primo oggetto che supera la prova: serve quando una pagina sposta i dati di un livello.
    /// I rami elencati in `skipping` non si aprono nemmeno.
    static func firstDict(in value: Any?, depth: Int = 12, skipping: Set<String> = [], where test: ([String: Any]) -> Bool) -> [String: Any]? {
        guard depth > 0 else { return nil }
        if let object = dict(value) {
            if test(object) { return object }
            for key in object.keys.sorted() where !skipping.contains(key) {
                if let found = firstDict(in: object[key], depth: depth - 1, skipping: skipping, where: test) { return found }
            }
        } else if let list = array(value) {
            for element in list {
                if let found = firstDict(in: element, depth: depth - 1, skipping: skipping, where: test) { return found }
            }
        }
        return nil
    }
}
