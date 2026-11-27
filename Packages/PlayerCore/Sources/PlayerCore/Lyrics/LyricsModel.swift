import Foundation

/// I testi delle canzoni: righe a tempo, parole a tempo.
///
/// Le fonti danno quasi sempre il tempo riga per riga. Il tempo di ogni parola allora lo stimiamo noi dal peso delle
/// sillabe, e lo diciamo (`wordTimingIsReal`), così chi disegna può essere più morbido quando è una stima.

/// Un pezzo di parola col suo tempo, quando la fonte divide le parole lunghe in sillabe.
public struct TimedSyllable: Sendable, Equatable, Codable {
    public var text: String
    public var start: Double
    public var duration: Double
    public var end: Double { start + duration }

    public init(text: String, start: Double, duration: Double) {
        self.text = text; self.start = start; self.duration = duration
    }
}

public struct TimedWord: Sendable, Equatable, Codable {
    public var text: String
    public var start: Double
    public var duration: Double
    /// Le sillabe della parola coi loro tempi, quando la fonte le dà e sono più d'una; vuoto se no.
    public var syllables: [TimedSyllable]
    public var end: Double { start + duration }

    public init(text: String, start: Double, duration: Double, syllables: [TimedSyllable] = []) {
        self.text = text; self.start = start; self.duration = duration; self.syllables = syllables
    }

    /// Quanto della parola è già cantato a un certo istante, da 0 a 1. Con le sillabe segue loro (una sillaba tenuta
    /// a lungo non corre come le altre), pesate per quante lettere hanno; senza, va dritta dall'inizio alla fine.
    public func progress(at time: Double) -> Double {
        if time <= start { return 0 }
        if time >= end { return 1 }
        guard syllables.count > 1 else { return duration > 0 ? min(1, (time - start) / duration) : 1 }
        let total = Double(syllables.reduce(0) { $0 + max(1, $1.text.count) })
        var sung = 0.0
        for syllable in syllables {
            let size = Double(max(1, syllable.text.count))
            if time >= syllable.end { sung += size; continue }
            if time > syllable.start, syllable.duration > 0 { sung += size * (time - syllable.start) / syllable.duration }
            break
        }
        return min(1, max(0, sung / total))
    }
}

/// Chi canta una riga, nei duetti: la prima voce, la seconda, o tutti insieme.
/// Le fonti numerano le persone (`v1`, `v2`, `v3`…): la prima resta `v1`, le altre si alternano fra `v2` e `v1`,
/// perché sullo schermo le parti sono due, una per lato.
public enum LyricVoice: String, Sendable, Codable, Hashable {
    case v1, v2, group
}

/// I cori sotto la voce principale di una riga, coi loro tempi.
public struct BackgroundVocals: Sendable, Equatable, Codable {
    public var start: Double
    public var end: Double
    public var words: [TimedWord]
    public var text: String { words.map(\.text).joined(separator: " ") }

    public init(start: Double, end: Double, words: [TimedWord]) {
        self.start = start; self.end = end; self.words = words
    }
}

public struct TimedLine: Sendable, Equatable, Codable {
    public var start: Double
    public var end: Double
    public var words: [TimedWord]
    /// Quando la fonte dice che la frase è finita (in LRC una riga vuota col suo tempo subito dopo), se lo dice.
    public var closed: Double?
    /// Chi la canta, se la fonte lo dice.
    public var voice: LyricVoice?
    /// I cori che le stanno sotto, se ci sono.
    public var background: BackgroundVocals?
    public var text: String { words.map(\.text).joined(separator: " ") }

    public init(start: Double, end: Double, words: [TimedWord], closed: Double? = nil, voice: LyricVoice? = nil,
                background: BackgroundVocals? = nil) {
        self.start = start; self.end = end; self.words = words; self.closed = closed; self.voice = voice
        self.background = background
    }
}

/// Una riga della colonna: una frase, oppure una pausa strumentale lunga.
public enum LyricRow: Sendable, Equatable {
    case line(TimedLine)
    case pause(start: Double, end: Double)

    public var start: Double {
        switch self { case .line(let l): l.start; case .pause(let s, _): s }
    }
}

public struct Lyrics: Sendable, Equatable, Codable {
    public var lines: [TimedLine]
    /// Vero se il tempo delle parole viene dalla fonte; falso se l'abbiamo stimato dal tempo della riga.
    public var wordTimingIsReal: Bool
    public var isEmpty: Bool { lines.isEmpty }
    /// Dove comincia ogni strofa (indici in `lines`), quando la fonte lo dice: nel testo senza tempi con le righe
    /// vuote, in TTML coi blocchi. Vuoto se non si sa: allora le strofe si deducono dai silenzi.
    public var stanzaStarts: [Int] = []
    /// Da chi viene il testo, quando la fonte chiede di essere citata dove lo si mostra.
    public var credit: String?

    public init(lines: [TimedLine], wordTimingIsReal: Bool) {
        self.lines = lines; self.wordTimingIsReal = wordTimingIsReal
    }

    /// Vero se le righe sono di più voci: allora chi disegna può metterle da due lati.
    public var hasSeveralVoices: Bool {
        Set(lines.compactMap(\.voice)).count > 1
    }

