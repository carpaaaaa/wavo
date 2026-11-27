import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// I testi in TTML: il formato che porta i tempi di ogni sillaba, chi canta (nei duetti) e i cori.
///
/// Com'è fatto: ogni `<p begin end>` è una riga; dentro, ogni `<span begin end>` è una parola o una sillaba. Le
/// sillabe di una stessa parola sono `<span>` attaccati, senza spazio in mezzo: qui tornano una parola sola, che
/// parte dalla prima sillaba e finisce con l'ultima, e i tempi delle sillabe restano in `TimedWord.syllables`.
/// `ttm:agent` sulla riga dice chi canta; uno `<span ttm:role="x-bg">` raccoglie i cori; ogni `<div>` è una strofa.
/// Un file con le sole righe (senza `<span>` a tempo) si legge lo stesso: le parole si stimano, come per un LRC.
public enum TTML {
    /// Un file letto: il testo, e quanto dura il brano secondo il file (`<body dur>`), se lo dice. La durata serve a
    /// capire se il testo è di un'altra edizione del brano (`DurationOffset`).
    public struct Document: Sendable, Equatable {
        public var lyrics: Lyrics
        public var duration: Double?
    }

    /// Il testo letto, o `nil` se non è TTML valido o non ha righe a tempo.
    public static func parse(_ text: String, trackDuration: Double? = nil) -> Lyrics? {
        document(text, trackDuration: trackDuration)?.lyrics
    }

    public static func document(_ text: String, trackDuration: Double? = nil) -> Document? {
        guard let data = text.data(using: .utf8) else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        // un file troncato darebbe un testo che finisce a metà canzone: meglio niente, e si chiede a un'altra fonte
        guard parser.parse(), let lyrics = reader.lyrics(trackDuration: trackDuration) else { return nil }
        return Document(lyrics: lyrics, duration: reader.bodyDuration)
    }

    /// I tempi come li scrive TTML: `mm:ss.fff`, `hh:mm:ss.fff`, `ss.fff`, `12.3s`, e anche `500ms`, `2m`, `1h`.
    static func seconds(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.contains(":") {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 3 else { return nil }
            var total = 0.0
            for part in parts {
                guard let value = number(part) else { return nil }
                total = total * 60 + value
            }
            return total
        }
        for (suffix, scale) in [("ms", 0.001), ("h", 3600.0), ("m", 60.0), ("s", 1.0)] where s.hasSuffix(suffix) {
            return number(s.dropLast(suffix.count)).map { $0 * scale }
        }
        return number(Substring(s))
    }

