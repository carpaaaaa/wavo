import Foundation

/// I blocchi `<script>` di una pagina. Non è un lettore di HTML: cerca solo i contenitori di dati, e tollera
/// attributi senza virgolette.
enum HTMLScripts {
    struct Script {
        var attributes: [String: String]
        var body: String
    }

    static func all(in html: String) -> [Script] {
        var found: [Script] = []
        var cursor = html.startIndex
        while let open = html.range(of: "<script", options: .caseInsensitive, range: cursor..<html.endIndex) {
            // «<scripts» e simili non sono un tag script: si passa oltre
            guard let (attributes, bodyStart) = attributes(in: html, from: open.upperBound) else { cursor = open.upperBound; continue }
            guard let close = html.range(of: "</script", options: .caseInsensitive, range: bodyStart..<html.endIndex) else { break }
            found.append(Script(attributes: attributes, body: String(html[bodyStart..<close.lowerBound])))
            cursor = close.upperBound
        }
        return found
    }

    static func body(id: String, in html: String) -> String? {
        all(in: html).first { $0.attributes["id"] == id }?.body
    }

    static func bodies(type: String, in html: String) -> [String] {
        all(in: html).filter { $0.attributes["type"]?.lowercased() == type }.map(\.body)
    }

    /// Legge gli attributi di un tag aperto e dice dove comincia il suo contenuto.
    private static func attributes(in html: String, from start: String.Index) -> ([String: String], String.Index)? {
        var result: [String: String] = [:]
        var i = start
        // «<scripts» o simili non sono un tag script
        guard i < html.endIndex, html[i] == ">" || html[i] == "/" || html[i].isWhitespace else { return nil }
        while i < html.endIndex {
            let character = html[i]
            if character == ">" { return (result, html.index(after: i)) }
            if character.isWhitespace || character == "/" { i = html.index(after: i); continue }
            // nome
            let nameStart = i
            while i < html.endIndex, !html[i].isWhitespace, html[i] != "=", html[i] != ">", html[i] != "/" { i = html.index(after: i) }
            let name = html[nameStart..<i].lowercased()
            while i < html.endIndex, html[i].isWhitespace { i = html.index(after: i) }
            guard i < html.endIndex, html[i] == "=" else { result[name] = ""; continue }
            i = html.index(after: i)
            while i < html.endIndex, html[i].isWhitespace { i = html.index(after: i) }
            guard i < html.endIndex else { break }
            // valore
            if html[i] == "\"" || html[i] == "'" {
                let quote = html[i]
                let valueStart = html.index(after: i)
                guard let end = html[valueStart...].firstIndex(of: quote) else { return nil }
                result[name] = String(html[valueStart..<end])
                i = html.index(after: end)
            } else {
                let valueStart = i
                while i < html.endIndex, !html[i].isWhitespace, html[i] != ">" { i = html.index(after: i) }
                result[name] = String(html[valueStart..<i])
            }
        }
        return nil
    }
}
