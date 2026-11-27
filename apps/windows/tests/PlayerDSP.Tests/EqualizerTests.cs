// Traduzione di Packages/PlayerAudio/Tests/PlayerDSPTests/EqualizerTests.swift.
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using PlayerModels;
using static PlayerDSP.Tests.Aiuti;

namespace PlayerDSP.Tests;

public class EqualizerTests
{
    static readonly double[] Rates = [44_100, 48_000, 96_000];

    private static float[] Gains(int band, float value)
    {
        var g = new float[10];
        g[band] = value;
        return g;
    }

    [Fact]
    public void LeBandeSonoQuelleDelFileCondiviso()
    {
        Assert.Equal([31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000], EQBands.Frequencies);
        Assert.Equal(10, EQBands.Count);
        Assert.Equal(12, EQBands.GainLimitDB);
    }

    [Fact]
    public void OgniCampanaDaSolaDàIlSuoGuadagnoAlCentro()
    {
        foreach (var rate in Rates)
            for (var band = 1; band <= 8; band++)
                foreach (var value in new float[] { -12, -6, 3.5f, 12 })
                {
                    var got = EQDesign.CombinedResponseDB(Gains(band, value), EQBands.Frequencies[band], rate);
                    Assert.True(Math.Abs(got - value) < 0.2, $"banda {band} a {rate} Hz: {got} invece di {value}");
                }
    }

    [Fact]
    public void GliScaffaliDannoIlGuadagnoPienoDallaLoroParte()
    {
        foreach (var rate in Rates)
        {
            foreach (var value in new float[] { -12, 6, 12 })
            {
                // Scaffale basso: pieno sotto, metà (in dB) alla frequenza della banda, niente in alto.
                var low = Gains(0, value);
                Assert.True(Math.Abs(EQDesign.CombinedResponseDB(low, 2, rate) - value) < 0.2);
                Assert.True(Math.Abs(EQDesign.CombinedResponseDB(low, 31.25, rate) - value / 2.0) < 0.2);
                Assert.True(Math.Abs(EQDesign.CombinedResponseDB(low, 4000, rate)) < 0.2);
                // Scaffale alto: pieno a Nyquist, metà alla frequenza della banda, niente in basso.
                var high = Gains(9, value);
                Assert.True(Math.Abs(EQDesign.CombinedResponseDB(high, rate / 2, rate) - value) < 0.2);
                Assert.True(Math.Abs(EQDesign.CombinedResponseDB(high, 16_000, rate) - value / 2.0) < 0.2);
                Assert.True(Math.Abs(EQDesign.CombinedResponseDB(high, 100, rate)) < 0.2);
            }
        }
    }

    [Fact]
    public void UnSenoVeroEsceColGuadagnoDellaBanda()
    {
        // Stessa verifica ma sull'audio: a 48 kHz ogni frequenza di banda ha un numero intero di campioni per ciclo.
        const double rate = 48_000;
        for (var band = 1; band <= 8; band++)
        {
            var eq = new GraphicEQ(rate, 1);
            eq.Set(new EQSettings(true, Gains(band, 6), 0, false));
            var x = Sine(EQBands.Frequencies[band], 0.2, rate, 96_000);
            RunMono(x, (p, n, _) => eq.Process(p, default, n));
            var output = Amplitude(x.AsSpan(48_000), EQBands.Frequencies[band], rate);
            Assert.True(Math.Abs(ToDecibels(output / 0.2) - 6) < 0.2, $"banda {band}");
        }
    }

