import Foundation

/// Di quanto spostare il testo rispetto alla posizione di riproduzione.
///
/// Il tempo del testo è `posizione + userMs - outputLatencyMs`:
/// - `userMs` è la correzione fatta a mano per quel brano: positiva fa arrivare il testo prima, negativa dopo;
/// - `outputLatencyMs` è il ritardo con cui l'audio arriva alle orecchie (cuffie senza filo, casse in rete): quello
///   che si sente è indietro di tanto rispetto alla posizione, e il testo deve stare con quello che si sente.
public struct LyricsOffsets: Sendable, Equatable, Codable {
    public var userMs: Int
    public var outputLatencyMs: Int

    public init(userMs: Int = 0, outputLatencyMs: Int = 0) {
        self.userMs = userMs; self.outputLatencyMs = outputLatencyMs
    }

    public static let zero = LyricsOffsets()

    /// Lo spostamento in secondi da sommare alla posizione per avere il tempo del testo.
    public var seconds: Double { Double(userMs - outputLatencyMs) / 1000 }
}

/// Le correzioni di tempo: una per brano (in millisecondi, per chiave del brano) e il ritardo d'uscita, uno per tutti.
/// Stanno in un file JSON nella cartella data; senza cartella restano in memoria.
public actor LyricsOffsetStore {
    /// Oltre un minuto non è una correzione: è un altro testo.
    public static let limitMs = 60_000

    struct Saved: Codable {
        var schema = 1
        var outputLatencyMs = 0
        var tracks: [String: Int] = [:]
    }

    private var saved: Saved
    private let file: URL?

    public init(directory: URL?) {
        file = directory?.appendingPathComponent("lyrics-offsets.json")
        saved = file.flatMap { DiskJSON.read(Saved.self, at: $0) } ?? Saved()
    }

    /// La correzione fatta a mano per un brano, in millisecondi (0 se non c'è).
    public func userOffsetMs(for trackKey: String) -> Int {
        saved.tracks[trackKey] ?? 0
    }

    /// Salva la correzione di un brano. Zero la toglie.
    public func setUserOffsetMs(_ ms: Int, for trackKey: String) {
        let clamped = min(Self.limitMs, max(-Self.limitMs, ms))
        saved.tracks[trackKey] = clamped == 0 ? nil : clamped
        persist()
    }

    /// Il ritardo d'uscita, uguale per tutti i brani.
    public var outputLatencyMs: Int { saved.outputLatencyMs }

    public func setOutputLatencyMs(_ ms: Int) {
        saved.outputLatencyMs = min(Self.limitMs, max(0, ms))
        persist()
    }

    /// Tutto quello che serve a `LyricsClock` per un brano.
    public func offsets(for trackKey: String) -> LyricsOffsets {
        LyricsOffsets(userMs: saved.tracks[trackKey] ?? 0, outputLatencyMs: saved.outputLatencyMs)
    }

    private func persist() {
        if let file { DiskJSON.write(saved, to: file) }
    }
}

/// Una correzione proposta, non misurata.
public struct OffsetGuess: Sendable, Equatable {
    /// Da mettere in `LyricsOffsets.userMs`: negativa se il testo deve arrivare dopo.
    public var offsetMs: Int
    /// Sempre vero: viene solo dalla differenza di durata, e chi la mostra deve dirlo e lasciarla correggere.
    public var isGuess: Bool
    /// Di quanto l'audio dura più del brano a cui appartiene il testo, in secondi.
    public var difference: Double
}

/// Quando l'audio che suona non dura quanto il brano del testo: un video con un'introduzione parlata, un'edizione
/// con qualche secondo in più all'inizio. Tutto il testo allora è spostato di quella differenza, più o meno.
public enum DurationOffset {
    /// Sotto il secondo e mezzo è la solita differenza fra edizioni dello stesso audio (silenzio in coda); sopra i
    /// trenta non è più un'introduzione: è un altro brano, o un'altra versione, e spostare il testo non lo aggiusta.
    public static let range = 1.5...30.0

    /// La correzione da proporre, pensando che i secondi in più (o in meno) stiano all'inizio. È un'ipotesi: i secondi
    /// in più possono stare anche in coda, e allora il testo andava bene com'era.
    public static func guess(audioDuration: Double?, lyricsDuration: Double?) -> OffsetGuess? {
        guard let audio = audioDuration, let lyrics = lyricsDuration, audio > 0, lyrics > 0 else { return nil }
        let difference = audio - lyrics
        guard range.contains(abs(difference)) else { return nil }
        // audio più lungo: il canto comincia dopo, quindi il testo va ritardato
        return OffsetGuess(offsetMs: Int((-difference * 1000).rounded()), isGuess: true, difference: difference)
    }
}
