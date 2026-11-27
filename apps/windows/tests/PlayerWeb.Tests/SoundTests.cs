// Traduzione di Packages/PlayerWeb/Tests/PlayerWebTests/SoundTests.swift.
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using PlayerWeb;

namespace PlayerWeb.Tests;

public class FadeTests
{
    [Fact]
    public void PotenzaCostanteNellIncrocio()
    {
        for (var step = 0; step <= 100; step++)
        {
            var p = step / 100.0;
            var outGain = FadeCurve.EqualPower.Gain(1, 0, p);
            var inGain = FadeCurve.EqualPower.Gain(0, 1, p);
            // i due quadrati fanno sempre uno: il volume insieme non scende a metà dissolvenza
            Assert.True(Math.Abs(outGain * outGain + inGain * inGain - 1) < 1e-12);
            Assert.True(Math.Abs(outGain - Math.Cos(p * Math.PI / 2)) < 1e-12);
            Assert.True(Math.Abs(inGain - Math.Sin(p * Math.PI / 2)) < 1e-12);
        }
        Assert.True(Math.Abs(FadeCurve.EqualPower.Gain(0, 1, 0.5) - Math.Sqrt(0.5)) < 1e-12);
    }

    [Fact]
    public void EstremiEValoriFuoriScala()
    {
        foreach (var curve in FadeCurves.All)
        {
            Assert.Equal(0.3, curve.Gain(0.3, 0.9, 0));
            Assert.True(Math.Abs(curve.Gain(0.3, 0.9, 1) - 0.9) < 1e-12);
            Assert.Equal(1, curve.Gain(1, 0, -4));
            Assert.True(Math.Abs(curve.Gain(1, 0, 9)) < 1e-12);
            Assert.True(Math.Abs(curve.Gain(1, 0, double.NaN)) < 1e-12);
            // sempre fra i due capi, e sempre nello stesso verso
            var last = 0.3;
            for (var step = 1; step <= 50; step++)
            {
                var g = curve.Gain(0.3, 0.9, step / 50.0);
                Assert.True(g >= last - 1e-12 && g <= 0.9 + 1e-12);
                last = g;
            }
        }
        Assert.Equal(0.5, FadeCurve.Linear.Gain(0, 1, 0.5));
        Assert.Equal(0.8, FadeCurve.Linear.Gain(1, 0.2, 0.25));
    }

    [Fact]
    public void LaDissolvenzaCamminaSoloQuandoGlieloSiDice()
    {
        var ramp = new GainRamp(1, 0, 4, FadeCurve.EqualPower);
        Assert.Equal(1, ramp.Value);
        Assert.False(ramp.IsDone);
        Assert.True(Math.Abs(ramp.Advance(2) - Math.Cos(Math.PI / 4)) < 1e-12);
        // una pausa: il tempo non passa, il valore resta
        Assert.True(Math.Abs(ramp.Advance(0) - Math.Cos(Math.PI / 4)) < 1e-12);
        Assert.True(Math.Abs(ramp.Advance(-3) - Math.Cos(Math.PI / 4)) < 1e-12);
        Assert.True(Math.Abs(ramp.Advance(5)) < 1e-12);
        Assert.True(ramp.IsDone);
        Assert.Equal(1, ramp.Progress);

        var instant = new GainRamp(0.2, 2, 0, FadeCurve.Linear);
        Assert.True(instant.IsDone);
        // il traguardo è tenuto fra zero e uno
        Assert.Equal(1, instant.Advance(1));
    }
}

public class SoundSettingsTests
{
    [Fact]
    public void IlMessaggioPerLaPagina()
    {
        var settings = new WebSoundSettings { NormalizationGainDb = -3.5 };
        Assert.Equal("""{"eq":false,"gains":[0,0,0,0,0,0,0,0,0,0],"limiter":true,"mono":false,"normalizationGainDB":-3.5,"preampDB":0}""",
            settings.Message.Json());

        settings = settings with
        {
            EqEnabled = true, Gains = [5, 4.5, 3.5, 2, 0.5, 0, 0, 0, 0, 0], PreampDb = -1, Mono = true, LimiterEnabled = false,
        };
        var message = settings.Message;
        Assert.True(message.Eq && message.Mono && !message.Limiter);
        Assert.Equal([5, 4.5, 3.5, 2, 0.5, 0, 0, 0, 0, 0], message.Gains);
        // il preamplificatore che va alla pagina è quello a mano più quello automatico
        Assert.True(Math.Abs(message.PreampDb - (-1 + settings.AutoPreampDb)) < 1e-12);
        Assert.True(settings.AutoPreampDb < -5 && settings.AutoPreampDb > -9);
        var decoded = JsonSerializer.Deserialize<WebSoundMessage>(message.Json(), PlayerModels.Json.Options);
        Assert.Equal(message, decoded);
    }

