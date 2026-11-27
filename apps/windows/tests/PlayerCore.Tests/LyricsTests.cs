// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/LyricsTests.swift.
using System.Text.Json;

namespace PlayerCore.Tests;

public class LyricsTests
{
    /// <summary>I testi di prova sono inventati: nessun testo di canzoni vere nei test.</summary>
    const string Sample = """
        [ar:Le Onde]
        [ti:Luce bianca]
        [00:01.20] Resta ancora un minuto qui
        [00:04.70] la città si spegne piano
        [00:08.20]
        [00:19.60] Luce bianca sopra i tetti
        """;

    [Fact]
    public void LrcReadsLinesAndSkipsLabels()
    {
        var lyrics = Lrc.Parse(Sample, trackDuration: 30);
        Assert.Equal(3, lyrics.Lines.Count);
        Assert.Equal("Resta ancora un minuto qui", lyrics.Lines[0].Text);
        Assert.Equal(1.2, lyrics.Lines[0].Start, 0.001);
        Assert.Equal(19.6, lyrics.Lines[2].Start, 0.001);
        Assert.False(lyrics.WordTimingIsReal);
    }

    [Fact]
    public void LrcTimeFormats()
    {
        Assert.Equal(62.0, Lrc.Seconds("01:02"));
        Assert.Equal(62.5, Lrc.Seconds("01:02.5") ?? 0, 0.0001);
        Assert.Equal(7.125, Lrc.Seconds("00:07.125") ?? 0, 0.0001);
        Assert.Equal(7.5, Lrc.Seconds("00:07:50") ?? 0, 0.0001);
        Assert.Null(Lrc.Seconds("ar:Nome"));
        Assert.Null(Lrc.Seconds("length:03:20"));
    }

    [Fact]
    public void LrcSeveralTimesOnOneLine()
    {
        var lyrics = Lrc.Parse("[00:10.00][00:30.00] ritornello che torna\n[00:20.00] strofa nel mezzo", trackDuration: 40);
        Assert.Equal(new[] { "ritornello che torna", "strofa nel mezzo", "ritornello che torna" }, lyrics.Lines.Select(l => l.Text));
    }

    [Fact]
    public void WordsStayInsideTheirLineAndInOrder()
    {
        var lyrics = Lrc.Parse(Sample, trackDuration: 30);
        for (var i = 0; i < lyrics.Lines.Count; i++)
        {
            var line = lyrics.Lines[i];
            var next = i + 1 < lyrics.Lines.Count ? lyrics.Lines[i + 1].Start : 30;
            Assert.Equal(line.Start, line.Words.FirstOrDefault()?.Start);
            Assert.True(line.End <= next);
            var t = line.Start;
            foreach (var word in line.Words)
            {
                Assert.Equal(t, word.Start, 0.0001);
                Assert.True(word.Duration > 0.05);
                t = word.End;
            }
            Assert.Equal(t, line.End, 0.0001);
        }
    }

    [Fact]
    public void AnEmptyTimedLineEndsThePhraseBefore()
    {
        // la seconda frase ha tempo fino a 8,2 (la riga vuota), non fino a 19,6
        var lyrics = Lrc.Parse(Sample, trackDuration: 30);
        Assert.True(lyrics.Lines[1].End <= 8.2);
    }

    [Fact]
    public void APhraseWithLotsOfRoomEndsEarly()
    {
        // quattro parole corte e venti secondi a disposizione: la frase non si spalma su tutti e venti
        var words = WordTiming.Estimate(["resta", "ancora", "un", "poco"], start: 10, available: 20);
        Assert.True(words[^1].End < 14);
        // con poco tempo invece lo usa quasi tutto, senza uscirne
        var tight = WordTiming.Estimate(["resta", "ancora", "un", "poco"], start: 10, available: 1.5);
        Assert.True(tight[^1].End <= 11.5);
        Assert.True(tight[^1].End > 11.2);
    }

    [Fact]
    public void LongerWordsTakeLonger()
    {
        var words = WordTiming.Estimate(["a", "dimenticare", "te"], start: 0, available: 3);
        Assert.True(words[1].Duration > words[0].Duration * 2);
        Assert.Equal(5.0, WordTiming.Weight("dimenticare"));
        Assert.True(WordTiming.Weight("qui,") > WordTiming.Weight("qui"));
        Assert.Equal(1.0, WordTiming.Weight("..."));
    }

