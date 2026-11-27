import Foundation
import PlayerCore

// I testi delle canzoni: lettura di LRC, del file delle parole di lrclib e di TTML, la stima dei tempi delle parole,
// e le correzioni di tempo. Tutti i testi sono inventati.

// MARK: Dal testo letto al JSON

func sillaba(_ s: TimedSyllable) -> J { ["text": .s(s.text), "start": .d(s.start), "duration": .d(s.duration)] }

func parola(_ w: TimedWord) -> J {
    var o: [String: J] = ["text": .s(w.text), "start": .d(w.start), "duration": .d(w.duration)]
    if !w.syllables.isEmpty { o["syllables"] = .a(w.syllables.map(sillaba)) }
    return .o(o)
}

func riga(_ l: TimedLine) -> J {
    var o: [String: J] = ["start": .d(l.start), "end": .d(l.end), "text": .s(l.text), "words": .a(l.words.map(parola))]
    if let c = l.closed { o["closed"] = .d(c) }
    if let v = l.voice { o["voice"] = .s(v.rawValue) }
    if let b = l.background { o["background"] = ["start": .d(b.start), "end": .d(b.end), "words": .a(b.words.map(parola))] }
    return .o(o)
}

func testo(_ t: Lyrics) -> J {
    ["wordTimingIsReal": .b(t.wordTimingIsReal), "stanzaStarts": j(t.stanzaStarts), "credit": j(t.credit),
     "hasSeveralVoices": .b(t.hasSeveralVoices), "lines": .a(t.lines.map(riga))]
}

func righeMostrate(_ rows: [LyricRow]) -> J {
    .a(rows.map { row -> J in
        switch row {
        case .line(let l): return ["kind": "line", "start": .d(l.start), "text": .s(l.text)]
        case .pause(let s, let e): return ["kind": "pause", "start": .d(s), "end": .d(e)]
        }
    })
}

// MARK: Testi di prova

let lrcSemplice = """
[ar:Le Onde]
[ti:Luce bianca]
[length: 03:20]
[00:05.20] Luce bianca sopra i tetti
[00:09.80] la città si spegne piano
[00:14.10]
[00:21.00] resta ancora un minuto qui,
[00:25.40] corro dietro alle tue scarpe!
[00:31.00] nel silenzio della sera
"""

let lrcRipetuto = """
[00:10.00][00:40.00] questo torna due volte
[00:20.00] nel silenzio della sera
[00:50.50] dimmi dove vanno i treni
"""

let lrcFormati = """
[0:01] uno
[00:02.5] due
[00:03.250] tre
[00:04:75] quattro
[01:05.00] cinque minuti dopo
[xx:yy] non un tempo
[00:-1.00] negativo
senza tempo
"""

let lrcParole = """
[00:01.00] <00:01.00>Res<00:01.40>ta <00:01.65>ancora <00:02.30>un <00:02.50>minuto
[00:04.70] <00:04.70>la <00:05.10>città <00:06.00>si spegne
[00:08.00]
[00:09.00] <00:09.00>due parole <00:10.00>tre
"""

let lrcMisto = """
[00:01.00] <00:01.00>con <00:01.50>parole
[00:04.00] senza i tempi delle parole
[00:08.00] <00:08.00>ancora <00:08.60>con
"""

let lrcAltreLingue = """
[00:01.00] 東京の夜は長い
[00:04.00] ありがとう
[00:07.00] MTV OK
[00:10.00] Привет как дела
"""

let lrcCRLF = "[00:01.00] prima riga\r\n[00:03.00] seconda riga\r\n\t [00:05.00]   terza riga con spazi   \r\n"

let lrcRitmo = """
[00:10.00] uno due tre quattro cinque sei
[00:12.00] sette otto nove dieci undici
[00:14.00] corto
[00:22.00] dodici tredici quattordici quindici
[00:24.00] sedici diciassette diciotto
[00:26.00] diciannove venti
"""

let fileParoleA = """
version: '1.0'
metadata:
  title: Luce bianca
  artist: Le Onde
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
- text: Non fermarti
  start_ms: 8000
  end_ms: 9000
  words:
  - text: 'Non '
    start_ms: 8000
  - text: "fermarti"
    start_ms: 8500
- text: Dopo un attimo
  start_ms: 9200
  end_ms: 9400
  words:
  - text: 'Dopo '
    start_ms: 9200
  - text: 'un '
    start_ms: 9250
  - text: attimo
    start_ms: 9300
plain: |
  Resta ancora un minuto qui
  Non fermarti
"""

let fileParoleB = """
lines:
  - text: Primo verso qui
    start_ms: 1000
    end_ms: 2500
    words:
      - text: 'Primo '
        start_ms: 1000
      - text: 'verso '
        start_ms: 1400
      - text: qui
        start_ms: 2000
  - text: Secondo verso
    start_ms: 3000
    end_ms: 4000
    words:
      - text: 'Secondo '
        start_ms: 3000
      - text: verso
        start_ms: 3500
"""