    [Fact]
    public void GuadagniSempreDieciESempreNelLimite()
    {
        var settings = new WebSoundSettings { EqEnabled = true, Gains = [40, -40, double.NaN, 3] };
        Assert.Equal([12, -12, 0, 3, 0, 0, 0, 0, 0, 0], settings.ClampedGains);
        settings = settings with { Gains = Enumerable.Repeat(1.0, 14).ToArray() };
        Assert.Equal(10, settings.ClampedGains.Length);
        settings = settings with { NormalizationGainDb = double.PositiveInfinity };
        Assert.Equal(0, settings.Message.NormalizationGainDb);
        // equalizzatore spento: niente preamplificatore, né a mano né automatico
        settings = settings with { EqEnabled = false, PreampDb = -6 };
        Assert.Equal(0, settings.Message.PreampDb);
        Assert.Equal(0, settings.AutoPreampDb);
    }

    [Fact]
    public void LeFormuleSonoQuelleDiWebAudio()
    {
        // una campana a 1 kHz, +12 dB, Q 1,414 a 48 kHz: i numeri che dà il filtro di WebKit per la stessa banda
        var gains = new double[10];
        gains[5] = 12;
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(gains, 1000) - 12.0) < 1e-6);
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(gains, 100) - 0.08154921) < 1e-4);
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(gains, 8000) - 0.10568467) < 1e-4);
        // gli scaffali: pieni dalla loro parte, metà guadagno alla frequenza di taglio, niente dall'altra
        var low = new double[10]; low[0] = 6;
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(low, 5) - 6) < 0.1);
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(low, 31.25) - 3) < 0.05);
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(low, 4000)) < 0.01);
        var high = new double[10]; high[9] = -6;
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(high, 23_000) + 6) < 0.3);
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(high, 16_000) + 3) < 0.05);
        Assert.True(Math.Abs(WebEqualizer.ResponseDb(high, 100)) < 0.01);
    }

    [Fact]
    public void IlPreamplificatoreAutomaticoToglieIlPicco()
    {
        Assert.Equal(0, WebEqualizer.AutoPreampDb(new double[10]));
        // solo tagli: non c'è niente da togliere
        Assert.Equal(0, WebEqualizer.AutoPreampDb([-4, -3.5, -2.5, -1.5, -0.5, 0, 0, 0, 0, 0]));
        var one = new double[10]; one[5] = 12;
        Assert.True(Math.Abs(WebEqualizer.AutoPreampDb(one) + 12) < 0.05);
        // bande vicine alzate insieme si sommano: il picco supera il guadagno più alto
        double[] dance = [4, 5.5, 4, 0, 1.5, 3, 4, 3.5, 3, 0];
        var peak = WebEqualizer.PeakDb(dance);
        Assert.True(peak > 5.5);
        Assert.True(Math.Abs(WebEqualizer.AutoPreampDb(dance) + peak) < 1e-12);
    }

    static string SpecPath([CallerFilePath] string here = "") =>
        Path.GetFullPath(Path.Combine(Path.GetDirectoryName(here)!, "../../../../spec/eq-presets.json"));

    [Fact]
    public void LeBandeSonoQuelleDellaSpecifica()
    {
        Assert.Equal([31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000], WebEqualizer.Frequencies);
        Assert.Equal(1.414, WebEqualizer.Q);
        // il file condiviso sta fuori dal progetto: se c'è, deve dire le stesse cose, per ogni curva
        var spec = SpecPath();
        if (!File.Exists(spec)) return;
        using var doc = JsonDocument.Parse(File.ReadAllText(spec));
        var root = doc.RootElement;
        Assert.Equal(WebEqualizer.Frequencies, root.GetProperty("bande_hz").EnumerateArray().Select(x => x.GetDouble()));
        Assert.Equal(WebEqualizer.LimitDb, root.GetProperty("limite_db").GetDouble());
        var presets = root.GetProperty("preset").EnumerateArray().ToList();
        Assert.True(presets.Count >= 20);
        foreach (var preset in presets)
        {
            var gains = preset.GetProperty("db").EnumerateArray().Select(x => x.GetDouble()).ToArray();
            Assert.Equal(10, gains.Length);
            var settings = new WebSoundSettings { EqEnabled = true, Gains = gains };
            Assert.Equal(gains, settings.ClampedGains);
            // dopo il preamplificatore automatico la curva non supera mai zero dB
            Assert.True(WebEqualizer.PeakDb(gains) + settings.AutoPreampDb <= 1e-9);
            Assert.True(settings.AutoPreampDb <= 0 && settings.AutoPreampDb > -13);
        }
    }

    [Fact]
    public void GliScriptSonoNelPacchetto()
    {
        var sound = WebScripts.Resource("sound");
        Assert.Contains("[31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]", sound);
        Assert.Contains("Q = 1.414", sound);
        Assert.Contains("createDynamicsCompressor", sound);
        Assert.Contains("setTargetAtTime", sound);
        Assert.Contains("messageHandlers.deck", WebScripts.Resource("deck"));
        Assert.Contains("HTMLMediaElement.prototype", WebScripts.Resource("guard"));
        Assert.Equal("\"a\\\"b\\n<\\/script>\"", WebScripts.Literal("a\"b\n</script>"));
    }
}

