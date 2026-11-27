import Foundation

/// Il campo `lyricsfile` delle voci di lrclib.net: per ogni riga l'inizio e la fine, e l'inizio di ogni parola. È un
/// piccolo YAML sempre uguale (`lines:`, poi `- text:`, `start_ms:`, `end_ms:`, `words:` con `- text:` e `start_ms:`),
/// letto qui riga per riga senza una libreria.
///
/// Perché conta: senza, i tempi delle parole dentro la riga si stimano, e dove una parola compare solo quando arriva
/// la stima si vede. Provato il 19 novembre 2026 contro l'audio delle anteprime di 18 brani (uno dei quali si vedeva
/// «tutto off sync»): errore mediano delle parole da 0,21 s con la stima a 0,075 s coi tempi veri, parole entro
/// 0,3 s dal 66% all'86%, 13 brani meglio e 3 peggio. Ancorati al punto della versione riga per riga andavano peggio
/// (0,15 s, 9 meglio e 6 peggio): si usano così come sono.
public enum LyricsFile {
    /// Il testo in LRC con le parole a tempo (`[mm:ss.xx] <mm:ss.xx>parola <mm:ss.xx>parola`), più una riga vuota alla
    /// fine detta di ogni frase quando dopo c'è silenzio. `nil` se non ci sono parole a tempo (con `wordsRequired`
    /// falso, se non ci sono righe a tempo: allora le parole si stimano, come per un LRC riga per riga).
    ///
    /// Il rientro si legge da com'è: c'è chi mette le righe a capo (`- text:`) e le parole allo stesso rientro di
    /// `words:`, e chi mette tutto due spazi più a destra e le parole due spazi più in là di `words:`.
    /// Un pezzo senza spazio in coda che non chiude la riga è una sillaba: continua nella parola dopo (le parole
    /// lunghe arrivano spesso divise, «mon» + «ster!»), e la parola parte dalla sua prima sillaba.
    public static func lrc(_ file: String, wordsRequired: Bool = true) -> String? {
        struct Line { var start: Double?; var end: Double?; var text = ""; var parts: [(text: String, start: Double?)] = [] }
        var lines: [Line] = []
        var started = false, lineIndent: Int?, wordIndent: Int?, inWord = false
        for raw in file.split(separator: "\n", omittingEmptySubsequences: false) {
            let row = String(raw)
            if !started { started = row.hasPrefix("lines:"); continue }
            let body = row.drop { $0 == " " }
            guard !body.isEmpty else { continue }
            let indent = row.count - body.count
            // fuori dall'elenco delle righe (per esempio `plain:`)
            if indent == 0, !body.hasPrefix("-") { break }
            if body.hasPrefix("- text:") {
                if lineIndent == nil { lineIndent = indent }
                if indent == lineIndent {
                    lines.append(Line(text: value(String(body), "- text:"))); wordIndent = nil; inWord = false
                } else if !lines.isEmpty {
                    lines[lines.count - 1].parts.append((value(String(body), "- text:"), nil)); wordIndent = indent; inWord = true
                }
                continue
            }
            guard !lines.isEmpty, let lineIndent, indent > lineIndent else { continue }
            let isStart = body.hasPrefix("start_ms:"), isEnd = body.hasPrefix("end_ms:")
            guard isStart || isEnd else { continue }
            let ms = millis(String(body), isStart ? "start_ms:" : "end_ms:")
            if inWord, let wordIndent, indent > wordIndent {
                if isStart { lines[lines.count - 1].parts[lines[lines.count - 1].parts.count - 1].start = ms }
            } else if isStart { lines[lines.count - 1].start = ms } else { lines[lines.count - 1].end = ms }
        }
        var out: [String] = [], timed = 0
        for (i, line) in lines.enumerated() {
            guard let start = line.start else { continue }
            // le sillabe tornano parole
            var words: [(text: String, start: Double?)] = [], glue = false
            for (k, part) in line.parts.enumerated() {
                let clean = part.text.filter { !"<>[]".contains($0) }.trimmingCharacters(in: .whitespaces)
                if glue, !words.isEmpty { words[words.count - 1].text += clean } else if !clean.isEmpty { words.append((clean, part.start)) }
                glue = !clean.isEmpty && !(part.text.last?.isWhitespace ?? true) && k + 1 < line.parts.count
            }
            var body = ""
            for (text, at) in words where !text.isEmpty {
                if let at { body += (body.isEmpty ? "" : " ") + "<\(stamp(at))>" + text; timed += 1 }
                else { body += (body.isEmpty ? "" : " ") + text }
            }
            if body.isEmpty { body = line.text.filter { !"<>[]".contains($0) } }
            guard !body.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            out.append("[\(stamp(start))] " + body)
            // la fine detta della frase, se prima della riga dopo resta silenzio
            let next = lines[(i + 1)...].first { $0.start != nil }?.start ?? .infinity
            if let end = line.end, end > start, next - end > 0.3 { out.append("[\(stamp(end))]") }
        }
        if wordsRequired { return timed >= 3 ? out.joined(separator: "\n") : nil }
        return out.count >= 3 ? out.joined(separator: "\n") : nil
    }

    private static func value(_ row: String, _ key: String) -> String {
        var v = String(row.dropFirst(key.count)).trimmingCharacters(in: .whitespaces)
        if v.count >= 2, v.hasPrefix("'"), v.hasSuffix("'") {
            v = String(v.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        } else if v.count >= 2, v.hasPrefix("\""), v.hasSuffix("\""),
                  let data = v.data(using: .utf8), let s = try? JSONDecoder().decode(String.self, from: data) {
            v = s
        }
        return v
    }

    private static func millis(_ row: String, _ key: String) -> Double? {
        Double(row.dropFirst(key.count).trimmingCharacters(in: .whitespaces)).map { $0 / 1000 }
    }

    static func stamp(_ t: Double) -> String {
        let cs = Int((max(0, t) * 100).rounded())
        return String(format: "%02d:%02d.%02d", cs / 6000, cs / 100 % 60, cs % 100)
    }
}