    /// Le strofe del testo, come intervalli di righe: quelle dette dalla fonte, se ci sono; se no un silenzio più
    /// lungo del solito fra una riga e l'altra apre una strofa nuova. Una strofa troppo lunga per stare sullo schermo
    /// si divide al suo silenzio più lungo.
    public func stanzas(maxLines: Int = 6, maxWords: Int = 30) -> [Range<Int>] {
        guard !lines.isEmpty else { return [] }
        let gaps = (0..<(lines.count - 1)).map { max(0, lines[$0 + 1].start - lines[$0].end) }
        var cuts: Set<Int> = [0]
        let known = stanzaStarts.filter { $0 > 0 && $0 < lines.count }
        cuts.formUnion(known)
        if known.isEmpty, !gaps.isEmpty {
            let usual = gaps.sorted()[gaps.count / 2]
            let wide = max(1.8, usual * 2.4 + 0.4)
            for (i, gap) in gaps.enumerated() where gap >= wide { cuts.insert(i + 1) }
        }
        // un silenzio davvero lungo divide sempre, anche dentro una strofa della fonte
        for (i, gap) in gaps.enumerated() where gap >= Self.longPause + 1 { cuts.insert(i + 1) }
        let edges = cuts.sorted() + [lines.count]
        var queue = (0..<(edges.count - 1)).map { edges[$0]..<edges[$0 + 1] }
        var out: [Range<Int>] = []
        while !queue.isEmpty {
            let range = queue.removeFirst()
            let words = range.reduce(0) { $0 + lines[$1].words.count }
            guard range.count > 1, range.count > maxLines || words > maxWords else { out.append(range); continue }
            // il taglio migliore: un silenzio lungo, e non troppo vicino a un bordo
            var best = range.lowerBound + range.count / 2, bestScore = -1.0
            for i in (range.lowerBound + 1)..<range.upperBound {
                let balance = 1 - abs(Double(i - range.lowerBound) / Double(range.count) - 0.5)
                let score = (gaps[i - 1] + 0.3) * balance
                if score > bestScore { bestScore = score; best = i }
            }
            queue.insert(best..<range.upperBound, at: 0)
            queue.insert(range.lowerBound..<best, at: 0)
        }
        return out
    }

    /// Una pausa conta come riga solo se è lunga: sotto questa soglia la frase cantata resta accesa.
    public static let longPause = 3.2
    /// La pausa comincia un attimo dopo la fine della frase e finisce un attimo prima della prossima.
    static let pauseLead = 1.0, pauseTail = 0.3

    /// Le righe da mostrare, con le pause lunghe in mezzo (anche prima della prima frase).
    public func rows(trackDuration: Double? = nil) -> [LyricRow] {
        var out: [LyricRow] = []
        if let first = lines.first, first.start > Self.longPause + Self.pauseTail {
            out.append(.pause(start: 0, end: first.start - Self.pauseTail))
        }
        for (i, line) in lines.enumerated() {
            out.append(.line(line))
            let next = i + 1 < lines.count ? lines[i + 1].start : trackDuration
            // la fine della frase: quella detta dalla fonte, se la dice; se no una stima prudente
            let end = wordTimingIsReal ? line.end : max(line.end, line.closed ?? Self.sungEnd(line))
            if let next, next - end > Self.longPause {
                out.append(.pause(start: end + Self.pauseLead, end: next - Self.pauseTail))
            }
        }
        return out
    }

    /// Quanto dura, a orecchio, una sillaba cantata piano.
    static let slowSyllable = 0.7

    /// Fin dove si può star certi che una frase coi tempi stimati sia finita. La fine stimata delle parole arriva spesso
    /// troppo presto, perché la stima non sa quando il cantante tiene le note: una pausa che partiva da lì spegneva la
    /// riga mentre la si cantava ancora (su 79 canzoni coi tempi veri, il 51% delle pause partiva prima della fine
    /// della frase, di un secondo e mezzo a metà). Si prende il più tardi fra la fine stimata e un canto lento, 0,7
    /// secondi per sillaba: lì le pause partite presto scendono al 19%, e restano mostrate tre pause vere su quattro.
    /// Se dopo non resta una pausa lunga, la riga resta accesa fino alla prossima.
    static func sungEnd(_ line: TimedLine) -> Double {
        let weight = line.words.reduce(0) { $0 + WordTiming.weight($1.text) }
        return max(line.end, line.start + weight * slowSyllable)
    }

    /// L'indice della riga in corso a un certo istante (-1 prima di tutto). `lead` la fa partire un filo prima.
    /// Scorre tutte le righe: per chiederlo spesso c'è `LyricsClock`, che cerca a metà e dice anche quando cambia.
    public static func index(of rows: [LyricRow], at time: Double, lead: Double = 0.12) -> Int {
        var index = -1
        for (i, row) in rows.enumerated() {
            let start: Double
            switch row { case .line(let l): start = l.start - lead; case .pause(let s, _): start = s }
            if time >= start { index = i } else { break }
        }
        return index
    }
}

/// Che testo c'è per un brano.
public enum LyricsResult: Sendable, Equatable, Codable {
    /// Righe a tempo (e parole, vere o stimate).
    case synced(Lyrics)
    /// Il testo c'è ma senza tempi: si può solo leggere.
    case plain(String)
    /// Il brano è strumentale.
    case instrumental
    /// Niente.
    case none
}
