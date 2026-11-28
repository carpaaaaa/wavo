import Foundation
import PlayerModels

/// «Il tuo anno in musica»: un riassunto di quello che si è ascoltato in un periodo, calcolato tutto sul Mac.
///
/// Le fonti, dalla più precisa:
/// - il libro dei giorni (`ListeningLedger`), dal giorno in cui è cominciato;
/// - la cronologia (le ultime voci, con la data), per i giorni prima del libro, finché arriva;
/// - per «sempre», i conti per canzone di tutta la vita (`SongTotal`): quello che non si trova nei giorni si somma
///   senza data (conta per le classifiche, non per il giorno più ascoltato né per le serie);
/// - il server, se c'è: il tempo totale per «sempre», gli ultimi 30 giorni per «ultimi 30 giorni», la serie migliore.
///
/// Un periodo che la storia non copre tutto lo dice (`isPartial`, `coverageStart`): niente numeri inventati.
public enum YearInMusic {
    public enum Period: String, CaseIterable, Hashable, Sendable {
        /// L'anno di calendario in corso.
        case year
        /// Oggi e i 29 giorni prima.
        case last30Days
        case allTime
    }

    /// Una voce di classifica: un artista, una canzone o un genere, con quante volte.
    public struct Ranked: Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// Per le canzoni: chi le fa.
        public var detail: String?
        public var plays: Int

