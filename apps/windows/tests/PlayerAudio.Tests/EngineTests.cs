// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/EngineTests.swift: il motore visto da fuori, con l'uscita
// fuori linea. Dove il Swift guardava l'uscita del tap qui si guarda quello che esce dal mixer, che è la stessa cosa
// più la somma dei due deck.
using PlayerDSP;
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class EngineTests
{
    const double Rate = Rig.Rate;

    [Fact]
    public async Task CaricaSuonaFermaSalta()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 6);
        var a = rig.Item("a.wav");
        Assert.Equal(EngineState.Idle, rig.Engine.State);
        var loading = rig.Engine.Load(a, autoplay: false);
        Assert.Equal(EngineState.Loading, rig.Engine.State);
        Assert.Equal(a, rig.Engine.CurrentItem);
        await loading;
        Assert.Equal(EngineState.Paused, rig.Engine.State);
        Assert.True(Math.Abs(rig.Engine.Duration - 6) < 0.01);
        Assert.Equal(0, rig.Engine.Position);

        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 0.5, 3));
        Assert.Equal(EngineState.Playing, rig.Engine.State);
        Assert.True(Math.Abs(rig.Engine.LivePosition - rig.Engine.Position) < 0.3);
        Assert.NotEmpty(rig.Engine.BufferedRanges);

        rig.Engine.Pause();
        Assert.Equal(EngineState.Paused, rig.Engine.State);
        rig.Render(0.2);
        var held = rig.Engine.LivePosition;
        rig.Render(0.3);
        Assert.True(Math.Abs(rig.Engine.LivePosition - held) < 0.001);

        rig.Engine.Seek(4);
        Assert.Equal(4, rig.Engine.Position);
        rig.Render(0.2);
        Assert.True(Math.Abs(rig.Engine.LivePosition - 4) < 0.01);
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 4.3, 3));

        // Salto mentre suona.
        rig.Engine.Seek(1);
        Assert.True(rig.RenderUntil(() => rig.Engine.LivePosition > 1.2 && rig.Engine.LivePosition < 2, 3));
        Assert.Equal(EngineState.Playing, rig.Engine.State);

        rig.Engine.Stop();
        Assert.Equal(EngineState.Idle, rig.Engine.State);
        Assert.Equal(0, rig.Engine.Position);
    }

    [Fact]
    public async Task UnSaltoChiestoMentreCaricaValeComePuntoDiPartenza()
    {
        // Riprendere da dove si era rimasti: si carica il brano e si chiede subito il punto.
        using var rig = new Rig();
        var tone = Sine(440, Math.Pow(10, -12.0 / 20), Rate, (int)(8 * Rate));
        rig.Scratch.WriteWav("a.wav", [tone, tone], Rate);
        var loading = rig.Engine.Load(rig.Item("a.wav"), autoplay: false);
        rig.Engine.Seek(5);
        Assert.Equal(5, rig.Engine.Position);
        await loading;
        Assert.Equal(EngineState.Paused, rig.Engine.State);
        Assert.True(Math.Abs(rig.Engine.LivePosition - 5) < 0.01);
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.LivePosition > 5.3 && rig.Engine.LivePosition < 6.5, 3));
        rig.Engine.Pause();
        rig.Render(0.3);
        // Partenza a metà brano: non è l'inizio, quindi entra con la rampa contro i clic, poi è il file com'è.
        var start = rig.StartIndex(0);
        var output = rig.LeftArray;
        Assert.True(MathF.Abs(output[start + 1]) < 0.01);
        var from = (int)(5 * Rate);
        for (var k = 600; k < 3000; k++) Assert.Equal(tone[from + k], output[start + k]);

        // Lo stesso con la partenza automatica.
        var again = rig.Engine.Load(rig.Item("a.wav"), autoplay: true);
        rig.Engine.Seek(3);
        await rig.Run(again);
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.LivePosition > 3.2 && rig.Engine.LivePosition < 4.5, 5));
    }

    [Fact]
    public async Task UnBranoNuovoMentreUnAltroSuona()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 8);
        rig.Scratch.WriteTone("b.wav", 880, -12, 8);
        rig.Scratch.WriteTone("c.wav", 660, -12, 8);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav"), c = rig.Item("c.wav");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(c);
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 0.5, 5));
        // Carico diretto: il vecchio sfuma, il preparato viene scartato, il nuovo suona.
        var loading = rig.Engine.Load(b);
        Assert.Equal(b, rig.Engine.CurrentItem);
        Assert.Null(rig.Engine.PreparedItem);
        await rig.Run(loading);
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 0.4, 5));
        Assert.True(rig.RenderUntil(() => rig.Engine.DeckStates().Count(d => d.Item is not null) == 1, 2));
        Assert.Equal(b, rig.Engine.DeckStates().First(d => d.Item is not null).Item);
        // Due carichi di fila: vale l'ultimo.
        _ = rig.Engine.Load(a);
        await rig.Run(rig.Engine.Load(c));
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.CurrentItem == c && rig.Engine.Position > 0.3, 5));
        rig.Render(0.3);
        var started = rig.Engine.DeckStates().Where(d => d.Started).ToList();
        Assert.Single(started);
        Assert.Equal(c, started[0].Item);
    }

    [Fact]
    public async Task AllaRipresaLaPosizioneNonTornaIndietro()
    {
        // Fra quello che è reso e quello che si sente c'è un tratto: alla ripresa la posizione resta ferma al punto della
        // pausa finché non è passato, non scivola all'indietro.
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 6);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.0, 5));
        rig.Engine.Pause();
        rig.Render(0.3);
        var pausedAt = rig.Engine.LivePosition;
        rig.Engine.Play();
        var lowest = pausedAt;
        for (var i = 0; i < 70; i++)
        {
            lowest = Math.Min(lowest, Math.Min(rig.Engine.LivePosition, rig.Engine.Position));
            rig.Pull();
        }
        Assert.True(lowest >= pausedAt - 0.001, $"la posizione è scesa a {lowest} dalla pausa a {pausedAt}");
        Assert.True(rig.Engine.LivePosition > pausedAt + 0.2);
    }

    [Fact]
    public async Task InPausaInFondoAlBranoPlayLoDàPerFinito()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 3);
        var a = rig.Item("a.wav");
        await rig.Engine.Load(a, autoplay: false);
        rig.Engine.Seek(3);
        rig.Render(0.3);
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Ended, 3));
        Assert.Equal([new AudioEngineEvent.ItemEnded(a)], rig.Endings);
    }

    [Fact]
    public async Task UnSaltoDuranteLaDissolvenzaLaChiude()
    {
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 3));
        rig.Scratch.WriteTone("a.wav", 440, -12, 6);
        rig.Scratch.WriteTone("b.wav", 880, -12, 6);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        // La sovrapposizione comincia a 3 secondi: da lì il brano corrente è il secondo e suonano tutti e due.
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b, 8));
        Assert.Equal(2, rig.Engine.DeckStates().Count(d => d.Started));
        rig.Render(0.5);
        Assert.True(rig.Engine.SkipToPrepared());
        Assert.True(rig.RenderUntil(() => rig.Engine.DeckStates().Count(d => d.Item is not null) == 1, 2));
        Assert.Equal(b, rig.Engine.DeckStates().First(d => d.Item is not null).Item);
        Assert.Equal(EngineState.Playing, rig.Engine.State);
        var before = rig.Engine.LivePosition;
        rig.Render(0.3);
        Assert.True(rig.Engine.LivePosition > before + 0.2);
        // Senza un brano pronto e senza dissolvenza in corso non c'è dove saltare.
        Assert.False(rig.Engine.SkipToPrepared());
    }

    [Fact]
    public async Task DopoUnaPausaRiprendeDaDovEraConUnaRampa()
    {
        using var rig = new Rig();
        var full = Math.Pow(10, -12.0 / 20);
        var tone = Sine(440, full, Rate, (int)(6 * Rate));
        rig.Scratch.WriteWav("a.wav", [tone, tone], Rate);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 0.7, 5));
        rig.Engine.Pause();
        rig.Render(0.4);
        var pausedFrame = (int)rig.Deck(0).Position;
        var pausedAt = rig.Engine.LivePosition;
        Assert.True(Math.Abs(pausedAt - pausedFrame / Rate) < 1e-9);
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.LivePosition > pausedAt + 0.5, 3));
        rig.Engine.Pause();
        rig.Render(0.3);

        // La seconda partenza comincia dal punto della pausa, al campione, e sale in 10 ms invece di partire di colpo.
        var output = rig.LeftArray;
        var start = rig.StartIndex(0);
        Assert.True(MathF.Abs(output[start]) < 0.01);
        var early = output.AsSpan(start, 110).ToArray().Max(MathF.Abs);
        Assert.True(early < full * 0.3);
        var later = Amplitude(output.AsSpan(start + 882, 2205), 440, Rate);
        Assert.True(Math.Abs(later / full - 1) < 0.01);
        for (var k = 500; k < 3000; k++) Assert.Equal(tone[pausedFrame + k], output[start + k]);
    }

    [Fact]
    public async Task IlGuadagnoDiNormalizzazioneValeDallInizio()
    {
        // La sorgente dichiara -8 LUFS, il traguardo è -14: la catena abbassa di 6 dB dal primo campione.
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Normal));
        rig.Scratch.WriteTone("a.wav", 1000, -8, 2.5);
        var loading = rig.Engine.Load(rig.Item("a.wav", lufs: -8));
        Assert.Equal(-6, rig.Engine.CurrentNormalizationGainDB);
        await loading;
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.2, 5));
        rig.Engine.Pause();
        rig.Render(0.3);
        var first = Amplitude(rig.LeftArray.AsSpan(rig.StartIndex(0), 4410), 1000, Rate);
        Assert.True(Math.Abs(ToDecibels(first / Math.Pow(10, -8.0 / 20)) + 6) < 0.05);
    }

    [Fact]
    public async Task UnVolumeScopertoAMetàAscoltoArrivaPiano()
    {
        // Il volume del brano si viene a sapere mentre suona: il guadagno ci arriva in 5 secondi, senza gradini.
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Normal));
        rig.Scratch.WriteTone("a.wav", 1000, -6, 8);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.Equal(0, rig.Engine.CurrentNormalizationGainDB);
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 0.5, 5));
        rig.Engine.SetLoudness(-6, -6, "a.wav");
        Assert.Equal(-8, rig.Engine.CurrentNormalizationGainDB);
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 6.3, 8));
        rig.Engine.Pause();
        rig.Render(0.3);
        var output = rig.LeftArray;
        var full = Math.Pow(10, -6.0 / 20);
        double Level(int index) => ToDecibels(Amplitude(output.AsSpan(index, 441), 1000, Rate) / full);
        var begin = rig.StartIndex(0);
        var end = rig.LastSound() - 1000;
        Assert.True(Math.Abs(Level(begin + 4410)) < 0.05);
        Assert.True(Math.Abs(Level(end - 1000) + 8) < 0.05);
        // Dove comincia a scendere, e che dopo 2,5 secondi è a metà strada (in dB).
        var startOfGlide = -1;
        for (var i = begin; i < end - 441; i += 441) if (Level(i) < -0.05) { startOfGlide = i; break; }
        Assert.True(startOfGlide > 0);
        Assert.True(Math.Abs(Level(startOfGlide + (int)(2.5 * Rate)) + 4) < 0.25);
        Assert.True(Math.Abs(Level(startOfGlide + (int)(5.2 * Rate)) + 8) < 0.05);
        // Nessun gradino: fra una finestra e la successiva il livello cambia di pochissimo.
        var worst = 0.0;
        var previous = Level(begin);
        for (var index = begin + 441; index < end - 441; index += 441)
        {
            var now = Level(index);
            worst = Math.Max(worst, Math.Abs(now - previous));
            previous = now;
        }
        Assert.True(worst < 0.05);
    }

    [Fact]
    public async Task CambiareLEqualizzatoreMentreSuona()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 1000, -20, 5);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 0.8, 5));
        rig.Engine.Settings = rig.Engine.Settings with { Eq = new EQSettings(true, [0, 0, 0, 0, 0, 9, 0, 0, 0, 0], 0, false) };
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 2.5, 5));
        rig.Engine.Pause();
        rig.Render(0.3);
        var output = rig.LeftArray;
        var full = Math.Pow(10, -20.0 / 20);
        var begin = rig.StartIndex(0);
        var end = rig.LastSound() - 1000;
        Assert.True(Math.Abs(ToDecibels(Amplitude(output.AsSpan(begin + 4410, 4410), 1000, Rate) / full)) < 0.05);
        Assert.True(Math.Abs(ToDecibels(Amplitude(output.AsSpan(end - 4410, 4410), 1000, Rate) / full) - 9) < 0.3);
        // Il cambio non fa clic: la curvatura dell'onda resta quella di un seno, mai un salto.
        var w = 2 * Math.PI * 1000 / Rate;
        var natural = full * Math.Pow(10, 9.0 / 20) * w * w;
        var worst = 0.0;
        for (var i = begin + 2; i < end; i++) worst = Math.Max(worst, Math.Abs((double)output[i] - 2 * (double)output[i - 1] + output[i - 2]));
        Assert.True(worst < natural * 1.25);
    }

    [Fact]
    public async Task LeListeHLSVengonoRifiutate()
    {
        using var rig = new Rig();
        await rig.Engine.Load(new EngineItem("hls", new Uri("https://example.invalid/stream/master.m3u8")));
        Assert.True(rig.Engine.State.IsFailed);
        Assert.Contains("unsupported", rig.Engine.State.Message);
    }

    [Fact]
    public async Task UnFileCheNonCÈFallisceSenzaBloccare()
    {
        using var rig = new Rig();
        await rig.Engine.Load(rig.Item("missing.wav"));
        Assert.True(rig.Engine.State.IsFailed);
        // Dopo un errore il motore accetta un altro brano.
        rig.Scratch.WriteTone("ok.wav", 440, -12, 2);
        await rig.Engine.Load(rig.Item("ok.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 0.3, 5));
    }

    [Fact]
    public async Task UnFileSenzaAudioÈRifiutato()
    {
        using var rig = new Rig();
        File.WriteAllText(rig.Scratch.Url("text.wav"), "non sono un file audio");
        await rig.Engine.Load(rig.Item("text.wav"));
        Assert.True(rig.Engine.State.IsFailed);
    }

    [Fact]
    public async Task MonoETantiFormati()
    {
        // Un file mono a 48 kHz su un motore a 44,1: si ricampiona prima della catena, che lo tratta come gli altri.
        using var rig = new Rig(new AudioSettings(new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 0, false), NormalizationTarget.Off));
        rig.Scratch.WriteTone("mono.wav", 1000, -20, 2.5, 48_000, channels: 1);
        await rig.Engine.Load(rig.Item("mono.wav"));
        Assert.True(Math.Abs(rig.Engine.Duration - 2.5) < 0.001);
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.5, 5));
        rig.Engine.Pause();
        rig.Render(0.3);
        var begin = rig.StartIndex(0);
        var level = Amplitude(rig.LeftArray.AsSpan(begin + 22_050, 22_050), 1000, Rate);
        Assert.True(Math.Abs(ToDecibels(level / Math.Pow(10, -20.0 / 20)) - 6) < 0.3);
        // Un canale solo esce uguale dalle due parti.
        Assert.Equal(rig.Left, rig.Right);
    }

    [Fact]
    public async Task LivelliESpettro()
    {
        using var rig = new Rig();
        rig.Engine.IsMeteringEnabled = true;
        rig.Scratch.WriteTone("a.wav", 1000, -12, 4);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.5, 5));
        var levels = rig.Engine.Levels;
        Assert.True(Math.Abs(levels.Left.PeakDB + 12) < 1.5, $"picco {levels.Left.PeakDB}");
        Assert.True(Math.Abs(levels.Left.RmsDB + 15) < 2.0, $"medio {levels.Left.RmsDB}");
        Assert.True(Math.Abs(levels.Right.PeakDB + 12) < 1.5);
        var spectrum = rig.Engine.Spectrum;
        Assert.Equal(32, spectrum.Count);
        var strongest = Enumerable.Range(0, spectrum.Count).MaxBy(i => spectrum[i]);
        var frequencies = new SpectrumAnalyzer(Rate).BandFrequencies;
        Assert.True(Math.Abs(Math.Log2(frequencies[strongest] / 1000)) < 0.5, $"banda più forte a {frequencies[strongest]} Hz");
        Assert.True(Math.Abs(spectrum[strongest] + 12) < 3);
        // In pausa le lancette scendono col tempo che passa davvero.
        rig.Engine.Pause();
        var deadline = DateTime.UtcNow.AddSeconds(4);
        while (rig.Engine.Levels.Left.PeakDB >= -40 && DateTime.UtcNow < deadline)
        {
            rig.Pull();
            await Task.Delay(20, TestContext.Current.CancellationToken);
        }
        Assert.True(rig.Engine.Levels.Left.PeakDB < -40);
        rig.Engine.IsMeteringEnabled = false;
        Assert.Empty(rig.Engine.Spectrum);
    }

    [Fact]
    public void LeUsciteAudioSiElencanoSenzaRompersi()
    {
        // Su questo sistema (senza WASAPI) l'elenco vero è vuoto, ma chiederlo non rompe niente.
        var real = OutputDeviceCatalog.Devices();
        Assert.Equal(real.Count, real.Select(d => d.Uid).Distinct().Count());
        Assert.True(real.Count(d => d.IsDefault) <= 1);

        var devices = new FakeDevices
        {
            List = [new OutputDevice("casse", "Speakers", false), new OutputDevice("cuffie", "Headphones", false)],
            Default = "casse",
        };
        using var rig = new Rig(devices: devices);
        Assert.Equal(devices.Devices(), rig.Engine.OutputDevices);
        Assert.Single(rig.Engine.OutputDevices, d => d.IsDefault);
        Assert.True(rig.Engine.OutputLatency is >= 0 and < 2);
        Assert.Null(rig.Engine.OutputDeviceUid);
        // Un'uscita che non c'è non viene tenuta: si torna a quella di sistema.
        rig.Engine.OutputDeviceUid = "un'uscita che non esiste";
        Assert.Null(rig.Engine.OutputDeviceUid);
        Assert.Null(rig.Output.DeviceUid);
        rig.Engine.OutputDeviceUid = "cuffie";
        Assert.Equal("cuffie", rig.Engine.OutputDeviceUid);
        Assert.Equal("cuffie", rig.Output.DeviceUid);
        // L'uscita scelta sparisce (cuffie staccate): si torna a quella di sistema.
        devices.List = [new OutputDevice("casse", "Speakers", false)];
        devices.RaiseChanged();
        Assert.Null(rig.Engine.OutputDeviceUid);
        Assert.Single(rig.Engine.OutputDevices);
    }

    [Fact]
    public void LaCurvaPerUscitaVieneRicordata()
    {
        var devices = new FakeDevices { List = [new OutputDevice("cuffie", "Headphones", true)], Default = "cuffie" };
        using var rig = new Rig(devices: devices);
        var curve = new EQSettings(true, [3, 2, 1], 0, true);
        rig.Engine.Settings = rig.Engine.Settings with { RememberEQPerDevice = true };
        rig.Engine.Settings = rig.Engine.Settings with { Eq = curve };
        Assert.Equal(curve, rig.Engine.Settings.DeviceEQ["cuffie"]);
        // Spento, i cambi non toccano più la memoria.
        rig.Engine.Settings = rig.Engine.Settings with { RememberEQPerDevice = false };
        rig.Engine.Settings = rig.Engine.Settings with { Eq = EQSettings.Flat };
        Assert.Equal(curve, rig.Engine.Settings.DeviceEQ["cuffie"]);
    }

    [Fact]
    public void CambiandoUscitaTornaLaSuaCurva()
    {
        var devices = new FakeDevices
        {
            List = [new OutputDevice("casse", "Speakers", false), new OutputDevice("cuffie", "Headphones", false)],
            Default = "casse",
        };
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, rememberEQPerDevice: true), devices: devices);
        var speakers = new EQSettings(true, [-6, -3], 0, true);
        var headphones = new EQSettings(true, [0, 0, 0, 0, 0, 0, 0, 3, 3, 3], 0, true);
        rig.Engine.Settings = rig.Engine.Settings with { Eq = speakers };
        // Le cuffie diventano l'uscita di sistema: non hanno ancora una curva, prendono quella di adesso.
        devices.Default = "cuffie";
        devices.RaiseChanged();
        Assert.Equal(speakers, rig.Engine.Settings.Eq);
        rig.Engine.Settings = rig.Engine.Settings with { Eq = headphones };
        // Si torna alle casse: torna la loro curva, e quella delle cuffie resta ricordata.
        devices.Default = "casse";
        devices.RaiseChanged();
        Assert.Equal(speakers, rig.Engine.Settings.Eq);
        Assert.Equal(headphones, rig.Engine.Settings.DeviceEQ["cuffie"]);
    }

    [Fact]
    public async Task GliEventiArrivanoAncheComeFlusso()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 1.0);
        var a = rig.Item("a.wav");
        await rig.Engine.Load(a);
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Ended, 3));
        var seen = new List<AudioEngineEvent>();
        while (rig.Engine.Events.TryRead(out var e)) seen.Add(e);
        Assert.Contains(new AudioEngineEvent.NeedsNext(a), seen);
        Assert.Equal(new AudioEngineEvent.ItemEnded(a), seen[^1]);
    }
}
