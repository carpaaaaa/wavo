// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/TTMLTests.swift.
namespace PlayerCore.Tests;

public class TtmlTests
{
    /// <summary>Testi inventati, nella forma dei file veri: un duetto, un coro, parole divise in sillabe, due strofe.</summary>
    internal const string DuetTtml = """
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
        """;

    [Fact]
    public void TimeFormats()
    {
        Assert.Equal(62.5, Ttml.Seconds("01:02.500"));
        Assert.Equal(3662.5, Ttml.Seconds("1:01:02.5"));
        Assert.Equal(12.345, Ttml.Seconds("12.345"));
        Assert.Equal(12.3, Ttml.Seconds("12.3s"));
        Assert.Equal(0.5, Ttml.Seconds("500ms"));
        Assert.Equal(120.0, Ttml.Seconds("2m"));
        Assert.Equal(3600.0, Ttml.Seconds("1h"));
        Assert.Equal(7.0, Ttml.Seconds("7"));
        Assert.Null(Ttml.Seconds(""));
        Assert.Null(Ttml.Seconds("presto"));
        Assert.Null(Ttml.Seconds("1:2:3:4"));
        Assert.Null(Ttml.Seconds("-3"));
    }

    [Fact]
    public void SyllablesBecomeOneWordAndKeepTheirTimes()
    {
        var lyrics = Ttml.Parse(DuetTtml);
        Assert.NotNull(lyrics);
        Assert.True(lyrics.WordTimingIsReal);
        Assert.Equal(4, lyrics.Lines.Count);
        var first = lyrics.Lines[0];
        Assert.Equal(new[] { "Resta", "ancora", "un", "minuto" }, first.Words.Select(w => w.Text));
        // «Res» + «ta»: una parola sola, dalla prima sillaba alla fine dell'ultima
        Assert.Equal(1.2, first.Words[0].Start);
        Assert.Equal(1.65, first.Words[0].End, 1e-9);
        Assert.Equal(new[] { "Res", "ta" }, first.Words[0].Syllables.Select(s => s.Text));
        Assert.Equal(new[] { 1.2, 1.4 }, first.Words[0].Syllables.Select(s => s.Start));
        Assert.Equal(1.65, first.Words[0].Syllables[1].End, 1e-9);
        // una parola intera non porta sillabe
        Assert.Empty(first.Words[1].Syllables);
        Assert.Equal(1.2, first.Start);
        Assert.Equal(3.6, first.End, 1e-9);
        // anche con le lettere accentate
        Assert.Equal(new[] { "la", "città", "si", "spegne" }, lyrics.Lines[1].Words.Select(w => w.Text));
        Assert.Equal(2, lyrics.Lines[1].Words[1].Syllables.Count);
    }

    [Fact]
    public void ADuetSaysWhoSings()
    {
        var lyrics = Ttml.Parse(DuetTtml);
        Assert.NotNull(lyrics);
        Assert.Equal(new LyricVoice?[] { LyricVoice.V1, LyricVoice.V2, LyricVoice.Group, LyricVoice.V1 }, lyrics.Lines.Select(l => l.Voice));
        Assert.True(lyrics.HasSeveralVoices);
    }

    [Fact]
    public void BackgroundVocalsAreASeparateTimedLine()
    {
        var lyrics = Ttml.Parse(DuetTtml);
        Assert.NotNull(lyrics);
        var line = lyrics.Lines[1];
        // i cori non finiscono fra le parole della voce principale
        Assert.Equal("la città si spegne", line.Text);
        Assert.Equal(7.0, line.End, 1e-9);
        var background = line.Background;
        Assert.NotNull(background);
        Assert.Equal(new[] { "(piano,", "piano)" }, background.Words.Select(w => w.Text));
        Assert.Equal(new[] { "(pia", "no," }, background.Words[0].Syllables.Select(s => s.Text));
        Assert.Equal(7.1, background.Start);
        Assert.Equal(8.2, background.End, 1e-9);
        Assert.Null(lyrics.Lines[0].Background);
    }