    [Fact]
    public void LeBandeTroppoAlteRestanoSpente()
    {
        // A 22,05 kHz il limite è 9922 Hz: 16 kHz è fuori, 8 kHz dentro.
        Assert.False(EQBands.IsActive(9, 22_050));
        Assert.True(EQBands.IsActive(8, 22_050));
        Assert.True(EQBands.IsActive(9, 44_100));
        Assert.Equal(0, EQDesign.CombinedResponseDB(Gains(9, 12), 9000, 22_050));
        Assert.Equal(BiquadCoefficients.Identity, EQBands.Coefficients(9, 12, 22_050));

        var eq = new GraphicEQ(22_050, 1);
        eq.Set(new EQSettings(true, Gains(9, 12), 0, false));
        var original = Sine(5000, 0.5, 22_050, 22_050);
        var x = (float[])original.Clone();
        RunMono(x, (p, n, _) => eq.Process(p, default, n));
        Assert.Equal(original[4000..], x[4000..]);
    }

    [Fact]
    public void CurvaPiattaNonToccaNemmenoUnBit()
    {
        var noise = new Noise();
        var original = noise.Samples(20_000, 0.9f);
        foreach (var settings in new[] { EQSettings.Flat, new EQSettings(true), new EQSettings(false, [6, 6, 6, 6, 6, 6, 6, 6, 6, 6], 3) })
        {
            foreach (var channels in new[] { 1, 2 })
            {
                var eq = new GraphicEQ(48_000, channels);
                eq.Set(settings);
                float[] l = (float[])original.Clone(), r = (float[])original.Clone();
                RunStereo(l, r, 333, (lp, rp, n, _) => eq.Process(lp, channels == 2 ? rp : default, n));
                Assert.Equal(original, l);
                Assert.Equal(original, r);
                Assert.True(eq.IsBypassed);
            }
        }
    }

    [Fact]
    public void TornataPiattaTornaTrasparente()
    {
        var noise = new Noise(7);
        var eq = new GraphicEQ(48_000, 2);
        eq.Set(new EQSettings(true, [8, 4, 0, -3, 0, 0, 2, 0, 0, 6], -2, false));
        float[] l = noise.Samples(48_000, 0.5f), r = noise.Samples(48_000, 0.5f);
        RunStereo(l, r, (lp, rp, n, _) => eq.Process(lp, rp, n));
        Assert.False(eq.IsBypassed);
        eq.Set(EQSettings.Flat);
        // Un secondo per stendere il cambio e far spegnere la memoria dei filtri.
        float[] l2 = noise.Samples(48_000, 0.5f), r2 = noise.Samples(48_000, 0.5f);
        RunStereo(l2, r2, (lp, rp, n, _) => eq.Process(lp, rp, n));
        var original = noise.Samples(10_000, 0.5f);
        float[] l3 = (float[])original.Clone(), r3 = (float[])original.Clone();
        RunStereo(l3, r3, (lp, rp, n, _) => eq.Process(lp, rp, n));
        Assert.True(eq.IsBypassed);
        Assert.Equal(original, l3);
        Assert.Equal(original, r3);
    }

    [Fact]
    public void IlGuadagnoAutomaticoGuardaLaCurvaIntera()
    {
        // Due bande vicine a +6 si sommano: la curva sale ben oltre 6 dB e il guadagno automatico deve saperlo.
        float[] stacked = [0, 0, 0, 6, 6, 6, 0, 0, 0, 0];
        var peak = EQDesign.PeakDB(stacked, 48_000);
        Assert.True(peak > 8);
        Assert.True(Math.Abs(EQDesign.AutoPreampDB(stacked, 48_000) + peak) < 1e-9);
        // Solo tagli: non c'è niente da abbassare.
        Assert.Equal(0, EQDesign.AutoPreampDB([-6, -3, 0, 0, 0, 0, 0, 0, -2, -4], 48_000));
    }

