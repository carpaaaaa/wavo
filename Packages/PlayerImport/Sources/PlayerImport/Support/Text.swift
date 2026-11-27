import Foundation
import PlayerModels

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Piccoli lavori sul testo che servono a più lettori.
enum ImportText {
    /// I separatori fra artista e titolo in una riga scritta a mano: trattino semplice, medio o lungo, sempre fra due spazi.
    static let dashSeparators = [" - ", " \u{2013} ", " \u{2014} "]

    static func firstArtist(_ line: String) -> String {
        Normalize.firstArtist(line)
    }

    /// «Artista - Titolo»: si taglia al primo separatore, così un trattino nel titolo resta nel titolo.
    static func splitDash(_ label: String) -> (artist: String, title: String)? {
        var best: Range<String.Index>?
        for separator in dashSeparators {
            if let range = label.range(of: separator), best.map({ range.lowerBound < $0.lowerBound }) ?? true { best = range }
        }
        guard let best else { return nil }
        let artist = String(label[..<best.lowerBound]).trimmed, title = String(label[best.upperBound...]).trimmed
        return artist.isEmpty || title.isEmpty ? nil : (artist, title)
    }

    /// «Titolo by Artista»: si taglia all'ultimo «by», perché il titolo può contenerne uno.
    static func splitBy(_ label: String) -> (artist: String, title: String)? {
        guard let range = label.range(of: " by ", options: [.caseInsensitive, .backwards]) else { return nil }
        let title = String(label[..<range.lowerBound]).trimmed, artist = String(label[range.upperBound...]).trimmed
        return artist.isEmpty || title.isEmpty ? nil : (artist, title)
    }

    /// I nomi in un campo artista di un file a colonne. Il punto e virgola separa sempre; la virgola solo quando
    /// non ha uno spazio dopo, perché «virgola e spazio» può stare dentro un nome solo.
    static func artistNames(inField field: String) -> [String] {
        let value = field.trimmed
        if value.contains(";") { return value.split(separator: ";").map { String($0).trimmed }.filter { !$0.isEmpty } }
        if value.contains(","), value.range(of: #",\s"#, options: .regularExpression) == nil {
            return value.split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
        }
        return value.isEmpty ? [] : [value]
    }

    /// Il nome di un file senza cartelle né estensione.
    static func stem(_ fileName: String) -> String {
        let last = fileName.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? fileName
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return last }
        return String(last[..<dot])
    }

    static func fileExtension(_ fileName: String) -> String {
        let last = fileName.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? fileName
        guard let dot = last.lastIndex(of: "."), dot != last.startIndex else { return "" }
        return String(last[last.index(after: dot)...]).lowercased()
    }

    /// Solo lettere e cifre, minuscole: per riconoscere i nomi delle colonne comunque siano scritti.
    static func columnKey(_ header: String) -> String {
        String(header.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// Un codice ISRC in forma pulita, o niente se non ha la lunghezza giusta.
    static func isrc(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let code = raw.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return code.count == 12 ? code : nil
    }

    /// Una durata plausibile in millisecondi, o niente. Un numero assurdo trovato in un file o in una risposta
    /// non deve diventare una durata, né far cadere il programma in una conversione.
    static func plausibleMs(_ milliseconds: Double) -> Int? {
        milliseconds.isFinite && milliseconds >= 1 && milliseconds < 1_000_000_000 ? Int(milliseconds.rounded()) : nil
    }

    static func plausibleMs(_ milliseconds: Int?) -> Int? {
        milliseconds.flatMap { plausibleMs(Double($0)) }
    }

    /// Una durata scritta in un file: millisecondi, secondi o «3:35». Senza unità dichiarata si decide dalla grandezza.
    enum DurationUnit { case milliseconds, seconds, auto }

    static func durationMs(_ raw: String, unit: DurationUnit) -> Int? {
        let value = raw.trimmed
        guard !value.isEmpty else { return nil }
        if value.contains(":") {
            let parts = value.split(separator: ":").map { Double(String($0).trimmed) }
            guard parts.count >= 2, parts.count <= 3, !parts.contains(where: { $0 == nil }) else { return nil }
            let seconds = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
            return plausibleMs(seconds * 1000)
        }
        guard let number = Double(value.replacingOccurrences(of: ",", with: ".")) else { return nil }
        switch unit {
        case .milliseconds: return plausibleMs(number)
        case .seconds: return plausibleMs(number * 1000)
        // nessun brano dura diecimila secondi e nessuno dura meno di dieci
        case .auto: return plausibleMs(number >= 10_000 ? number : number * 1000)
        }
    }
}
