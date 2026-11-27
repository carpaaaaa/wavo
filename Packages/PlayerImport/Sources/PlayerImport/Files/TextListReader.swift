import Foundation

/// Una lista scritta a mano: un brano per riga, «Artista - Titolo» oppure «Titolo by Artista».
enum TextListReader {
    static func read(_ text: String, fileName: String) -> ImportBundle {
        var lines: [String] = []
        var links = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = stripNumbering(String(rawLine))
            // un commento è «# testo»: un titolo può cominciare con «#» attaccato a una parola
            if line.isEmpty || line == "#" || line.hasPrefix("# ") || line.hasPrefix("//") { continue }
            if line.lowercased().hasPrefix("http://") || line.lowercased().hasPrefix("https://") { links += 1; continue }
            lines.append(line)
        }

        // il formato si decide una volta per tutto il file: «by» è anche una parola dei titoli
        let dashed = lines.filter { ImportText.splitDash($0) != nil }.count
        let byed = lines.filter { ImportText.splitDash($0) == nil && ImportText.splitBy($0) != nil }.count
        let useBy = byed > dashed

        var items: [ImportedTrack] = []
        var titleOnly = 0
        for line in lines {
            if let (artist, title) = ImportText.splitDash(line) ?? (useBy ? ImportText.splitBy(line) : nil) {
                items.append(ImportedTrack(title: title, artist: artist))
            } else {
                titleOnly += 1
                items.append(ImportedTrack(title: line, artist: ""))
            }
        }

        var bundle = ImportBundle()
        if items.isEmpty {
            bundle.warnings.append("\(fileName): no songs were found.")
        } else {
            bundle.collections.append(ImportedCollection(name: ImportText.stem(fileName), kind: .playlist, items: items, origin: ImportOrigin.text))
        }
        if titleOnly > 0, !items.isEmpty {
            bundle.warnings.append("\(fileName): \(titleOnly) lines have no artist. They are kept, but will need to be confirmed by hand.")
        }
        if links > 0 { bundle.warnings.append("\(fileName): \(links) lines are links and were skipped. Paste a link in the link import instead.") }
        return bundle
    }

    /// Toglie «1. », «12) », i pallini e i trattini da elenco in testa alla riga.
    static func stripNumbering(_ line: String) -> String {
        line.trimmed
            .replacingOccurrences(of: "^(\\d{1,4}[.)]\\s+|[-*\u{2022}\u{00B7}]\\s+)", with: "", options: .regularExpression)
            .trimmed
    }
}