    [Fact]
    public void ColGuadagnoAutomaticoLaCurvaNonSuperaLoZero()
    {
        var cases = EQPresetLibrary.All.Select(p => p.Gains.ToArray()).ToList();
        cases.Add([12, 12, 12, 12, 12, 12, 12, 12, 12, 12]);
        cases.Add([12, -12, 12, -12, 12, -12, 12, -12, 12, -12]);
        cases.Add([0, 0, 0, 6, 6, 6, 0, 0, 0, 0]);
        Assert.True(cases.Count > 20);
        foreach (var rate in new[] { 22_050.0, 44_100, 48_000, 96_000, 192_000 })
        {
            // Griglia fitta e diversa da quella usata dentro, per non controllare il conto con sé stesso.
            var grid = Enumerable.Range(0, 3000).Select(i => 1.0 * Math.Pow(rate / 2, i / 2999.0)).ToArray();
            foreach (var g in cases)
            {
                var settings = new EQSettings(true, g, 0, true);
                var curve = EQDesign.ResponseCurve(settings, grid, rate);
                Assert.True(curve.Max() <= 0.02, $"curva sopra lo zero a {rate} Hz con [{string.Join(", ", g)}]");
                // E non abbassa più del necessario: il punto più alto tocca quasi lo zero quando c'è un aumento.
                if (g.Any(v => v > 0) && EQDesign.PeakDB(g, rate) > 0.05) Assert.True(curve.Max() > -0.1);
            }
        }
    }

    [Fact]
    public void ColGuadagnoAutomaticoUnSenoAFondoScalaNonSatura()
    {
        const double rate = 48_000;
        var settings = new EQSettings(true, [5, 4.5f, 3.5f, 2, 0.5f, 0, 0, 0, 0, 0], 0, true);
        foreach (var f in new[] { 31.25, 62.5, 125.0 })
        {
            var eq = new GraphicEQ(rate, 1);
            eq.Set(settings);
            eq.Reset();
            var x = Sine(f, 1, rate, 96_000);
            RunMono(x, (p, n, _) => eq.Process(p, default, n));
            Assert.True(Peak(x.AsSpan(48_000)) <= 1.001);
        }
    }

