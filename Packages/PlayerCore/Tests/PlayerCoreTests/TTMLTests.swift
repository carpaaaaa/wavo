import Foundation
import Testing
@testable import PlayerCore

// Testi inventati, nella forma dei file veri: un duetto, un coro, parole divise in sillabe, due strofe.
let duetTTML = """
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word" xml:lang="it">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v1"/>
      <ttm:agent type="person" xml:id="v2"/>
      <ttm:agent type="group" xml:id="v1000"/>
      <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <translations>
          <translation type="subtitle" xml:lang="en"><text for="L1"><span begin="1.2" end="3.6">Stay a minute more</span></text></translation>
        </translations>
      </iTunesMetadata>
    </metadata>
  </head>
  <body dur="2:05.000">
    <div begin="1.200" end="9.000" itunes:songPart="Verse">
      <p begin="1.200" end="3.600" itunes:key="L1" ttm:agent="v1"><span begin="1.200" end="1.400">Res</span><span begin="1.400" end="1.650">ta</span> <span begin="1.650" end="2.300">ancora</span> <span begin="2.300" end="2.500">un</span> <span begin="2.500" end="3.600">minuto</span></p>
      <p begin="4.700" end="8.200" itunes:key="L2" ttm:agent="v2"><span begin="4.700" end="5.100">la</span> <span begin="5.100" end="5.600">cit</span><span begin="5.600" end="6.000">tà</span> <span begin="6.000" end="6.400">si</span> <span begin="6.400" end="7.000">spegne</span> <span ttm:role="x-bg"><span begin="7.100" end="7.500">(pia</span><span begin="7.500" end="7.900">no,</span> <span begin="7.900" end="8.200">piano)</span></span></p>
    </div>
    <div begin="19.600" end="24.000" itunes:songPart="Chorus">
      <p begin="19.600" end="22.000" itunes:key="L3" ttm:agent="v1000"><span begin="19.600" end="20.200">Luce</span> <span begin="20.200" end="21.000">bianca</span> <span begin="21.000" end="22.000">sopra i tetti</span></p>
      <p begin="00:22.500" end="00:24.000" itunes:key="L4" ttm:agent="v1"><span begin="22.5s" end="23s">oh</span> <span ttm:role="x-translation" xml:lang="en">oh <span begin="1" end="2">yes</span></span><span begin="00:00:23.000" end="00:00:24.000">sì</span></p>
    </div>
  </body>
</tt>
"""

@Suite struct TTMLTests {
    @Test func timeFormats() {
        #expect(TTML.seconds("01:02.500") == 62.5)
        #expect(TTML.seconds("1:01:02.5") == 3662.5)
        #expect(TTML.seconds("12.345") == 12.345)
        #expect(TTML.seconds("12.3s") == 12.3)
        #expect(TTML.seconds("500ms") == 0.5)
        #expect(TTML.seconds("2m") == 120)
        #expect(TTML.seconds("1h") == 3600)
        #expect(TTML.seconds("7") == 7)
        #expect(TTML.seconds("") == nil)
        #expect(TTML.seconds("presto") == nil)
        #expect(TTML.seconds("1:2:3:4") == nil)
        #expect(TTML.seconds("-3") == nil)
    }

    @Test func syllablesBecomeOneWordAndKeepTheirTimes() throws {
        let lyrics = try #require(TTML.parse(duetTTML))
        #expect(lyrics.wordTimingIsReal)
        #expect(lyrics.lines.count == 4)
        let first = lyrics.lines[0]
        #expect(first.words.map(\.text) == ["Resta", "ancora", "un", "minuto"])
        // «Res» + «ta»: una parola sola, dalla prima sillaba alla fine dell'ultima
        #expect(first.words[0].start == 1.2)
        #expect(abs(first.words[0].end - 1.65) < 1e-9)
        #expect(first.words[0].syllables.map(\.text) == ["Res", "ta"])
        #expect(first.words[0].syllables.map(\.start) == [1.2, 1.4])
        #expect(abs(first.words[0].syllables[1].end - 1.65) < 1e-9)
        // una parola intera non porta sillabe
        #expect(first.words[1].syllables.isEmpty)
        #expect(first.start == 1.2)
        #expect(abs(first.end - 3.6) < 1e-9)
        // anche con le lettere accentate
        #expect(lyrics.lines[1].words.map(\.text) == ["la", "città", "si", "spegne"])
        #expect(lyrics.lines[1].words[1].syllables.count == 2)
    }

