import Foundation

/// Una voce di lrclib.net: la fonte libera dei testi a tempo.
public struct LRCLIBRecord: Codable, Sendable, Equatable {
    public var id: Int?
    public var trackName: String?
    public var artistName: String?
    public var albumName: String?
    public var duration: Double?
    public var instrumental: Bool?
    public var plainLyrics: String?
    public var syncedLyrics: String?
    /// Il testo con i tempi veri di ogni parola, quando la fonte li ha (`LyricsFile`). Nuovo a novembre 2026.
    public var lyricsfile: String?

    public init(id: Int? = nil, trackName: String? = nil, artistName: String? = nil, albumName: String? = nil, duration: Double? = nil,
                instrumental: Bool? = nil, plainLyrics: String? = nil, syncedLyrics: String? = nil, lyricsfile: String? = nil) {
        self.id = id; self.trackName = trackName; self.artistName = artistName; self.albumName = albumName
        self.duration = duration; self.instrumental = instrumental; self.plainLyrics = plainLyrics; self.syncedLyrics = syncedLyrics
        self.lyricsfile = lyricsfile
    }

    /// Lo stesso brano col testo che si userà: quello coi tempi delle parole, se c'è (`LyricsFile.lrc`), se no quello riga per riga.
    public var withWordTimes: LRCLIBRecord? {
        guard instrumental != true, let file = lyricsfile, let lrc = LyricsFile.lrc(file) else { return nil }
        var copy = self
        copy.syncedLyrics = lrc
        copy.lyricsfile = nil
        return copy
    }
}

public enum LRCLIB {
    public static let host = "https://lrclib.net"

    /// La domanda precisa: titolo, artista, album e durata (il servizio vuole la durata entro due secondi).
    public static func getURL(title: String, artist: String, album: String?, duration: Double?) -> URL? {
        var items: [(String, String?)] = [("track_name", title), ("artist_name", artist)]
        if let album, !album.isEmpty { items.append(("album_name", album)) }
        if let duration, duration > 0 { items.append(("duration", String(Int(duration.rounded())))) }
        return Web.url(host + "/api/get", query: items)
    }

    /// La ricerca larga, quando la domanda precisa non trova niente (album diverso, durata diversa).
    public static func searchURL(title: String, artist: String) -> URL? {
        Web.url(host + "/api/search", query: [("track_name", clean(title)), ("artist_name", artist)])
    }

    /// Le ricerche larghe da fare: col nome dell'artista com'è e, se sono più artisti («A & B», «A feat. B»), anche col
    /// primo da solo. Una ricerca dà al massimo 20 voci, e le versioni giuste di un brano possono stare sotto un nome solo
    /// (con «Start A Riot» di «Duckwrth & Shaboozey» una sincronizzazione giusta era sotto «Duckwrth», un'altra sotto «Shaboozey»).
    public static func searchURLs(title: String, artist: String) -> [URL] {
        var urls = [searchURL(title: title, artist: artist)]
        let first = firstArtist(artist)
        if !first.isEmpty, key(first) != key(artist) { urls.append(searchURL(title: title, artist: first)) }
        return urls.compactMap { $0 }
    }

    /// Il primo nome di un artista composto: «Duckwrth & Shaboozey» → «Duckwrth».
    public static func firstArtist(_ artist: String) -> String {
        let parts = artist.replacingOccurrences(of: #"\s*(,|&|\+|;|/|\bx\b|\bfeat\.?|\bft\.?|\bwith\b|\band\b|\be\b)\s*"#, with: "\u{1}",
                                                options: [.regularExpression, .caseInsensitive])
        return parts.split(separator: "\u{1}").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? artist
    }