    [Fact]
    public void IlGuadagnoAManoVienePresoSeÈPiùBasso()
    {
        var boosted = new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], -9, true);
        Assert.Equal(-9, EQDesign.EffectivePreampDB(boosted, 48_000));
        var manual = new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 2, false);
        Assert.Equal(2, EQDesign.EffectivePreampDB(manual, 48_000));
        var auto = new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 2, true);
        Assert.True(Math.Abs(EQDesign.EffectivePreampDB(auto, 48_000) + 6) < 0.01);
    }

    [Fact]
    public void CambiareIlGuadagnoGeneraleNonFaGradini()
    {
        // Segnale costante: senza rampa un cambio di guadagno sarebbe un gradino netto.
        const double rate = 48_000;
        var eq = new GraphicEQ(rate, 1);
        eq.Set(new EQSettings(true, [], 0, false));
        var x = Repeat(0.5f, 24_000);
        var changed = false;
        RunMono(x, 256, (p, n, position) =>
        {
            if (position >= 4096 && !changed)
            {
                eq.Set(new EQSettings(true, [], -12, false));
                changed = true;
            }
            eq.Process(p, default, n);
        });
        var jump = LargestStep(x);
        var total = 0.5 * (1 - Math.Pow(10, -12.0 / 20));
        // La discesa è stesa su 20 ms (960 campioni): ogni passo vale un novecentosessantesimo del totale.
        Assert.True(jump < total / 960 * 1.5);
        Assert.True(jump > 0);
        Assert.True(Math.Abs(x[^1] - 0.5 * Math.Pow(10, -12.0 / 20)) < 1e-6);
    }

    [Fact]
    public void TrascinareUnCursoreNonFaClic()
    {
        // Un seno a 1 kHz mentre la banda a 1 kHz passa da 0 a +12 e poi a -12: la curvatura dell'onda (differenza
        // seconda) non deve mai superare quella del seno più forte che ne esce. Un clic la farebbe schizzare.
        const double rate = 48_000;
        const double f = 1000;
        var eq = new GraphicEQ(rate, 1);
        eq.Set(new EQSettings(true, [], 0, false));
        var x = Sine(f, 0.2, rate, 72_000);
        var stage = 0;
        RunMono(x, 128, (p, n, position) =>
        {
            if (position >= 12_032 && stage == 0)
            {
                eq.Set(new EQSettings(true, [0, 0, 0, 0, 0, 12, 0, 0, 0, 0], 0, false));
                stage = 1;
            }
            if (position >= 36_096 && stage == 1)
            {
                eq.Set(new EQSettings(true, [0, 0, 0, 0, 0, -12, 0, 0, 0, 0], 0, false));
                stage = 2;
            }
            eq.Process(p, default, n);
        });
        var loudest = 0.2 * Math.Pow(10, 12.0 / 20);
        var w = 2 * Math.PI * f / rate;
        var natural = loudest * w * w;
        var worst = 0.0;
        for (var i = 2; i < x.Length; i++) worst = Math.Max(worst, Math.Abs((double)x[i] - 2 * (double)x[i - 1] + x[i - 2]));
        Assert.True(worst < natural * 1.25, $"curvatura {worst} contro {natural} naturale");
        // E alla fine il livello è quello nuovo.
        Assert.True(Math.Abs(ToDecibels(Amplitude(x.AsSpan(60_000), f, rate) / 0.2) + 12) < 0.1);
        Assert.True(Math.Abs(ToDecibels(Amplitude(x.AsSpan(30_000, 6000), f, rate) / 0.2) - 12) < 0.1);
    }

    [Fact]
    public void AccendereESpegnereNonFaGradini()
    {
        // Segnale costante attraverso uno scaffale basso a +12: accendere e spegnere deve salire e scendere piano.
        const double rate = 48_000;
        var eq = new GraphicEQ(rate, 1);
        var x = Repeat(0.2f, 96_000);
        var stage = 0;
        RunMono(x, 512, (p, n, position) =>
        {
            if (position >= 8192 && stage == 0)
            {
                eq.Set(new EQSettings(true, [12], 0, false));
                stage = 1;
            }
            if (position >= 48_128 && stage == 1) { eq.Set(EQSettings.Flat); stage = 2; }
            eq.Process(p, default, n);
        });
        Assert.True(LargestStep(x) < 0.004);
        Assert.True(MathF.Abs(x[40_000] - 0.2f * MathF.Pow(10, 12f / 20)) < 0.002);
        Assert.True(MathF.Abs(x[95_999] - 0.2f) < 1e-5);
    }

    [Fact]
    public async Task LeImpostazioniAttraversanoIThreadSenzaRompersi()
    {
        // Un thread cambia le impostazioni a raffica mentre un altro elabora: niente deve rompersi, e alla fine vale
        // l'ultima consegna. Provato con gli atomici veri e con quelli di ripiego.
        foreach (var fallback in new[] { false, true })
        {
            var eq = new GraphicEQ(48_000, 2, fallback);
            var done = new Box<bool>(false);
            var writer = Task.Run(() =>
            {
                for (var i = 0; i < 4000; i++)
                {
                    var g = (float)(i % 25) - 12;
                    eq.Set(new EQSettings(true, [g, -g, g, -g, g, -g, g, -g, g, -g], 0, i % 2 == 0));
                }
                eq.Set(new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 0, false));
                done.Value = true;
            }, TestContext.Current.CancellationToken);
            var reader = Task.Run(() =>
            {
                var finite = true;
                float[] l = new float[512], r = new float[512];
                var phase = 0;
                while (!done.Value)
                {
                    for (var i = 0; i < 512; i++) { l[i] = (float)Math.Sin((phase + i) * 0.13) * 0.3f; r[i] = l[i]; }
                    phase += 512;
                    eq.Process(l, r, 512);
                    if (!l.All(v => float.IsFinite(v) && MathF.Abs(v) < 50)) finite = false;
                }
                return finite;
            }, TestContext.Current.CancellationToken);
            await writer;
            Assert.True(await reader);
            // Dopo l'ultima consegna: un seno a 1 kHz esce a +6 dB.
            var x = Sine(1000, 0.1, 48_000, 96_000);
            var y = (float[])x.Clone();
            RunStereo(x, y, (lp, rp, n, _) => eq.Process(lp, rp, n));
            Assert.True(Math.Abs(ToDecibels(Amplitude(x.AsSpan(48_000), 1000, 48_000) / 0.1) - 6) < 0.1);
        }
    }

    [Fact]
    public void LaMemoriaDeiFiltriPassaDaUnBranoAlSuccessivo()
    {
        // Lo stesso audio in un equalizzatore solo, oppure spezzato in due con la memoria passata di mano: deve uscire
        // identico. È quello che serve a non sentire lo stacco fra due brani di un album.
        const double rate = 44_100;
        var settings = new EQSettings(true, [9, 6, 3, 0, -2, 0, 2, 4, 0, 5], -3, false);
        var noise = new Noise(99);
        var source = noise.Samples(40_000, 0.4f);

        var whole = new GraphicEQ(rate, 1);
        whole.Set(settings); whole.Reset();
        var expected = (float[])source.Clone();
        RunMono(expected, (p, n, _) => whole.Process(p, default, n));

        var first = new GraphicEQ(rate, 1);
        var second = new GraphicEQ(rate, 1);
        first.Set(settings); first.Reset();
        second.Set(settings); second.Reset();
        float[] a = source[..17_000], b = source[17_000..];
        RunMono(a, (p, n, _) => first.Process(p, default, n));
        var state = new double[GraphicEQ.StateCount];
        first.CopyState(state);
        second.LoadState(state);
        RunMono(b, (p, n, _) => second.Process(p, default, n));
        Assert.Equal(expected, a.Concat(b).ToArray());

        // Senza passare la memoria il secondo pezzo parte diverso: la prova sopra non passa per caso.
        var cold = new GraphicEQ(rate, 1);
        cold.Set(settings); cold.Reset();
        var c = source[17_000..];
        RunMono(c, (p, n, _) => cold.Process(p, default, n));
        Assert.NotEqual(expected[17_000..], c);
    }

    [Fact]
    public void DopoUnResetLeImpostazioniValgonoSubito()
    {
        var eq = new GraphicEQ(48_000, 1);
        eq.Set(new EQSettings(true, [], -6, false));
        eq.Reset();
        var x = Repeat(1, 64);
        RunMono(x, (p, n, _) => eq.Process(p, default, n));
        Assert.True(MathF.Abs(x[0] - MathF.Pow(10, -6f / 20)) < 1e-6);
    }
}

