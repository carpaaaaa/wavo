import Foundation
import Testing
@testable import PlayerCore

// Testi inventati, come negli altri test: nessun testo di canzoni vere.

private func song(_ count: Int = 36) -> [(Double, String)] { Invented.song(count) }
private func jitter(_ i: Int, _ seed: Int, _ amount: Double) -> Double { Invented.jitter(i, seed, amount) }
private func lrc(_ lines: [(Double, String)]) -> String { Invented.lrc(lines) }
private func record(_ id: Int, _ lines: [(Double, String)], duration: Double = 125) -> LRCLIBRecord { Invented.record(id, lines, duration: duration) }
private func other(_ seed: Int, amount: Double = 0.2, shift: Double = 0) -> [(Double, String)] { Invented.other(seed, amount: amount, shift: shift) }
private func broken() -> [(Double, String)] { Invented.broken() }

private let wordFile = """
version: '1.0'
metadata:
  title: Luce bianca
  artist: Le Onde
  duration_ms: 125000
lines:
- text: Resta ancora un minuto qui
  start_ms: 1200
  end_ms: 3600
  words:
  - text: 'Resta '
    start_ms: 1200
  - text: 'ancora '
    start_ms: 1650
  - text: 'un '
    start_ms: 2300
  - text: 'minuto '
    start_ms: 2500
  - text: qui
    start_ms: 3100
- text: Don't stop
  start_ms: 8000
  end_ms: 9000
  words:
  - text: 'Don''t '
    start_ms: 8000
  - text: "stop"
    start_ms: 8500
plain: |
  Resta ancora un minuto qui
  Don't stop
"""

@Suite struct LRCVersionsTests {
    @Test func versionsGroupCopies() {
        var copy = song()
        copy = copy.enumerated().map { i, l in (l.0 + jitter(i, 9, 0.03), l.1) }
        var withBlank = lrc(song())
        withBlank += "\n[02:00.00] "
        let list = [record(1, song()), record(2, copy), LRCLIBRecord(id: 3, duration: 125, syncedLyrics: withBlank), record(4, other(5))]
        let fams = LRCVersions.families(list)
        #expect(fams.count == 2)
        #expect(fams[0].copies == 3)
    }

    @Test func versionsReplaceABrokenOneEvenIfMostCopied() {
        // la rotta ha sei copie, le due giuste una sola ciascuna: contano le sincronizzazioni, non le copie
        let copies = (10..<15).map { record($0, broken()) }
        let picked = LRCVersions.pick(primary: record(1, broken()), among: copies + [record(20, other(1)), record(21, other(2))])
        #expect(picked?.id == 20 || picked?.id == 21)
    }

    @Test func versionsKeepAGoodOne() {
        let picked = LRCVersions.pick(primary: record(1, other(7, amount: 0.15)), among: [record(20, other(1)), record(21, other(2)), record(22, broken())])
        #expect(picked?.id == 1)
    }

    @Test func versionsIgnoreAnotherEdition() {
        // le altre sono un'altra edizione (intro più lunga di 8,46 s): non votano, anche se la data ha qualche difetto
        let picked = LRCVersions.pick(primary: record(1, broken()), among: [record(20, other(1, shift: 8.46)), record(21, other(2, shift: 8.46))])
        #expect(picked?.id == 1)
    }

    @Test func versionsKeepTheOnlyOne() {
        #expect(LRCVersions.pick(primary: record(1, broken()), among: [])?.id == 1)
        #expect(LRCVersions.pick(primary: nil, among: [record(2, song())]) == nil)
    }

    @Test func versionsRepairLinesButKeepThePlaceInTheSong() {
        // la sana sta tutta 0,3 s dopo: prende il posto della rotta riga per riga, ma resta dove stava la rotta
        let picked = LRCVersions.pick(primary: record(1, broken()), among: [record(20, other(1, amount: 0.05, shift: 0.3)), record(21, other(2, amount: 0.05, shift: 0.3))])
        let lines = LRC.parse(picked?.syncedLyrics ?? "").lines
        let truth = song()
        #expect(lines.count == truth.count)
        // le righe spostate della rotta sono tornate al loro posto, e nessuna è finita 0,3 s dopo
        #expect(zip(lines, truth).allSatisfy { abs($0.start - $1.0) < 0.12 })
    }

