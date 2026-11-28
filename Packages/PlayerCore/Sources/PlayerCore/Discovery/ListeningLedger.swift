import Foundation
import PlayerModels

/// I conti di ascolto giorno per giorno, tenuti sul Mac (mai sul server): per ogni giorno quante canzoni, quanto tempo
/// (stimato dalla durata dei brani), in che parte della giornata, e quante volte per artista, per album e per canzone.
///
/// La cronologia tiene solo le ultime 600 voci e i conteggi per canzone; da qui invece i periodi («quest'anno», «ultimi
/// 30 giorni») si leggono davvero, ma solo dal giorno in cui il libro è cominciato (`since`): quello che c'era prima
/// non si recupera e non si inventa. Il genere non si salva qui: nel momento in cui si ascolta spesso non si sa ancora,
/// si legge dopo dai generi degli album (`albums`).
///
/// I giorni sono quelli del calendario di chi ascolta (`YYYY-MM-DD`). I giorni più vecchi di due anni e mezzo si
/// fondono in `earlier`, che tiene solo i più ascoltati: il file resta piccolo.
public struct ListeningLedger: Codable, Equatable, Sendable {
    /// Un giorno (o, in `earlier`, tanti giorni insieme).
    public struct Day: Codable, Equatable, Sendable {
        public var plays = 0
        /// Secondi stimati: la durata dei brani contati (210 secondi quando il catalogo non la dice).
        public var seconds = 0
        /// Notte (0 alle 6), mattina (6 alle 12), pomeriggio (12 alle 18), sera (18 alle 24).
        public var parts = [0, 0, 0, 0]
        /// Per artista (chiave piegata), per album (identificativo) e per canzone (`SongIdentity`).
        public var artists: [String: Int] = [:]
        public var albums: [String: Int] = [:]
        public var songs: [String: Int] = [:]

        public init() {}

        enum CodingKeys: String, CodingKey { case plays, seconds, parts, artists, albums, songs }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            plays = try c.decodeIfPresent(Int.self, forKey: .plays) ?? 0
            seconds = try c.decodeIfPresent(Int.self, forKey: .seconds) ?? 0
            let found = try c.decodeIfPresent([Int].self, forKey: .parts) ?? []
            parts = found.count == 4 ? found : [0, 0, 0, 0]
            artists = try c.decodeIfPresent([String: Int].self, forKey: .artists) ?? [:]
            albums = try c.decodeIfPresent([String: Int].self, forKey: .albums) ?? [:]
            songs = try c.decodeIfPresent([String: Int].self, forKey: .songs) ?? [:]
        }

        /// Un ascolto in più. `hour`: l'ora (0 a 23) in cui è cominciato.
        mutating func add(_ track: Track, hour: Int) {
            plays += 1
            seconds += Self.seconds(of: track)
            parts[min(3, max(0, hour / 6))] += 1
            artists[ListeningLedger.artistKey(track), default: 0] += 1
            if let album = track.album?.id { albums[album, default: 0] += 1 }
            songs[SongIdentity.key(track), default: 0] += 1
        }

        /// Somma un altro giorno a questo.
        mutating func merge(_ other: Day) {
            plays += other.plays
            seconds += other.seconds
            for i in 0..<4 { parts[i] += other.parts[i] }
            artists.merge(other.artists, uniquingKeysWith: +)
            albums.merge(other.albums, uniquingKeysWith: +)
            songs.merge(other.songs, uniquingKeysWith: +)
        }

        /// Tiene solo i `limit` più ascoltati di ogni elenco.
        mutating func keepTop(_ limit: Int) {
            func top(_ table: [String: Int]) -> [String: Int] {
                guard table.count > limit else { return table }
                let kept = table.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(limit)
                return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
            }
            artists = top(artists); albums = top(albums); songs = top(songs)
        }

