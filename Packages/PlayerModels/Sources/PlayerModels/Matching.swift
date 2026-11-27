import Foundation

/// Come si confrontano due nomi che vengono da cataloghi diversi.
public enum Normalize {
    /// Le code che cambiano da un servizio all'altro e non dicono che il brano è un altro: «(feat. …)», «- Remastered 2011».
    static let harmlessTails: [String] = [
        #"\s*[\(\[][^\)\]]*\b(feat|ft|featuring|with|remaster(ed)?|mono|stereo|deluxe|bonus|explicit|clean|album version|single version|original mix|radio edit)\b[^\)\]]*[\)\]]"#,
        #"\s+-\s+[^-]*\b(remaster(ed)?|mono|stereo|deluxe|bonus|album version|single version|original mix|radio edit)\b.*$"#,
        #"\s+(feat|ft|featuring)\.?\s+.*$"#,
    ]

    /// Le parole che invece dicono che è un'altra registrazione: vanno d'accordo solo se le hanno tutti e due.
    public static let versionWords: [String] = ["live", "acoustic", "remix", "instrumental", "karaoke", "demo", "cover", "sped up", "slowed", "reprise", "edit", "extended", "unplugged"]

    /// Il titolo senza le code innocue.
    public static func cleanTitle(_ title: String) -> String {
        var s = title
        for pattern in harmlessTails {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// La chiave di confronto: senza code innocue, minuscole, senza accenti né punteggiatura.
    public static func key(_ s: String) -> String {
        fold(cleanTitle(s))
    }

    /// I segni usati come lettere nei nomi d'arte: «Ke$ha», «A$AP», «P!nk». Fra due lettere valgono la lettera.
    static func lettereDArte(_ s: String) -> String {
        let segni: [Character: Character] = ["$": "s", "!": "i", "@": "a"]
        let lettere = Array(s)
        guard lettere.contains(where: { segni[$0] != nil }) else { return s }
        var uscita = ""
        for (posto, segno) in lettere.enumerated() {
            if let lettera = segni[segno], posto > 0, posto + 1 < lettere.count,
               lettere[posto - 1].isLetter, lettere[posto + 1].isLetter {
                uscita.append(lettera)
            } else {
                uscita.append(segno)
            }
        }
        return uscita
    }

    /// Minuscole, senza accenti né punteggiatura, senza toccare le code.
    public static func fold(_ s: String) -> String {
        let folded = lettereDArte(s).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
    }

    /// Le parole di una stringa, piegate una per una.
    public static func tokens(_ s: String) -> [String] {
        let folded = lettereDArte(s).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        return folded.split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// Le parole di versione presenti in un titolo («live», «remix»…).
    public static func versionFlags(_ title: String) -> Set<String> {
        let lower = " " + tokens(title).joined(separator: " ") + " "
        return Set(versionWords.filter { lower.contains(" \($0) ") })
    }

    /// Il primo nome di un artista composto: «A & B», «A feat. B», «A, B» → «A».
    public static func firstArtist(_ artist: String) -> String {
        let parts = artist.replacingOccurrences(of: #"\s*(,|&|\+|;|/|\bx\b|\bfeat\.?|\bft\.?|\bfeaturing\b|\bwith\b|\band\b|\be\b)\s*"#,
                                                with: "\u{1}", options: [.regularExpression, .caseInsensitive])
        return parts.split(separator: "\u{1}").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? artist
    }
}

/// Quanto due brani di cataloghi diversi sono la stessa registrazione.
///
/// Prima il codice ISRC: se c'è da tutte e due le parti ed è uguale, è lei. Se no un punteggio da 0 a 1: titolo 0,45,
/// artista 0,35, durata 0,20 (piena entro due secondi, zero oltre dieci), più un piccolo premio per lo stesso album.
/// Una parola di versione («live», «remix», «acoustic»…) che sta da una parte sola abbatte il punteggio.
public enum TrackMatcher {
    /// Sopra: è lei senza chiedere. Fra le due soglie: si chiede. Sotto: non è lei.
    public static let accept = 0.85, ask = 0.65

    public enum Verdict: Sendable, Equatable { case same, maybe, different }

    public struct Candidate: Sendable {
        public var title: String
        public var artist: String
        public var album: String?
        public var durationMs: Int?
        public var isrc: String?

        public init(title: String, artist: String, album: String? = nil, durationMs: Int? = nil, isrc: String? = nil) {
            self.title = title; self.artist = artist; self.album = album; self.durationMs = durationMs; self.isrc = isrc
        }

        public init(_ track: Track) {
            self.init(title: track.title, artist: track.artistLine, album: track.album?.title, durationMs: track.durationMs, isrc: track.isrc)
        }
    }

    public static func score(_ a: Candidate, _ b: Candidate) -> Double {
        if let x = a.isrc, let y = b.isrc, x.count >= 12, x.uppercased() == y.uppercased() { return 1 }

        let title = similarity(Normalize.tokens(Normalize.cleanTitle(a.title)), Normalize.tokens(Normalize.cleanTitle(b.title)))
        let artist = max(similarity(Normalize.tokens(a.artist), Normalize.tokens(b.artist)),
                         similarity(Normalize.tokens(Normalize.firstArtist(a.artist)), Normalize.tokens(Normalize.firstArtist(b.artist))) * 0.95)
        var duration = 0.5 // non si sa: mezzo credito
        if let x = a.durationMs, let y = b.durationMs, x > 0, y > 0 {
            let diff = abs(Double(x - y)) / 1000
            duration = diff <= 2 ? 1 : max(0, 1 - (diff - 2) / 8)
        }
        var total = title * 0.45 + artist * 0.35 + duration * 0.20
        if let x = a.album, let y = b.album, !x.isEmpty, Normalize.key(x) == Normalize.key(y) { total = min(1, total + 0.05) }
        // una versione diversa (live contro studio, remix contro originale) non è lo stesso brano
        if Normalize.versionFlags(a.title) != Normalize.versionFlags(b.title) { total *= 0.6 }
        // titolo o artista del tutto diversi: non basta che la durata coincida
        if title < 0.5 || artist < 0.34 { total = min(total, 0.5) }
        return total
    }

    public static func verdict(_ a: Candidate, _ b: Candidate) -> Verdict {
        let s = score(a, b)
        return s >= accept ? .same : (s >= ask ? .maybe : .different)
    }

    /// Il migliore fra i candidati, col suo punteggio; `nil` se nessuno arriva alla soglia del dubbio.
    public static func best<T>(for wanted: Candidate, among items: [T], as candidate: (T) -> Candidate) -> (item: T, score: Double)? {
        var best: (T, Double)?
        for item in items {
            let s = score(wanted, candidate(item))
            if s > (best?.1 ?? 0) { best = (item, s) }
        }
        guard let best, best.1 >= ask else { return nil }
        return (best.0, best.1)
    }

    /// Somiglianza fra due liste di parole: le parole in comune (ognuna contata una volta) sulla lista più lunga, con
    /// credito pieno quando una contiene tutta l'altra ed è lunga quasi uguale.
    static func similarity(_ a: [String], _ b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        var pool = b
        var common = 0
        for word in a {
            if let i = pool.firstIndex(of: word) { pool.remove(at: i); common += 1 }
        }
        let jaccard = Double(common) / Double(a.count + b.count - common)
        // stesse lettere scritte attaccate o staccate («blink182» e «blink 182»)
        if a.joined() == b.joined() { return 1 }
        return jaccard
    }
}
