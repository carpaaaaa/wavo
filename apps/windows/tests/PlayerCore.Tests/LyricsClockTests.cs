// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/LyricsClockTests.swift.
namespace PlayerCore.Tests;

public class LyricsClockTests
{
    /// <summary>Due righe coi tempi veri delle parole e una pausa lunga in mezzo.</summary>
    static Lyrics Sample =>
        Lrc.Parse("""
            [00:10.00] <00:10.00>Luce <00:10.80>bianca <00:11.90>sopra
            [00:13.00]
            [00:20.00] <00:20.00>resta <00:21.00>qui
            [00:22.00]
            """, trackDuration: 30);

    [Fact]
    public void ItSaysLineWordAndProgress()
    {
        var clock = new LyricsClock(Sample, trackDuration: 30);
        // prima di tutto: nessuna riga, e il primo cambio è la riga che si accende un filo prima del suo tempo
        var state = clock.StateAt(5);
        Assert.True(state.Line == -1 && state.Word == -1 && state.WordProgress == 0);
        // riga accesa in anticipo, parola non ancora cominciata
        state = clock.StateAt(9.95);
        Assert.True(state.Line == 0 && state.Word == -1);
        Assert.Equal(10, state.NextChange ?? 0, 1e-9);
        // a metà della prima parola (10,0 → 10,8)
        state = clock.StateAt(10.4);
        Assert.True(state.Line == 0 && state.Word == 0);
        Assert.Equal(0.5, state.WordProgress, 1e-6);
        Assert.Equal(10.8, state.NextChange ?? 0, 1e-9);
        // seconda parola
        state = clock.StateAt(11.0);
        Assert.Equal(1, state.Word);
        // finita l'ultima parola la riga resta la stessa, con la parola piena
        state = clock.StateAt(14);
        Assert.True(state.Line == 0 && state.Word == 2 && state.WordProgress == 1);
        // seconda riga
        state = clock.StateAt(21.5);
        Assert.True(state.Line == 1 && state.Word == 1);
        Assert.Equal(0.5, state.WordProgress, 1e-6);
        // dopo l'ultima parola non cambia più niente
        Assert.Null(clock.StateAt(25).NextChange);
    }

    [Fact]
    public void TheIntroPauseAndTheLongPauseAreRows()
    {
        var clock = new LyricsClock(Sample, trackDuration: 30);
        // righe: intro, frase, pausa, frase, coda
        Assert.Equal(5, clock.Rows.Count);
        Assert.Equal(0, clock.StateAt(1).Row);
        Assert.Equal(-1, clock.StateAt(1).Line);
        Assert.Equal(1, clock.StateAt(10.5).Row);
        Assert.Equal(2, clock.StateAt(16).Row);
        Assert.Equal(0, clock.StateAt(16).Line);
        Assert.Equal(3, clock.StateAt(20.5).Row);
        // dalla frase, il prossimo cambio dopo l'ultima parola è l'inizio della pausa
        if (clock.Rows[2] is not LyricRow.Pause(var start, _)) { Assert.Fail("manca la pausa"); return; }
        Assert.Equal(start, clock.StateAt(12.5).NextChange ?? 0, 1e-9);
    }

    [Fact]
    public void ItAgreesWithTheLineByLineSearch()
    {
        // la ricerca a metà deve dare la stessa riga di quella che le scorre tutte
        var song = Lrc.Parse(Invented.Lrc(Invented.Song()), trackDuration: 125);
        foreach (var lead in new[] { 0.0, 0.12, 0.5 })
        {
            var clock = new LyricsClock(song, trackDuration: 125, lead: lead);
            var t = -1.0;
            while (t < 130)
            {
                Assert.Equal(Lyrics.Index(clock.Rows, t + LyricsClock.Tolerance, lead: lead), clock.StateAt(t).Row);
                t += 0.173;
            }
        }
    }

    [Fact]
    public void OffsetsMoveTheLyrics()
    {
        var clock = new LyricsClock(Sample, trackDuration: 30);
        // senza correzioni a 9,5 s la riga non è ancora accesa
        Assert.Equal(-1, clock.StateAt(9.5).Line);
        // mezzo secondo di anticipo chiesto dall'utente: il testo arriva prima
        var early = new LyricsOffsets(UserMs: 500);
        Assert.Equal(0, clock.StateAt(9.5, early).Line);
        Assert.Equal(0, clock.StateAt(9.5, early).Word);
        // cuffie che ritardano di 300 ms: quello che si sente è indietro, e il testo aspetta
        var late = new LyricsOffsets(OutputLatencyMs: 300);
        Assert.Equal(-1, clock.StateAt(10.1, late).Word);
        Assert.Equal(0, clock.StateAt(10.31, late).Word);
        // le due cose si sommano
        Assert.Equal(0.2, new LyricsOffsets(UserMs: 500, OutputLatencyMs: 300).Seconds);
        // e il prossimo cambio è detto in posizione di riproduzione, non in tempo del testo
        Assert.Equal(10 - 0.12 - 0.5, clock.StateAt(9.0, early).NextChange ?? 0, 1e-9);
    }

