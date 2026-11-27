import Foundation

/// A che punto del testo si è, data la posizione di riproduzione: riga, parola, quanto della parola è cantato, e
/// quando cambierà qualcosa. Con l'ultimo dato chi disegna si sveglia al momento giusto invece di chiedere di continuo.
///
/// Si costruisce una volta per testo (prepara le tavole dei tempi) e poi si interroga quante volte si vuole: ogni
/// risposta cerca a metà, non scorre le righe.
public struct LyricsClock: Sendable {
    public struct State: Sendable, Equatable {
        /// La riga in corso in `lyrics.lines`; -1 prima della prima.
        public var line: Int
        /// La parola in corso nella riga; -1 se la riga è accesa ma la prima parola non è ancora cominciata.
        public var word: Int
        /// Quanto della parola è già cantato, da 0 a 1 (resta 1 fino alla parola dopo).
        public var wordProgress: Double
        /// La riga in corso in `rows`, pause comprese; -1 prima di tutto.
        public var row: Int
        /// La parola in corso nei cori della riga; -1 se non ce ne sono o non sono cominciati.
        public var backgroundWord: Int
        public var backgroundProgress: Double
        /// La posizione di riproduzione a cui cambierà riga o parola; `nil` se non cambia più niente.
        public var nextChange: Double?
    }

    public let lyrics: Lyrics
    /// Le righe da mostrare, con le pause lunghe (`Lyrics.rows`).
    public let rows: [LyricRow]
    /// Di quanto una riga si accende prima del suo tempo: l'occhio vuole trovarla già lì.
    public let lead: Double

    private let lineStarts: [Double]
    private let rowStarts: [Double]
    private let changes: [Double]

    public init(lyrics: Lyrics, trackDuration: Double? = nil, lead: Double = 0.12) {
        self.lyrics = lyrics
        self.lead = lead
        let rows = lyrics.rows(trackDuration: trackDuration)
        self.rows = rows

        // le tavole devono salire sempre: nei duetti due righe possono partire quasi insieme
        var lineStarts: [Double] = [], high = -Double.infinity
        for line in lyrics.lines {
            high = max(high, line.start - lead)
            lineStarts.append(high)
        }
        self.lineStarts = lineStarts

        var rowStarts: [Double] = []
        high = -Double.infinity
        for row in rows {
            let start: Double
            switch row { case .line(let l): start = l.start - lead; case .pause(let s, _): start = s }
            high = max(high, start)
            rowStarts.append(high)
        }
        self.rowStarts = rowStarts

        var changes = lineStarts + rowStarts
        for line in lyrics.lines {
            changes.append(contentsOf: line.words.map(\.start))
            if let background = line.background { changes.append(contentsOf: background.words.map(\.start)) }
        }
        changes.sort()
        self.changes = changes
    }

    /// Chi si sveglia all'istante detto da `nextChange` deve trovare il cambio già fatto: sommando e togliendo le
    /// correzioni i conti possono restare un soffio sotto, e allora si resterebbe a chiedere sempre lo stesso istante.
    static let tolerance = 0.0005

    /// Lo stato a una posizione di riproduzione, con le correzioni di tempo del brano.
    public func state(at position: Double, offsets: LyricsOffsets = .zero) -> State {
        let shift = offsets.seconds
        let time = position + shift
        let probe = time + Self.tolerance
        let line = Self.last(in: lineStarts, atOrBefore: probe)
        let row = Self.last(in: rowStarts, atOrBefore: probe)
        var word = -1, progress = 0.0, backgroundWord = -1, backgroundProgress = 0.0
        if line >= 0 {
            let current = lyrics.lines[line]
            (word, progress) = Self.word(in: current.words, probe: probe, time: time)
            if let background = current.background {
                (backgroundWord, backgroundProgress) = Self.word(in: background.words, probe: probe, time: time)
            }
        }
        let next = Self.first(in: changes, after: probe).map { changes[$0] - shift }
        return State(line: line, word: word, wordProgress: progress, row: row, backgroundWord: backgroundWord,
                     backgroundProgress: backgroundProgress, nextChange: next)
    }

    /// Tutte le righe che si stanno cantando in quell'istante: nei duetti possono essere due, una sopra l'altra.
    public func activeLines(at position: Double, offsets: LyricsOffsets = .zero) -> [Int] {
        let time = position + offsets.seconds
        let latest = Self.last(in: lineStarts, atOrBefore: time + Self.tolerance)
        guard latest >= 0 else { return [] }
        var out: [Int] = []
        // le voci che si accavallano sono vicine: basta guardare poche righe indietro
        for i in max(0, latest - 4)...latest {
            let line = lyrics.lines[i]
            let end = max(line.end, line.background?.end ?? line.end)
            if i == latest || time < end { out.append(i) }
        }
        return out
    }

    /// La parola in corso fra `words` (in ordine di tempo) e quanto è cantata.
    private static func word(in words: [TimedWord], probe: Double, time: Double) -> (index: Int, progress: Double) {
        var low = 0, high = words.count
        while low < high {
            let mid = (low + high) / 2
            if words[mid].start <= probe { low = mid + 1 } else { high = mid }
        }
        let index = low - 1
        guard index >= 0 else { return (-1, 0) }
        return (index, words[index].progress(at: time))
    }

    /// L'ultimo indice con un valore non oltre `time` in una tavola che sale; -1 se non c'è.
    static func last(in sorted: [Double], atOrBefore time: Double) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] <= time { low = mid + 1 } else { high = mid }
        }
        return low - 1
    }

    /// Il primo indice con un valore oltre `time` in una tavola che sale; `nil` se non c'è.
    static func first(in sorted: [Double], after time: Double) -> Int? {
        let index = last(in: sorted, atOrBefore: time) + 1
        return index < sorted.count ? index : nil
    }
}