    @Test func aDuetSaysWhoSings() throws {
        let lyrics = try #require(TTML.parse(duetTTML))
        #expect(lyrics.lines.map(\.voice) == [.v1, .v2, .group, .v1])
        #expect(lyrics.hasSeveralVoices)
    }

    @Test func backgroundVocalsAreASeparateTimedLine() throws {
        let lyrics = try #require(TTML.parse(duetTTML))
        let line = lyrics.lines[1]
        // i cori non finiscono fra le parole della voce principale
        #expect(line.text == "la città si spegne")
        #expect(abs(line.end - 7.0) < 1e-9)
        let background = try #require(line.background)
        #expect(background.words.map(\.text) == ["(piano,", "piano)"])
        #expect(background.words[0].syllables.map(\.text) == ["(pia", "no,"])
        #expect(background.start == 7.1)
        #expect(abs(background.end - 8.2) < 1e-9)
        #expect(lyrics.lines[0].background == nil)
    }

    @Test func aPieceWithSeveralWordsSharesItsTime() throws {
        let lyrics = try #require(TTML.parse(duetTTML))
        let words = lyrics.lines[2].words
        #expect(words.map(\.text) == ["Luce", "bianca", "sopra", "i", "tetti"])
        #expect(words[2].start == 21.0)
        #expect(abs(words[4].end - 22.0) < 1e-9)
        // «sopra» pesa più di «i»
        #expect(words[2].duration > words[3].duration)
    }

    @Test func translationsAreNotSung() throws {
        let lyrics = try #require(TTML.parse(duetTTML))
        // la traduzione in mezzo alla riga si salta, e quella nell'intestazione non diventa una riga
        #expect(lyrics.lines[3].words.map(\.text) == ["oh", "sì"])
        #expect(lyrics.lines[3].words[0].start == 22.5)
        #expect(lyrics.lines[3].words[1].start == 23)
        #expect(!lyrics.lines.contains { $0.text.contains("Stay") })
    }

    @Test func divsAreStanzas() throws {
        let document = try #require(TTML.document(duetTTML))
        #expect(document.lyrics.stanzaStarts == [0, 2])
        #expect(document.lyrics.stanzas() == [0..<2, 2..<4])
        #expect(document.duration == 125)
    }

