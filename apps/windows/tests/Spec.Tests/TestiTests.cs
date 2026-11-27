// lyrics-lrc.json, lyrics-lyricsfile.json, lyrics-ttml.json, lyrics-timing.json: lettura dei testi e tempi.
using System.Text.Json;
using PlayerCore;

namespace Spec.Tests;

public class TestiTests
{
    const double Tempo = 1e-9;

    /// <summary>Confronta un testo letto con quello scritto dal generatore Swift.</summary>
    internal static void Testo(Differenze d, string caso, JsonElement atteso, Lyrics? trovato)
    {
        if (atteso.Nullo() || trovato is null)
        {
            d.Uguale($"{caso} present", atteso.Nullo(), trovato is null);
            return;
        }
        d.Uguale($"{caso} wordTimingIsReal", atteso.B("wordTimingIsReal"), trovato.WordTimingIsReal);
        d.Elenco($"{caso} stanzaStarts", atteso.Elenco("stanzaStarts").Select(x => x.GetInt32()), trovato.StanzaStarts);
        d.Uguale($"{caso} credit", atteso.SN("credit"), trovato.Credit);
        d.Uguale($"{caso} hasSeveralVoices", atteso.B("hasSeveralVoices"), trovato.HasSeveralVoices);
        var righe = atteso.Elenco("lines").ToList();
        d.Uguale($"{caso} lines", righe.Count, trovato.Lines.Count);
        for (var i = 0; i < Math.Min(righe.Count, trovato.Lines.Count); i++)
        {
            var a = righe[i];
            var t = trovato.Lines[i];
            var r = $"{caso} line {i}";
            d.Vicino($"{r} start", a.D("start"), t.Start, Tempo);
            d.Vicino($"{r} end", a.D("end"), t.End, Tempo);
            d.Uguale($"{r} text", a.S("text"), t.Text);
            d.Vicino($"{r} closed", a.DN("closed"), t.Closed, Tempo);
            d.Uguale($"{r} voice", a.SN("voice"), t.Voice switch { LyricVoice.V1 => "v1", LyricVoice.V2 => "v2", LyricVoice.Group => "group", _ => null });
            Parole(d, r, a.Prendi("words"), t.Words);
            if (a.Ha("background") || t.Background is not null)
            {
                if (!a.Ha("background") || t.Background is null) { d.Uguale($"{r} background", a.Ha("background"), t.Background is not null); continue; }
                var b = a.Prendi("background");
                d.Vicino($"{r} background start", b.D("start"), t.Background.Start, Tempo);
                d.Vicino($"{r} background end", b.D("end"), t.Background.End, Tempo);
                Parole(d, $"{r} background", b.Prendi("words"), t.Background.Words);
            }
        }
    }

    internal static void Parole(Differenze d, string caso, JsonElement attese, IReadOnlyList<TimedWord> trovate)
    {
        var parole = attese.EnumerateArray().ToList();
        d.Uguale($"{caso} words", parole.Count, trovate.Count);
        for (var j = 0; j < Math.Min(parole.Count, trovate.Count); j++)
            Parola(d, $"{caso} word {j}", parole[j], trovate[j]);
    }

    internal static void Parola(Differenze d, string caso, JsonElement a, TimedWord t)
    {
        d.Uguale($"{caso} text", a.S("text"), t.Text);
        d.Vicino($"{caso} start", a.D("start"), t.Start, Tempo);
        d.Vicino($"{caso} duration", a.D("duration"), t.Duration, Tempo);
        var sillabe = a.TryGetProperty("syllables", out var s) ? s.EnumerateArray().ToList() : [];
        d.Uguale($"{caso} syllables", sillabe.Count, t.Syllables.Count);
        for (var k = 0; k < Math.Min(sillabe.Count, t.Syllables.Count); k++)
        {
            d.Uguale($"{caso} syllable {k} text", sillabe[k].S("text"), t.Syllables[k].Text);
            d.Vicino($"{caso} syllable {k} start", sillabe[k].D("start"), t.Syllables[k].Start, Tempo);
            d.Vicino($"{caso} syllable {k} duration", sillabe[k].D("duration"), t.Syllables[k].Duration, Tempo);
        }
    }