public class PositionTests
{
    [Fact]
    public void FraUnAggiornamentoELAltroSiCalcola()
    {
        var playing = new WebPosition(10, 200, 1, 500);
        Assert.Equal(10.25, playing.PositionAt(500.25));
        Assert.Equal(10, playing.PositionAt(499));
        // senza notizie da più di due secondi non si inventa oltre
        Assert.Equal(12, playing.PositionAt(530));
        var paused = new WebPosition(10, 200, 0, 500);
        Assert.Equal(10, paused.PositionAt(600));
        var nearEnd = new WebPosition(199.5, 200, 1, 500);
        Assert.Equal(200, nearEnd.PositionAt(501));
        var fast = new WebPosition(0, 0, 2, 500);
        Assert.Equal(1, fast.PositionAt(500.5));
    }

    [Fact]
    public void IlTimbroToglieIlViaggioDelMessaggio()
    {
        var now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
        // partito otto millisecondi fa: l'istante è otto millisecondi prima dell'arrivo
        var sent = (1_800_000_000 - 0.008) * 1000;
        Assert.True(Math.Abs(WebPosition.Stamp(sent, now, 77) - 76.992) < 1e-6);
        // orologi che non tornano (viaggio negativo o troppo lungo): vale l'arrivo
        Assert.Equal(77, WebPosition.Stamp((1_800_000_000 + 2) * 1000.0, now, 77));
        Assert.Equal(77, WebPosition.Stamp((1_800_000_000 - 9) * 1000.0, now, 77));
        Assert.Equal(77, WebPosition.Stamp(null, now, 77));
    }
}

public class PageInfoTests
{
    static WebBlockKind Kind(string status, string? reason = null, string? sub = null, bool age = false, bool wall = false, bool? inCountry = null) =>
        WebPageInfo.Classify(status, reason, sub, age, wall, inCountry).Kind;

    [Fact]
    public void IMotiviDelRifiuto()
    {
        Assert.Equal(WebBlockKind.Unavailable, Kind("ERROR", "Video unavailable"));
        Assert.Equal(WebBlockKind.Unavailable, Kind("UNPLAYABLE", "This video is not available"));
        Assert.Equal(WebBlockKind.RegionBlocked, Kind("UNPLAYABLE", "Video unavailable", "The uploader has not made this video available in your country"));
        Assert.Equal(WebBlockKind.RegionBlocked, Kind("UNPLAYABLE", "Video non disponibile", inCountry: false));
        Assert.Equal(WebBlockKind.BotCheck, Kind("LOGIN_REQUIRED", "Sign in to confirm you’re not a bot"));
        Assert.Equal(WebBlockKind.BotCheck, Kind("LOGIN_REQUIRED", "Accedi per confermare che non sei un bot"));
        Assert.Equal(WebBlockKind.AgeGate, Kind("LOGIN_REQUIRED", "Sign in to confirm your age", age: true));
        Assert.Equal(WebBlockKind.SignInRequired, Kind("LOGIN_REQUIRED", "This video is private"));
        Assert.Equal(WebBlockKind.AgeGate, Kind("AGE_VERIFICATION_REQUIRED"));
        Assert.Equal(WebBlockKind.AgeGate, Kind("CONTENT_CHECK_REQUIRED"));
        Assert.Equal(WebBlockKind.Unavailable, Kind("LIVE_STREAM_OFFLINE"));
        Assert.Equal(WebBlockKind.AdBlockerRefused, Kind("OK", wall: true));
        var reason = WebPageInfo.Classify("UNPLAYABLE", "A", "B", false, false, null);
        Assert.Equal("A B", reason.Message);
        Assert.True(new WebBlockReason(WebBlockKind.BotCheck).NeedsSignIn && new WebBlockReason(WebBlockKind.AgeGate).NeedsSignIn &&
                    !new WebBlockReason(WebBlockKind.RegionBlocked).NeedsSignIn);
    }

