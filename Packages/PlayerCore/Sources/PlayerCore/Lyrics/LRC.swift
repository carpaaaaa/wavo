import Foundation

public enum LRC {
    /// Legge un testo in formato LRC (`[mm:ss.xx] frase`, anche con più tempi sulla stessa riga e con i tempi
    /// delle parole `<mm:ss.xx>`). Le righe vuote col tempo sono il segno di una pausa: chiudono la frase prima.
    public static func parse(_ text: String, trackDuration: Double? = nil) -> Lyrics {
        struct Entry { var time: Double; var body: String }
        var entries: [Entry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw).drop(while: { $0 == " " || $0 == "\t" })
            var times: [Double] = []
            while let (time, after) = leadingTag(rest, open: "[", close: "]") { times.append(time); rest = after.drop(while: { $0 == " " }) }
            guard !times.isEmpty else { continue }
            let body = rest.trimmingCharacters(in: .whitespaces)
            for t in times { entries.append(Entry(time: t, body: body)) }
        }
        entries.sort { $0.time < $1.time }

        // quanto tempo ha ogni riga cantata e quanto pesa (in sillabe): serve a capire a che passo si canta lì attorno
        var room: [Int: Int] = [:], measures: [(available: Double, weight: Double)] = []
        for (i, entry) in entries.enumerated() where !entry.body.isEmpty {
            let next = i + 1 < entries.count ? entries[i + 1].time : (trackDuration.map { max($0, entry.time + 1) } ?? entry.time + 5)
            let texts = entry.body.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            room[i] = measures.count
            measures.append((max(0.3, next - entry.time), texts.reduce(0) { $0 + WordTiming.weight($1) }))
        }

        var lines: [TimedLine] = []
        var real = false, estimated = false
        for (i, entry) in entries.enumerated() where !entry.body.isEmpty {
            let next = i + 1 < entries.count ? entries[i + 1].time : (trackDuration.map { max($0, entry.time + 1) } ?? entry.time + 5)
            let available = max(0.3, next - entry.time)
            if let words = taggedWords(entry.body, lineStart: entry.time, lineEnd: entry.time + available), !words.isEmpty {
                real = true
                lines.append(TimedLine(start: entry.time, end: words[words.count - 1].end, words: words))
            } else {
                let texts = entry.body.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard !texts.isEmpty else { continue }
                estimated = true
                let words = WordTiming.estimate(texts, start: entry.time, available: available, pace: room[i].flatMap { WordTiming.pace(at: $0, lines: measures) })
                lines.append(TimedLine(start: entry.time, end: words[words.count - 1].end, words: words))
            }
            if i + 1 < entries.count, entries[i + 1].body.isEmpty { lines[lines.count - 1].closed = entries[i + 1].time }
        }
        return Lyrics(lines: lines, wordTimingIsReal: real && !estimated)
    }

    /// Un tempo fra due segni in testa alla stringa: `[01:23.45]` o `<01:23.45>`. Le etichette come `[ar:Nome]` non lo sono.
    static func leadingTag(_ s: Substring, open: Character, close: Character) -> (Double, Substring)? {
        guard s.first == open, let end = s.firstIndex(of: close) else { return nil }
        let inside = s[s.index(after: s.startIndex)..<end]
        guard let time = seconds(inside) else { return nil }
        return (time, s[s.index(after: end)...])
    }

    /// `mm:ss`, `mm:ss.xx`, `mm:ss.xxx`, `mm:ss:xx`.
    static func seconds(_ s: Substring) -> Double? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, let minutes = Int(parts[0]), minutes >= 0 else { return nil }
        if parts.count == 3 {
            guard let sec = Int(parts[1]), let frac = Int(parts[2]), sec >= 0, frac >= 0 else { return nil }
            return Double(minutes) * 60 + Double(sec) + Double(frac) / pow(10, Double(parts[2].count))
        }
        guard let sec = Double(parts[1]), sec >= 0, parts[1].allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return Double(minutes) * 60 + sec
    }

    /// Le parole coi loro tempi, se la riga li porta (`<00:12.30>parola <00:12.80>parola`).
    static func taggedWords(_ body: String, lineStart: Double, lineEnd: Double) -> [TimedWord]? {
        guard body.contains("<") else { return nil }
        var pieces: [(time: Double, text: String)] = []
        var rest = Substring(body)
        var pending = lineStart
        var buffer = ""
        var found = false
        while !rest.isEmpty {
            if rest.first == "<", let (time, after) = leadingTag(rest, open: "<", close: ">") {
                if !buffer.trimmingCharacters(in: .whitespaces).isEmpty { pieces.append((pending, buffer.trimmingCharacters(in: .whitespaces))) }
                buffer = ""; pending = time; rest = after; found = true
            } else { buffer.append(rest.removeFirst()) }
        }
        if !buffer.trimmingCharacters(in: .whitespaces).isEmpty { pieces.append((pending, buffer.trimmingCharacters(in: .whitespaces))) }
        guard found, !pieces.isEmpty else { return nil }
        var words: [TimedWord] = []
        for (i, piece) in pieces.enumerated() {
            let end = i + 1 < pieces.count ? pieces[i + 1].time : min(lineEnd, piece.time + 1.6)
            // un pezzo può contenere più parole: si dividono il suo tempo secondo il peso
            let texts = piece.text.split(separator: " ").map(String.init)
            words += WordTiming.spread(texts, start: piece.time, duration: max(0.08, end - piece.time), hold: i + 1 == pieces.count)
        }
        return words
    }
}