    [Fact]
    public void RealWordTimesAreKept()
    {
        var lyrics = Lrc.Parse("[00:10.00] <00:10.00>Luce <00:10.80>bianca <00:11.90>sopra i tetti\n[00:15.00] <00:15.00>fine", trackDuration: 20);
        Assert.True(lyrics.WordTimingIsReal);
        var words = lyrics.Lines[0].Words;
        Assert.Equal(new[] { "Luce", "bianca", "sopra", "i", "tetti" }, words.Select(w => w.Text));
        Assert.Equal(10.8, words[1].Start, 0.001);
        Assert.Equal(0.8, words[0].Duration, 0.001);
        Assert.Equal(11.9, words[2].Start, 0.001);
        Assert.True(words[4].End <= 15);
    }

    [Fact]
    public void LongPausesBecomeRows()
    {
        var lyrics = Lrc.Parse(Sample, trackDuration: 30);
        var rows = lyrics.Rows(trackDuration: 30);
        // frase, frase, pausa lunga, frase, pausa di coda
        Assert.Equal(5, rows.Count);
        if (rows[2] is not LyricRow.Pause(var s, var e)) { Assert.Fail("manca la pausa"); return; }
        Assert.True(s > lyrics.Lines[1].End && e < 19.6);
        Assert.Equal(-1, Lyrics.Index(rows, 0));
        Assert.Equal(0, Lyrics.Index(rows, 1.15));
        Assert.Equal(1, Lyrics.Index(rows, 5));
        Assert.Equal(2, Lyrics.Index(rows, 15));
        Assert.Equal(3, Lyrics.Index(rows, 20));
    }

    [Fact]
    public void APauseNeverStartsWhileTheLineMayStillBeSung()
    {
        // sei sillabe: cantate piano (0,7 s l'una) arrivano a 5,2 s, ben oltre la fine stimata delle parole
        var lyrics = Lrc.Parse("[00:01.00] resta qui stanotte\n[00:21.00] dopo", trackDuration: 30);
        var rows = lyrics.Rows(trackDuration: 30);
        if (rows[1] is not LyricRow.Pause(var s, _)) { Assert.Fail("manca la pausa"); return; }
        Assert.True(lyrics.Lines[0].End < 4);
        Assert.True(s >= 1 + 6 * 0.7);
    }

    [Fact]
    public void AnEmptyTimedLineSaysWhereThePhraseEnds()
    {
        var lyrics = Lrc.Parse("[00:01.00] resta qui stanotte\n[00:02.50]\n[00:21.00] dopo", trackDuration: 30);
        Assert.Equal(2.5, lyrics.Lines[0].Closed);
        Assert.Null(lyrics.Lines[1].Closed);
        if (lyrics.Rows(trackDuration: 30)[1] is not LyricRow.Pause(var s, _)) { Assert.Fail("manca la pausa"); return; }
        // la fine detta dalla fonte vale più della stima prudente
        Assert.True(s < 1 + 6 * 0.7);
    }

    [Fact]
    public void AShortGapAfterASlowLineKeepsTheLineLit()
    {
        // la riga dopo arriva a 8,5 s: cantata piano la frase arriva a 7,3 s, quindi non resta una pausa lunga in mezzo
        var lyrics = Lrc.Parse("[00:01.00] resta qui stanotte con me\n[00:09.50] dopo", trackDuration: 20);
        var rows = lyrics.Rows(trackDuration: 20);
        Assert.True(rows.Count > 1 && rows[1] is LyricRow.Line, "la riga doveva restare accesa fino alla prossima");
    }

    [Fact]
    public void AnIntroBecomesAPause()
    {
        var lyrics = Lrc.Parse("[00:12.00] prima frase dopo l'intro\n[00:15.00] seconda", trackDuration: 20);
        var rows = lyrics.Rows(trackDuration: 20);
        if (rows[0] is not LyricRow.Pause(var s, var e)) { Assert.Fail("manca l'intro"); return; }
        Assert.True(s == 0 && e < 12);
        Assert.Equal(0, Lyrics.Index(rows, 3));
    }