    @Test func lineOnlyFilesGetEstimatedWords() throws {
        let text = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="00:01.20" end="00:04.70">Resta ancora un minuto qui</p>
        <p begin="00:04.70" end="00:08.20">la città si <span>spegne</span> piano</p>
        <p begin="00:19.60" end="00:23.00">Luce bianca sopra i tetti</p>
        </div></body></tt>
        """
        let lyrics = try #require(TTML.parse(text, trackDuration: 30))
        #expect(lyrics.wordTimingIsReal == false)
        #expect(lyrics.lines.map(\.text) == ["Resta ancora un minuto qui", "la città si spegne piano", "Luce bianca sopra i tetti"])
        #expect(lyrics.lines.map(\.start) == [1.2, 4.7, 19.6])
        #expect(lyrics.stanzaStarts.isEmpty)
        for (i, line) in lyrics.lines.enumerated() {
            let next = i + 1 < lyrics.lines.count ? lyrics.lines[i + 1].start : 30
            #expect(line.words.first?.start == line.start)
            #expect(line.end <= next)
            #expect(line.words.allSatisfy { $0.duration > 0.05 })
        }
        // la seconda riga dice dove finisce (8,2) e dopo c'è silenzio: la frase si chiude lì, non a 19,6
        #expect(lyrics.lines[1].closed == 8.2)
        #expect(lyrics.lines[1].end <= 8.2)
        // la prima finisce dove comincia la seconda: non dice niente di più
        #expect(lyrics.lines[0].closed == nil)
        // e la pausa lunga diventa una riga, come per un LRC
        let rows = lyrics.rows(trackDuration: 30)
        #expect(rows.contains { if case .pause = $0 { true } else { false } })
    }

    @Test func itGivesTheSameLinesAsTheSameSongInLRC() throws {
        // lo stesso testo riga per riga, in TTML e in LRC: stesse parole stimate
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body>
        <p begin="1.2s" end="4.7s">Resta ancora un minuto qui</p>
        <p begin="4.7s" end="19.6s">la città si spegne piano</p>
        <p begin="19.6s" end="30s">Luce bianca sopra i tetti</p>
        </body></tt>
        """
        let lrc = "[00:01.20] Resta ancora un minuto qui\n[00:04.70] la città si spegne piano\n[00:19.60] Luce bianca sopra i tetti"
        let a = try #require(TTML.parse(ttml, trackDuration: 30)), b = LRC.parse(lrc, trackDuration: 30)
        #expect(a.lines.count == b.lines.count)
        for (x, y) in zip(a.lines, b.lines) {
            #expect(x.words.map(\.text) == y.words.map(\.text))
            #expect(zip(x.words, y.words).allSatisfy { abs($0.start - $1.start) < 1e-9 && abs($0.duration - $1.duration) < 1e-9 })
        }
    }

    @Test func spacesInsideThePiecesAlsoSeparateWords() throws {
        // c'è chi mette lo spazio dentro il pezzo invece che fra i pezzi
        let text = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1" end="4"><span begin="1" end="1.5">Res</span><span begin="1.5" end="2">ta </span><span begin="2" end="3">qui</span><span begin="3" end="4"> ora</span></p></div></body></tt>
        """
        let lyrics = try #require(TTML.parse(text))
        #expect(lyrics.lines[0].words.map(\.text) == ["Resta", "qui", "ora"])
        #expect(lyrics.lines[0].words.map(\.start) == [1, 2, 3])
    }

    @Test func entitiesAndApostrophesStayInsideTheirWord() throws {
        // il lettore XML consegna «Don», «'» e «t» in tre volte: devono restare una parola sola
        let text = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="1" end="4"><span begin="1" end="2">Don&apos;t</span> <span begin="2" end="3">sto</span><span begin="3" end="3.5">p,</span> <span begin="3.5" end="4">R&amp;B</span></p></body></tt>
        """
        let lyrics = try #require(TTML.parse(text))
        #expect(lyrics.lines[0].words.map(\.text) == ["Don't", "stop,", "R&B"])
        #expect(lyrics.lines[0].words[1].syllables.map(\.text) == ["sto", "p,"])
    }

    @Test func aPieceWithoutAnEndStopsAtTheNext() throws {
        let text = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="1" end="4"><span begin="1">uno</span> <span begin="2">due</span></p></body></tt>
        """
        let lyrics = try #require(TTML.parse(text))
        #expect(lyrics.lines[0].words.map(\.end) == [2, 4])
    }

    @Test func brokenFilesGiveNothing() {
        #expect(TTML.parse("non è xml") == nil)
        #expect(TTML.parse("<tt><body><p begin=\"1\" end=\"2\">tagliato a met") == nil)
        #expect(TTML.parse("<tt xmlns=\"http://www.w3.org/ns/ttml\"><body></body></tt>") == nil)
        // righe senza nessun tempo non servono
        #expect(TTML.parse("<tt><body><p>senza tempo</p></body></tt>") == nil)
    }
}