    @Test func shiftedMovesEveryTime() {
        #expect(LRCVersions.shifted("[00:01.00] a <00:01.50>b\n[01:00.25] c", by: -0.5) == "[00:00.50] a <00:01.00>b\n[00:59.75] c")
        #expect(LRCVersions.shifted("[00:00.20] a", by: -0.5) == "[00:00.00] a")
    }

    @Test func versionsSpotLinesThatCannotBeSung() {
        let rows = LRCVersions.rows("[00:10.00] corro dietro alle tue scarpe nella sera\n[00:10.40] la città si spegne\n[00:14.00] fine")
        #expect(LRCVersions.impossible(rows) == 1)
        // le righe a tempo con le parole <mm:ss.xx> si leggono senza i tempi dentro
        #expect(LRCVersions.rows("[00:01.00] <00:01.00>luce <00:01.40>bianca")[0].key == "lucebianca")
    }

    @Test func versionsChorusPairsWithItsOwnRepeat() {
        // la seconda versione non ha il primo ritornello: il secondo non deve appaiarsi col primo
        let a = LRCVersions.rows(lrc(song()))
        let b = LRCVersions.rows(lrc(Array(song().dropFirst())))
        let pairs = LRCVersions.match(a, b)
        #expect(pairs.allSatisfy { abs(a[$0.0].time - b[$0.1].time) < 0.01 })
    }

    @Test func lrclibSearchesTheFirstArtistToo() {
        #expect(LRCLIB.firstArtist("Duckwrth & Shaboozey") == "Duckwrth")
        #expect(LRCLIB.firstArtist("Carl Brave x Franco126") == "Carl Brave")
        #expect(LRCLIB.firstArtist("Hugel feat. Taio Cruz") == "Hugel")
        #expect(LRCLIB.firstArtist("Coez") == "Coez")
        #expect(LRCLIB.searchURLs(title: "Luce bianca", artist: "Le Onde").count == 1)
        let urls = LRCLIB.searchURLs(title: "Luce bianca", artist: "Le Onde & Gli Altri")
        #expect(urls.count == 2)
        #expect(urls[1].absoluteString.contains("artist_name=Le%20Onde") && !urls[1].absoluteString.contains("Altri"))
    }

    @Test func lyricsFileGivesRealWordTimes() throws {
        let lrc = try #require(LyricsFile.lrc(wordFile))
        let lyrics = LRC.parse(lrc, trackDuration: 125)
        #expect(lyrics.wordTimingIsReal)
        #expect(lyrics.lines.count == 2)
        #expect(lyrics.lines[0].words.map(\.text) == ["Resta", "ancora", "un", "minuto", "qui"])
        #expect(zip(lyrics.lines[0].words.map(\.start), [1.2, 1.65, 2.3, 2.5, 3.1]).allSatisfy { abs($0 - $1) < 0.006 })
        // la frase finisce dove lo dice il file, non alla riga dopo
        #expect(abs((lyrics.lines[0].closed ?? 0) - 3.6) < 0.006)
        #expect(abs(lyrics.lines[0].words.last!.end - 3.6) < 0.006)
        #expect(lyrics.lines[1].words.map(\.text) == ["Don't", "stop"])
    }

    @Test func lyricsFileWithoutWordsIsNotUsed() {
        #expect(LyricsFile.lrc("version: '1.0'\nlines:\n- text: Luce bianca\n  start_ms: 1000\n  end_ms: 2000\nplain: |\n  Luce bianca") == nil)
    }

    @Test func chooseStartsFromRealWordTimes() {
        var exact = record(1, song())
        exact.lyricsfile = nil
        var worded = record(30, other(3, amount: 0.05))
        worded.lyricsfile = wordFile
        let picked = LRCVersions.choose(primary: exact, others: [worded, record(20, other(1)), record(21, other(2))], duration: 125)
        #expect(picked?.id == 30)
        #expect(picked?.syncedLyrics?.contains("<00:01.65>ancora") == true)
        // un file delle parole rotto non si usa, e non sposta niente: resta la versione data
        var brokenWords = record(31, broken())
        brokenWords.lyricsfile = Invented.wordFile(broken())
        #expect(LRCVersions.choose(primary: exact, others: [brokenWords, record(20, other(1)), record(21, other(2))], duration: 125)?.id == 1)
        // un brano con le parole a tempo ma di un'altra durata (un'altra edizione) non si usa
        worded.duration = 140
        #expect(LRCVersions.choose(primary: exact, others: [worded], duration: 125)?.id == 1)
    }
}