    [Fact]
    public void LrclibQuestions()
    {
        var url = Lrclib.GetUrl(title: "Luce bianca", artist: "Le Onde", album: "Notte & giorno", duration: 200.6);
        var s = url?.AbsoluteUri ?? "";
        Assert.StartsWith("https://lrclib.net/api/get?", s, StringComparison.Ordinal);
        Assert.Contains("track_name=Luce%20bianca", s, StringComparison.Ordinal);
        Assert.Contains("album_name=Notte%20%26%20giorno", s, StringComparison.Ordinal);
        Assert.Contains("duration=201", s, StringComparison.Ordinal);
        Assert.True(Lrclib.SearchUrl(title: "Luce bianca (feat. Qualcuno)", artist: "Le Onde")?.AbsoluteUri.Contains("track_name=Luce%20bianca&", StringComparison.Ordinal) == true);
    }

    [Fact]
    public void TitlesAreComparedWithoutTheirTails()
    {
        Assert.Equal("Luce bianca", Lrclib.Clean("Luce bianca (feat. Qualcuno)"));
        Assert.Equal("Luce bianca", Lrclib.Clean("Luce bianca - Remastered 2011"));
        Assert.Equal("Luce bianca", Lrclib.Clean("Luce bianca (Live)"));
        Assert.Equal("Bianca - Luce", Lrclib.Clean("Bianca - Luce"));
        Assert.Equal(Lrclib.Key("luce bianca"), Lrclib.Key("Lucè Bianca!"));
        Assert.Equal("leonde|lucebianca|200", Lrclib.CacheKey(title: "Luce bianca", artist: "Le Onde", duration: 200.4));
    }

    [Fact]
    public void TheBestResultHasTimesTheSameTitleAndTheClosestLength()
    {
        LrclibRecord[] records =
        [
            new() { Id = 1, TrackName = "Luce bianca", ArtistName = "Le Onde", AlbumName = "A", Duration = 230, Instrumental = false, PlainLyrics = "x", SyncedLyrics = "[00:01.00] troppo lunga" },
            new() { Id = 2, TrackName = "Luce bianca", ArtistName = "Le Onde", AlbumName = "B", Duration = 201, Instrumental = false, PlainLyrics = "x", SyncedLyrics = null },
            new() { Id = 3, TrackName = "Luce bianca (Live)", ArtistName = "Le Onde", AlbumName = "C", Duration = 202, Instrumental = false, PlainLyrics = "x", SyncedLyrics = "[00:01.00] quella giusta" },
            new() { Id = 4, TrackName = "Luce nera", ArtistName = "Le Onde", AlbumName = "D", Duration = 200, Instrumental = false, PlainLyrics = "x", SyncedLyrics = "[00:01.00] altro brano" },
            new() { Id = 5, TrackName = "Luce bianca", ArtistName = "Altri", AlbumName = "E", Duration = 200, Instrumental = false, PlainLyrics = "x", SyncedLyrics = "[00:01.00] altro artista" },
        ];
        Assert.Equal(3, Lrclib.Best(records, title: "Luce bianca", artist: "Le Onde", duration: 200)?.Id);
        Assert.Null(Lrclib.Best(records, title: "Luce bianca", artist: "Le Onde", duration: 100));
    }

    [Fact]
    public void ResultsWithoutTimesAreNoLyrics()
    {
        Assert.Equal(LyricsResult.None, Lrclib.Result(null, trackDuration: 200));
        Assert.Equal(LyricsResult.None, Lrclib.Result(new LrclibRecord { Id = 1, TrackName = "x", ArtistName = "y", AlbumName = null, Duration = 200, Instrumental = true, PlainLyrics = null, SyncedLyrics = null }, trackDuration: 200));
        Assert.Equal(LyricsResult.None, Lrclib.Result(new LrclibRecord { Id = 1, TrackName = "x", ArtistName = "y", AlbumName = null, Duration = 200, Instrumental = false, PlainLyrics = "solo parole", SyncedLyrics = null }, trackDuration: 200));
        if (Lrclib.Result(new LrclibRecord { Id = 1, TrackName = "x", ArtistName = "y", AlbumName = null, Duration = 200, Instrumental = false, PlainLyrics = null, SyncedLyrics = "[00:01.00] una frase" }, trackDuration: 200) is LyricsResult.Synced(var lyrics))
        {
            Assert.Single(lyrics.Lines);
        }
        else Assert.Fail("dovevano esserci i testi");
    }