    [Fact]
    public void APieceWithSeveralWordsSharesItsTime()
    {
        var lyrics = Ttml.Parse(DuetTtml);
        Assert.NotNull(lyrics);
        var words = lyrics.Lines[2].Words;
        Assert.Equal(new[] { "Luce", "bianca", "sopra", "i", "tetti" }, words.Select(w => w.Text));
        Assert.Equal(21.0, words[2].Start);
        Assert.Equal(22.0, words[4].End, 1e-9);
        // «sopra» pesa più di «i»
        Assert.True(words[2].Duration > words[3].Duration);
    }

    [Fact]
    public void TranslationsAreNotSung()
    {
        var lyrics = Ttml.Parse(DuetTtml);
        Assert.NotNull(lyrics);
        // la traduzione in mezzo alla riga si salta, e quella nell'intestazione non diventa una riga
        Assert.Equal(new[] { "oh", "sì" }, lyrics.Lines[3].Words.Select(w => w.Text));
        Assert.Equal(22.5, lyrics.Lines[3].Words[0].Start);
        Assert.Equal(23.0, lyrics.Lines[3].Words[1].Start);
        Assert.DoesNotContain(lyrics.Lines, l => l.Text.Contains("Stay", StringComparison.Ordinal));
    }

    [Fact]
    public void DivsAreStanzas()
    {
        var document = Ttml.ReadDocument(DuetTtml);
        Assert.NotNull(document);
        Assert.Equal(new[] { 0, 2 }, document.Lyrics.StanzaStarts);
        Assert.Equal(new Range[] { 0..2, 2..4 }, document.Lyrics.Stanzas());
        Assert.Equal(125.0, document.Duration);
    }

    [Fact]
    public void LineOnlyFilesGetEstimatedWords()
    {
        var text = """
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
            <p begin="00:01.20" end="00:04.70">Resta ancora un minuto qui</p>
            <p begin="00:04.70" end="00:08.20">la città si <span>spegne</span> piano</p>
            <p begin="00:19.60" end="00:23.00">Luce bianca sopra i tetti</p>
            </div></body></tt>
            """;
        var lyrics = Ttml.Parse(text, trackDuration: 30);
        Assert.NotNull(lyrics);
        Assert.False(lyrics.WordTimingIsReal);
        Assert.Equal(new[] { "Resta ancora un minuto qui", "la città si spegne piano", "Luce bianca sopra i tetti" }, lyrics.Lines.Select(l => l.Text));
        Assert.Equal(new[] { 1.2, 4.7, 19.6 }, lyrics.Lines.Select(l => l.Start));
        Assert.Empty(lyrics.StanzaStarts);
        for (var i = 0; i < lyrics.Lines.Count; i++)
        {
            var line = lyrics.Lines[i];
            var next = i + 1 < lyrics.Lines.Count ? lyrics.Lines[i + 1].Start : 30;
            Assert.Equal(line.Start, line.Words.FirstOrDefault()?.Start);
            Assert.True(line.End <= next);
            Assert.True(line.Words.All(w => w.Duration > 0.05));
        }
        // la seconda riga dice dove finisce (8,2) e dopo c'è silenzio: la frase si chiude lì, non a 19,6
        Assert.Equal(8.2, lyrics.Lines[1].Closed);
        Assert.True(lyrics.Lines[1].End <= 8.2);
        // la prima finisce dove comincia la seconda: non dice niente di più
        Assert.Null(lyrics.Lines[0].Closed);
        // e la pausa lunga diventa una riga, come per un LRC
        var rows = lyrics.Rows(trackDuration: 30);
        Assert.Contains(rows, r => r is LyricRow.Pause);
    }