    /// Vero se una voce è davvero il brano: il titolo è lo stesso, l'artista anche (o lo contiene), la durata entro `tolerance`.
    static func matches(_ r: LRCLIBRecord, title: String, artist: String, duration: Double?, tolerance: Double = 4) -> Bool {
        let wantTitle = key(title), wantArtist = key(artist), wantFirst = key(firstArtist(artist))
        guard key(r.trackName ?? "") == wantTitle else { return false }
        let a = key(r.artistName ?? "")
        guard !a.isEmpty, a == wantArtist || a.contains(wantArtist) || wantArtist.contains(a) || (!wantFirst.isEmpty && a.contains(wantFirst)) else { return false }
        if let duration, duration > 0, let d = r.duration { return abs(d - duration) <= tolerance }
        return true
    }

    /// Le voci di una ricerca che sono davvero il brano: hanno i tempi, il titolo è lo stesso, l'artista anche (o lo
    /// contiene), la durata entro `tolerance`.
    public static func candidates(_ records: [LRCLIBRecord], title: String, artist: String, duration: Double?, tolerance: Double = 4) -> [LRCLIBRecord] {
        records.filter { r in
            guard let synced = r.syncedLyrics, !synced.isEmpty else { return false }
            return matches(r, title: title, artist: artist, duration: duration, tolerance: tolerance)
        }
    }

    /// Il risultato migliore di una ricerca: ha i tempi, il titolo è lo stesso e la durata è la più vicina (entro `tolerance`).
    public static func best(_ records: [LRCLIBRecord], title: String, artist: String, duration: Double?, tolerance: Double = 4) -> LRCLIBRecord? {
        let candidates = candidates(records, title: title, artist: artist, duration: duration, tolerance: tolerance)
        guard let duration, duration > 0 else { return candidates.first }
        return candidates.min { abs(($0.duration ?? .infinity) - duration) < abs(($1.duration ?? .infinity) - duration) }
    }

    /// Il testo a tempo di una voce, o niente. Il testo senza tempi e i brani strumentali qui sono «niente»: li
    /// distingue `LRCLIBProvider`, che sa anche da dove vengono.
    public static func result(from record: LRCLIBRecord?, trackDuration: Double?, credit: String? = nil) -> LyricsResult {
        guard let record, record.instrumental != true, let synced = record.syncedLyrics, !synced.isEmpty else { return .none }
        var lyrics = LRC.parse(synced, trackDuration: trackDuration ?? record.duration)
        lyrics.stanzaStarts = stanzaStarts(plain: record.plainLyrics, lineCount: lyrics.lines.count)
        lyrics.credit = credit
        return lyrics.isEmpty ? .none : .synced(lyrics)
    }

    /// Dove comincia ogni strofa, letto dal testo senza tempi: lì le strofe sono separate da una riga vuota.
    /// Vale solo se le righe sono tante quante quelle del testo a tempo: se no non si sa quale è quale.
    public static func stanzaStarts(plain: String?, lineCount: Int) -> [Int] {
        guard let plain else { return [] }
        var starts: [Int] = [], count = 0, fresh = true
        for raw in plain.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { fresh = true; continue }
            if fresh { starts.append(count); fresh = false }
            count += 1
        }
        return count == lineCount && starts.count > 1 ? starts : []
    }

    /// Il titolo senza le code che cambiano da un servizio all'altro: «(feat. …)», «- Remastered 2011», «(Live)».
    public static func clean(_ title: String) -> String {
        var s = title
        for pattern in [#"\s*[\(\[][^\)\]]*(feat|ft\.|with|remaster|version|edit|live|mono|stereo|deluxe|bonus)[^\)\]]*[\)\]]"#,
                        #"\s+-\s+.*(remaster|version|edit|live|mono|stereo|single|deluxe|bonus).*$"#,
                        #"\s+(feat|ft)\.?\s+.*$"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// La chiave per confrontare due nomi: senza code, minuscole, senza accenti né punteggiatura.
    public static func key(_ s: String) -> String {
        let folded = clean(s).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }).lowercased()
    }

    /// La chiave del brano per la memoria dei testi già cercati.
    public static func cacheKey(title: String, artist: String, duration: Double?) -> String {
        "\(key(artist))|\(key(title))|\(Int((duration ?? 0).rounded()))"
    }
}
