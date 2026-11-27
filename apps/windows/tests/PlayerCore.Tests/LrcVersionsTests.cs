// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/LRCVersionsTests.swift.
namespace PlayerCore.Tests;

// Testi inventati, come negli altri test: nessun testo di canzoni vere.

public class LrcVersionsTests
{
    static List<(double Time, string Text)> Song(int count = 36) => Invented.Song(count);
    static double Jitter(int i, int seed, double amount) => Invented.Jitter(i, seed, amount);
    static string LrcText(IEnumerable<(double Time, string Text)> lines) => Invented.Lrc(lines);
    static LrclibRecord Record(int id, IEnumerable<(double Time, string Text)> lines, double duration = 125) => Invented.Record(id, lines, duration);
    static List<(double Time, string Text)> Other(int seed, double amount = 0.2, double shift = 0) => Invented.Other(seed, amount, shift);
    static List<(double Time, string Text)> Broken() => Invented.Broken();

    const string WordFile = """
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
        """;

    [Fact]
    public void VersionsGroupCopies()
    {
        var copy = Song();
        copy = copy.Select((l, i) => (l.Time + Jitter(i, 9, 0.03), l.Text)).ToList();
        var withBlank = LrcText(Song());
        withBlank += "\n[02:00.00] ";
        LrclibRecord[] list = [Record(1, Song()), Record(2, copy), new LrclibRecord { Id = 3, Duration = 125, SyncedLyrics = withBlank }, Record(4, Other(5))];
        var fams = LrcVersions.Families(list);
        Assert.Equal(2, fams.Count);
        Assert.Equal(3, fams[0].Copies);
    }

    [Fact]
    public void VersionsReplaceABrokenOneEvenIfMostCopied()
    {
        // la rotta ha sei copie, le due giuste una sola ciascuna: contano le sincronizzazioni, non le copie
        var copies = Enumerable.Range(10, 5).Select(i => Record(i, Broken()));
        var picked = LrcVersions.Pick(primary: Record(1, Broken()), among: copies.Concat([Record(20, Other(1)), Record(21, Other(2))]));
        Assert.True(picked?.Id == 20 || picked?.Id == 21);
    }

    [Fact]
    public void VersionsKeepAGoodOne()
    {
        var picked = LrcVersions.Pick(primary: Record(1, Other(7, amount: 0.15)), among: [Record(20, Other(1)), Record(21, Other(2)), Record(22, Broken())]);
        Assert.Equal(1, picked?.Id);
    }

    [Fact]
    public void VersionsIgnoreAnotherEdition()
    {
        // le altre sono un'altra edizione (intro più lunga di 8,46 s): non votano, anche se la data ha qualche difetto
        var picked = LrcVersions.Pick(primary: Record(1, Broken()), among: [Record(20, Other(1, shift: 8.46)), Record(21, Other(2, shift: 8.46))]);
        Assert.Equal(1, picked?.Id);
    }

    [Fact]
    public void VersionsKeepTheOnlyOne()
    {
        Assert.Equal(1, LrcVersions.Pick(primary: Record(1, Broken()), among: [])?.Id);
        Assert.Null(LrcVersions.Pick(primary: null, among: [Record(2, Song())]));
    }

    [Fact]
    public void VersionsRepairLinesButKeepThePlaceInTheSong()
    {
        // la sana sta tutta 0,3 s dopo: prende il posto della rotta riga per riga, ma resta dove stava la rotta
        var picked = LrcVersions.Pick(primary: Record(1, Broken()), among: [Record(20, Other(1, amount: 0.05, shift: 0.3)), Record(21, Other(2, amount: 0.05, shift: 0.3))]);
        var lines = Lrc.Parse(picked?.SyncedLyrics ?? "").Lines;
        var truth = Song();
        Assert.Equal(truth.Count, lines.Count);
        // le righe spostate della rotta sono tornate al loro posto, e nessuna è finita 0,3 s dopo
        Assert.True(lines.Zip(truth).All(p => Math.Abs(p.First.Start - p.Second.Time) < 0.12));
    }

