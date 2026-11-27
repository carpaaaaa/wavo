import Foundation
import Testing
@testable import PlayerCore

@Suite struct LyricsClockTests {
    /// Due righe coi tempi veri delle parole e una pausa lunga in mezzo.
    private var lyrics: Lyrics {
        LRC.parse("""
        [00:10.00] <00:10.00>Luce <00:10.80>bianca <00:11.90>sopra
        [00:13.00]
        [00:20.00] <00:20.00>resta <00:21.00>qui
        [00:22.00]
        """, trackDuration: 30)
    }

    @Test func itSaysLineWordAndProgress() {
        let clock = LyricsClock(lyrics: lyrics, trackDuration: 30)
        // prima di tutto: nessuna riga, e il primo cambio è la riga che si accende un filo prima del suo tempo
        var state = clock.state(at: 5)
        #expect(state.line == -1 && state.word == -1 && state.wordProgress == 0)
        // riga accesa in anticipo, parola non ancora cominciata
        state = clock.state(at: 9.95)
        #expect(state.line == 0 && state.word == -1)
        #expect(abs((state.nextChange ?? 0) - 10) < 1e-9)
        // a metà della prima parola (10,0 → 10,8)
        state = clock.state(at: 10.4)
        #expect(state.line == 0 && state.word == 0)
        #expect(abs(state.wordProgress - 0.5) < 1e-6)
        #expect(abs((state.nextChange ?? 0) - 10.8) < 1e-9)
        // seconda parola
        state = clock.state(at: 11.0)
        #expect(state.word == 1)
        // finita l'ultima parola la riga resta la stessa, con la parola piena
        state = clock.state(at: 14)
        #expect(state.line == 0 && state.word == 2 && state.wordProgress == 1)
        // seconda riga
        state = clock.state(at: 21.5)
        #expect(state.line == 1 && state.word == 1)
        #expect(abs(state.wordProgress - 0.5) < 1e-6)
        // dopo l'ultima parola non cambia più niente
        #expect(clock.state(at: 25).nextChange == nil)
    }

    @Test func theIntroPauseAndTheLongPauseAreRows() {
        let clock = LyricsClock(lyrics: lyrics, trackDuration: 30)
        // righe: intro, frase, pausa, frase, coda
        #expect(clock.rows.count == 5)
        #expect(clock.state(at: 1).row == 0)
        #expect(clock.state(at: 1).line == -1)
        #expect(clock.state(at: 10.5).row == 1)
        #expect(clock.state(at: 16).row == 2)
        #expect(clock.state(at: 16).line == 0)
        #expect(clock.state(at: 20.5).row == 3)
        // dalla frase, il prossimo cambio dopo l'ultima parola è l'inizio della pausa
        guard case .pause(let start, _) = clock.rows[2] else { Issue.record("manca la pausa"); return }
        #expect(abs((clock.state(at: 12.5).nextChange ?? 0) - start) < 1e-9)
    }

    @Test func itAgreesWithTheLineByLineSearch() {
        // la ricerca a metà deve dare la stessa riga di quella che le scorre tutte
        let song = LRC.parse(Invented.lrc(Invented.song()), trackDuration: 125)
        for lead in [0.0, 0.12, 0.5] {
            let clock = LyricsClock(lyrics: song, trackDuration: 125, lead: lead)
            var t = -1.0
            while t < 130 {
                #expect(clock.state(at: t).row == Lyrics.index(of: clock.rows, at: t + LyricsClock.tolerance, lead: lead))
                t += 0.173
            }
        }
    }

    @Test func offsetsMoveTheLyrics() {
        let clock = LyricsClock(lyrics: lyrics, trackDuration: 30)
        // senza correzioni a 9,5 s la riga non è ancora accesa
        #expect(clock.state(at: 9.5).line == -1)
        // mezzo secondo di anticipo chiesto dall'utente: il testo arriva prima
        let early = LyricsOffsets(userMs: 500)
        #expect(clock.state(at: 9.5, offsets: early).line == 0)
        #expect(clock.state(at: 9.5, offsets: early).word == 0)
        // cuffie che ritardano di 300 ms: quello che si sente è indietro, e il testo aspetta
        let late = LyricsOffsets(outputLatencyMs: 300)
        #expect(clock.state(at: 10.1, offsets: late).word == -1)
        #expect(clock.state(at: 10.31, offsets: late).word == 0)
        // le due cose si sommano
        #expect(LyricsOffsets(userMs: 500, outputLatencyMs: 300).seconds == 0.2)
        // e il prossimo cambio è detto in posizione di riproduzione, non in tempo del testo
        #expect(abs((clock.state(at: 9.0, offsets: early).nextChange ?? 0) - (10 - 0.12 - 0.5)) < 1e-9)
    }

