// eq.json, loudness.json, normalization.json, fades.json: equalizzatore, volume percepito, normalizzazione, passaggi.
using System.Text.Json;
using PlayerAudio;
using PlayerDSP;

namespace Spec.Tests;

public class SuonoTests
{
    /// <summary>I coefficienti di un filtro, con la tolleranza relativa dell'intestazione.</summary>
    static void Coefficienti(Differenze d, string caso, JsonElement a, BiquadCoefficients c, double tolleranza = 1e-12)
    {
        d.Relativo($"{caso} b0", a.D("b0"), c.B0, tolleranza);
        d.Relativo($"{caso} b1", a.D("b1"), c.B1, tolleranza);
        d.Relativo($"{caso} b2", a.D("b2"), c.B2, tolleranza);
        d.Relativo($"{caso} a1", a.D("a1"), c.A1, tolleranza);
        d.Relativo($"{caso} a2", a.D("a2"), c.A2, tolleranza);
    }

    static float F(JsonElement e) => (float)e.D();

    [Fact]
    public void Equalizzatore()
    {
        var dati = Dati.Leggi("eq.json");
        var d = new Differenze();
        d.Elenco("frequencies", dati.Numeri("frequencies"), EQBands.Frequencies);
        d.Uguale("peakingQ", dati.D("peakingQ"), EQBands.PeakingQ);
        d.Uguale("shelfQ", dati.D("shelfQ"), EQBands.ShelfQ);
        d.Uguale("bypassRatio", dati.D("bypassRatio"), EQBands.BypassRatio);
        d.Uguale("gainLimitDB", dati.D("gainLimitDB"), (double)EQBands.GainLimitDB);
        var frequenze = dati.Numeri("responseFrequencies");

        // le curve pronte lette dallo stesso file
        var pronte = EQPresetLibrary.Parse(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "Fixtures", "eq-presets.json")));
        foreach (var perFrequenza in dati.Elenco("bySampleRate"))
        {
            var fs = perFrequenza.D("sampleRate");
            foreach (var p in perFrequenza.Elenco("presets"))
            {
                var id = p.S("id");
                var caso = $"{id}@{fs}";
                var pronta = pronte.FirstOrDefault(x => x.Id == id);
                if (pronta is null) { d.Vero(caso, false, "preset missing"); continue; }
                d.Numeri($"{caso} gains", p.Numeri("gains"), pronta.Gains.Select(g => (double)g).ToList(), 1e-6);
                var guadagni = pronta.Gains;
                foreach (var b in p.Elenco("bands"))
                {
                    var banda = b.I("band");
                    d.Uguale($"{caso} band {banda} active", b.B("active"), EQBands.IsActive(banda, fs));
                    Coefficienti(d, $"{caso} band {banda}", b.Prendi("coefficients"), EQBands.Coefficients(banda, guadagni[banda], fs));
                }
                d.Numeri($"{caso} responseDB", p.Numeri("responseDB"), frequenze.Select(f => EQDesign.CombinedResponseDB(guadagni, f, fs)).ToList(), 1e-9);
                d.Vicino($"{caso} peakDB", p.D("peakDB"), EQDesign.PeakDB(guadagni, fs), 1e-9);
                d.Vicino($"{caso} autoPreampDB", p.D("autoPreampDB"), EQDesign.AutoPreampDB(guadagni, fs), 1e-9);
                var impostazioni = new EQSettings(true, guadagni);
                d.Vicino($"{caso} effectivePreampDB", p.D("effectivePreampDB"), EQDesign.EffectivePreampDB(impostazioni, fs), 1e-9);
                d.Numeri($"{caso} curveDB", p.Numeri("curveDB"), EQDesign.ResponseCurve(impostazioni, frequenze, fs).Select(x => (double)x).ToList(), 1e-5);
            }
        }

        foreach (var s in dati.Elenco("singleBands"))
        {
            var (tipo, f, g, fs, q) = (s.S("type"), s.D("frequency"), s.D("gainDB"), s.D("sampleRate"), s.D("q"));
            var c = tipo switch
            {
                "peaking" => BiquadCoefficients.Peaking(f, g, q, fs),
                "lowShelf" => BiquadCoefficients.LowShelf(f, g, fs, q),
                _ => BiquadCoefficients.HighShelf(f, g, fs, q),
            };
            var caso = $"{tipo} {f} Hz {g} dB @{fs}";
            Coefficienti(d, caso, s.Prendi("coefficients"), c);
            d.Numeri($"{caso} responseDB", s.Numeri("responseDB"), frequenze.Select(x => c.FrequencyResponse(x, fs)).ToList(), 1e-9);
        }

        var n = 0;
        foreach (var s in dati.Elenco("settings"))
        {
            var impostazioni = new EQSettings(true, s.Elenco("gainsIn").Select(F).ToList(), F(s.Prendi("preampIn")));
            var caso = $"settings {n++}";
            d.Numeri($"{caso} gains", s.Numeri("gains"), impostazioni.Gains.Select(x => (double)x).ToList(), 1e-6);
            d.Vicino($"{caso} preampDB", s.D("preampDB"), impostazioni.PreampDB, 1e-6);
            d.Uguale($"{caso} isFlat", s.B("isFlat"), impostazioni.IsFlat);
        }
        d.Verifica();
    }

    /// <summary>Il rumore dei segnali di prova, come lo descrive il file: xorshift32 e il filtro rosa di Paul Kellet.</summary>
    struct RumoreRosa(uint seme)
    {
        uint stato = seme;
        double b0, b1, b2;

        public double Bianco()
        {
            stato ^= stato << 13;
            stato ^= stato >> 17;
            stato ^= stato << 5;
            return stato / 4_294_967_296.0 * 2.0 - 1.0;
        }

        public double Rosa()
        {
            var w = Bianco();
            b0 = 0.99765 * b0 + w * 0.0990460;
            b1 = 0.96300 * b1 + w * 0.2965164;
            b2 = 0.57000 * b2 + w * 1.0526913;
            return b0 + b1 + b2 + w * 0.1848;
        }
    }

    static float Seno(int n, double ampiezza, double frequenza, double fs, double fase = 0) =>
        (float)(ampiezza * Math.Sin(2.0 * Math.PI * frequenza * n / fs + fase));

    static double Db(double x) => Math.Pow(10, x / 20);

    /// <summary>I segnali del generatore, per nome, ricostruiti dalla loro definizione.</summary>
    static (double Fs, float[] Sinistra, float[]? Destra, bool DualMono) Segnale(string nome)
    {
        const int n = 480_000;
        float[] Sin(int quanti, Func<int, double> ampiezza, double frequenza, double fs, double fase = 0) =>
            Enumerable.Range(0, quanti).Select(i => Seno(i, ampiezza(i), frequenza, fs, fase)).ToArray();
        switch (nome)
        {
            case "stereo 1 kHz sine at -20.0 dBFS peak, 48000 Hz, 10 s": { var s = Sin(480_000, _ => Db(-20), 1000, 48_000); return (48_000, s, s, true); }
            case "stereo 1 kHz sine at -23.0 dBFS peak, 44100 Hz, 10 s": { var s = Sin(441_000, _ => Db(-23), 1000, 44_100); return (44_100, s, s, true); }
            case "stereo 1 kHz sine at -3.0 dBFS peak, 48000 Hz, 10 s": { var s = Sin(480_000, _ => Db(-3), 1000, 48_000); return (48_000, s, s, true); }
            case "mono 1 kHz sine at -20 dBFS, dual mono": return (48_000, Sin(n, _ => Db(-20), 1000, 48_000), null, true);
            case "mono 1 kHz sine at -20 dBFS, not dual mono": return (48_000, Sin(n, _ => Db(-20), 1000, 48_000), null, false);
            case "silence": return (48_000, new float[n], new float[n], true);
            case "300 ms sine (shorter than one block)": { var s = Sin(14_400, _ => Db(-20), 1000, 48_000); return (48_000, s, s, true); }
            case "relative gate: 10 s at -20 dBFS then 10 s at -40 dBFS": { var s = Sin(2 * n, i => Db(i < n ? -20 : -40), 1000, 48_000); return (48_000, s, s, true); }
            case "absolute gate: 10 s at -20 dBFS then 10 s at -90 dBFS": { var s = Sin(2 * n, i => Db(i < n ? -20 : -90), 1000, 48_000); return (48_000, s, s, true); }
            case "true peak: 12 kHz sine at full scale, phase pi/4": { var s = Sin(n, _ => 1, 12_000, 48_000, Math.PI / 4); return (48_000, s, s, true); }
            case "pink-ish noise, seed 0x12345678, 10 s stereo":
            {
                var rumore = new RumoreRosa(0x1234_5678);
                var l = new float[n];
                var r = new float[n];
                for (var i = 0; i < n; i++) { l[i] = (float)(rumore.Rosa() * 0.05); r[i] = (float)(rumore.Rosa() * 0.05); }
                return (48_000, l, r, true);
            }
            case "pink-ish noise, seed 1, mono dual, 44100 Hz, 10 s":
            {
                var rumore = new RumoreRosa(1);
                var l = new float[441_000];
                for (var i = 0; i < l.Length; i++) l[i] = (float)(rumore.Rosa() * 0.1);
                return (44_100, l, null, true);
            }
            default: throw new InvalidOperationException($"Unknown signal: {nome}");
        }
    }

    [Fact]
    public void VolumePercepito()
    {
        var dati = Dati.Leggi("loudness.json");
        var d = new Differenze();
        d.Uguale("absoluteGate", dati.D("absoluteGate"), LoudnessMeter.AbsoluteGate);
        d.Uguale("relativeGate", dati.D("relativeGate"), LoudnessMeter.RelativeGate);

        var rumore = dati.Prendi("noise");
        var prova = new RumoreRosa((uint)rumore.L("seed"));
        d.Elenco("noise firstPink", rumore.Numeri("firstPink"), Enumerable.Range(0, 8).Select(_ => prova.Rosa()).ToList());
        var bianco = new RumoreRosa((uint)rumore.L("seed"));
        d.Elenco("noise firstWhite", rumore.Numeri("firstWhite"), Enumerable.Range(0, 8).Select(_ => bianco.Bianco()).ToList());

        foreach (var s in dati.Elenco("signals"))
        {
            var nome = s.S("name");
            var (fs, sinistra, destra, dualMono) = Segnale(nome);
            d.Uguale($"{nome} sampleRate", s.D("sampleRate"), fs);
            d.Uguale($"{nome} frames", s.I("frames"), sinistra.Length);
            d.Uguale($"{nome} channels", s.I("channels"), destra is null ? 1 : 2);
            d.Uguale($"{nome} dualMono", s.B("dualMono"), dualMono);
            var misura = new LoudnessMeter(fs, destra is null ? 1 : 2, dualMono);
            misura.Process(sinistra, destra ?? default(ReadOnlySpan<float>), sinistra.Length);
            d.Vicino($"{nome} integrated", s.D("integrated"), misura.Integrated, 0.01);
            d.Vicino($"{nome} momentary", s.D("momentary"), misura.Momentary, 0.01);
            d.Vicino($"{nome} shortTerm", s.D("shortTerm"), misura.ShortTerm, 0.01);
            d.Vicino($"{nome} samplePeakDB", s.D("samplePeakDB"), misura.SamplePeakDB, 1e-5);
            d.Vicino($"{nome} truePeakDB", s.D("truePeakDB"), misura.TruePeakDB, 0.01);
        }

        var frequenze = Dati.Leggi("eq.json").Numeri("responseFrequencies");
        foreach (var k in dati.Elenco("kWeighting"))
        {
            var fs = k.D("sampleRate");
            Coefficienti(d, $"kWeighting shelf @{fs}", k.Prendi("shelf"), KWeighting.Shelf(fs));
            Coefficienti(d, $"kWeighting highPass @{fs}", k.Prendi("highPass"), KWeighting.HighPass(fs));
            d.Numeri($"kWeighting responseDB @{fs}", k.Numeri("responseDB"), frequenze.Select(f => KWeighting.ResponseDB(f, fs)).ToList(), 1e-9);
        }
        foreach (var e in dati.Elenco("energyToLoudness"))
            d.Vicino($"loudness({e.D("energy")})", e.D("lufs"), LoudnessMeter.Loudness(e.D("energy")), 1e-9);
        d.Verifica();
    }

    static NormalizationTarget Traguardo(string nome) => nome switch
    {
        "off" => NormalizationTarget.Off, "quiet" => NormalizationTarget.Quiet, "normal" => NormalizationTarget.Normal, "loud" => NormalizationTarget.Loud,
        _ => throw new InvalidOperationException(nome),
    };

    [Fact]
    public void Normalizzazione()
    {
        var dati = Dati.Leggi("normalization.json");
        var d = new Differenze();
        d.Uguale("peakCeilingDB", dati.D("peakCeilingDB"), NormalizationGain.PeakCeilingDB);
        d.Uguale("replayGainReferenceLUFS", dati.D("replayGainReferenceLUFS"), NormalizationGain.ReplayGainReferenceLUFS);
        d.Uguale("maximumGainDB", dati.D("maximumGainDB"), NormalizationGain.MaximumGainDB);
        d.Uguale("minimumGainDB", dati.D("minimumGainDB"), NormalizationGain.MinimumGainDB);
        d.Uguale("decibelFloor", dati.D("decibelFloor"), (double)Decibels.Floor);
        foreach (var t in dati.Elenco("targets"))
        {
            var traguardo = Traguardo(t.S("target"));
            d.Uguale($"{t.S("target")} lufs", t.DN("lufs"), traguardo.Lufs());
            d.Uguale($"{t.S("target")} allowsLimiter", t.B("allowsLimiter"), traguardo.AllowsLimiter());
        }
        foreach (var g in dati.Elenco("gain"))
        {
            var caso = $"gainDB({g.S("target")}, {g.D("measuredLUFS")}, {g.DN("truePeakDB")}, {g.B("limiterAvailable")})";
            d.Vicino(caso, g.D("gainDB"), NormalizationGain.GainDB(g.D("measuredLUFS"), g.DN("truePeakDB"), Traguardo(g.S("target")), g.B("limiterAvailable")), 1e-9);
        }
        var n = 0;
        foreach (var a in dati.Elenco("album"))
            d.Vicino($"albumLUFS {n++}", a.DN("albumLUFS"), NormalizationGain.AlbumLUFS(a.Elenco("tracks").Select(x => (x.D("lufs"), x.D("duration"))).ToList()), 1e-9);
        foreach (var r in dati.Elenco("replayGain"))
        {
            d.Vicino($"lufs(fromReplayGain {r.D("replayGainDB")})", r.D("lufs"), NormalizationGain.Lufs(r.D("replayGainDB")), 1e-9);
            d.Vicino($"replayGain back {r.D("replayGainDB")}", r.D("back"), NormalizationGain.ReplayGainDB(NormalizationGain.Lufs(r.D("replayGainDB"))), 1e-9);
        }
        foreach (var p in dati.Elenco("peakFromLinear"))
            d.Vicino($"peakDB({p.D("linear")})", p.D("dB"), NormalizationGain.PeakDB(p.D("linear")), 1e-9);
        foreach (var x in dati.Elenco("decibels"))
        {
            d.Vicino($"toLinear({x.D("dB")})", x.D("linear"), Decibels.ToLinear(x.D("dB")), 1e-9);
            d.Relativo($"toLinear float({x.D("dB")})", x.D("linearFloat"), Decibels.ToLinear((float)x.D("dB")), 1e-5);
        }
        d.Verifica();
    }

    static FadeCurve Curva(string nome) => nome == "linear" ? FadeCurve.Linear : FadeCurve.EqualPower;

    [Fact]
    public void Dissolvenze()
    {
        var dati = Dati.Leggi("fades.json");
        var d = new Differenze();
        d.Uguale("manualSkipFade", dati.D("manualSkipFade"), TransitionPlanner.ManualSkipFade);
        d.Uguale("maximumCrossfade", dati.D("maximumCrossfade"), AudioSettings.MaximumCrossfade);
        foreach (var c in dati.Elenco("curves"))
        {
            var curva = Curva(c.S("curve"));
            foreach (var s in c.Elenco("samples"))
            {
                d.Vicino($"{c.S("curve")} gainIn({s.D("t")})", s.D("gainIn"), curva.GainIn(s.D("t")), 1e-6);
                d.Vicino($"{c.S("curve")} gainOut({s.D("t")})", s.D("gainOut"), curva.GainOut(s.D("t")), 1e-6);
            }
        }
        var e = dati.Prendi("envelope");
        FadeSegment Tratto(JsonElement o) => new(o.L("start"), o.L("length"), Curva(o.S("curve")));
        var inviluppo = new FadeEnvelope(Tratto(e.Prendi("fadeIn")), Tratto(e.Prendi("fadeOut")));
        foreach (var s in e.Elenco("samples"))
        {
            var p = s.L("position");
            d.Vicino($"envelope gain({p})", s.D("gain"), inviluppo.Gain(p), 1e-6);
            d.Vicino($"envelope overlapShare({p})", s.D("overlapShare"), inviluppo.OverlapShare(p), 1e-6);
        }

        foreach (var c in dati.Elenco("plans"))
        {
            var nome = c.S("name");
            var s = c.Prendi("settings");
            var regolazioni = new AudioSettings(crossfadeSeconds: s.D("crossfadeSeconds"), smartCrossfade: s.B("smartCrossfade"), trimSilence: s.B("trimSilence"));
            var fuori = c.Prendi("outgoing");
            var dentro = c.Prendi("incoming");
            var nulla = new Uri("file:///dev/null");
            var piano = TransitionPlanner.Plan(regolazioni,
                new EngineItem("out", nulla, albumId: fuori.SN("albumID")), new TrackTiming(fuori.D("duration"), fuori.D("leadingSilence"), fuori.D("trailingSilence")),
                new EngineItem("in", nulla, albumId: dentro.SN("albumID")), new TrackTiming(dentro.D("duration"), dentro.D("leadingSilence"), dentro.D("trailingSilence")),
                c.DN("earliestOutgoingStart"));
            var p = c.Prendi("plan");
            d.Uguale($"{nome} kind", p.S("kind"), piano.Kind == TransitionKind.Gapless ? "gapless" : "crossfade");
            d.Vicino($"{nome} overlap", p.D("overlap"), piano.Overlap, 1e-9);
            d.Vicino($"{nome} outgoingStart", p.D("outgoingStart"), piano.OutgoingStart, 1e-9);
            d.Vicino($"{nome} outgoingEnd", p.D("outgoingEnd"), piano.OutgoingEnd, 1e-9);
            d.Vicino($"{nome} incomingStart", p.D("incomingStart"), piano.IncomingStart, 1e-9);
            d.Uguale($"{nome} curve", p.S("curve"), piano.Curve == FadeCurve.Linear ? "linear" : "equalPower");
            var inv = c.Prendi("envelopes44100");
            var uscita = piano.OutgoingEnvelope(44_100);
            var entrata = piano.IncomingEnvelope(44_100);
            d.Uguale($"{nome} outgoing fade out start", inv.Prendi("outgoingFadeOut").L("start"), uscita.FadeOut.Start);
            d.Uguale($"{nome} outgoing fade out length", inv.Prendi("outgoingFadeOut").L("length"), uscita.FadeOut.Length);
            d.Uguale($"{nome} incoming fade in start", inv.Prendi("incomingFadeIn").L("start"), entrata.FadeIn.Start);
            d.Uguale($"{nome} incoming fade in length", inv.Prendi("incomingFadeIn").L("length"), entrata.FadeIn.Length);
        }
        foreach (var x in dati.Elenco("needsNextLead"))
            d.Vicino($"needsNextLead({x.D("crossfadeSeconds")})", x.D("needsNextLead"), TransitionPlanner.NeedsNextLead(x.D("crossfadeSeconds")), 1e-9);
        foreach (var x in dati.Elenco("antiClickRamp"))
            d.Uguale($"antiClickRamp({x.D("sampleRate")})", x.I("rampFrames"), new AntiClickRamp(x.D("sampleRate")).RampFrames);
        d.Verifica();
    }
}