    [Fact]
    public void ItGivesTheSameLinesAsTheSameSongInLRC()
    {
        // lo stesso testo riga per riga, in TTML e in LRC: stesse parole stimate
        var ttml = """
            <tt xmlns="http://www.w3.org/ns/ttml"><body>
            <p begin="1.2s" end="4.7s">Resta ancora un minuto qui</p>
            <p begin="4.7s" end="19.6s">la città si spegne piano</p>
            <p begin="19.6s" end="30s">Luce bianca sopra i tetti</p>
            </body></tt>
            """;
        var lrc = "[00:01.20] Resta ancora un minuto qui\n[00:04.70] la città si spegne piano\n[00:19.60] Luce bianca sopra i tetti";
        Lyrics? a = Ttml.Parse(ttml, trackDuration: 30), b = Lrc.Parse(lrc, trackDuration: 30);
        Assert.NotNull(a);
        Assert.Equal(b.Lines.Count, a.Lines.Count);
        foreach (var (x, y) in a.Lines.Zip(b.Lines))
        {
            Assert.Equal(y.Words.Select(w => w.Text), x.Words.Select(w => w.Text));
            Assert.True(x.Words.Zip(y.Words).All(p => Math.Abs(p.First.Start - p.Second.Start) < 1e-9 && Math.Abs(p.First.Duration - p.Second.Duration) < 1e-9));
        }
    }

    [Fact]
    public void SpacesInsideThePiecesAlsoSeparateWords()
    {
        // c'è chi mette lo spazio dentro il pezzo invece che fra i pezzi
        var text = """
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1" end="4"><span begin="1" end="1.5">Res</span><span begin="1.5" end="2">ta </span><span begin="2" end="3">qui</span><span begin="3" end="4"> ora</span></p></div></body></tt>
            """;
        var lyrics = Ttml.Parse(text);
        Assert.NotNull(lyrics);
        Assert.Equal(new[] { "Resta", "qui", "ora" }, lyrics.Lines[0].Words.Select(w => w.Text));
        Assert.Equal(new[] { 1.0, 2.0, 3.0 }, lyrics.Lines[0].Words.Select(w => w.Start));
    }

    [Fact]
    public void EntitiesAndApostrophesStayInsideTheirWord()
    {
        // il lettore XML consegna «Don», «'» e «t» in tre volte: devono restare una parola sola
        var text = """
            <tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="1" end="4"><span begin="1" end="2">Don&apos;t</span> <span begin="2" end="3">sto</span><span begin="3" end="3.5">p,</span> <span begin="3.5" end="4">R&amp;B</span></p></body></tt>
            """;
        var lyrics = Ttml.Parse(text);
        Assert.NotNull(lyrics);
        Assert.Equal(new[] { "Don't", "stop,", "R&B" }, lyrics.Lines[0].Words.Select(w => w.Text));
        Assert.Equal(new[] { "sto", "p," }, lyrics.Lines[0].Words[1].Syllables.Select(s => s.Text));
    }

    [Fact]
    public void APieceWithoutAnEndStopsAtTheNext()
    {
        var text = """
            <tt xmlns="http://www.w3.org/ns/ttml"><body><p begin="1" end="4"><span begin="1">uno</span> <span begin="2">due</span></p></body></tt>
            """;
        var lyrics = Ttml.Parse(text);
        Assert.NotNull(lyrics);
        Assert.Equal(new[] { 2.0, 4.0 }, lyrics.Lines[0].Words.Select(w => w.End));
    }

    [Fact]
    public void BrokenFilesGiveNothing()
    {
        Assert.Null(Ttml.Parse("non è xml"));
        Assert.Null(Ttml.Parse("<tt><body><p begin=\"1\" end=\"2\">tagliato a met"));
        Assert.Null(Ttml.Parse("<tt xmlns=\"http://www.w3.org/ns/ttml\"><body></body></tt>"));
        // righe senza nessun tempo non servono
        Assert.Null(Ttml.Parse("<tt><body><p>senza tempo</p></body></tt>"));
    }
}