    @Test func followingNextChangeVisitsEveryChangeOnce() {
        // chi si sveglia sempre all'istante detto deve attraversare tutta la canzone senza fermarsi né saltare parole
        let song = LRC.parse(Invented.lrc(Invented.song()), trackDuration: 125)
        let clock = LyricsClock(lyrics: song, trackDuration: 125)
        for offsets in [LyricsOffsets.zero, LyricsOffsets(userMs: 333, outputLatencyMs: 47), LyricsOffsets(userMs: -1250)] {
            var position = -5.0, steps = 0, seen = Set<[Int]>()
            while let next = clock.state(at: position, offsets: offsets).nextChange {
                #expect(next > position)
                position = next
                let state = clock.state(at: position, offsets: offsets)
                seen.insert([state.line, state.word])
                steps += 1
                if steps > 10_000 { Issue.record("non finisce mai"); break }
            }
            let words = song.lines.enumerated().flatMap { i, line in line.words.indices.map { [i, $0] } }
            #expect(Set(words).isSubset(of: seen))
        }
    }

    @Test func syllablesDriveTheProgressInsideAWord() throws {
        let lyrics = try #require(TTML.parse("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="1" end="5"><span begin="1" end="2">lu</span><span begin="2" end="5">ce</span> </p></body></tt>
        """))
        let clock = LyricsClock(lyrics: lyrics)
        // due sillabe di due lettere: la prima dura un secondo, la seconda tre
        #expect(abs(clock.state(at: 1.5).wordProgress - 0.25) < 1e-6)
        #expect(abs(clock.state(at: 2.0).wordProgress - 0.5) < 1e-6)
        #expect(abs(clock.state(at: 3.5).wordProgress - 0.75) < 1e-6)
        #expect(clock.state(at: 6).wordProgress == 1)
    }

    @Test func backgroundVocalsHaveTheirOwnWord() throws {
        let lyrics = try #require(TTML.parse(duetTTML))
        let clock = LyricsClock(lyrics: lyrics)
        // nella seconda riga: voce principale finita, coro in corso
        let state = clock.state(at: 7.7)
        #expect(state.line == 1 && state.word == 3 && state.wordProgress == 1)
        #expect(state.backgroundWord == 0)
        #expect(state.backgroundProgress > 0.5 && state.backgroundProgress < 1)
        #expect(clock.state(at: 8.0).backgroundWord == 1)
        // dove non ci sono cori
        #expect(clock.state(at: 2).backgroundWord == -1)
        // il coro conta fra i cambi
        #expect(abs((clock.state(at: 7.2).nextChange ?? 0) - 7.9) < 1e-9)
    }

    @Test func overlappingVoicesAreBothActive() {
        // la seconda voce entra mentre la prima canta ancora
        let lyrics = Lyrics(lines: [
            TimedLine(start: 1, end: 5, words: [TimedWord(text: "lunga", start: 1, duration: 4)], voice: .v1),
            TimedLine(start: 3, end: 6, words: [TimedWord(text: "sopra", start: 3, duration: 3)], voice: .v2),
            TimedLine(start: 10, end: 11, words: [TimedWord(text: "dopo", start: 10, duration: 1)], voice: .v1),
        ], wordTimingIsReal: true)
        let clock = LyricsClock(lyrics: lyrics, lead: 0)
        #expect(clock.activeLines(at: 0) == [])
        #expect(clock.activeLines(at: 2) == [0])
        #expect(clock.activeLines(at: 4) == [0, 1])
        #expect(clock.activeLines(at: 5.5) == [1])
        #expect(clock.activeLines(at: 10.5) == [2])
        #expect(clock.state(at: 4).line == 1)
    }

    @Test func anEmptyTextNeverChanges() {
        let clock = LyricsClock(lyrics: Lyrics(lines: [], wordTimingIsReal: false))
        let state = clock.state(at: 12)
        #expect(state.line == -1 && state.row == -1 && state.nextChange == nil)
    }
}

@Suite struct LyricsOffsetsTests {
    @Test func theStoreRemembersOnDisk() async {
        let directory = temporaryDirectory()
        let store = LyricsOffsetStore(directory: directory)
        #expect(await store.userOffsetMs(for: "isrc:ITABC2600001") == 0)
        await store.setUserOffsetMs(-350, for: "isrc:ITABC2600001")
        await store.setUserOffsetMs(120, for: "dz:42")
        await store.setOutputLatencyMs(180)
        #expect(await store.offsets(for: "isrc:ITABC2600001") == LyricsOffsets(userMs: -350, outputLatencyMs: 180))

        // un'altra volta, dalla stessa cartella
        let again = LyricsOffsetStore(directory: directory)
        #expect(await again.userOffsetMs(for: "isrc:ITABC2600001") == -350)
        #expect(await again.userOffsetMs(for: "dz:42") == 120)
        #expect(await again.outputLatencyMs == 180)
        // il ritardo d'uscita vale per tutti, anche per chi non ha una correzione sua
        #expect(await again.offsets(for: "mai visto") == LyricsOffsets(userMs: 0, outputLatencyMs: 180))

        // zero toglie la correzione; i valori assurdi si fermano al limite
        await again.setUserOffsetMs(0, for: "dz:42")
        await again.setUserOffsetMs(999_999, for: "isrc:ITABC2600001")
        await again.setOutputLatencyMs(-20)
        let third = LyricsOffsetStore(directory: directory)
        #expect(await third.userOffsetMs(for: "dz:42") == 0)
        #expect(await third.userOffsetMs(for: "isrc:ITABC2600001") == LyricsOffsetStore.limitMs)
        #expect(await third.outputLatencyMs == 0)
    }

    @Test func withoutAFolderItStaysInMemory() async {
        let store = LyricsOffsetStore(directory: nil)
        await store.setUserOffsetMs(200, for: "x")
        #expect(await store.userOffsetMs(for: "x") == 200)
    }

    @Test func aDifferentDurationProposesAnOffsetOnlyInItsRange() throws {
        // l'audio ha otto secondi in più (un video con l'introduzione): il testo va ritardato di otto secondi
        let longer = try #require(DurationOffset.guess(audioDuration: 208, lyricsDuration: 200))
        #expect(longer.offsetMs == -8000)
        #expect(longer.isGuess)
        #expect(longer.difference == 8)
        // l'audio è più corto: il testo va anticipato
        #expect(DurationOffset.guess(audioDuration: 197.5, lyricsDuration: 200)?.offsetMs == 2500)
        // sotto il secondo e mezzo e sopra i trenta non si propone niente
        #expect(DurationOffset.guess(audioDuration: 201.4, lyricsDuration: 200) == nil)
        #expect(DurationOffset.guess(audioDuration: 201.5, lyricsDuration: 200)?.offsetMs == -1500)
        #expect(DurationOffset.guess(audioDuration: 230, lyricsDuration: 200)?.offsetMs == -30_000)
        #expect(DurationOffset.guess(audioDuration: 230.5, lyricsDuration: 200) == nil)
        #expect(DurationOffset.guess(audioDuration: 200, lyricsDuration: 200) == nil)
        // senza una delle due durate non si sa
        #expect(DurationOffset.guess(audioDuration: nil, lyricsDuration: 200) == nil)
        #expect(DurationOffset.guess(audioDuration: 200, lyricsDuration: 0) == nil)
    }

    @Test func theProposedOffsetPutsTheLyricsBackInPlace() throws {
        // lo stesso testo su un audio con cinque secondi di introduzione in più
        let lyrics = LRC.parse("[00:10.00] <00:10.00>Luce <00:10.80>bianca", trackDuration: 30)
        let clock = LyricsClock(lyrics: lyrics, trackDuration: 35)
        let guess = try #require(DurationOffset.guess(audioDuration: 35, lyricsDuration: 30))
        let offsets = LyricsOffsets(userMs: guess.offsetMs)
        #expect(clock.state(at: 12, offsets: offsets).line == -1)
        #expect(clock.state(at: 15.4, offsets: offsets).word == 0)
        #expect(clock.state(at: 15.9, offsets: offsets).word == 1)
    }
}
