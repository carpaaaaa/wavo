import Foundation

/// File a colonne: virgola, punto e virgola o tabulazione, con campi fra virgolette che possono contenere
/// separatori, virgolette raddoppiate e ritorni a capo.
enum DelimitedText {
    /// Il testo di un file, qualunque sia la codifica con cui è stato salvato.
    static func decode(_ data: Data) -> String {
        var text: String
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            text = String(decoding: data.dropFirst(3), as: UTF8.self)
        } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let utf16 = String(data: data, encoding: .utf16) {
            text = utf16
        } else if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else if let latin = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) {
            // i vecchi file di playlist sono spesso in Latin-1
            text = latin
        } else {
            text = String(decoding: data, as: UTF8.self)
        }
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        return text
    }

    /// Il separatore più usato nella prima riga, fuori dalle virgolette. A parità vince la virgola.
    static func delimiter(for text: String) -> Unicode.Scalar {
        var counts: [Unicode.Scalar: Int] = [",": 0, ";": 0, "\t": 0]
        var inQuotes = false
        for scalar in text.unicodeScalars {
            if scalar == "\"" { inQuotes.toggle(); continue }
            if inQuotes { continue }
            if scalar == "\n" || scalar == "\r" {
                if counts.values.contains(where: { $0 > 0 }) { break }
                continue
            }
            if counts[scalar] != nil { counts[scalar, default: 0] += 1 }
        }
        let order: [Unicode.Scalar] = [",", ";", "\t"]
        return order.max { counts[$0, default: 0] < counts[$1, default: 0] } ?? ","
    }

    /// Le righe del file, ognuna coi suoi campi. `limit` ferma la lettura presto, per chi vuole solo l'intestazione.
    static func records(_ source: String, delimiter chosen: Unicode.Scalar? = nil, limit: Int? = nil) -> [[String]] {
        var text = Substring(source)
        var delimiter = chosen
        // la riga «sep=;» che alcuni fogli di calcolo mettono in cima
        if text.prefix(4).lowercased() == "sep=", let end = text.firstIndex(where: { $0.isNewline }) {
            let hint = text[text.index(text.startIndex, offsetBy: 4)..<end].unicodeScalars.first
            if delimiter == nil, let hint { delimiter = hint }
            text = text[text.index(after: end)...]
        }
        let separator = delimiter ?? self.delimiter(for: String(text))

        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false, quoted = false

        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
            quoted = false
        }
        func endRow() {
            endField()
            // una riga vuota, o di soli separatori, non è una riga
            if !row.allSatisfy({ $0.trimmed.isEmpty }) { rows.append(row) }
            row = []
        }

        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if inQuotes {
                if scalar == "\"" {
                    if i + 1 < scalars.count, scalars[i + 1] == "\"" { field.append("\""); i += 2; continue }
                    inQuotes = false
                } else {
                    field.append(scalar)
                }
                i += 1
                continue
            }
            if scalar == "\"", !quoted, String(field).trimmed.isEmpty {
                // le virgolette aprono un campo solo all'inizio: in mezzo sono un carattere come gli altri (12" Mix)
                field = String.UnicodeScalarView()
                inQuotes = true; quoted = true
            } else if scalar == separator {
                endField()
            } else if scalar == "\n" || scalar == "\r" {
                if scalar == "\r", i + 1 < scalars.count, scalars[i + 1] == "\n" { i += 1 }
                endRow()
                if let limit, rows.count >= limit { return rows }
            } else {
                field.append(scalar)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty || quoted { endRow() }
        return rows
    }
}
