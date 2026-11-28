import Foundation
import Testing
@testable import PlayerCore
import PlayerModels

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func date(_ y: Int, _ m: Int, _ d: Int, _ hour: Int = 12) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
}

private func song(_ title: String, _ artist: String, album: String? = nil, seconds: Int = 200) -> Track {
    Track(key: "k:\(title)|\(artist)", title: title, artists: [ArtistRef(name: artist)], album: album.map { AlbumRef(title: $0, id: $0) },
          durationMs: seconds * 1000)
}

// MARK: - Il libro dei giorni

@Suite struct ListeningLedgerTests {
    @Test func recordsPlaysPerDayWithArtistsAlbumsSongsAndPartsOfTheDay() {
        var ledger = ListeningLedger()
        let one = ledger.record(song("One", "Daft Punk", album: "A1"), at: date(2026, 11, 3, 23), calendar: utc)
        let two = ledger.record(song("Two", "Daft Punk", album: "A1", seconds: 100), at: date(2026, 11, 3, 2), calendar: utc)
        let three = ledger.record(song("Three", "Justice", album: "A2"), at: date(2026, 11, 4, 9), calendar: utc)
        #expect(one && two && three)
        #expect(ledger.since == "2026-11-03")
        let first = ledger.days["2026-11-03"]!
        #expect(first.plays == 2 && first.seconds == 300)
        #expect(first.parts == [1, 0, 0, 1])
        #expect(first.artists == ["daftpunk": 2])
        #expect(first.albums == ["A1": 2])
        #expect(first.songs.count == 2)
        #expect(ledger.days["2026-11-04"]!.parts == [0, 1, 0, 0])
        #expect(ledger.artistNames["daftpunk"] == "Daft Punk")
        #expect(ledger.songInfo[SongIdentity.key(song("One", "Daft Punk"))]?.title == "One")
    }

    @Test func theSameSongAgainWithinAMinuteIsOnePlay() {
        var ledger = ListeningLedger()
        let track = song("One", "Daft Punk")
        let first = ledger.record(track, at: date(2026, 11, 3), calendar: utc)
        let again = ledger.record(track, at: date(2026, 11, 3).addingTimeInterval(30), calendar: utc)
        let later = ledger.record(track, at: date(2026, 11, 3).addingTimeInterval(200), calendar: utc)
        #expect(first && !again && later)
        #expect(ledger.days["2026-11-03"]!.plays == 2)
    }

