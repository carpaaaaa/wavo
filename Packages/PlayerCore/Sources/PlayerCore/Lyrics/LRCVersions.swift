import Foundation

/// Su lrclib.net lo stesso brano ha spesso molte voci, quasi tutte copie di poche sincronizzazioni fatte a mano, e la
/// domanda precisa (`/api/get`) dà la più copiata, anche quando è sbagliata. Con «Start A Riot» (19 novembre 2026: «il
/// testo è molto buggato, o è prima o è dopo») la più copiata aveva 13 righe su 73 spostate da 1 a 4 secondi e righe da
/// cantare in mezzo secondo, mentre due sincronizzazioni fatte da altri andavano d'accordo fra loro.
///
/// Qui le copie si raggruppano (contano le sincronizzazioni, non le copie) e la versione data si cambia solo quando è
/// chiaramente rotta e un'altra è chiaramente sana. Si riparano le righe, non la posizione di tutto il testo: se tutto il
/// testo è avanti o indietro lo dice solo l'audio (provato il 19 novembre sulle anteprime: la mediana delle versioni
/// sembrava aiutare, e con un'altra misura dell'inizio peggiorava).
public enum LRCVersions {
    struct Row: Equatable {
        var time: Double
        var key: String
        /// Sillabe stimate (`WordTiming.weight`).
        var weight: Double
        /// Tempo fino alla riga dopo, righe vuote comprese.
        var room: Double
    }

    struct Family {
        var record: LRCLIBRecord
        var rows: [Row]
        var copies: Int
    }

    /// Meno di 80 ms a sillaba non si canta (12,5 sillabe al secondo: il rap più veloce sta sotto le 11).
    static let fastest = 0.08
    /// Due voci sono la stessa sincronizzazione (copia, anche ritoccata o con una riga vuota in più) se, tolto lo
    /// spostamento, quasi tutte le righe stanno entro un decimo.
    static let copyTolerance = 0.1
    /// Spostata in blocco di più: è un'altra edizione del brano (un'intro diversa), non vota.
    static let otherEdition = 2.0
    /// Una riga è smentita quando almeno due altre sincronizzazioni, d'accordo fra loro entro mezzo secondo, la mettono a
    /// più di un secondo da dove sta.
    static let agree = 0.5, wrong = 1.0

    /// La versione da usare: `primary` (la risposta di `/api/get`, o la migliore della ricerca), a meno che sia chiaramente
    /// rotta (almeno tre fra righe impossibili da cantare e righe smentite dalle altre) e fra le altre della stessa edizione
    /// ce ne sia una con al massimo un terzo dei suoi difetti.
    public static func pick(primary: LRCLIBRecord?, among records: [LRCLIBRecord]) -> LRCLIBRecord? {
        guard let primary, primary.instrumental != true, primary.syncedLyrics?.isEmpty == false else { return primary }
        let all = families([primary] + records)
        guard let mine = all.first, all.count >= 2 else { return primary }
        var pool = [mine]
        for f in all.dropFirst() {
            if let rel = relation(mine.rows, f.rows), abs(rel.shift) <= otherEdition { pool.append(f) }
        }
        guard pool.count >= 2 else { return primary }
        let flaws = pool.indices.map { defects(of: $0, in: pool) }
        guard flaws[0] >= 3 else { return primary }
        var best = 1
        for i in 2..<pool.count {
            if flaws[i] < flaws[best] || (flaws[i] == flaws[best] && pool[i].copies > pool[best].copies) { best = i }
        }
        guard flaws[best] * 3 <= flaws[0] else { return primary }
        // la versione sana prende il posto della rotta riga per riga, ma il testo resta dove stava nel brano: se l'altra
        // sta tutta un po' più avanti o indietro, chi ha ragione lo dice solo l'audio («Enemy», 19 novembre: cambiando
        // versione senza questo, nell'anteprima l'errore saliva da 0,13 a 0,30 s, perché l'altra stava 0,27 s dopo)
        var chosen = pool[best].record
        if let rel = relation(mine.rows, pool[best].rows), abs(rel.shift) >= 0.01, let synced = chosen.syncedLyrics {
            chosen.syncedLyrics = shifted(synced, by: -rel.shift)
        }
        return chosen
    }