    static WebPageInfo Info(string json) => JsonSerializer.Deserialize<WebPageInfo>(json, PlayerModels.Json.Options)!;

    [Fact]
    public void LaRispostaParlaDelVideoGiusto()
    {
        var ok = Info("""{"ready":true,"api":true,"videoId":"BSTsnWoslP4","responseVideoId":"BSTsnWoslP4","status":"OK","loudnessDb":-4.88,"adsAnnounced":false}""");
        Assert.True(ok.SpeaksOf("BSTsnWoslP4"));
        Assert.False(ok.SpeaksOf("xQQxllqJXLc"));
        Assert.Null(ok.Block);
        // la risposta del brano di prima non vale per quello nuovo
        var stale = Info("""{"ready":true,"api":true,"videoId":"xQQxllqJXLc","responseVideoId":"BSTsnWoslP4","status":"OK"}""");
        Assert.False(stale.SpeaksOf("xQQxllqJXLc"));
        // un video rifiutato non ha i suoi dettagli: vale l'identificativo che il lettore dice di avere
        var refused = Info("""{"ready":true,"api":true,"videoId":"aaaaaaaaaaa","status":"ERROR","reason":"Video unavailable"}""");
        Assert.True(refused.SpeaksOf("aaaaaaaaaaa"));
        Assert.Equal(WebBlockKind.Unavailable, refused.Block?.Kind);
        Assert.Equal("Video unavailable", refused.Block?.Message);
        var empty = Info("""{"ready":false}""");
        Assert.False(empty.SpeaksOf("aaaaaaaaaaa"));
    }
}

public class AdsTests
{
    [Fact]
    public void LeRegoleSonoUnaListaValida()
    {
        using var doc = JsonDocument.Parse(WebAds.EncodedRules);
        var rules = doc.RootElement.EnumerateArray().ToList();
        Assert.Equal(WebAds.Paths.Count + 1 + 2 + WebAds.AdHosts.Count + 1, rules.Count);
        foreach (var rule in rules)
        {
            var filter = rule.GetProperty("trigger").GetProperty("url-filter").GetString()!;
            _ = new Regex(filter);
            Assert.Equal(JsonValueKind.String, rule.GetProperty("action").GetProperty("type").ValueKind);
        }
        // l'eccezione per la prova del sito viene dopo i blocchi, se no non li supera
        Assert.Equal("ignore-previous-rules", rules[^1].GetProperty("action").GetProperty("type").GetString());
        var filters = rules.Select(r => r.GetProperty("trigger").GetProperty("url-filter").GetString()!).ToList();
        // i percorsi delle pubblicità sì, quelli del brano mai
        bool Blocked(string url) => filters.Take(filters.Count - 1).Any(f => Regex.IsMatch(url, f));
        Assert.True(Blocked("https://music.youtube.com/api/stats/ads?ver=2"));
        Assert.True(Blocked("https://www.youtube.com/pagead/viewthroughconversion/1"));
        Assert.True(Blocked("https://music.youtube.com/api/stats/qoe?cpn=x&adformat=15_2"));
        Assert.True(Blocked("https://googleads.g.doubleclick.net/pagead/id"));
        Assert.False(Blocked("https://music.youtube.com/api/stats/qoe?cpn=x&fmt=251"));
        Assert.False(Blocked("https://music.youtube.com/youtubei/v1/player?prettyPrint=false"));
        Assert.False(Blocked("https://music.youtube.com/youtubei/v1/search?prettyPrint=false"));
        Assert.False(Blocked("https://rr3---sn-abc.googlevideo.com/videoplayback?expire=1"));
        Assert.False(Blocked("https://music.youtube.com/watch?v=BSTsnWoslP4"));
    }