        static func seconds(of track: Track) -> Int { (track.durationMs ?? 210_000) / 1000 }
    }

    /// Come si mostra una canzone: il titolo e chi la fa.
    public struct SongInfo: Codable, Equatable, Sendable {
        public var title: String
        public var artist: String

        public init(title: String, artist: String) {
            self.title = title; self.artist = artist
        }
    }

    public var days: [String: Day] = [:]
    public var earlier = Day()
    /// Il primo giorno registrato; nullo finché il libro è vuoto.
    public var since: String?
    /// Chiave piegata dell'artista → il nome com'è scritto.
    public var artistNames: [String: String] = [:]
    /// Chiave della canzone → titolo e artista.
    public var songInfo: [String: SongInfo] = [:]
    /// L'ultima canzone registrata e quando: la stessa di nuovo entro un minuto (una jam che riallinea) non conta.
    var lastSong: String?
    var lastAt: Double?

    public init() {}

    enum CodingKeys: String, CodingKey { case days, earlier, since, artistNames, songInfo, lastSong, lastAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = try c.decodeIfPresent([String: Day].self, forKey: .days) ?? [:]
        earlier = try c.decodeIfPresent(Day.self, forKey: .earlier) ?? Day()
        since = try c.decodeIfPresent(String.self, forKey: .since)
        artistNames = try c.decodeIfPresent([String: String].self, forKey: .artistNames) ?? [:]
        songInfo = try c.decodeIfPresent([String: SongInfo].self, forKey: .songInfo) ?? [:]
        lastSong = try c.decodeIfPresent(String.self, forKey: .lastSong)
        lastAt = try c.decodeIfPresent(Double.self, forKey: .lastAt)
    }

    public var isEmpty: Bool { days.isEmpty && earlier.plays == 0 }

    /// Quanti giorni si tengono per intero (due anni e mezzo).
    public static let keptDays = 900
    /// Quante voci si tengono per elenco nei giorni fusi.
    public static let keptTop = 500

    // MARK: Chiavi

    /// `2026-11-28`, nel calendario dato.
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// La chiave dell'artista di un brano: il primo nome, piegato.
    public static func artistKey(_ track: Track) -> String {
        Normalize.fold(Normalize.firstArtist(track.primaryArtist))
    }

    // MARK: Scrivere

    /// Un brano ascoltato. Falso (e niente cambia) se è lo stesso brano di meno di un minuto fa.
    @discardableResult
    public mutating func record(_ track: Track, at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        let song = SongIdentity.key(track)
        if let lastSong, let lastAt, lastSong == song, abs(date.timeIntervalSince1970 - lastAt) < 60 { return false }
        lastSong = song
        lastAt = date.timeIntervalSince1970
        let key = Self.dayKey(date, calendar: calendar)
        if since == nil || key < since! { since = key }
        var day = days[key] ?? Day()
        day.add(track, hour: calendar.component(.hour, from: date))
        days[key] = day
        let artist = Self.artistKey(track)
        if !artist.isEmpty, artistNames[artist] == nil { artistNames[artist] = track.primaryArtist }
        if songInfo[song] == nil { songInfo[song] = SongInfo(title: track.title, artist: track.primaryArtist) }
        return true
    }

    /// I giorni troppo vecchi si fondono in `earlier`, e i nomi che nessun giorno usa più si buttano.
    public mutating func compact(now: Date = Date(), calendar: Calendar = .current) {
        let cutoff = Self.dayKey(calendar.date(byAdding: .day, value: -Self.keptDays, to: now) ?? now, calendar: calendar)
        let old = days.keys.filter { $0 < cutoff }
        guard !old.isEmpty else { return }
        for key in old {
            if let day = days.removeValue(forKey: key) { earlier.merge(day) }
        }
        earlier.keepTop(Self.keptTop)
        var songs = Set(earlier.songs.keys), artists = Set(earlier.artists.keys)
        for day in days.values { songs.formUnion(day.songs.keys); artists.formUnion(day.artists.keys) }
        songInfo = songInfo.filter { songs.contains($0.key) }
        artistNames = artistNames.filter { artists.contains($0.key) }
    }
}