    [Fact]
    public void FollowingNextChangeVisitsEveryChangeOnce()
    {
        // chi si sveglia sempre all'istante detto deve attraversare tutta la canzone senza fermarsi né saltare parole
        var song = Lrc.Parse(Invented.Lrc(Invented.Song()), trackDuration: 125);
        var clock = new LyricsClock(song, trackDuration: 125);
        foreach (var offsets in new[] { LyricsOffsets.Zero, new LyricsOffsets(UserMs: 333, OutputLatencyMs: 47), new LyricsOffsets(UserMs: -1250) })
        {
            double position = -5.0;
            var steps = 0;
            var seen = new HashSet<(int, int)>();
            while (clock.StateAt(position, offsets).NextChange is double next)
            {
                Assert.True(next > position);
                position = next;
                var state = clock.StateAt(position, offsets);
                seen.Add((state.Line, state.Word));
                steps += 1;
                if (steps > 10_000) { Assert.Fail("non finisce mai"); break; }
            }
            var words = song.Lines.SelectMany((line, i) => Enumerable.Range(0, line.Words.Count).Select(k => (i, k)));
            Assert.Subset(seen, words.ToHashSet());
        }
    }

    [Fact]
    public void SyllablesDriveTheProgressInsideAWord()
    {
        var lyrics = Ttml.Parse("""
            <tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="1" end="5"><span begin="1" end="2">lu</span><span begin="2" end="5">ce</span> </p></body></tt>
            """);
        Assert.NotNull(lyrics);
        var clock = new LyricsClock(lyrics);
        // due sillabe di due lettere: la prima dura un secondo, la seconda tre
        Assert.Equal(0.25, clock.StateAt(1.5).WordProgress, 1e-6);
        Assert.Equal(0.5, clock.StateAt(2.0).WordProgress, 1e-6);
        Assert.Equal(0.75, clock.StateAt(3.5).WordProgress, 1e-6);
        Assert.Equal(1.0, clock.StateAt(6).WordProgress);
    }

    [Fact]
    public void BackgroundVocalsHaveTheirOwnWord()
    {
        var lyrics = Ttml.Parse(TtmlTests.DuetTtml);
        Assert.NotNull(lyrics);
        var clock = new LyricsClock(lyrics);
        // nella seconda riga: voce principale finita, coro in corso
        var state = clock.StateAt(7.7);
        Assert.True(state.Line == 1 && state.Word == 3 && state.WordProgress == 1);
        Assert.Equal(0, state.BackgroundWord);
        Assert.True(state.BackgroundProgress > 0.5 && state.BackgroundProgress < 1);
        Assert.Equal(1, clock.StateAt(8.0).BackgroundWord);
        // dove non ci sono cori
        Assert.Equal(-1, clock.StateAt(2).BackgroundWord);
        // il coro conta fra i cambi
        Assert.Equal(7.9, clock.StateAt(7.2).NextChange ?? 0, 1e-9);
    }

    [Fact]
    public void OverlappingVoicesAreBothActive()
    {
        // la seconda voce entra mentre la prima canta ancora
        var lyrics = new Lyrics(
        [
            new TimedLine(start: 1, end: 5, words: [new TimedWord(text: "lunga", start: 1, duration: 4)], voice: LyricVoice.V1),
            new TimedLine(start: 3, end: 6, words: [new TimedWord(text: "sopra", start: 3, duration: 3)], voice: LyricVoice.V2),
            new TimedLine(start: 10, end: 11, words: [new TimedWord(text: "dopo", start: 10, duration: 1)], voice: LyricVoice.V1),
        ], wordTimingIsReal: true);
        var clock = new LyricsClock(lyrics, lead: 0);
        Assert.Empty(clock.ActiveLines(0));
        Assert.Equal(new[] { 0 }, clock.ActiveLines(2));
        Assert.Equal(new[] { 0, 1 }, clock.ActiveLines(4));
        Assert.Equal(new[] { 1 }, clock.ActiveLines(5.5));
        Assert.Equal(new[] { 2 }, clock.ActiveLines(10.5));
        Assert.Equal(1, clock.StateAt(4).Line);
    }

    [Fact]
    public void AnEmptyTextNeverChanges()
    {
        var clock = new LyricsClock(new Lyrics([], wordTimingIsReal: false));
        var state = clock.StateAt(12);
        Assert.True(state.Line == -1 && state.Row == -1 && state.NextChange is null);
    }
}