    [Fact]
    public void GliScriptLavoranoSoloSulSito()
    {
        var page = WebAds.Page(WebAds.Hosts);
        Assert.Contains("""["music.youtube.com"].indexOf(location.hostname) < 0""", page);
        foreach (var key in new[] { "adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams" }) Assert.Contains(key, page);
        var skipper = WebAds.Skipper(WebAds.Hosts);
        Assert.Contains("ad-showing", skipper);
        // non salta mai avanti nel brano: solo muto e veloce
        Assert.DoesNotContain("currentTime", skipper);
        Assert.NotEqual(WebAds.Fingerprint("a"), WebAds.Fingerprint("b"));
        Assert.Equal(WebAds.Fingerprint(WebAds.EncodedRules), WebAds.Fingerprint(WebAds.EncodedRules));
    }

    // Solo Windows: le regole di WebKit diventano un controllo nel richiamo di WebView2.

    [Fact]
    public void IlControlloFaComeWebKit()
    {
        Assert.True(WebAds.ShouldBlock("https://music.youtube.com/api/stats/ads?ver=2"));
        Assert.True(WebAds.ShouldBlock("https://music.youtube.com/api/stats/qoe?cpn=x&adformat=15_2"));
        Assert.True(WebAds.ShouldBlock("https://securepubads.g.doubleclick.net/tag/js/gpt.js"));
        Assert.True(WebAds.ShouldBlock("https://imasdk.googleapis.com/js/sdkloader/ima3.js"));
        Assert.True(WebAds.ShouldBlock("https://www.google.com/pagead/1p-user-list/1"));
        // l'eccezione: la prova del sito passa, anche se è su un indirizzo di pubblicità
        Assert.False(WebAds.ShouldBlock("https://static.doubleclick.net/instream/ad_status.js"));
        // il brano e le sue richieste mai
        Assert.False(WebAds.ShouldBlock("https://music.youtube.com/api/stats/qoe?cpn=x&fmt=251"));
        Assert.False(WebAds.ShouldBlock("https://rr3---sn-abc.googlevideo.com/videoplayback?expire=1"));
        Assert.False(WebAds.ShouldBlock("https://music.youtube.com/youtubei/v1/player?prettyPrint=false"));
        // le regole con «if-domain» valgono solo dalle pagine del sito
        Assert.False(WebAds.ShouldBlock("https://securepubads.g.doubleclick.net/tag/js/gpt.js", "example.com"));
        Assert.True(WebAds.ShouldBlock("https://music.youtube.com/api/stats/ads?ver=2", "example.com"));
        Assert.False(WebAds.ShouldBlock("https://notdoubleclick.net.example.com/x"));
    }

    [Fact]
    public void IFiltriLarghiCopronoOgniBlocco()
    {
        string[] blocked =
        [
            "https://music.youtube.com/api/stats/ads?ver=2", "https://www.youtube.com/pagead/viewthroughconversion/1",
            "https://music.youtube.com/ptracking?x=1", "https://music.youtube.com/get_midroll_info?x",
            "https://music.youtube.com/youtubei/v1/player/ad_break?x", "https://www.youtube.com/pcs/activeview?x",
            "https://music.youtube.com/api/stats/qoe?cpn=x&adformat=15_2", "https://www.google.com/pagead/1p-user-list/1",
            "https://imasdk.googleapis.com/js/sdkloader/ima3.js", "https://googleads.g.doubleclick.net/pagead/id",
            "https://doubleclick.net/x", "https://tpc.googlesyndication.com/x", "https://www.googleadservices.com/x",
            "https://www.googletagservices.com/x", "https://adservice.google.com/x",
        ];
        foreach (var url in blocked)
        {
            Assert.True(WebAds.ShouldBlock(url), url);
            // ogni richiesta da fermare passa almeno da un filtro largo, se no il richiamo non la vedrebbe
            Assert.Contains(WebAds.ResourceFilters, f => WebAds.WildcardMatches(f, url));
        }
        // il brano non passa dai filtri: niente lavoro inutile a ogni pezzo di audio
        Assert.DoesNotContain(WebAds.ResourceFilters, f => WebAds.WildcardMatches(f, "https://rr3---sn-abc.googlevideo.com/videoplayback?expire=1"));
        Assert.DoesNotContain(WebAds.ResourceFilters, f => WebAds.WildcardMatches(f, "https://music.youtube.com/youtubei/v1/player?prettyPrint=false"));
    }
}