    /// Il testo LRC con tutti i tempi (delle righe e delle parole) spostati di `delta` secondi, mai sotto zero.
    public static func shifted(_ synced: String, by delta: Double) -> String {
        guard let re = try? NSRegularExpression(pattern: #"([\[<])(\d+):(\d+(?:\.\d+)?)([\]>])"#) else { return synced }
        // costruito, non convertito: la conversione con `as` non c'è su tutte le piattaforme
        let ns = NSString(string: synced)
        var out = "", last = 0
        for m in re.matches(in: synced, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let minutes = Double(ns.substring(with: m.range(at: 2))) ?? 0, seconds = Double(ns.substring(with: m.range(at: 3))) ?? 0
            let t = max(0, minutes * 60 + seconds + delta)
            let cs = Int((t * 100).rounded())
            out += ns.substring(with: m.range(at: 1)) + String(format: "%02d:%02d.%02d", cs / 6000, cs / 100 % 60, cs % 100) + ns.substring(with: m.range(at: 4))
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// La versione da usare fra la risposta della domanda precisa (`primary`) e le altre voci dello stesso brano già
    /// filtrate (`LRCLIB.candidates`): se una ha i tempi veri delle parole (prima `primary`, poi quella con la durata più
    /// vicina, entro 2 s) si parte da lei; poi il controllo delle versioni rotte (`pick`).
    public static func choose(primary: LRCLIBRecord?, others: [LRCLIBRecord], duration: Double?) -> LRCLIBRecord? {
        if primary?.instrumental == true { return primary }
        let pool = (primary.map { [$0] } ?? []) + others.sorted {
            guard let duration, duration > 0 else { return false }
            return abs(($0.duration ?? .infinity) - duration) < abs(($1.duration ?? .infinity) - duration)
        }
        let worded = pool.lazy.filter { r in
            guard let duration, duration > 0, let d = r.duration else { return true }
            return abs(d - duration) <= 2
        }.compactMap(\.withWordTimes).first
        if let worded, pick(primary: worded, among: others)?.syncedLyrics == worded.syncedLyrics { return worded }
        // il file delle parole ha difetti: non si usa, neanche per il punto in cui mettere il testo (con «Enemy», il 19
        // novembre, il file stava tutto 0,7 s dopo e la versione che lo sostituiva ereditava il ritardo)
        return pick(primary: primary, among: others) ?? primary
    }

    /// Le righe cantate di un testo LRC, ognuna col tempo che ha fino alla riga dopo.
    static func rows(_ synced: String) -> [Row] {
        var entries: [(time: Double, body: String)] = []
        for raw in synced.split(whereSeparator: \.isNewline) {
            var rest = Substring(raw).drop(while: { $0 == " " || $0 == "\t" })
            var times: [Double] = []
            while let (time, after) = LRC.leadingTag(rest, open: "[", close: "]") { times.append(time); rest = after.drop(while: { $0 == " " }) }
            guard !times.isEmpty else { continue }
            let body = String(rest).replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
            for t in times { entries.append((t, body)) }
        }
        entries.sort { $0.time < $1.time }
        var out: [Row] = []
        for (i, entry) in entries.enumerated() {
            let words = entry.body.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard !words.isEmpty else { continue }
            let next = i + 1 < entries.count ? entries[i + 1].time : .infinity
            out.append(Row(time: entry.time, key: lineKey(entry.body), weight: words.reduce(0) { $0 + WordTiming.weight($1) }, room: next - entry.time))
        }
        return out
    }

    /// Il testo di una riga per confrontarla con le altre versioni: minuscole, senza accenti né punteggiatura.
    static func lineKey(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
    }

    /// Le voci raggruppate per sincronizzazione: la prima voce di ogni gruppo lo rappresenta (quindi `primary`, se viene
    /// per prima, rappresenta il suo).
    static func families(_ records: [LRCLIBRecord]) -> [Family] {
        var out: [Family] = []
        var seen = Set<Int>()
        for r in records {
            if let id = r.id { guard seen.insert(id).inserted else { continue } }
            guard r.instrumental != true, let synced = r.syncedLyrics, !synced.isEmpty else { continue }
            let rows = rows(synced)
            guard rows.count >= 6 else { continue }
            if let k = out.firstIndex(where: { isCopy($0.rows, rows) }) { out[k].copies += 1 }
            else { out.append(Family(record: r, rows: rows, copies: 1)) }
        }
        return out
    }

    static func isCopy(_ a: [Row], _ b: [Row]) -> Bool {
        guard let rel = relation(a, b), abs(rel.shift) <= copyTolerance else { return false }
        let close = rel.pairs.filter { abs(b[$0.1].time - a[$0.0].time - rel.shift) <= copyTolerance }.count
        return Double(close) >= 0.85 * Double(min(a.count, b.count))
    }

    /// Lo spostamento in blocco di `b` rispetto ad `a` e le righe in comune; `nil` se in comune ce ne sono poche.
    static func relation(_ a: [Row], _ b: [Row]) -> (shift: Double, pairs: [(Int, Int)])? {
        let pairs = match(a, b)
        guard pairs.count >= max(6, min(a.count, b.count) / 2) else { return nil }
        return (median(pairs.map { b[$0.1].time - a[$0.0].time }), pairs)
    }

    /// Le righe uguali di due versioni, in ordine. Prima l'accordo più lungo sul testo; poi di nuovo, preferendo fra le
    /// righe uguali (i ritornelli) quelle che stanno allo stesso punto, così un ritornello non si appaia col ritornello dopo.
    static func match(_ a: [Row], _ b: [Row]) -> [(Int, Int)] {
        let first = align(a, b, shift: nil)
        guard first.count >= 3 else { return first }
        return align(a, b, shift: median(first.map { b[$0.1].time - a[$0.0].time }))
    }

    private static func align(_ a: [Row], _ b: [Row], shift: Double?) -> [(Int, Int)] {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return [] }
        let width = m + 1
        var score = [Double](repeating: 0, count: (n + 1) * width)
        func gain(_ i: Int, _ j: Int) -> Double? {
            guard !a[i].key.isEmpty, a[i].key == b[j].key else { return nil }
            guard let shift else { return 1 }
            return 1 + 0.5 * max(0, 1 - abs(b[j].time - a[i].time - shift) / 3)
        }
        for i in 1...n {
            for j in 1...m {
                var v = max(score[(i - 1) * width + j], score[i * width + j - 1])
                if let g = gain(i - 1, j - 1) { v = max(v, score[(i - 1) * width + j - 1] + g) }
                score[i * width + j] = v
            }
        }
        var out: [(Int, Int)] = []
        var i = n, j = m
        while i > 0, j > 0 {
            if let g = gain(i - 1, j - 1), abs(score[i * width + j] - (score[(i - 1) * width + j - 1] + g)) < 1e-9 {
                out.append((i - 1, j - 1)); i -= 1; j -= 1
            } else if score[(i - 1) * width + j] >= score[i * width + j - 1] { i -= 1 } else { j -= 1 }
        }
        return out.reversed()
    }

    /// I difetti di una versione: righe che non si possono cantare nel tempo che hanno, più righe smentite dalle altre
    /// sincronizzazioni (almeno due d'accordo fra loro).
    static func defects(of index: Int, in pool: [Family]) -> Int {
        let f = pool[index]
        var votes: [Int: [Double]] = [:]
        for (k, o) in pool.enumerated() where k != index {
            guard let rel = relation(f.rows, o.rows), abs(rel.shift) <= otherEdition else { continue }
            for (i, j) in rel.pairs { votes[i, default: []].append(o.rows[j].time - rel.shift) }
        }
        var contradicted = 0
        for (i, v) in votes where v.count >= 2 {
            let sorted = v.sorted()
            var group: [Double] = []
            for (s, low) in sorted.enumerated() {
                let g = sorted[s...].prefix { $0 <= low + agree }
                if g.count > group.count { group = Array(g) }
            }
            if group.count >= 2, abs(f.rows[i].time - median(group)) > wrong { contradicted += 1 }
        }
        return impossible(f.rows) + contradicted
    }

    static func impossible(_ rows: [Row]) -> Int {
        rows.filter { $0.weight >= 4 && $0.room < $0.weight * fastest }.count
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