    [Fact]
    public void ShiftedMovesEveryTime()
    {
        Assert.Equal("[00:00.50] a <00:01.00>b\n[00:59.75] c", LrcVersions.Shifted("[00:01.00] a <00:01.50>b\n[01:00.25] c", -0.5));
        Assert.Equal("[00:00.00] a", LrcVersions.Shifted("[00:00.20] a", -0.5));
    }

    [Fact]
    public void VersionsSpotLinesThatCannotBeSung()
    {
        var rows = LrcVersions.Rows("[00:10.00] corro dietro alle tue scarpe nella sera\n[00:10.40] la città si spegne\n[00:14.00] fine");
        Assert.Equal(1, LrcVersions.Impossible(rows));
        // le righe a tempo con le parole <mm:ss.xx> si leggono senza i tempi dentro
        Assert.Equal("lucebianca", LrcVersions.Rows("[00:01.00] <00:01.00>luce <00:01.40>bianca")[0].Key);
    }

    [Fact]
    public void VersionsChorusPairsWithItsOwnRepeat()
    {
        // la seconda versione non ha il primo ritornello: il secondo non deve appaiarsi col primo
        var a = LrcVersions.Rows(LrcText(Song()));
        var b = LrcVersions.Rows(LrcText(Song().Skip(1)));
        var pairs = LrcVersions.Match(a, b);
        Assert.True(pairs.All(p => Math.Abs(a[p.A].Time - b[p.B].Time) < 0.01));
    }

    [Fact]
    public void LrclibSearchesTheFirstArtistToo()
    {
        Assert.Equal("Duckwrth", Lrclib.FirstArtist("Duckwrth & Shaboozey"));
        Assert.Equal("Carl Brave", Lrclib.FirstArtist("Carl Brave x Franco126"));
        Assert.Equal("Hugel", Lrclib.FirstArtist("Hugel feat. Taio Cruz"));
        Assert.Equal("Coez", Lrclib.FirstArtist("Coez"));
        Assert.Single(Lrclib.SearchUrls(title: "Luce bianca", artist: "Le Onde"));
        var urls = Lrclib.SearchUrls(title: "Luce bianca", artist: "Le Onde & Gli Altri");
        Assert.Equal(2, urls.Count);
        Assert.True(urls[1].AbsoluteUri.Contains("artist_name=Le%20Onde", StringComparison.Ordinal) && !urls[1].AbsoluteUri.Contains("Altri", StringComparison.Ordinal));
    }

    [Fact]
    public void LyricsFileGivesRealWordTimes()
    {
        var lrc = LyricsFile.ToLrc(WordFile);
        Assert.NotNull(lrc);
        var lyrics = Lrc.Parse(lrc, trackDuration: 125);
        Assert.True(lyrics.WordTimingIsReal);
        Assert.Equal(2, lyrics.Lines.Count);
        Assert.Equal(new[] { "Resta", "ancora", "un", "minuto", "qui" }, lyrics.Lines[0].Words.Select(w => w.Text));
        Assert.True(lyrics.Lines[0].Words.Select(w => w.Start).Zip([1.2, 1.65, 2.3, 2.5, 3.1]).All(p => Math.Abs(p.First - p.Second) < 0.006));
        // la frase finisce dove lo dice il file, non alla riga dopo
        Assert.Equal(3.6, lyrics.Lines[0].Closed ?? 0, 0.006);
        Assert.Equal(3.6, lyrics.Lines[0].Words[^1].End, 0.006);
        Assert.Equal(new[] { "Don't", "stop" }, lyrics.Lines[1].Words.Select(w => w.Text));
    }

    [Fact]
    public void LyricsFileWithoutWordsIsNotUsed()
    {
        Assert.Null(LyricsFile.ToLrc("version: '1.0'\nlines:\n- text: Luce bianca\n  start_ms: 1000\n  end_ms: 2000\nplain: |\n  Luce bianca"));
    }