    [Fact]
    public void LrclibJSONDecodes()
    {
        var json = """{"id":7,"trackName":"Luce bianca","artistName":"Le Onde","albumName":"Notte","duration":200.0,"instrumental":false,"plainLyrics":"a\nb","syncedLyrics":"[00:01.00] a\n[00:03.00] b"}""";
        var record = JsonSerializer.Deserialize<LrclibRecord>(json, PlayerModels.Json.Options);
        Assert.NotNull(record);
        Assert.True(record.Id == 7 && record.Duration == 200);
        Assert.NotEqual(LyricsResult.None, Lrclib.Result(record, trackDuration: null));
    }

    // Il passo delle righe vicine

    [Fact]
    public void ALineWithFewerSyllablesEndsEarlierThanItsNeighbours()
    {
        // quattro righe ogni quattro secondi: tre piene (dieci sillabe) e una corta (quattro), cantate allo stesso passo.
        // La corta non si stende fino alla riga dopo: finisce prima, e poi c'è il respiro
        var text = """
            [00:00.00] resta ancora qui con me stanotte
            [00:04.00] luce bianca sopra tutti i tetti
            [00:08.00] resta ancora
            [00:12.00] porta via la notte dentro me
            [00:16.00] resta ancora qui con me stanotte
            """;
        var lines = Lrc.Parse(text, trackDuration: 20).Lines;
        double full = lines[1].End - lines[1].Start, @short = lines[2].End - lines[2].Start;
        Assert.True(full > 3.2);
        Assert.True(@short < 2.2);
        // e l'ultima parola della riga corta comincia presto, non a ridosso della riga dopo
        Assert.True(lines[2].Words[1].Start < 9.2);
    }

    [Fact]
    public void ThePaceNeverSlowsALineDown()
    {
        string[] texts = ["resta", "ancora", "un", "poco"];
        foreach (var available in new[] { 0.8, 1.5, 3.0, 8.0, 20.0 })
        {
            var plain = WordTiming.Estimate(texts, start: 10, available: available);
            foreach (var pace in new[] { 0.11, 0.2, 0.3, 0.45 })
            {
                var paced = WordTiming.Estimate(texts, start: 10, available: available, pace: pace);
                Assert.True(paced[paced.Count - 1].End <= plain[plain.Count - 1].End + 1e-9);
                Assert.Equal(10.0, paced[0].Start);
            }
        }
    }

    [Fact]
    public void ThePaceComesFromTheTightLinesNearby()
    {
        // righe piene a 0,2 secondi per sillaba, e una con una pausa lunga dopo
        List<(double Available, double Weight)> lines = [(2.0, 10), (2.0, 10), (9.0, 10), (2.0, 10), (2.2, 10)];
        var pace = WordTiming.Pace(2, lines)!.Value;
        Assert.True(pace >= 0.19 && pace <= 0.23);
        // una riga sola: il suo tempo è tutto quello che si sa
        Assert.Equal(0.45, WordTiming.Pace(0, [(3.0, 6)]));
        Assert.Null(WordTiming.Pace(0, []));
    }

    // Strofe

    [Fact]
    public void StanzasFollowTheSourceOrTheSilences()
    {
        // la fonte dice dove cominciano le strofe (righe vuote nel testo senza tempi)
        var record = new LrclibRecord
        {
            Id = 1, Duration = 40, PlainLyrics = "uno\ndue\n\ntre\nquattro",
            SyncedLyrics = "[00:01.00] uno\n[00:03.00] due\n[00:05.00] tre\n[00:07.00] quattro",
        };
        if (Lrclib.Result(record, trackDuration: 40) is not LyricsResult.Synced(var lyrics)) { Assert.Fail("mancano i testi"); return; }
        Assert.Equal(new[] { 0, 2 }, lyrics.StanzaStarts);
        Assert.Equal(new Range[] { 0..2, 2..4 }, lyrics.Stanzas());
        // senza: un silenzio più lungo del solito apre una strofa
        var silent = Lrc.Parse("[00:01.00] uno due\n[00:03.00] tre quattro\n[00:05.00] cinque sei\n[00:12.00] sette otto\n[00:14.00] nove dieci", trackDuration: 20);
        Assert.Equal(new Range[] { 0..3, 3..5 }, silent.Stanzas());
        // se le righe non tornano col testo senza tempi, non si sa quale è quale
        Assert.Empty(Lrclib.StanzaStarts(plain: "uno\n\ndue", lineCount: 5));
    }
}