public class EQSettingsTests
{
    [Fact]
    public void IGuadagniSonoSempreDieciEDentroILimiti()
    {
        Assert.Equal([1, 2, 0, 0, 0, 0, 0, 0, 0, 0], new EQSettings(false, [1, 2]).Gains);
        Assert.Equal(Enumerable.Repeat(12f, 10), new EQSettings(false, Enumerable.Repeat(30f, 14)).Gains);
        var s = new EQSettings() with { Gains = [-40, float.NaN, 3] };
        Assert.Equal([-12, 0, 3, 0, 0, 0, 0, 0, 0, 0], s.Gains);
    }

    [Fact]
    public void SiSalvanoESiRileggono()
    {
        var s = new EQSettings(true, [1, -2, 3, -4, 5, -6, 7, -8, 9, -10], -3.5f, false);
        var data = JsonSerializer.Serialize(s, Json.Options);
        Assert.Equal(s, JsonSerializer.Deserialize<EQSettings>(data, Json.Options));
        Assert.Contains("\"preampDB\"", data);
        Assert.Contains("\"autoPreamp\"", data);
        // Un file vecchio o scritto a mano, con pezzi mancanti, si legge lo stesso.
        var partial = JsonSerializer.Deserialize<EQSettings>("""{"enabled":true,"gains":[3,3]}""", Json.Options)!;
        Assert.True(partial.Enabled && partial.Gains.Count == 10 && partial.AutoPreamp);
    }