    private static func number(_ s: Substring) -> Double? {
        guard !s.isEmpty, s.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }) else { return nil }
        return Double(s)
    }

    // MARK: - Lettura

    /// Un pezzo di riga, nell'ordine in cui compare.
    private enum Token {
        /// Un pezzo col suo tempo: una parola, una sillaba, o più parole insieme.
        case timed(text: String, begin: Double, end: Double?)
        /// Testo senza tempo suo.
        case untimed(String)
        /// Uno spazio: qui finisce una parola.
        case space
    }

    private struct Paragraph {
        var begin: Double?
        var end: Double?
        var agent: String?
        var div: Int
        var main: [Token] = []
        var background: [Token] = []
    }

    private struct Span {
        var begin: Double?
        var end: Double?
        var background: Bool
        var buffer = ""
        var hasChildren = false
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private var agents: [(id: String, type: String)] = []
        private var paragraphs: [Paragraph] = []
        private(set) var bodyDuration: Double?
        private var inBody = false
        private var div = 0
        private var open: Paragraph?
        private var loose = ""
        private var spans: [Span] = []
        /// Dentro una traduzione o una traslitterazione: non è testo cantato, si salta tutto.
        private var skipping = 0

        /// Il nome senza il prefisso (`ttm:agent` → `agent`): il prefisso lo sceglie chi scrive il file.
        private static func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            if skipping > 0 { skipping += 1; return }
            var attributes: [String: String] = [:]
            for (name, value) in attributeDict { attributes[Self.local(name)] = value }
            switch Self.local(elementName) {
            case "agent":
                if !inBody, let id = attributes["id"] { agents.append((id, attributes["type"] ?? "person")) }
            case "body":
                inBody = true
                bodyDuration = attributes["dur"].flatMap(TTML.seconds)
            case "div":
                if inBody { div += 1 }
            case "p":
                guard inBody else { return }
                open = Paragraph(begin: attributes["begin"].flatMap(TTML.seconds), end: attributes["end"].flatMap(TTML.seconds),
                                 agent: attributes["agent"], div: div)
                loose = ""
                spans = []
            case "span":
                guard open != nil else { return }
                flushPending()
                let role = attributes["role"] ?? ""
                if role == "x-translation" || role == "x-roman" { skipping = 1; return }
                let inherited = spans.last?.background ?? false
                if !spans.isEmpty { spans[spans.count - 1].hasChildren = true }
                spans.append(Span(begin: attributes["begin"].flatMap(TTML.seconds), end: attributes["end"].flatMap(TTML.seconds),
                                  background: inherited || role == "x-bg"))
            case "br":
                guard open != nil else { return }
                flushPending()
                append(.space, background: spans.last?.background ?? false)
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if skipping > 0 { skipping -= 1; return }
            switch Self.local(elementName) {
            case "span":
                guard open != nil, let span = spans.popLast() else { return }
                if span.hasChildren || span.begin == nil {
                    between(span.buffer, background: span.background)
                } else if let begin = span.begin {
                    if span.buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if !span.buffer.isEmpty { append(.space, background: span.background) }
                    } else {
                        append(.timed(text: span.buffer, begin: begin, end: span.end), background: span.background)
                    }
                }
            case "p":
                guard open != nil else { return }
                between(loose, background: false)
                loose = ""
                if let paragraph = open { paragraphs.append(paragraph) }
                open = nil
                spans = []
            case "body":
                inBody = false
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard skipping == 0, open != nil else { return }
            if spans.isEmpty { loose += string } else { spans[spans.count - 1].buffer += string }
        }

        /// Il testo raccolto finora fuori dai pezzi a tempo, quando ne comincia uno nuovo.
        private func flushPending() {
            if spans.isEmpty {
                between(loose, background: false)
                loose = ""
            } else {
                let last = spans.count - 1
                between(spans[last].buffer, background: spans[last].background)
                spans[last].buffer = ""
            }
        }

        /// Testo che sta fra un pezzo e l'altro: di solito è solo lo spazio che separa due parole.
        private func between(_ text: String, background: Bool) {
            guard !text.isEmpty else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { append(.space, background: background); return }
            if text.first?.isWhitespace == true { append(.space, background: background) }
            append(.untimed(trimmed), background: background)
            if text.last?.isWhitespace == true { append(.space, background: background) }
        }

        private func append(_ token: Token, background: Bool) {
            if background { open?.background.append(token) } else { open?.main.append(token) }
        }

        // MARK: Dalle righe lette al testo

        func lyrics(trackDuration: Double?) -> Lyrics? {
            struct Draft {
                var begin: Double
                var end: Double?
                var words: [TimedWord]
                var texts: [String]
                var background: BackgroundVocals?
                var agent: String?
                var div: Int
            }
            var drafts: [Draft] = []
            for p in paragraphs {
                let main = TTML.words(from: p.main, lineBegin: p.begin, lineEnd: p.end)
                guard !main.words.isEmpty || !main.texts.isEmpty else { continue }
                guard let begin = p.begin ?? main.words.first?.start else { continue }
                let back = TTML.words(from: p.background, lineBegin: p.begin, lineEnd: p.end)
                var background: BackgroundVocals?
                if let first = back.words.first, let last = back.words.last {
                    background = BackgroundVocals(start: first.start, end: last.end, words: back.words)
                }
                drafts.append(Draft(begin: begin, end: p.end, words: main.words, texts: main.texts, background: background, agent: p.agent, div: p.div))
            }
            guard !drafts.isEmpty else { return nil }
            drafts.sort { $0.begin < $1.begin }
            let total = trackDuration ?? bodyDuration

            func nextBegin(after i: Int) -> Double {
                if i + 1 < drafts.count { return drafts[i + 1].begin }
                return total.map { max($0, drafts[i].begin + 1) } ?? (drafts[i].end ?? drafts[i].begin + 5)
            }
            /// Il tempo che ha una riga senza parole a tempo: fino alla sua fine detta, e mai oltre la riga dopo.
            func available(_ i: Int) -> Double {
                let next = nextBegin(after: i)
                let end = drafts[i].end.map { min($0, next) } ?? next
                return max(0.3, (end > drafts[i].begin ? end : next) - drafts[i].begin)
            }

            // il passo delle righe senza parole a tempo, come per un LRC
            var room: [Int: Int] = [:], measures: [(available: Double, weight: Double)] = []
            for (i, draft) in drafts.enumerated() where draft.words.isEmpty {
                room[i] = measures.count
                measures.append((available(i), draft.texts.reduce(0) { $0 + WordTiming.weight($1) }))
            }

            let voices = voiceMap(used: drafts.compactMap(\.agent))
            var lines: [TimedLine] = []
            var real = false, estimated = false, stanzaStarts: [Int] = [], lastDiv: Int?
            for (i, draft) in drafts.enumerated() {
                var line: TimedLine
                if let first = draft.words.first, let last = draft.words.last {
                    real = true
                    line = TimedLine(start: min(draft.begin, first.start), end: last.end, words: draft.words)
                } else {
                    estimated = true
                    let words = WordTiming.estimate(draft.texts, start: draft.begin, available: available(i),
                                                    pace: room[i].flatMap { WordTiming.pace(at: $0, lines: measures) })
                    guard let last = words.last else { continue }
                    line = TimedLine(start: draft.begin, end: last.end, words: words)
                    // la fine detta della frase, se prima della riga dopo resta silenzio
                    if let end = draft.end, end > draft.begin, nextBegin(after: i) - end > 0.3 { line.closed = end }
                }
                line.voice = draft.agent.flatMap { voices[$0] }
                line.background = draft.background
                if draft.div != lastDiv { stanzaStarts.append(lines.count); lastDiv = draft.div }
                lines.append(line)
            }
            guard !lines.isEmpty else { return nil }
            var lyrics = Lyrics(lines: lines, wordTimingIsReal: real && !estimated)
            lyrics.stanzaStarts = stanzaStarts.count > 1 ? stanzaStarts : []
            return lyrics
        }

        /// Dalle sigle del file alle due parti sullo schermo: i gruppi sono `group`; le persone, nell'ordine in cui il
        /// file le presenta (o in cui cantano, se non le presenta), si alternano fra `v1` e `v2`.
        private func voiceMap(used: [String]) -> [String: LyricVoice] {
            var map: [String: LyricVoice] = [:]
            var people = 0
            let declared = agents.map(\.id)
            var seen = Set<String>()
            for id in declared + used where seen.insert(id).inserted {
                let type = agents.first { $0.id == id }?.type ?? "person"
                if type == "group" { map[id] = .group; continue }
                map[id] = people % 2 == 0 ? .v1 : .v2
                people += 1
            }
            return map
        }
    }

    /// Le parole di una riga dai suoi pezzi. `texts` sono le parole senza tempo, quando la riga non ne ha nessuno.
    private static func words(from tokens: [Token], lineBegin: Double?, lineEnd: Double?) -> (words: [TimedWord], texts: [String]) {
        struct Piece {
            var text: String
            var start: Double?
            var end: Double?
            var syllables: [(text: String, start: Double, end: Double?)] = []
        }
        var pieces: [Piece] = []
        var current: Piece?
        func close() {
            if let piece = current, !piece.text.isEmpty { pieces.append(piece) }
            current = nil
        }
        for token in tokens {
            switch token {
            case .space:
                close()
            case .untimed(let text):
                close()
                for word in text.split(whereSeparator: \.isWhitespace) { pieces.append(Piece(text: String(word))) }
            case .timed(let raw, let begin, let end):
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { close(); continue }
                if raw.first?.isWhitespace == true { close() }
                let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                if parts.count > 1 {
                    // più parole in un pezzo solo: si dividono il suo tempo secondo il peso
                    close()
                    let duration = max(0.08, (end ?? begin + 0.3 * Double(parts.count)) - begin)
                    for word in WordTiming.spread(parts, start: begin, duration: duration, hold: false) {
                        pieces.append(Piece(text: word.text, start: word.start, end: word.end))
                    }
                } else if var piece = current, piece.start != nil {
                    // attaccato al pezzo prima, senza spazio: è un'altra sillaba della stessa parola
                    piece.text += trimmed
                    piece.end = end
                    piece.syllables.append((trimmed, begin, end))
                    current = piece
                } else {
                    close()
                    current = Piece(text: trimmed, start: begin, end: end, syllables: [(trimmed, begin, end)])
                }
                if raw.last?.isWhitespace == true { close() }
            }
        }
        close()

        guard pieces.contains(where: { $0.start != nil }) else { return ([], pieces.map(\.text)) }

        // i pezzi a tempo senza fine detta finiscono dove comincia il prossimo
        for i in pieces.indices where pieces[i].start != nil && pieces[i].end == nil {
            let next = pieces[(i + 1)...].first { $0.start != nil }?.start
            pieces[i].end = next ?? lineEnd ?? (pieces[i].start ?? 0) + 0.4
        }
        // il testo senza tempo in mezzo a una riga a tempo prende il posto che resta fra i vicini
        var i = 0
        while i < pieces.count {
            guard pieces[i].start == nil else { i += 1; continue }
            var j = i
            while j < pieces.count, pieces[j].start == nil { j += 1 }
            let from = i > 0 ? pieces[i - 1].end : (lineBegin ?? (j < pieces.count ? pieces[j].start : nil))
            let to = j < pieces.count ? pieces[j].start : (lineEnd ?? from)
            if let from, let to {
                let spread = WordTiming.spread(pieces[i..<j].map(\.text), start: from, duration: max(0.02 * Double(j - i), to - from), hold: false)
                for (k, word) in spread.enumerated() { pieces[i + k].start = word.start; pieces[i + k].end = word.end }
            }
            i = j
        }

        var words: [TimedWord] = []
        for piece in pieces {
            guard let start = piece.start else { continue }
            let end = max(start + 0.01, piece.end ?? start + 0.4)
            var syllables: [TimedSyllable] = []
            if piece.syllables.count > 1 {
                for (k, syllable) in piece.syllables.enumerated() {
                    let stop = syllable.end ?? (k + 1 < piece.syllables.count ? piece.syllables[k + 1].start : end)
                    syllables.append(TimedSyllable(text: syllable.text, start: syllable.start, duration: max(0.01, stop - syllable.start)))
                }
            }
            words.append(TimedWord(text: piece.text, start: start, duration: end - start, syllables: syllables))
        }
        return (words, [])
    }
}