    [Fact]
    public void ChooseStartsFromRealWordTimes()
    {
        var exact = Record(1, Song());
        exact = exact with { Lyricsfile = null };
        var worded = Record(30, Other(3, amount: 0.05));
        worded = worded with { Lyricsfile = WordFile };
        var picked = LrcVersions.Choose(primary: exact, others: [worded, Record(20, Other(1)), Record(21, Other(2))], duration: 125);
        Assert.Equal(30, picked?.Id);
        Assert.True(picked?.SyncedLyrics?.Contains("<00:01.65>ancora", StringComparison.Ordinal) == true);
        // un file delle parole rotto non si usa, e non sposta niente: resta la versione data
        var brokenWords = Record(31, Broken());
        brokenWords = brokenWords with { Lyricsfile = Invented.WordFile(Broken()) };
        Assert.Equal(1, LrcVersions.Choose(primary: exact, others: [brokenWords, Record(20, Other(1)), Record(21, Other(2))], duration: 125)?.Id);
        // un brano con le parole a tempo ma di un'altra durata (un'altra edizione) non si usa
        worded = worded with { Duration = 140 };
        Assert.Equal(1, LrcVersions.Choose(primary: exact, others: [worded], duration: 125)?.Id);
    }
}

// Il file delle parole nelle sue due impaginazioni

public class LyricsFileLayoutTests
{
    /// <summary>
    /// La stessa cosa impaginata come fanno altri: tutto due spazi più a destra, le parole due spazi più in là di
    /// <c>words:</c>, le parole lunghe divise in sillabe (senza spazio in coda), un metadato dopo <c>lines:</c> che non è una riga.
    /// </summary>
    const string IndentedFile = """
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
        """;

    [Fact]
    public void TheIndentedLayoutGivesWordsWithSyllablesJoined()
    {
        var lrc = LyricsFile.ToLrc(IndentedFile);
        Assert.NotNull(lrc);
        var lyrics = Lrc.Parse(lrc, trackDuration: 125);
        Assert.True(lyrics.WordTimingIsReal);
        Assert.Equal(2, lyrics.Lines.Count);
        // «Res» + «ta» sono una parola sola, che parte dalla prima sillaba
        Assert.Equal(new[] { "Resta", "ancora", "un", "minuto" }, lyrics.Lines[0].Words.Select(w => w.Text));
        Assert.True(lyrics.Lines[0].Words.Select(w => w.Start).Zip([1.2, 1.65, 2.3, 2.5]).All(p => Math.Abs(p.First - p.Second) < 0.006));
        // la frase finisce dove lo dice il file, non alla riga dopo
        Assert.Equal(3.6, lyrics.Lines[0].Closed ?? 0, 0.006);
        Assert.Equal(new[] { "Don't", "stop" }, lyrics.Lines[1].Words.Select(w => w.Text));
    }

    [Fact]
    public void TheLastPartOfALineIsAWordEvenWithoutASpace()
    {
        // «minuto» chiude la riga senza spazio: non si attacca a «Don't» della riga dopo
        var lrc = LyricsFile.ToLrc(IndentedFile);
        Assert.NotNull(lrc);
        Assert.Contains(">minuto\n", lrc, StringComparison.Ordinal);
    }

    [Fact]
    public void ALineOnlyFileIsUsedOnlyWhenAsked()
    {
        var lines = """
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
            """;
        Assert.Null(LyricsFile.ToLrc(lines));
        var lrc = LyricsFile.ToLrc(lines, wordsRequired: false);
        Assert.True(lrc?.StartsWith("[00:01.00] Luce bianca sopra i tetti", StringComparison.Ordinal) == true);
        Assert.Null(LyricsFile.ToLrc("version: '1.0'\nlines:\n", wordsRequired: false));
    }

    [Fact]
    public void TheTwoLayoutsReadTheSame()
    {
        // parole allo stesso rientro di `words:`, `plain:` dopo le righe: stesso risultato
        var flat = """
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
            """;
        Assert.Equal(LyricsFile.ToLrc(IndentedFile), LyricsFile.ToLrc(flat));
    }
}