    [Fact]
    public void IPresetArrivanoDalFile()
    {
        // Il contenuto del file può cambiare (è condiviso fra le piattaforme): qui si controlla la forma.
        var presets = EQPresetLibrary.All;
        Assert.True(presets.Count >= 10);
        var flat = presets[0];
        Assert.Equal("flat", flat.Id);
        Assert.Equal(new float[10], flat.Gains);
        Assert.Equal(presets.Count, presets.Select(p => p.Id).Distinct().Count());
        foreach (var preset in presets)
        {
            Assert.Equal(10, preset.Gains.Count);
            Assert.True(preset.Gains.All(g => MathF.Abs(g) <= EQBands.GainLimitDB));
            Assert.False(string.IsNullOrEmpty(preset.Names.GetValueOrDefault("it")), $"manca il nome italiano di {preset.Id}");
            Assert.False(string.IsNullOrEmpty(preset.Names.GetValueOrDefault("en")), $"manca il nome inglese di {preset.Id}");
            Assert.Equal(preset.Names["it"], preset.Name("it"));
            // Una lingua che non c'è ripiega sull'inglese.
            Assert.Equal(preset.Names["en"], preset.Name("xx"));
            Assert.Equal(preset, EQPresetLibrary.Preset(preset.Id));
        }
        Assert.Null(EQPresetLibrary.Preset("non esiste"));
        var curved = presets.First(p => p.Gains.Any(g => g != 0));
        var applied = new EQSettings().Applying(curved);
        Assert.True(applied.Enabled && applied.Gains.SequenceEqual(curved.Gains));
    }

    [Fact]
    public void IlFormatoDelFileDeiPreset()
    {
        var json = """{"versione":1,"preset":[{"id":"a","it":"Uno","en":"One","db":[1,2,3,4,5,6,7,8,9,10]},{"id":"b","en":"Two","db":[0,0,0,0,0,0,0,0,0,-20]}]}""";
        var parsed = EQPresetLibrary.Parse(Encoding.UTF8.GetBytes(json));
        Assert.Equal(2, parsed.Count);
        Assert.Equal(new EQPreset("a", new Dictionary<string, string> { ["it"] = "Uno", ["en"] = "One" }, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]), parsed[0]);
        Assert.Equal(-12, parsed[1].Gains[^1]);
        Assert.Equal("Two", parsed[1].Name("it"));
    }

    [Fact]
    public void LaCopiaDeiPresetÈUgualeAlFileCondiviso()
    {
        // La libreria incorpora spec/eq-presets.json collegandolo, non copiandolo: quello che porta deve essere il file
        // condiviso, al byte. Il file sta quattro livelli sopra la cartella di questa prova.
        var shared = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(ThisFile())!, "..", "..", "..", "..", "spec", "eq-presets.json"));
        Assert.True(File.Exists(shared), $"manca {shared}");
        using var stream = EQPresetLibrary.OpenBundledFile();
        Assert.NotNull(stream);
        using var memory = new MemoryStream();
        stream.CopyTo(memory);
        Assert.Equal(File.ReadAllBytes(shared), memory.ToArray());
    }

    private static string ThisFile([CallerFilePath] string path = "") => path;

    [Fact]
    public void UnFileRottoVieneRifiutato()
    {
        Assert.ThrowsAny<Exception>(() => EQPresetLibrary.Parse(Encoding.UTF8.GetBytes("{}")));
        Assert.ThrowsAny<Exception>(() => EQPresetLibrary.Parse(Encoding.UTF8.GetBytes("""{"preset":[{"id":"x","db":[1,2,3]}]}""")));
    }
}