// MARK: - Il file delle parole nelle sue due impaginazioni

/// La stessa cosa impaginata come fanno altri: tutto due spazi più a destra, le parole due spazi più in là di
/// `words:`, le parole lunghe divise in sillabe (senza spazio in coda), un metadato dopo `lines:` che non è una riga.
private let indentedFile = """
version: '1.0'

metadata:
  title: "Luce bianca"
  artist: "Le Onde"
  duration_ms: 125000

lines:
  - text: "Resta ancora un minuto"
    start_ms: 1200
    end_ms: 3600
    words:
      - text: "Res"
        start_ms: 1200
        end_ms: 1400
      - text: "ta "
        start_ms: 1400
        end_ms: 1650
      - text: "ancora "
        start_ms: 1650
        end_ms: 2300
      - text: "un "
        start_ms: 2300
        end_ms: 2500
      - text: "minuto"
        start_ms: 2500
        end_ms: 3600
  - text: "Don't stop"
    start_ms: 8000
    end_ms: 9000
    words:
      - text: "Don't "
        start_ms: 8000
        end_ms: 8500
      - text: 'stop'
        start_ms: 8500
        end_ms: 9000
"""

@Suite struct LyricsFileLayoutTests {
    @Test func theIndentedLayoutGivesWordsWithSyllablesJoined() throws {
        let lrc = try #require(LyricsFile.lrc(indentedFile))
        let lyrics = LRC.parse(lrc, trackDuration: 125)
        #expect(lyrics.wordTimingIsReal)
        #expect(lyrics.lines.count == 2)
        // «Res» + «ta» sono una parola sola, che parte dalla prima sillaba
        #expect(lyrics.lines[0].words.map(\.text) == ["Resta", "ancora", "un", "minuto"])
        #expect(zip(lyrics.lines[0].words.map(\.start), [1.2, 1.65, 2.3, 2.5]).allSatisfy { abs($0 - $1) < 0.006 })
        // la frase finisce dove lo dice il file, non alla riga dopo
        #expect(abs((lyrics.lines[0].closed ?? 0) - 3.6) < 0.006)
        #expect(lyrics.lines[1].words.map(\.text) == ["Don't", "stop"])
    }

    @Test func theLastPartOfALineIsAWordEvenWithoutASpace() throws {
        // «minuto» chiude la riga senza spazio: non si attacca a «Don't» della riga dopo
        let lrc = try #require(LyricsFile.lrc(indentedFile))
        #expect(lrc.contains(">minuto\n"))
    }

    @Test func aLineOnlyFileIsUsedOnlyWhenAsked() {
        let lines = """
        version: '1.0'
        lines:
          - text: "Luce bianca sopra i tetti"
            start_ms: 1000
            end_ms: 3000
          - text: "La città si spegne piano"
            start_ms: 4000
            end_ms: 6000
          - text: "Resta ancora un minuto qui"
            start_ms: 7000
            end_ms: 9000
        """
        #expect(LyricsFile.lrc(lines) == nil)
        let lrc = LyricsFile.lrc(lines, wordsRequired: false)
        #expect(lrc?.hasPrefix("[00:01.00] Luce bianca sopra i tetti") == true)
        #expect(LyricsFile.lrc("version: '1.0'\nlines:\n", wordsRequired: false) == nil)
    }

    @Test func theTwoLayoutsReadTheSame() throws {
        // parole allo stesso rientro di `words:`, `plain:` dopo le righe: stesso risultato
        let flat = """
        version: '1.0'
        lines:
        - text: Resta ancora un minuto
          start_ms: 1200
          end_ms: 3600
          words:
          - text: 'Resta '
            start_ms: 1200
          - text: 'ancora '
            start_ms: 1650
          - text: 'un '
            start_ms: 2300
          - text: minuto
            start_ms: 2500
        - text: Don't stop
          start_ms: 8000
          end_ms: 9000
          words:
          - text: 'Don''t '
            start_ms: 8000
          - text: "stop"
            start_ms: 8500
        plain: |
          Resta ancora un minuto
          Don't stop
        """
        #expect(LyricsFile.lrc(flat) == LyricsFile.lrc(indentedFile))
    }
}