let fileSillabe = """
lines:
- text: Un mostro qui
  start_ms: 500
  end_ms: 2000
  words:
  - text: 'Un '
    start_ms: 500
  - text: mon
    start_ms: 800
  - text: 'stro! '
    start_ms: 1100
  - text: 'l''ultimo '
    start_ms: 1400
  - text: "c\\u00e8 [sì]"
    start_ms: 1700
"""

let fileSenzaParole = """
lines:
- text: Prima riga
  start_ms: 1000
  end_ms: 2000
- text: Seconda riga
  start_ms: 4000
  end_ms: 5000
- text: Terza riga
  start_ms: 5100
"""

let filePocheParole = """
lines:
- text: Solo due parole
  start_ms: 1000
  words:
  - text: 'Solo '
    start_ms: 1000
  - text: due
    start_ms: 1300
"""

let ttmlDuetto = """
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xml:lang="it">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v1"/>
      <ttm:agent type="person" xml:id="v2"/>
      <ttm:agent type="group" xml:id="v1000"/>
    </metadata>
  </head>
  <body dur="3:10.000">
    <div begin="2.000" end="10.000">
      <p begin="2.000" end="4.400" ttm:agent="v1"><span begin="2.000" end="2.300">Cor</span><span begin="2.300" end="2.700">ro</span> <span begin="2.700" end="3.100">dietro</span> <span begin="3.100" end="3.300">alle</span> <span begin="3.300" end="4.400">scarpe</span></p>
      <p begin="5.000" end="8.500" ttm:agent="v2"><span begin="5.000" end="5.400">nel</span> <span begin="5.400" end="6.200">silenzio</span> <span begin="6.200" end="7.000">della sera</span> <span ttm:role="x-bg"><span begin="7.100" end="7.600">(sera,</span> <span begin="7.600" end="8.200">sera)</span></span></p>
    </div>
    <div begin="20.000" end="26.000">
      <p begin="20.000" end="22.500" ttm:agent="v1000"><span begin="20.000" end="20.700">dimmi</span> <span begin="20.700" end="21.200">dove</span> <span begin="21.200" end="22.500">vanno</span></p>
      <p begin="00:23.000" end="00:25.000" ttm:agent="v1"><span begin="23s" end="23500ms">i</span> <span ttm:role="x-translation" xml:lang="en">the <span begin="1" end="2">trains</span></span><span begin="00:00:23.500" end="00:00:25.000">treni</span></p>
    </div>
  </body>
</tt>
"""

let ttmlSoloRighe = """
<tt xmlns="http://www.w3.org/ns/ttml">
  <body>
    <div>
      <p begin="00:01.000" end="00:03.000">Prima riga senza parole</p>
      <p begin="00:08.000" end="00:09.500">seconda riga</p>
      <p begin="00:12.000">terza riga senza fine</p>
    </div>
  </body>
</tt>
"""

let ttmlPezzi = """
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body>
    <div>
      <p begin="1.0" end="3.0" ttm:agent="v2"><span begin="1.0" end="2.0">tre parole qui</span> <span begin="2.0" end="3.0">fine</span></p>
      <p begin="4.0" end="7.0" ttm:agent="v1"><span begin="4.0" end="4.5">uno</span> due <span begin="5.5" end="6.0">tre</span></p>
      <p begin="8.0" end="10.0"><span begin="8.0">a</span> <span begin="9.0">b</span></p>
      <p begin="11.0" end="13.0"><span begin="11.0" end="12.0">prima</span><br/><span begin="12.0" end="13.0">dopo</span></p>
    </div>
  </body>
</tt>
"""

let ttmlRotto = "<tt><body><div><p begin=\"1\">abc"
let ttmlVuoto = "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div></div></body></tt>"

// MARK: File