public enum WordTiming {
    /// Quanto dura, a orecchio, una sillaba cantata.
    static let syllable = 0.27
    /// Quando alla riga resta molto più tempo di quanto serve per cantarla, la frase finisce prima e il resto è pausa.
    static let stretch = 1.4

    /// Stima il tempo di ogni parola dentro una riga di cui si sa solo l'inizio e quanto tempo ha a disposizione.
    /// - Parameter pace: quanto dura una sillaba nelle righe lì attorno (`pace(at:lines:)`), se si sa. Una riga con
    ///   meno sillabe delle vicine nello stesso tempo non le canta più piano: finisce prima e poi c'è il respiro.
    ///   Senza questo le sue parole venivano stese fino alla riga dopo e arrivavano in ritardo (segnalato il 18
    ///   novembre 2026: «a volte c'è un po' di delay con il testo»). Non rallenta mai rispetto alla stima senza.
    public static func estimate(_ texts: [String], start: Double, available: Double, pace: Double? = nil) -> [TimedWord] {
        let weight = texts.reduce(0) { $0 + Self.weight($1) }
        let natural = weight * syllable + 0.2
        let room = max(0.3, available - 0.12)
        var duration = min(room, max(min(room, natural), min(room, natural * stretch)))
        if let pace { duration = min(duration, max(0.3, weight * pace * 1.05 + 0.1)) }
        return spread(texts, start: start, duration: duration, hold: true)
    }

    /// A che passo si canta attorno a una riga, in secondi per sillaba: fra le righe vicine (tre prima, tre dopo, lei
    /// compresa) si guarda quanto tempo hanno per sillaba, e si prende un valore basso (il terzo più stretto su dieci):
    /// le righe più piene sono quelle cantate senza pause, e dicono il passo vero. Niente se non ci sono righe.
    public static func pace(at index: Int, lines: [(available: Double, weight: Double)]) -> Double? {
        func ratios(_ range: Range<Int>) -> [Double] {
            range.compactMap { lines[$0].weight >= 2 ? lines[$0].available / lines[$0].weight : nil }.sorted()
        }
        guard lines.indices.contains(index) else { return nil }
        var near = ratios(max(0, index - 3)..<min(lines.count, index + 4))
        // poche righe attorno: si guarda tutta la canzone
        if near.count < 3 { near = ratios(0..<lines.count) }
        guard !near.isEmpty else { return nil }
        return min(0.45, max(0.11, near[Int(Double(near.count - 1) * 0.3)]))
    }

    /// Divide una durata fra le parole secondo il peso; l'ultima tiene la nota un po' di più.
    static func spread(_ texts: [String], start: Double, duration: Double, hold: Bool) -> [TimedWord] {
        guard !texts.isEmpty else { return [] }
        var weights = texts.map(weight)
        if hold { weights[weights.count - 1] *= 1.3 }
        let total = weights.reduce(0, +)
        var t = start
        return zip(texts, weights).map { text, w in
            let d = duration * w / total
            defer { t += d }
            return TimedWord(text: text, start: t, duration: d)
        }
    }

    /// Il peso di una parola: le sillabe stimate (gruppi di vocali), almeno una, più un respiro dopo la punteggiatura.
    public static func weight(_ word: String) -> Double {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y", "à", "á", "â", "ä", "è", "é", "ê", "ë", "ì", "í", "î", "ï", "ò", "ó", "ô", "ö", "ù", "ú", "û", "ü"]
        var groups = 0
        var inVowels = false
        var letters = 0
        for ch in word.lowercased() {
            if ch.isLetter || ch.isNumber { letters += 1 }
            let isVowel = vowels.contains(ch)
            if isVowel && !inVowels { groups += 1 }
            inVowels = isVowel
        }
        // lingue senza vocali latine (o sigle): si va a lettere
        var w = groups > 0 ? Double(groups) : max(1, Double(letters) / 2.5)
        if letters > 0, let last = word.last, ",;:.!?…".contains(last) { w += 0.35 }
        return max(1, w)
    }
}