    @Test func survivesJSONAndOldFilesWithMissingKeys() throws {
        var ledger = ListeningLedger()
        ledger.record(song("One", "Daft Punk"), at: date(2026, 11, 3), calendar: utc)
        let again = try JSONDecoder().decode(ListeningLedger.self, from: JSONEncoder().encode(ledger))
        #expect(again == ledger)
        let sparse = try JSONDecoder().decode(ListeningLedger.self, from: Data(#"{"since":"2026-01-01","days":{"2026-01-01":{"plays":3}}}"#.utf8))
        #expect(sparse.days["2026-01-01"]?.plays == 3 && sparse.days["2026-01-01"]?.parts == [0, 0, 0, 0])
    }

    @Test func oldDaysFoldIntoEarlierAndTheFileStaysSmall() {
        var ledger = ListeningLedger()
        ledger.record(song("Old", "Daft Punk"), at: date(2023, 1, 5), calendar: utc)
        for i in 0..<700 { ledger.record(song("Song \(i)", "Artist \(i)"), at: date(2023, 1, 6), calendar: utc) }
        ledger.record(song("New", "Justice"), at: date(2026, 11, 3), calendar: utc)
        ledger.compact(now: date(2026, 11, 28), calendar: utc)
        #expect(ledger.days.keys.sorted() == ["2026-11-03"])
        #expect(ledger.earlier.plays == 701)
        #expect(ledger.earlier.songs.count == ListeningLedger.keptTop)
        #expect(ledger.songInfo.count == ListeningLedger.keptTop + 1)
        #expect(ledger.since == "2023-01-05")
    }
}

// MARK: - Il riassunto

@Suite struct YearInMusicTests {
    private let now = date(2026, 11, 28)

    /// Un anno inventato: dal 3 novembre, due artisti e tre canzoni.
    private func ledger() -> ListeningLedger {
        var ledger = ListeningLedger()
        for day in 3...9 {
            ledger.record(song("Alpha", "Daft Punk", album: "A1", seconds: 400), at: date(2026, 11, day, 10), calendar: utc)
            ledger.record(song("Alpha", "Daft Punk", album: "A1", seconds: 400), at: date(2026, 11, day, 15), calendar: utc)
            ledger.record(song("Beta", "Justice", album: "A2", seconds: 400), at: date(2026, 11, day, 16), calendar: utc)
        }
        ledger.record(song("Gamma", "Moderat", album: "A3", seconds: 400), at: date(2026, 11, 20, 20), calendar: utc)
        return ledger
    }

    private let genres = ["A1": [Genre(id: 106, name: "Electro")], "A2": [Genre(id: 106, name: "Electro")], "A3": [Genre(id: 106, name: "Electro"), Genre(id: 132, name: "Pop")]]

    @Test func rankingsTimeStreakAndBusiestDayFromTheLedger() {
        let summary = YearInMusic.summarize(period: .year, ledger: ledger(), albumGenres: genres, now: now, calendar: utc)
        #expect(summary.plays == 22)
        #expect(summary.topArtists.map(\.name) == ["Daft Punk", "Justice", "Moderat"])
        #expect(summary.topArtists.map(\.plays) == [14, 7, 1])
        #expect(summary.topSongs.map(\.name) == ["Alpha", "Beta", "Gamma"])
        #expect(summary.topSongs[0].detail == "Daft Punk")
        #expect(summary.topGenres.map(\.name) == ["Electro", "Pop"])
        #expect(summary.topGenres[0].plays == 22 && summary.topGenres[1].plays == 1)
        #expect(summary.totalSeconds == 22 * 400)
        #expect(summary.distinctArtists == 3)
        // 3 ascolti da 400 secondi al giorno = 1200 secondi: ogni giorno vale per la serie, per sette giorni
        #expect(summary.longestStreak == 7)
        #expect(summary.busiestDay?.seconds == 1200)
        #expect(summary.busiestDay.map { utc.component(.day, from: $0.day) } == 3)
    }

    @Test func aPeriodThePastDoesNotCoverSaysSo() {
        let year = YearInMusic.summarize(period: .year, ledger: ledger(), now: now, calendar: utc)
        #expect(year.isPartial)
        #expect(year.coverageStart == date(2026, 11, 3, 0))
        #expect(year.periodStart == date(2026, 1, 1, 0))
        let month = YearInMusic.summarize(period: .last30Days, ledger: ledger(), now: now, calendar: utc)
        #expect(month.isPartial)
        #expect(month.periodStart == date(2026, 10, 30, 0))
        #expect(month.coverageStart == date(2026, 11, 3, 0))
        // una storia che comincia prima dell'inizio del periodo lo copre tutto
        var old = ledger()
        old.record(song("Ancient", "Daft Punk"), at: date(2025, 12, 31), calendar: utc)
        #expect(!YearInMusic.summarize(period: .year, ledger: old, now: now, calendar: utc).isPartial)
        #expect(!YearInMusic.summarize(period: .allTime, ledger: old, now: now, calendar: utc).isPartial)
    }

    @Test func last30DaysLeavesOutOlderDays() {
        var l = ledger()
        l.record(song("Ancient", "Daft Punk"), at: date(2026, 10, 1), calendar: utc)
        l.record(song("Edge", "Daft Punk"), at: date(2026, 10, 30), calendar: utc)
        let month = YearInMusic.summarize(period: .last30Days, ledger: l, now: now, calendar: utc)
        #expect(month.plays == 23)
        #expect(YearInMusic.summarize(period: .year, ledger: l, now: now, calendar: utc).plays == 24)
    }

    @Test func historyBeforeTheLedgerComesFromTheListeningHistory() {
        // le voci della cronologia valgono per i giorni prima del libro; quelle dopo sono già nel libro e non si contano due volte
        let legacy = [Taste.Play(track: song("Old Hit", "Oasis", album: "L1"), at: date(2026, 9, 1, 8)),
                      Taste.Play(track: song("Old Hit", "Oasis", album: "L1"), at: date(2026, 9, 2, 8)),
                      Taste.Play(track: song("Alpha", "Daft Punk", album: "A1"), at: date(2026, 11, 5, 10))]
        let summary = YearInMusic.summarize(period: .year, ledger: ledger(), legacy: legacy, now: now, calendar: utc)
        #expect(summary.plays == 24)
        #expect(summary.topArtists.map(\.name).contains("Oasis"))
        #expect(summary.topArtists.first(where: { $0.name == "Daft Punk" })?.plays == 14)
        #expect(summary.historyStart == date(2026, 9, 1, 0))
        #expect(summary.coverageStart == date(2026, 9, 1, 0))
    }

    @Test func noLedgerAtAllStillReadsTheListeningHistory() {
        let legacy = (0..<5).map { Taste.Play(track: song("S\($0)", "Oasis"), at: date(2026, 10, 1 + $0, 9)) }
        let summary = YearInMusic.summarize(period: .year, ledger: ListeningLedger(), legacy: legacy, now: now, calendar: utc)
        #expect(summary.plays == 5 && summary.topArtists.first?.name == "Oasis")
        #expect(summary.isPartial)
    }

    @Test func allTimeAddsTheLifetimeCountsThatDaysDoNotKnow() {
        let totals = [YearInMusic.SongTotal(track: song("Alpha", "Daft Punk", album: "A1"), plays: 20),
                      YearInMusic.SongTotal(track: song("Veteran", "Oasis", album: "L1"), plays: 30)]
        let all = YearInMusic.summarize(period: .allTime, ledger: ledger(), totals: totals, now: now, calendar: utc)
        // Alpha: 20 in tutto, 14 già nei giorni, restano 6; Veteran: 30 senza data
        #expect(all.plays == 22 + 6 + 30)
        #expect(all.topArtists.first?.name == "Oasis" && all.topArtists.first?.plays == 30)
        #expect(all.topSongs.first?.name == "Veteran")
        // queste voci non hanno un giorno: non spostano il giorno più ascoltato
        #expect(all.busiestDay?.seconds == 1200)
        // per un anno invece non contano: nessuna data
        #expect(YearInMusic.summarize(period: .year, ledger: ledger(), totals: totals, now: now, calendar: utc).plays == 22)
    }

    /// Trenta giorni del server fino a oggi: i primi quattro (prima del 3 novembre) hanno 5000 secondi, poi sei giorni vuoti,
    /// poi venti giorni da 900 secondi con uno da 20 000.
    private func serverDays() -> [YearInMusic.ServerFigures.Day] {
        (0..<30).map { i -> YearInMusic.ServerFigures.Day in
            let day = utc.date(byAdding: .day, value: i - 29, to: date(2026, 11, 28, 0))!
            return .init(day: ListeningLedger.dayKey(day, calendar: utc), seconds: i < 4 ? 5_000 : (i < 10 ? 0 : (i == 25 ? 20_000 : 900)))
        }
    }

    @Test func serverFiguresWinWhereTheyKnowBetter() {
        let server = YearInMusic.ServerFigures(totalSeconds: 360_000, bestStreakDays: 41, days: serverDays())
        // il libro comincia il 3 novembre: gli ultimi 30 giorni del server valgono solo da lì, come dice la scheda («Since 3 Nov»)
        let month = YearInMusic.summarize(period: .last30Days, ledger: ledger(), server: server, now: now, calendar: utc)
        #expect(month.isPartial)
        #expect(month.totalSeconds == 19 * 900 + 20_000)
        #expect(month.longestStreak == 20)
        #expect(month.busiestDay?.seconds == 20_000)
        let all = YearInMusic.summarize(period: .allTime, ledger: ledger(), server: server, now: now, calendar: utc)
        #expect(all.totalSeconds == 360_000)
        #expect(all.longestStreak == 41)
        // per l'anno il server non sa niente di più: il tempo viene dai brani ascoltati
        #expect(YearInMusic.summarize(period: .year, ledger: ledger(), server: server, now: now, calendar: utc).totalSeconds == 22 * 400)
    }

    @Test func aFullyCoveredMonthUsesAllThirtyServerDays() {
        var old = ledger()
        old.record(song("Ancient", "Daft Punk"), at: date(2026, 9, 1), calendar: utc)
        let server = YearInMusic.ServerFigures(totalSeconds: 360_000, bestStreakDays: 41, days: serverDays())
        let month = YearInMusic.summarize(period: .last30Days, ledger: old, server: server, now: now, calendar: utc)
        #expect(!month.isPartial)
        #expect(month.totalSeconds == 4 * 5_000 + 19 * 900 + 20_000)
    }

    @Test func serverTotalsNeverInventTheListenerType() {
        // un account vecchio con tanto tempo sul server e pochi giorni su questo Mac: niente «Marathoner» da una divisione fra
        // il totale di una vita e i giorni di una settimana
        var young = ListeningLedger()
        for day in 20...22 { for i in 0..<12 { young.record(song("S\(day)-\(i)", "Artist \(i % 6)"), at: date(2026, 11, day, 10 + i % 8), calendar: utc) } }
        let heavy = YearInMusic.ServerFigures(totalSeconds: 3_000 * 3600, bestStreakDays: 2, days: (0..<30).map { i in
            let day = utc.date(byAdding: .day, value: i - 29, to: date(2026, 11, 28, 0))!
            return .init(day: ListeningLedger.dayKey(day, calendar: utc), seconds: 6 * 3600)
        })
        for period in YearInMusic.Period.allCases {
            let summary = YearInMusic.summarize(period: period, ledger: young, server: heavy, now: now, calendar: utc)
            #expect(summary.listener.id != "marathoner", "\(period)")
        }
        // senza giorni con una data non c'è una media da calcolare
        let totals = [YearInMusic.SongTotal(track: song("Veteran", "Oasis"), plays: 500)]
        let onlyTotals = YearInMusic.summarize(period: .allTime, ledger: ListeningLedger(), totals: totals, server: heavy, now: now, calendar: utc)
        #expect(onlyTotals.listener.id != "marathoner")
    }

    @Test func streaksNeedTenMinutesAndConsecutiveDays() {
        #expect(YearInMusic.streak([("2026-11-01", 700), ("2026-11-02", 599), ("2026-11-03", 900), ("2026-11-04", 900)]) == 2)
        #expect(YearInMusic.streak([("2026-02-28", 700), ("2026-03-01", 700)]) == 2)
        #expect(YearInMusic.streak([("2026-12-31", 700), ("2027-01-01", 700), ("2027-01-02", 700)]) == 3)
        #expect(YearInMusic.streak([]) == 0)
    }

    @Test func anEmptyHistoryIsEmptyNotInvented() {
        let summary = YearInMusic.summarize(period: .allTime, ledger: ListeningLedger(), now: now, calendar: utc)
        #expect(summary.isEmpty && summary.topArtists.isEmpty && summary.topSongs.isEmpty && summary.busiestDay == nil)
        #expect(summary.listener.id == "starting")
    }
}

// MARK: - Il tipo di ascoltatore

@Suite struct ListenerTypeTests {
    private func facts(plays: Int = 200, artists: Int = 20, songs: Int = 150, top: (String, Double)? = ("Daft Punk", 0.1), genres: Int = 3,
                       topGenre: Double = 0.6, parts: [Int] = [10, 60, 70, 60], streak: Int = 4, activeDays: Int = 40, seconds: Int = 200 * 200)
        -> YearInMusic.Facts {
        YearInMusic.Facts(plays: plays, distinctArtists: artists, distinctSongs: songs, topArtist: top.map { (name: $0.0, share: $0.1) },
                          genreCount: genres, topGenreShare: topGenre, parts: parts, longestStreak: streak, activeDays: activeDays, seconds: seconds)
    }

    @Test func eachTypeFiresOnItsOwnNumbers() {
        #expect(YearInMusic.listener(facts(plays: 9)).id == "starting")
        #expect(YearInMusic.listener(facts(parts: [70, 40, 50, 40])).id == "night-owl")
        #expect(YearInMusic.listener(facts(parts: [5, 100, 50, 45])).id == "early-bird")
        #expect(YearInMusic.listener(facts(streak: 30)).id == "daily-ritual")
        #expect(YearInMusic.listener(facts(top: ("Daft Punk", 0.42))).id == "loyalist")
        #expect(YearInMusic.listener(facts(songs: 60)).id == "on-repeat")
        #expect(YearInMusic.listener(facts(artists: 140)).id == "explorer")
        #expect(YearInMusic.listener(facts(genres: 7, topGenre: 0.25)).id == "genre-hopper")
        #expect(YearInMusic.listener(facts(seconds: 40 * 5 * 3600)).id == "marathoner")
        #expect(YearInMusic.listener(facts()).id == "steady")
    }

    @Test func theFirstMatchingRuleWinsAndLinesCarryTheNumbers() {
        // notte e serie insieme: vince la notte, che sta prima
        #expect(YearInMusic.listener(facts(parts: [70, 40, 50, 40], streak: 30)).id == "night-owl")
        #expect(YearInMusic.listener(facts(top: ("Daft Punk", 0.42))).line == "Daft Punk makes up 42% of everything you played.")
        #expect(YearInMusic.listener(facts(streak: 30)).line.contains("30 days"))
        // pochi ascolti non fanno un fedele: serve un po' di storia
        #expect(YearInMusic.listener(facts(plays: 20, songs: 20, top: ("A", 0.9))).id == "steady")
    }

    @Test func sameNumbersSameAnswerAndNoLongDashes() {
        let f = facts(top: ("Justice", 0.35))
        #expect(YearInMusic.listener(f) == YearInMusic.listener(f))
        let all = [facts(plays: 3), facts(parts: [70, 40, 50, 40]), facts(parts: [5, 100, 50, 45]), facts(streak: 30), facts(top: ("A", 0.5)),
                   facts(songs: 60), facts(artists: 140), facts(genres: 7, topGenre: 0.2), facts(seconds: 40 * 5 * 3600), facts()]
        for f in all {
            let type = YearInMusic.listener(f)
            #expect(!(type.title + type.line).contains("\u{2014}") && !(type.title + type.line).contains("\u{2013}"))
            #expect(!type.line.isEmpty && type.line.count < 90)
        }
    }
}
