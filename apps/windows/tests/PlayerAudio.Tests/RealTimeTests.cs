// Prove nuove, senza un corrispettivo nel Swift: i comandi dati uno dopo l'altro senza audio in mezzo, il salto in un
// file remoto, e il motore col costruttore pubblico e il battito suo (la strada che userà il lettore dell'app).
using System.Collections.Concurrent;
using PlayerDSP;
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class RealTimeTests
{
    const double Rate = Rig.Rate;

    [Fact]
    public async Task PausaESaltoSenzaAudioInMezzo()
    {
        // Pausa e poi salto, prima che la discesa della pausa sia resa: il deck resta fermo, al punto nuovo.
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 6);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.0, 5));
        rig.Engine.Pause();
        rig.Engine.Seek(4);
        Assert.Equal(EngineState.Paused, rig.Engine.State);
        Assert.DoesNotContain(rig.Engine.DeckStates(), d => d.Started);
        Assert.Equal(4, rig.Engine.LivePosition, 9);
        rig.Render(0.2);
        Assert.Equal(4, rig.Engine.LivePosition, 9);
        Assert.True(rig.Left.Skip(rig.Left.Count - 4410).All(v => v == 0));
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.LivePosition > 4.2, 2));
    }

    [Fact]
    public async Task SaltoEPausaSenzaAudioInMezzo()
    {
        // Salto e poi pausa, prima che il salto sia arrivato: il salto non si perde e il deck si ferma lì.
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 6);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.0, 5));
        rig.Engine.Seek(4);
        rig.Engine.Pause();
        Assert.Equal(EngineState.Paused, rig.Engine.State);
        Assert.DoesNotContain(rig.Engine.DeckStates(), d => d.Started);
        Assert.Equal(4, rig.Engine.LivePosition, 9);
        rig.Render(0.2);
        Assert.Equal(4, rig.Engine.Position, 9);
        Assert.True(rig.Left.Skip(rig.Left.Count - 4410).All(v => v == 0));
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.LivePosition > 4.2, 2));
    }

    [Fact]
    public async Task UnSaltoInUnFileRemotoRipartedalPuntoGiusto()
    {
        // Il nastro di prima si butta, il lavoratore riparte dal punto nuovo: dopo la rampa esce il file da lì, al bit.
        var server = new FakeServer();
        using var rig = new Rig(http: server.Client());
        var noise = new Noise(77);
        float[] left = noise.Samples(6 * Rig.Rate, 0.3f), right = noise.Samples(6 * Rig.Rate, 0.3f);
        server.Serve("/noise.wav", Scratch.WavBytes([left, right], Rig.Rate), "audio/wav");
        await rig.Engine.Load(new EngineItem("remote", FakeServer.Address("/noise.wav")));
        Assert.True(await rig.Until(() => rig.Engine.Position > 0.5, 5));
        var asked = rig.Left.Count;
        rig.Engine.Seek(2);
        Assert.True(await rig.Until(() => rig.Engine.LivePosition > 2.5, 5));
        var output = rig.LeftArray;
        var from = 2 * Rig.Rate;
        // Dove è atterrato: il campione 2 s + 1000 del file, che col rumore compare una volta sola.
        var landed = Array.IndexOf(output, left[from + 1000], asked) - 1000;
        Assert.True(landed > asked, "il punto nuovo non compare nell'uscita");
        for (var k = 600; k < 3000; k++) Assert.Equal(left[from + k], output[landed + k]);
        Assert.Equal(right[from + 2000], rig.Right[landed + 2000]);
    }

    [Fact]
    public async Task IlMotoreColSuoBattitoSuonaDaSolo()
    {
        // Costruttore pubblico, battito suo, uscita muta che va col tempo vero: due brani brevi, il seguito dato quando
        // viene chiesto, e gli eventi che arrivano da soli.
        using var scratch = new Scratch();
        scratch.WriteTone("a.wav", 440, -12, 0.6);
        scratch.WriteTone("b.wav", 880, -12, 0.6);
        var a = new EngineItem("a", new Uri(scratch.Url("a.wav")));
        var b = new EngineItem("b", new Uri(scratch.Url("b.wav")));
        using var engine = new AudioEngine(new AudioSettings(normalization: NormalizationTarget.Off),
                                           new LoudnessAnalyzer(scratch.Url("cache")), new NullAudioOutput(44_100, realTime: true),
                                           devices: new NoOutputDevices())
        {
            LoudnessAnalysis = LoudnessAnalysisPolicy.Never,
        };
        var seen = new ConcurrentQueue<AudioEngineEvent>();
        var ended = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        engine.OnNeedsNext = after =>
        {
            seen.Enqueue(new AudioEngineEvent.NeedsNext(after));
            if (after == a) engine.PrepareNext(b);
        };
        engine.OnTransition = (from, to) => seen.Enqueue(new AudioEngineEvent.Transition(from, to));
        engine.OnItemEnded = item =>
        {
            seen.Enqueue(new AudioEngineEvent.ItemEnded(item));
            if (item == b) ended.TrySetResult();
        };
        var changes = new ConcurrentQueue<string>();
        engine.PropertyChanged += (_, e) => changes.Enqueue(e.PropertyName ?? "");
        await engine.Load(a);
        var finished = await Task.WhenAny(ended.Task, Task.Delay(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken));
        Assert.Same(ended.Task, finished);
        Assert.True(await Rig.Eventually(() => engine.State == EngineState.Ended));
        var ordered = seen.Where(e => e is not AudioEngineEvent.NeedsNext).ToList();
        Assert.Equal([new AudioEngineEvent.Transition(a, b), new AudioEngineEvent.ItemEnded(a), new AudioEngineEvent.ItemEnded(b)], ordered);
        Assert.Contains(nameof(AudioEngine.State), changes);
        Assert.Contains(nameof(AudioEngine.Position), changes);
        Assert.True(Math.Abs(engine.Position - 0.6) < 0.01);
    }
}