        public init(id: String, name: String, detail: String? = nil, plays: Int) {
            self.id = id; self.name = name; self.detail = detail; self.plays = plays
        }
    }

    public struct BusyDay: Hashable, Sendable {
        public var day: Date
        public var seconds: Int
    }

    /// Che tipo di ascoltatore sei, in una riga: un nome e una frase.
    public struct ListenerType: Hashable, Sendable {
        public var id: String
        public var title: String
        public var line: String
    }

    /// Quante volte si è ascoltata una canzone in tutto (i conti per canzone della cronologia).
    public struct SongTotal: Sendable {
        public var track: Track
        public var plays: Int

        public init(track: Track, plays: Int) {
            self.track = track; self.plays = plays
        }
    }

    /// I numeri che il server sa e il Mac no. Tutti facoltativi: senza server non c'è niente.
    public struct ServerFigures: Sendable {
        public struct Day: Sendable {
            public var day: String
            public var seconds: Int

            public init(day: String, seconds: Int) {
                self.day = day; self.seconds = seconds
            }
        }

        public var totalSeconds: Int?
        public var bestStreakDays: Int?
        /// Gli ultimi 30 giorni (UTC), dal più vecchio.
        public var days: [Day]

        public init(totalSeconds: Int? = nil, bestStreakDays: Int? = nil, days: [Day] = []) {
            self.totalSeconds = totalSeconds; self.bestStreakDays = bestStreakDays; self.days = days
        }
    }

    public struct Summary: Hashable, Sendable {
        public var period: Period
        /// L'inizio del periodo (1 gennaio, 29 giorni fa); nullo per «sempre».
        public var periodStart: Date?
        public var today: Date
        /// Quando comincia quello che il Mac sa: il primo giorno del libro o l'ascolto più vecchio della cronologia.
        public var historyStart: Date?
        /// Vero se la storia comincia dopo l'inizio del periodo: il riassunto copre solo da `coverageStart`.
        public var isPartial: Bool
        public var plays: Int
        public var totalSeconds: Int
        public var topArtists: [Ranked]
        public var topSongs: [Ranked]
        public var topGenres: [Ranked]
        public var distinctArtists: Int
        public var longestStreak: Int
        public var busiestDay: BusyDay?
        public var listener: ListenerType

        public var isEmpty: Bool { plays == 0 }

        /// Da quando vale il riassunto: l'inizio del periodo, o dopo se la storia comincia dopo.
        public var coverageStart: Date? {
            guard let historyStart else { return periodStart }
            guard let periodStart else { return historyStart }
            return max(historyStart, periodStart)
        }
    }

    /// Un giorno vale per la serie da 10 minuti in su (come sul server).
    public static let streakSeconds = 600

    public static func summarize(period: Period, ledger: ListeningLedger, legacy: [Taste.Play] = [], totals: [SongTotal] = [],
                                 albumGenres: [String: [Genre]] = [:], server: ServerFigures? = nil,
                                 now: Date = Date(), calendar: Calendar = .current) -> Summary {
        let today = calendar.startOfDay(for: now)
        let periodStart: Date? = switch period {
        case .year: calendar.date(from: DateComponents(year: calendar.component(.year, from: now), month: 1, day: 1))
        case .last30Days: calendar.date(byAdding: .day, value: -29, to: today)
        case .allTime: nil
        }
        let startKey = periodStart.map { ListeningLedger.dayKey($0, calendar: calendar) }

        // 1. i giorni del periodo: quelli del libro, poi le voci della cronologia che stanno prima del libro
        var dated: [String: ListeningLedger.Day] = [:]
        var undated = ListeningLedger.Day()
        var names = ledger.artistNames, info = ledger.songInfo
        for (key, day) in ledger.days where startKey == nil || key >= startKey! { dated[key] = day }
        if period == .allTime { undated.merge(ledger.earlier) }
        var oldestLegacy: Date?
        for play in legacy {
            if oldestLegacy == nil || play.at < oldestLegacy! { oldestLegacy = play.at }
            let key = ListeningLedger.dayKey(play.at, calendar: calendar)
            if let since = ledger.since, key >= since { continue }
            if let startKey, key < startKey { continue }
            var day = dated[key] ?? ListeningLedger.Day()
            day.add(play.track, hour: calendar.component(.hour, from: play.at))
            dated[key] = day
            let artist = ListeningLedger.artistKey(play.track)
            if !artist.isEmpty, names[artist] == nil { names[artist] = play.track.primaryArtist }
            let song = SongIdentity.key(play.track)
            if info[song] == nil { info[song] = ListeningLedger.SongInfo(title: play.track.title, artist: play.track.primaryArtist) }
        }

        // 2. per «sempre»: quello che i conti di tutta la vita sanno e i giorni no, senza data
        if period == .allTime {
            var known: [String: Int] = undated.songs
            for day in dated.values { known.merge(day.songs, uniquingKeysWith: +) }
            for total in totals {
                let song = SongIdentity.key(total.track)
                let rest = total.plays - (known[song] ?? 0)
                guard rest > 0 else { continue }
                undated.plays += rest
                undated.seconds += rest * ListeningLedger.Day.seconds(of: total.track)
                undated.songs[song, default: 0] += rest
                let artist = ListeningLedger.artistKey(total.track)
                if !artist.isEmpty {
                    undated.artists[artist, default: 0] += rest
                    if names[artist] == nil { names[artist] = total.track.primaryArtist }
                }
                if let album = total.track.album?.id { undated.albums[album, default: 0] += rest }
                if info[song] == nil { info[song] = ListeningLedger.SongInfo(title: total.track.title, artist: total.track.primaryArtist) }
            }
        }

        // 3. tutto insieme
        var all = undated
        for day in dated.values { all.merge(day) }
        let plays = all.plays

        let historyStartKeys = [ledger.since, oldestLegacy.map { ListeningLedger.dayKey($0, calendar: calendar) }].compactMap { $0 }
        let historyStart = historyStartKeys.min().flatMap { Self.date(of: $0, calendar: calendar) }
        let partial: Bool
        if let periodStart, let historyStart { partial = historyStart > periodStart } else { partial = periodStart != nil }

        func ranked(_ table: [String: Int], name: (String) -> String, detail: ((String) -> String?)? = nil, limit: Int) -> [Ranked] {
            table.sorted { $0.value != $1.value ? $0.value > $1.value : name($0.key) < name($1.key) }
                .prefix(limit)
                .map { Ranked(id: $0.key, name: name($0.key), detail: detail?($0.key), plays: $0.value) }
        }
        let topArtists = ranked(all.artists, name: { names[$0] ?? $0 }, limit: 5)
        let topSongs = ranked(all.songs.filter { info[$0.key] != nil }, name: { info[$0]?.title ?? $0 }, detail: { info[$0]?.artist }, limit: 5)

        // i generi: dai dischi, col genere ricordato; una canzone di un disco con due generi conta per tutti e due
        var genrePlays: [String: Int] = [:]
        var withGenre = 0
        for (album, count) in all.albums {
            guard let genres = albumGenres[album], !genres.isEmpty else { continue }
            withGenre += count
            for genre in genres where genre.id > 0 { genrePlays[genre.name, default: 0] += count }
        }
        let topGenres = ranked(genrePlays, name: { $0 }, limit: 5)

        // 4. tempo, giorno più ascoltato, serie
        var seconds = all.seconds
        var busiest: BusyDay?
        var streak = 0
        let localDays = dated.map { (day: $0.key, seconds: $0.value.seconds) }
        if period == .allTime, let total = server?.totalSeconds, total > 0 { seconds = total }
        // gli ultimi 30 giorni li conta il server, che sente anche gli altri dispositivi; ma solo dal giorno da cui vale il
        // riassunto: se la storia di questo Mac comincia dopo, la scheda dice «Since ...» e le ore non vanno prima di lì
        let giorniDelServer: [ServerFigures.Day] = {
            guard period == .last30Days, let server else { return [] }
            guard partial, let da = historyStartKeys.min() else { return server.days }
            return server.days.filter { $0.day >= da }
        }()
        if !giorniDelServer.isEmpty {
            seconds = giorniDelServer.reduce(0) { $0 + $1.seconds }
            busiest = Self.busiest(giorniDelServer.map { (day: $0.day, seconds: $0.seconds) }, calendar: calendar)
            streak = Self.streak(giorniDelServer.map { (day: $0.day, seconds: $0.seconds) })
        } else {
            busiest = Self.busiest(localDays, calendar: calendar)
            streak = Self.streak(localDays)
            if period == .allTime, let best = server?.bestStreakDays { streak = max(streak, best) }
        }

        // per il tipo contano solo i giorni con una data: il totale del server o le canzoni senza giorno non dicono quante
        // ore si ascoltano nei giorni in cui si ascolta
        let datedSeconds = dated.values.reduce(0) { $0 + $1.seconds }
        let share = Double(topArtists.first?.plays ?? 0) / Double(max(1, plays))
        let genreShare = Double(topGenres.first?.plays ?? 0) / Double(max(1, withGenre))
        let listener = Self.listener(Facts(plays: plays, distinctArtists: all.artists.count, distinctSongs: all.songs.count,
                                           topArtist: topArtists.first.map { ($0.name, share) }, genreCount: genrePlays.count,
                                           topGenreShare: genreShare, parts: all.parts, longestStreak: streak,
                                           activeDays: dated.values.filter { $0.plays > 0 }.count, seconds: datedSeconds))
        return Summary(period: period, periodStart: periodStart, today: today, historyStart: historyStart, isPartial: partial, plays: plays,
                       totalSeconds: seconds, topArtists: topArtists, topSongs: topSongs, topGenres: topGenres,
                       distinctArtists: all.artists.count, longestStreak: streak, busiestDay: busiest, listener: listener)
    }

    // MARK: Tipo di ascoltatore

    /// I numeri da cui nasce il tipo.
    public struct Facts: Sendable {
        public var plays: Int
        public var distinctArtists: Int
        public var distinctSongs: Int
        /// Il nome del primo artista e la sua parte di tutti gli ascolti (da 0 a 1).
        public var topArtist: (name: String, share: Double)?
        public var genreCount: Int
        /// La parte degli ascolti del primo genere, fra quelli che hanno un genere.
        public var topGenreShare: Double
        /// Notte, mattina, pomeriggio, sera.
        public var parts: [Int]
        public var longestStreak: Int
        /// I giorni con almeno un ascolto, fra quelli che hanno una data.
        public var activeDays: Int
        /// I secondi di quegli stessi giorni (mai un totale che comprende altro).
        public var seconds: Int

        public init(plays: Int, distinctArtists: Int, distinctSongs: Int, topArtist: (name: String, share: Double)?, genreCount: Int,
                    topGenreShare: Double, parts: [Int], longestStreak: Int, activeDays: Int, seconds: Int) {
            self.plays = plays; self.distinctArtists = distinctArtists; self.distinctSongs = distinctSongs; self.topArtist = topArtist
            self.genreCount = genreCount; self.topGenreShare = topGenreShare; self.parts = parts; self.longestStreak = longestStreak
            self.activeDays = activeDays; self.seconds = seconds
        }
    }

    /// Il tipo: la prima regola che vale, nell'ordine. Deterministico: gli stessi numeri danno sempre la stessa risposta.
    public static func listener(_ f: Facts) -> ListenerType {
        func make(_ id: String, _ title: String, _ line: String) -> ListenerType { ListenerType(id: id, title: title, line: line) }
        guard f.plays >= 10 else {
            return make("starting", "Just getting started", "Your listening history is still short. Come back after a few more songs.")
        }
        let total = Double(max(1, f.parts.reduce(0, +)))
        let night = Double(f.parts[0]) / total, morning = Double(f.parts[1]) / total
        let perSong = Double(f.plays) / Double(max(1, f.distinctSongs))
        let perActiveDay = f.activeDays > 0 ? f.seconds / f.activeDays : 0
        if night >= 0.3 { return make("night-owl", "Night owl", "A big part of your listening happens between midnight and 6 am.") }
        if morning >= 0.45 { return make("early-bird", "Early bird", "Your day starts with music: most plays come before noon.") }
        if f.longestStreak >= 21 { return make("daily-ritual", "Daily ritual", "Music every day: your longest run is \(f.longestStreak) days in a row.") }
        if let top = f.topArtist, f.plays >= 30, top.share >= 0.3 {
            return make("loyalist", "Loyalist", "\(top.name) makes up \(Int((top.share * 100).rounded()))% of everything you played.")
        }
        if perSong >= 2.5 && f.plays >= 30 { return make("on-repeat", "On repeat", "You come back to the same songs again and again.") }
        if f.distinctArtists >= 25, Double(f.distinctArtists) / Double(f.plays) >= 0.55 {
            return make("explorer", "Explorer", "\(f.distinctArtists) different artists, and there is always someone new.")
        }
        if f.genreCount >= 5, f.topGenreShare < 0.4 { return make("genre-hopper", "Genre hopper", "No single genre owns your listening.") }
        if perActiveDay >= 4 * 3600 {
            return make("marathoner", "Marathoner", "On the days you listen, you really listen: about \(perActiveDay / 3600) hours.")
        }
        return make("steady", "Steady listener", "A balanced mix of artists, songs and hours.")
    }

    // MARK: Giorni

    /// `2026-11-28` come data (mezzanotte nel calendario dato).
    static func date(of key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Il numero del giorno dall'epoca, per contare i giorni di fila senza guardare il calendario.
    private static func dayNumber(_ key: String) -> Int? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        guard let date = utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return Int((date.timeIntervalSince1970 / 86_400).rounded())
    }

    /// Il giorno più ascoltato, se c'è almeno un giorno con del tempo.
    static func busiest(_ days: [(day: String, seconds: Int)], calendar: Calendar) -> BusyDay? {
        guard let best = days.filter({ $0.seconds > 0 }).max(by: { $0.seconds != $1.seconds ? $0.seconds < $1.seconds : $0.day > $1.day }),
              let date = date(of: best.day, calendar: calendar) else { return nil }
        return BusyDay(day: date, seconds: best.seconds)
    }

    /// I giorni di fila più lunghi, ognuno con almeno 10 minuti.
    static func streak(_ days: [(day: String, seconds: Int)]) -> Int {
        let numbers = days.filter { $0.seconds >= streakSeconds }.compactMap { dayNumber($0.day) }.sorted()
        var best = 0, run = 0, previous: Int?
        for n in numbers {
            run = previous.map { n == $0 + 1 ? run + 1 : (n == $0 ? run : 1) } ?? 1
            previous = n
            best = max(best, run)
        }
        return best
    }
}