// Nel Swift LyricsOffsetStore è un actor e le prove aspettano; qui la memoria è una classe con un lucchetto e risponde
// subito, quindi le prove non hanno bisogno di essere asincrone.
public class LyricsOffsetsTests
{
    [Fact]
    public void TheStoreRemembersOnDisk()
    {
        var directory = Support.TemporaryDirectory();
        var store = new LyricsOffsetStore(directory);
        Assert.Equal(0, store.UserOffsetMs("isrc:ITABC2600001"));
        store.SetUserOffsetMs(-350, "isrc:ITABC2600001");
        store.SetUserOffsetMs(120, "dz:42");
        store.SetOutputLatencyMs(180);
        Assert.Equal(new LyricsOffsets(UserMs: -350, OutputLatencyMs: 180), store.Offsets("isrc:ITABC2600001"));

        // un'altra volta, dalla stessa cartella
        var again = new LyricsOffsetStore(directory);
        Assert.Equal(-350, again.UserOffsetMs("isrc:ITABC2600001"));
        Assert.Equal(120, again.UserOffsetMs("dz:42"));
        Assert.Equal(180, again.OutputLatencyMs);
        // il ritardo d'uscita vale per tutti, anche per chi non ha una correzione sua
        Assert.Equal(new LyricsOffsets(UserMs: 0, OutputLatencyMs: 180), again.Offsets("mai visto"));

        // zero toglie la correzione; i valori assurdi si fermano al limite
        again.SetUserOffsetMs(0, "dz:42");
        again.SetUserOffsetMs(999_999, "isrc:ITABC2600001");
        again.SetOutputLatencyMs(-20);
        var third = new LyricsOffsetStore(directory);
        Assert.Equal(0, third.UserOffsetMs("dz:42"));
        Assert.Equal(LyricsOffsetStore.LimitMs, third.UserOffsetMs("isrc:ITABC2600001"));
        Assert.Equal(0, third.OutputLatencyMs);
    }

    [Fact]
    public void WithoutAFolderItStaysInMemory()
    {
        var store = new LyricsOffsetStore(directory: null);
        store.SetUserOffsetMs(200, "x");
        Assert.Equal(200, store.UserOffsetMs("x"));
    }

    [Fact]
    public void ADifferentDurationProposesAnOffsetOnlyInItsRange()
    {
        // l'audio ha otto secondi in più (un video con l'introduzione): il testo va ritardato di otto secondi
        var longer = DurationOffset.Guess(audioDuration: 208, lyricsDuration: 200);
        Assert.NotNull(longer);
        Assert.Equal(-8000, longer.OffsetMs);
        Assert.True(longer.IsGuess);
        Assert.Equal(8.0, longer.Difference);
        // l'audio è più corto: il testo va anticipato
        Assert.Equal(2500, DurationOffset.Guess(audioDuration: 197.5, lyricsDuration: 200)?.OffsetMs);
        // sotto il secondo e mezzo e sopra i trenta non si propone niente
        Assert.Null(DurationOffset.Guess(audioDuration: 201.4, lyricsDuration: 200));
        Assert.Equal(-1500, DurationOffset.Guess(audioDuration: 201.5, lyricsDuration: 200)?.OffsetMs);
        Assert.Equal(-30_000, DurationOffset.Guess(audioDuration: 230, lyricsDuration: 200)?.OffsetMs);
        Assert.Null(DurationOffset.Guess(audioDuration: 230.5, lyricsDuration: 200));
        Assert.Null(DurationOffset.Guess(audioDuration: 200, lyricsDuration: 200));
        // senza una delle due durate non si sa
        Assert.Null(DurationOffset.Guess(audioDuration: null, lyricsDuration: 200));
        Assert.Null(DurationOffset.Guess(audioDuration: 200, lyricsDuration: 0));
    }

    [Fact]
    public void TheProposedOffsetPutsTheLyricsBackInPlace()
    {
        // lo stesso testo su un audio con cinque secondi di introduzione in più
        var lyrics = Lrc.Parse("[00:10.00] <00:10.00>Luce <00:10.80>bianca", trackDuration: 30);
        var clock = new LyricsClock(lyrics, trackDuration: 35);
        var guess = DurationOffset.Guess(audioDuration: 35, lyricsDuration: 30);
        Assert.NotNull(guess);
        var offsets = new LyricsOffsets(UserMs: guess.OffsetMs);
        Assert.Equal(-1, clock.StateAt(12, offsets).Line);
        Assert.Equal(0, clock.StateAt(15.4, offsets).Word);
        Assert.Equal(1, clock.StateAt(15.9, offsets).Word);
    }
}