    [Fact]
    public void LrcParse()
    {
        var dati = Dati.Leggi("lyrics-lrc.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("parse"))
            Testo(d, c.S("name"), c.Prendi("result"), Lrc.Parse(c.S("text"), c.DN("trackDuration")));
        d.Verifica();
    }

    [Fact]
    public void LrcWordTiming()
    {
        var dati = Dati.Leggi("lyrics-lrc.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("weight"))
            d.Vicino($"weight({c.S("word")})", c.D("weight"), WordTiming.Weight(c.S("word")), Tempo);
        var n = 0;
        foreach (var c in dati.Elenco("estimate"))
            Parole(d, $"estimate {n++}", c.Prendi("words"), WordTiming.Estimate(c.Testi("texts"), c.D("start"), c.D("available"), c.DN("pace")));
        n = 0;
        foreach (var c in dati.Elenco("pace"))
        {
            var righe = c.Elenco("lines").Select(r => (r.D("available"), r.D("weight"))).ToList();
            d.Vicino($"pace {n++}", c.DN("pace"), WordTiming.Pace(c.I("index"), righe), Tempo);
        }
        d.Verifica();
    }

    [Fact]
    public void LyricsFileToLrc()
    {
        var dati = Dati.Leggi("lyrics-lyricsfile.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("cases"))
        {
            var nome = c.S("name");
            var lrc = LyricsFile.ToLrc(c.S("file"), c.B("wordsRequired"));
            d.Uguale($"lrc {nome}", c.SN("lrc"), lrc);
            Testo(d, $"parsed {nome}", c.Prendi("parsed"), lrc is null ? null : Lrc.Parse(lrc));
        }
        d.Verifica();
    }

    [Fact]
    public void TtmlDocument()
    {
        var dati = Dati.Leggi("lyrics-ttml.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("cases"))
        {
            var nome = c.S("name");
            var doc = Ttml.ReadDocument(c.S("ttml"), c.DN("trackDuration"));
            var atteso = c.Prendi("result");
            if (atteso.Nullo() || doc is null) { d.Uguale($"{nome} present", atteso.Nullo(), doc is null); continue; }
            d.Vicino($"{nome} bodyDuration", atteso.DN("bodyDuration"), doc.Duration, Tempo);
            Testo(d, nome, atteso.Prendi("lyrics"), doc.Lyrics);
        }
        d.Verifica();
    }

    [Fact]
    public void Timing()
    {
        var dati = Dati.Leggi("lyrics-timing.json");
        var d = new Differenze();
        d.Uguale("longPause", dati.D("longPause"), Lyrics.LongPause);
        d.Elenco("durationOffsetRange", dati.Numeri("durationOffsetRange"), [DurationOffset.RangeLower, DurationOffset.RangeUpper]);
        foreach (var c in dati.Elenco("offsets"))
            d.Vicino($"offsets({c.I("userMs")}, {c.I("outputLatencyMs")})", c.D("seconds"), new LyricsOffsets(c.I("userMs"), c.I("outputLatencyMs")).Seconds, Tempo);
        foreach (var c in dati.Elenco("durationOffset"))
        {
            var caso = $"guess({c.DN("audioDuration")}, {c.DN("lyricsDuration")})";
            var g = DurationOffset.Guess(c.DN("audioDuration"), c.DN("lyricsDuration"));
            var a = c.Prendi("guess");
            if (a.Nullo() || g is null) { d.Uguale($"{caso} present", a.Nullo(), g is null); continue; }
            d.Uguale($"{caso} offsetMs", a.I("offsetMs"), g.OffsetMs);
            d.Uguale($"{caso} isGuess", a.B("isGuess"), g.IsGuess);
            d.Vicino($"{caso} difference", a.D("difference"), g.Difference, Tempo);
        }
        foreach (var c in dati.Elenco("wordProgress"))
        {
            var w = c.Prendi("word");
            var sillabe = w.TryGetProperty("syllables", out var s)
                ? s.EnumerateArray().Select(x => new TimedSyllable(x.S("text"), x.D("start"), x.D("duration"))).ToList() : null;
            var parola = new TimedWord(w.S("text"), w.D("start"), w.D("duration"), sillabe);
            foreach (var p in c.Elenco("samples"))
                d.Vicino($"progress({parola.Text}, {p.D("time")})", p.D("progress"), parola.Progress(p.D("time")), Tempo);
        }

        // le viste: si ricostruisce lo stesso testo con le funzioni di lettura, poi righe, strofe e indice
        var testi = new Dictionary<string, (Lyrics Testo, double Durata)>
        {
            ["estimated words (LRC)"] = (Lrc.Parse(Campioni.LrcSemplice, 200), 200),
            ["real words (enhanced LRC)"] = (Lrc.Parse(Campioni.LrcParole, 12), 12),
            ["TTML duet"] = (Ttml.Parse(Campioni.TtmlDuetto)!, 190),
        };
        foreach (var v in dati.Elenco("views"))
        {
            var nome = v.S("name");
            var (testo, durata) = testi[nome];
            Testo(d, $"view {nome}", v.Prendi("lyrics"), testo);
            var rows = testo.Rows(v.DN("trackDuration"));
            var attese = v.Elenco("rows").ToList();
            d.Uguale($"view {nome} rows", attese.Count, rows.Count);
            for (var i = 0; i < Math.Min(attese.Count, rows.Count); i++)
            {
                var a = attese[i];
                switch (rows[i])
                {
                    case LyricRow.Line l:
                        d.Uguale($"view {nome} row {i} kind", a.S("kind"), "line");
                        d.Vicino($"view {nome} row {i} start", a.D("start"), l.Value.Start, Tempo);
                        d.Uguale($"view {nome} row {i} text", a.SN("text"), l.Value.Text);
                        break;
                    case LyricRow.Pause p:
                        d.Uguale($"view {nome} row {i} kind", a.S("kind"), "pause");
                        d.Vicino($"view {nome} row {i} start", a.D("start"), p.Start, Tempo);
                        d.Vicino($"view {nome} row {i} end", a.DN("end"), p.End, Tempo);
                        break;
                }
            }
            static IEnumerable<string> Intervalli(IEnumerable<Range> r) => r.Select(x => $"{x.Start.Value}..{x.End.Value}");
            static IEnumerable<string> Coppie(JsonElement e) => e.EnumerateArray().Select(x => $"{x[0].GetInt32()}..{x[1].GetInt32()}");
            d.Elenco($"view {nome} stanzas", Coppie(v.Prendi("stanzas")), Intervalli(testo.Stanzas()));
            d.Elenco($"view {nome} stanzas max 2", Coppie(v.Prendi("stanzasMax2Lines")), Intervalli(testo.Stanzas(2, 30)));
            foreach (var x in v.Elenco("index"))
                d.Uguale($"view {nome} index at {x.D("time")}", x.I("row"), Lyrics.Index(rows, x.D("time")));
        }

        var duetto = Ttml.Parse(Campioni.TtmlDuetto)!;
        foreach (var o in dati.Elenco("clock"))
        {
            var offsets = new LyricsOffsets(o.I("userMs"), o.I("outputLatencyMs"));
            var orologio = new LyricsClock(duetto, 190);
            var nome = $"clock {offsets.UserMs}/{offsets.OutputLatencyMs}";
            d.Vicino($"{nome} lead", o.D("lead"), orologio.Lead, Tempo);
            foreach (var s in o.Elenco("states"))
            {
                var p = s.D("position");
                var stato = orologio.StateAt(p, offsets);
                var c = $"{nome} at {p}";
                d.Uguale($"{c} line", s.I("line"), stato.Line);
                d.Uguale($"{c} word", s.I("word"), stato.Word);
                d.Vicino($"{c} wordProgress", s.D("wordProgress"), stato.WordProgress, Tempo);
                d.Uguale($"{c} row", s.I("row"), stato.Row);
                d.Uguale($"{c} backgroundWord", s.I("backgroundWord"), stato.BackgroundWord);
                d.Vicino($"{c} backgroundProgress", s.D("backgroundProgress"), stato.BackgroundProgress, Tempo);
                d.Vicino($"{c} nextChange", s.DN("nextChange"), stato.NextChange, Tempo);
                d.Elenco($"{c} activeLines", s.Elenco("activeLines").Select(x => x.GetInt32()), orologio.ActiveLines(p, offsets));
            }
        }
        d.Verifica();
    }
}

/// <summary>I testi inventati del generatore, presi dai file stessi (così non si riscrivono a mano).</summary>
static class Campioni
{
    static readonly JsonElement Lrc = Dati.Leggi("lyrics-lrc.json");
    static readonly JsonElement File = Dati.Leggi("lyrics-ttml.json");

    static string Da(JsonElement dati, string sezione, string campo, string nome) =>
        dati.Elenco(sezione).First(c => c.S("name") == nome).S(campo);

    public static string LrcSemplice => Da(Lrc, "parse", "text", "tags, blank timed line closes the phrase");
    public static string LrcParole => Da(Lrc, "parse", "text", "word timed (enhanced LRC)");
    public static string TtmlDuetto => Da(File, "cases", "ttml", "same, with a playback duration");
}