func testiLRC() -> J {
    let campioni: [(String, String, Double?)] = [
        ("tags, blank timed line closes the phrase", lrcSemplice, nil), ("same with track duration", lrcSemplice, 200),
        ("several timestamps on one line", lrcRipetuto, 60), ("time formats and invalid tags", lrcFormati, nil),
        ("word timed (enhanced LRC)", lrcParole, 12), ("some lines word timed, some not", lrcMisto, 10),
        ("non Latin scripts", lrcAltreLingue, 12), ("CRLF line ends, leading tabs and spaces", lrcCRLF, nil),
        ("pace from neighbouring lines", lrcRitmo, 30), ("empty text", "", nil),
    ]
    let casi: [J] = campioni.map { nome, t, durata in
        ["name": .s(nome), "text": .s(t), "trackDuration": j(durata), "result": testo(LRC.parse(t, trackDuration: durata))]
    }
    let parole = ["ciao", "a", "rhythm", "strength", "MTV", "東京", "hello,", "yeah!", "...", "è", "aiuola", "queue", "123",
                  "don't", "", "y", "über", "Città.", "tschüss", "ok…"]
    let pesi: [J] = parole.map { ["word": .s($0), "weight": .d(WordTiming.weight($0))] }
    let stime: [([String], Double, Double, Double?)] = [
        (["luce", "bianca"], 10, 4, nil), (["luce", "bianca", "sopra", "i", "tetti"], 10, 1.5, nil),
        (["luce", "bianca", "sopra", "i", "tetti"], 10, 8, nil), (["luce", "bianca", "sopra", "i", "tetti"], 10, 8, 0.2),
        (["corto"], 0, 0.2, nil), (["una", "parola", "più"], 3, 30, 0.45),
    ]
    let estimate: [J] = stime.map { t, inizio, spazio, passo in
        ["texts": j(t), "start": .d(inizio), "available": .d(spazio), "pace": j(passo),
         "words": .a(WordTiming.estimate(t, start: inizio, available: spazio, pace: passo).map(parola))]
    }
    let passi: [([(Double, Double)], Int)] = [
        ([(2.0, 10), (2.0, 10), (9.0, 10), (2.0, 10), (2.2, 10)], 2), ([(3.0, 6)], 0), ([], 0),
        ([(4.0, 1), (4.0, 1.5), (5.0, 8)], 0), ([(1.0, 20), (1.0, 20), (1.0, 20), (30, 4)], 3), ([(2.0, 4)], 5),
    ]
    let pace: [J] = passi.map { righe, indice in
        ["lines": .a(righe.map { ["available": .d($0.0), "weight": .d($0.1)] }), "index": .i(indice),
         "pace": j(WordTiming.pace(at: indice, lines: righe.map { (available: $0.0, weight: $0.1) }))]
    }
    return ["header": intestazione("PlayerCore.LRC.parse, WordTiming.weight / estimate / pace. Line `end` is the end of its last word; `closed` is the time of the following blank timed line.",
                                   tolleranza: "times 1e-9 absolute; texts and flags exact"),
            "parse": .a(casi), "weight": .a(pesi), "estimate": .a(estimate), "pace": .a(pace)]
}

func testiFileParole() -> J {
    let campioni: [(String, String, Bool)] = [
        ("lines at column 0, words at the indent of `words:`; quoted values; closing stamp only when silence follows", fileParoleA, true),
        ("everything two spaces right", fileParoleB, true),
        ("syllables without a trailing space glue to the next piece; brackets removed; JSON escapes", fileSillabe, true),
        ("no words: nil when words are required", fileSenzaParole, true),
        ("no words, words not required", fileSenzaParole, false),
        ("fewer than three timed words", filePocheParole, true),
        ("no `lines:` key", "plain: |\n  ciao\n", true),
    ]
    let casi: [J] = campioni.map { nome, file, richieste in
        let lrc = LyricsFile.lrc(file, wordsRequired: richieste)
        return ["name": .s(nome), "file": .s(file), "wordsRequired": .b(richieste), "lrc": j(lrc),
                "parsed": lrc.map { testo(LRC.parse($0)) } ?? .null]
    }
    return ["header": intestazione("PlayerCore.LyricsFile.lrc (the `lyricsfile` field of lrclib records) and LRC.parse of its output",
                                   tolleranza: "lrc string exact; times 1e-9 absolute"),
            "cases": .a(casi)]
}

func testiTTML() -> J {
    let campioni: [(String, String, Double?)] = [
        ("duet with agents, syllables, background vocals, a skipped translation, two divs, time formats", ttmlDuetto, nil),
        ("same, with a playback duration", ttmlDuetto, 200),
        ("lines only: words are estimated, `closed` from the paragraph end", ttmlSoloRighe, 20),
        ("several words in one span, untimed text between spans, spans without end, br; undeclared agents", ttmlPezzi, nil),
        ("truncated document", ttmlRotto, nil), ("no paragraphs", ttmlVuoto, nil), ("not XML", "{\"ttml\": 1}", nil),
    ]
    let casi: [J] = campioni.map { nome, t, durata in
        let doc = TTML.document(t, trackDuration: durata)
        return ["name": .s(nome), "ttml": .s(t), "trackDuration": j(durata),
                "result": doc.map { ["bodyDuration": j($0.duration), "lyrics": testo($0.lyrics)] } ?? .null]
    }
    return ["header": intestazione("PlayerCore.TTML.document: lines, words with syllables, voices (v1/v2/group), background vocals, stanza starts, body duration",
                                   tolleranza: "times 1e-9 absolute; texts, voices and flags exact"),
            "cases": .a(casi)]
}

// MARK: Tempi

func tempiDelTesto() -> J {
    let scarti: [(Int, Int)] = [(0, 0), (250, 0), (-300, 150), (0, 200), (60_000, 0), (-60_000, 60_000)]
    let offsets: [J] = scarti.map { ["userMs": .i($0.0), "outputLatencyMs": .i($0.1), "seconds": .d(LyricsOffsets(userMs: $0.0, outputLatencyMs: $0.1).seconds)] }

    let durate: [(Double?, Double?)] = [(213, 210), (210, 213), (211.4, 210), (211.5, 210), (240, 210), (240.5, 210), (180, 210.25),
                                        (nil, 200), (200, nil), (0, 200), (210.0005, 210)]
    let guess: [J] = durate.map { audio, testoDurata in
        let g = DurationOffset.guess(audioDuration: audio, lyricsDuration: testoDurata)
        return ["audioDuration": j(audio), "lyricsDuration": j(testoDurata),
                "guess": g.map { ["offsetMs": .i($0.offsetMs), "isGuess": .b($0.isGuess), "difference": .d($0.difference)] } ?? .null]
    }

    let semplice = TimedWord(text: "luce", start: 1, duration: 0.5)
    let sillabe = TimedWord(text: "mostro", start: 1, duration: 1, syllables: [TimedSyllable(text: "mo", start: 1, duration: 0.2),
                                                                               TimedSyllable(text: "stro", start: 1.2, duration: 0.8)])
    let ferma = TimedWord(text: "zero", start: 2, duration: 0)
    let istanti = [0.5, 1.0, 1.1, 1.2, 1.25, 1.6, 2.0, 2.5]
    let progress: [J] = [semplice, sillabe, ferma].map { w in
        ["word": parola(w), "samples": .a(istanti.map { ["time": .d($0), "progress": .d(w.progress(at: $0))] })]
    }

    let stimato = LRC.parse(lrcSemplice, trackDuration: 200)
    let vero = LRC.parse(lrcParole, trackDuration: 12)
    let duetto = TTML.parse(ttmlDuetto)!
    let tempiIndice = [0.0, 5.0, 5.08, 5.1, 9.0, 17.0, 20.9, 40.0]
    func vista(_ nome: String, _ l: Lyrics, _ durata: Double?) -> J {
        let rows = l.rows(trackDuration: durata)
        return ["name": .s(nome), "lyrics": testo(l), "trackDuration": j(durata), "rows": righeMostrate(rows),
                "stanzas": .a(l.stanzas().map { [.i($0.lowerBound), .i($0.upperBound)] }),
                "stanzasMax2Lines": .a(l.stanzas(maxLines: 2, maxWords: 30).map { [.i($0.lowerBound), .i($0.upperBound)] }),
                "index": .a(tempiIndice.map { ["time": .d($0), "row": .i(Lyrics.index(of: rows, at: $0))] })]
    }
    let viste: [J] = [vista("estimated words (LRC)", stimato, 200), vista("real words (enhanced LRC)", vero, 12),
                      vista("TTML duet", duetto, 190)]

    let posizioni = [0.0, 1.85, 1.9, 2.0, 2.5, 4.0, 5.0, 7.3, 8.0, 19.0, 20.0, 23.2, 40.0]
    let orologi: [J] = [(0, 0), (200, 100)].map { user, latency in
        let offsets = LyricsOffsets(userMs: user, outputLatencyMs: latency)
        let clock = LyricsClock(lyrics: duetto, trackDuration: 190)
        let stati: [J] = posizioni.map { p in
            let s = clock.state(at: p, offsets: offsets)
            return ["position": .d(p), "line": .i(s.line), "word": .i(s.word), "wordProgress": .d(s.wordProgress), "row": .i(s.row),
                    "backgroundWord": .i(s.backgroundWord), "backgroundProgress": .d(s.backgroundProgress), "nextChange": j(s.nextChange),
                    "activeLines": j(clock.activeLines(at: p, offsets: offsets))]
        }
        return ["userMs": .i(user), "outputLatencyMs": .i(latency), "lead": .d(clock.lead), "states": .a(stati)]
    }
    return ["header": intestazione("PlayerCore lyrics timing: LyricsOffsets.seconds, DurationOffset.guess, TimedWord.progress, Lyrics.rows / stanzas / index, LyricsClock.state / activeLines (lyrics of the TTML duet in lyrics-ttml.json). Note: the Mac app uses only the offsets; see docs/PLAYER.md.",
                                   tolleranza: "1e-9 absolute; indices exact"),
            "longPause": .d(Lyrics.longPause), "offsets": .a(offsets), "durationOffsetRange": [.d(DurationOffset.range.lowerBound), .d(DurationOffset.range.upperBound)],
            "durationOffset": .a(guess), "wordProgress": .a(progress), "views": .a(viste), "clock": .a(orologi)]
}
