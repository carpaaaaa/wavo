// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/OfflineTests.swift.
using PlayerDSP;
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

/// <summary>Gli stessi passaggi del lettore, ma fuori linea: qui la somma dei due deck si vede, e si controlla al campione.</summary>
public class OfflineTests
{
    const double Rate = 44_100;

    private static DecodedAudio Tone(double frequency, double seconds, double amplitude = 0.25)
    {
        var s = Sine(frequency, amplitude, Rate, (int)(seconds * Rate));
        return new DecodedAudio(Rate, [s, (float[])s.Clone()]);
    }

    private static EngineItem Item(string id, string? album = null) => new(id, new Uri($"file:///tmp/{id}.wav"), albumId: album);

    [Fact]
    public void LaDissolvenzaTieneLaPotenzaCostante()
    {
        var settings = new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 2);
        DecodedAudio a = Tone(440, 5), b = Tone(880, 5);
        var plan = TransitionPlanner.Plan(settings, Item("a"), new TrackTiming(5), Item("b"), new TrackTiming(5));
        Assert.Equal(new TransitionPlan(TransitionKind.Crossfade, 2, 3, 5, 0, FadeCurve.EqualPower), plan);
        var mixed = OfflineRenderer.RenderTransition(a, b, plan, settings);
        // Tre secondi del primo da solo, due insieme, tre del secondo da solo.
        Assert.Equal((int)(8 * Rate), mixed.Frames);
        var output = mixed.Channels[0];
        (double Down, double Up) Levels(double seconds)
        {
            var window = output.AsSpan((int)(seconds * Rate), 4410);
            return (Amplitude(window, 440, Rate) / 0.25, Amplitude(window, 880, Rate) / 0.25);
        }
        var before = Levels(2.0);
        Assert.True(Math.Abs(before.Down - 1) < 0.001 && before.Up < 0.001);
        var after = Levels(6.0);
        Assert.True(after.Down < 0.001 && Math.Abs(after.Up - 1) < 0.001);
        // Lungo tutta la sovrapposizione: chi scende e chi sale, sommati in potenza, fanno uno.
        for (var t = 3.05; t < 4.85; t += 0.1)
        {
            var (down, up) = Levels(t);
            Assert.True(Math.Abs(down * down + up * up - 1) < 0.01, $"a {t} s: {down}, {up}");
        }
        var middle = Levels(3.95);
        Assert.True(Math.Abs(middle.Down - Math.Cos(0.5 * Math.PI / 2)) < 0.02);
        Assert.True(Math.Abs(middle.Up - Math.Sin(0.5 * Math.PI / 2)) < 0.02);
    }

    [Fact]
    public void AttaccatiSenzaCurvaÈIlFileContinuo()
    {
        // Un seno tagliato in due, senza dissolvenza: la resa è il seno intero, al bit.
        var settings = new AudioSettings(normalization: NormalizationTarget.Off);
        var whole = Sine(333, 0.3, Rate, 60_000);
        var a = new DecodedAudio(Rate, [whole[..25_000]]);
        var b = new DecodedAudio(Rate, [whole[25_000..]]);
        var plan = TransitionPlanner.Plan(settings, Item("a"), new TrackTiming(a.Duration), Item("b"), new TrackTiming(b.Duration));
        Assert.True(plan.Kind == TransitionKind.Gapless && plan.Overlap == 0);
        var output = OfflineRenderer.RenderTransition(a, b, plan, settings);
        Assert.Single(output.Channels);
        Assert.Equal(whole, output.Channels[0]);
    }

    [Fact]
    public void AttaccatiConLaCurvaContinuanoComeUnFlussoSolo()
    {
        // Con l'equalizzatore acceso e la memoria dei filtri passata di mano, il risultato è quello di un flusso solo.
        var settings = new AudioSettings(eq: new EQSettings(true, [9, 6, 3, 0, -2, 0, 2, 0, 3, 5], -9, false), normalization: NormalizationTarget.Off);
        var noise = new Noise(31);
        var whole = noise.Samples(50_000, 0.3f);
        var a = new DecodedAudio(Rate, [whole[..22_000], whole[..22_000]]);
        var b = new DecodedAudio(Rate, [whole[22_000..], whole[22_000..]]);
        var plan = TransitionPlanner.Plan(settings, Item("a"), new TrackTiming(a.Duration), Item("b"), new TrackTiming(b.Duration));
        var joined = OfflineRenderer.RenderTransition(a, b, plan, settings);
        var single = OfflineRenderer.Render(new DecodedAudio(Rate, [whole, (float[])whole.Clone()]), settings);
        var worst = joined.Channels[0].Zip(single.Channels[0]).Max(p => MathF.Abs(p.First - p.Second));
        Assert.True(worst < 1e-6);
    }

    [Fact]
    public void IlSilenzioSiTagliaSoloSeChiesto()
    {
        DecodedAudio Padded(double frequency)
        {
            var silence = new float[(int)(Rate * 0.5)];
            var body = Sine(frequency, 0.25, Rate, (int)(Rate * 2), phase: 1);
            return new DecodedAudio(Rate, [silence.Concat(body).Concat(silence).ToArray()]);
        }
        DecodedAudio a = Padded(440), b = Padded(880);
        var timing = new TrackTiming(3, 0.5, 0.5);

        var settings = new AudioSettings(normalization: NormalizationTarget.Off);
        var keep = TransitionPlanner.Plan(settings, Item("a"), timing, Item("b"), timing);
        Assert.True(keep.OutgoingEnd == 3 && keep.IncomingStart == 0);
        var kept = OfflineRenderer.RenderTransition(a, b, keep, settings);
        Assert.Equal((int)(Rate * 6), kept.Frames);
        // Fra i due toni resta un secondo di silenzio.
        Assert.True(kept.Channels[0].AsSpan((int)(Rate * 2.5), (int)Rate).ToArray().All(v => v == 0));

        settings = settings with { TrimSilence = true };
        var cut = TransitionPlanner.Plan(settings, Item("a"), timing, Item("b"), timing);
        Assert.True(cut.OutgoingEnd == 2.5 && cut.IncomingStart == 0.5 && cut.Kind == TransitionKind.Gapless);
        var trimmed = OfflineRenderer.RenderTransition(a, b, cut, settings);
        Assert.Equal((int)(Rate * 5), trimmed.Frames);
        // Il secondo tono comincia dove finisce il primo, senza un campione di vuoto.
        var join = (int)(Rate * 2.5);
        Assert.NotEqual(0, trimmed.Channels[0][join - 1]);
        Assert.NotEqual(0, trimmed.Channels[0][join]);
        Assert.True(Amplitude(trimmed.Channels[0].AsSpan(join - 4410, 4410), 440, Rate) > 0.24);
        Assert.True(Amplitude(trimmed.Channels[0].AsSpan(join, 4410), 880, Rate) > 0.24);
    }

    [Fact]
    public void AncheLaSommaDeiDueDeckRestaSottoIlTetto()
    {
        // Il caso peggiore: lo stesso segnale forte sui due deck, in fase, con una curva che alza. Ogni deck ha il suo
        // limitatore e non vede l'altro, ma durante la sovrapposizione si tiene sotto la sua parte del tetto.
        var settings = new AudioSettings(eq: new EQSettings(true, [0, 0, 0, 0, 6, 6, 6, 0, 0, 0], 0, false),
                                         normalization: NormalizationTarget.Off, crossfadeSeconds: 2);
        DecodedAudio a = Tone(1000, 4, 0.9), b = Tone(1000, 4, 0.9);
        var ceiling = Math.Pow(10, -1.0 / 20);
        var alone = OfflineRenderer.Render(a, settings);
        double alonePeak = Peak(alone.Channels[0]);
        Assert.True(alonePeak <= ceiling + 1e-6);
        Assert.True(alonePeak > ceiling * 0.99);
        var plan = TransitionPlanner.Plan(settings, Item("a"), new TrackTiming(4), Item("b"), new TrackTiming(4));
        var mixed = OfflineRenderer.RenderTransition(a, b, plan, settings);
        double peak = Peak(mixed.Channels[0]);
        Assert.True(peak <= ceiling + 1e-4, $"la somma arriva a {peak}");
        // E non è stata abbassata più del dovuto: a metà dissolvenza la somma tocca ancora il tetto.
        var middle = (int)(3.0 * Rate);
        Assert.True(Peak(mixed.Channels[0].AsSpan(middle - 2205, 4410)) > ceiling * 0.97);
    }

    [Fact]
    public void MusicaSottoIlTettoNonVieneToccataDallaDivisione()
    {
        // Due brani a -12 dBFS: durante la dissolvenza il limitatore non deve fare niente.
        var settings = new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 2);
        DecodedAudio a = Tone(440, 4), b = Tone(880, 4);
        var plan = TransitionPlanner.Plan(settings, Item("a"), new TrackTiming(4), Item("b"), new TrackTiming(4));
        var limited = OfflineRenderer.RenderTransition(a, b, plan, settings);
        var free = OfflineRenderer.RenderTransition(a, b, plan, settings with { LimiterEnabled = false });
        Assert.Equal(limited, free);
    }

    [Fact]
    public void FrequenzeDiverseNonSiPossonoSommareFuoriLinea()
    {
        var a = new DecodedAudio(44_100, [[0, 0]]);
        var b = new DecodedAudio(48_000, [[0, 0]]);
        var plan = new TransitionPlan(TransitionKind.Gapless, 0, 0, 0, 0, FadeCurve.EqualPower);
        Assert.Throws<OfflineRenderer.SampleRateMismatchException>(() => OfflineRenderer.RenderTransition(a, b, plan, new AudioSettings()));
    }
}

public class PlannerTests
{
    private static EngineItem Item(string id, string? album = null) => new(id, new Uri($"file:///tmp/{id}"), albumId: album);

    private static TransitionPlan Plan(AudioSettings settings, EngineItem? a = null, EngineItem? b = null, double durationA = 200,
                                       double durationB = 180, double? earliest = null) =>
        TransitionPlanner.Plan(settings, a ?? Item("a"), new TrackTiming(durationA), b ?? Item("b"), new TrackTiming(durationB), earliest);

    [Fact]
    public void ZeroÈSpentoDavvero()
    {
        var p = Plan(new AudioSettings(crossfadeSeconds: 0));
        Assert.Equal(TransitionKind.Gapless, p.Kind);
        Assert.Equal(0, p.Overlap);
        Assert.True(p.OutgoingStart == 200 && p.OutgoingEnd == 200 && p.IncomingStart == 0);
        Assert.Equal(FadeEnvelope.Unity, p.OutgoingEnvelope(48_000));
        Assert.Equal(FadeEnvelope.Unity, p.IncomingEnvelope(48_000));
    }

    [Fact]
    public void LaDissolvenzaVaDaZeroADodici()
    {
        Assert.Equal(5, Plan(new AudioSettings(crossfadeSeconds: 5)).Overlap);
        Assert.Equal(12, Plan(new AudioSettings(crossfadeSeconds: 12)).Overlap);
        Assert.Equal(12, Plan(new AudioSettings(crossfadeSeconds: 40)).Overlap);
        Assert.Equal(0, Plan(new AudioSettings(crossfadeSeconds: -3)).Overlap);
        Assert.Equal(12, new AudioSettings(crossfadeSeconds: 99).CrossfadeSeconds);
        var s = new AudioSettings() with { CrossfadeSeconds = double.NaN };
        Assert.Equal(0, s.CrossfadeSeconds);
        var p = Plan(new AudioSettings(crossfadeSeconds: 8));
        Assert.True(p.Kind == TransitionKind.Crossfade && p.OutgoingStart == 192 && p.OutgoingEnd == 200);
        FadeEnvelope output = p.OutgoingEnvelope(44_100), incoming = p.IncomingEnvelope(44_100);
        Assert.Equal(new FadeSegment(192 * 44_100, 8 * 44_100, FadeCurve.EqualPower), output.FadeOut);
        Assert.Equal(new FadeSegment(0, 8 * 44_100, FadeCurve.EqualPower), incoming.FadeIn);
    }

    [Fact]
    public void StessoAlbumNienteDissolvenza()
    {
        EngineItem a = Item("a", "x"), b = Item("b", "x"), c = Item("c", "y");
        Assert.Equal(TransitionKind.Gapless, Plan(new AudioSettings(crossfadeSeconds: 6, smartCrossfade: true), a, b).Kind);
        Assert.Equal(6, Plan(new AudioSettings(crossfadeSeconds: 6, smartCrossfade: true), a, c).Overlap);
        Assert.Equal(6, Plan(new AudioSettings(crossfadeSeconds: 6, smartCrossfade: false), a, b).Overlap);
        // Senza album dichiarato non si può dire che siano lo stesso.
        Assert.Equal(6, Plan(new AudioSettings(crossfadeSeconds: 6, smartCrossfade: true)).Overlap);
        Assert.False(TransitionPlanner.IsSameAlbum(Item("a", ""), Item("b", "")));
    }

    [Fact]
    public void BraniCortiNonSiSciolgonoPerIntero()
    {
        // Mai più di metà di un brano.
        Assert.Equal(5, Plan(new AudioSettings(crossfadeSeconds: 12), durationA: 10, durationB: 200).Overlap);
        Assert.Equal(4, Plan(new AudioSettings(crossfadeSeconds: 12), durationA: 200, durationB: 8).Overlap);
    }

    [Fact]
    public void SeÈTardiLaDissolvenzaSiAccorcia()
    {
        // Mancano 3 secondi alla fine e si può partire da 197,5: restano 2,5 secondi di dissolvenza, non 8.
        var p = Plan(new AudioSettings(crossfadeSeconds: 8), earliest: 197.5);
        Assert.True(Math.Abs(p.Overlap - 2.5) < 1e-9);
        Assert.True(Math.Abs(p.OutgoingStart - 197.5) < 1e-9);
        // Troppo tardi per qualunque dissolvenza: si attacca alla fine.
        var late = Plan(new AudioSettings(crossfadeSeconds: 8), earliest: 199.995);
        Assert.True(late.Kind == TransitionKind.Gapless && late.OutgoingStart == 200);
    }

    [Fact]
    public void IlSilenzioTagliato()
    {
        var settings = new AudioSettings(crossfadeSeconds: 4, trimSilence: true);
        var timingA = new TrackTiming(100, 1, 3);
        var timingB = new TrackTiming(50, 0.8, 2);
        var p = TransitionPlanner.Plan(settings, Item("a"), timingA, Item("b"), timingB);
        Assert.True(p.OutgoingEnd == 97 && p.OutgoingStart == 93 && p.IncomingStart == 0.8 && p.Overlap == 4);
        var q = TransitionPlanner.Plan(settings with { TrimSilence = false }, Item("a"), timingA, Item("b"), timingB);
        Assert.True(q.OutgoingEnd == 100 && q.IncomingStart == 0);
        // Un brano tutto silenzio non finisce prima di cominciare.
        var empty = TransitionPlanner.Plan(settings, Item("a"), new TrackTiming(10, 10, 0), Item("b"), new TrackTiming(10, 10, 0));
        Assert.True(empty.OutgoingEnd > 0 && empty.IncomingStart < 10 && empty.OutgoingStart >= 0);
    }

    [Fact]
    public void QuandoChiedereIlSeguito()
    {
        Assert.Equal(30, TransitionPlanner.NeedsNextLead(0));
        Assert.Equal(30, TransitionPlanner.NeedsNextLead(12));
        Assert.Equal(30, TransitionPlanner.NeedsNextLead(25));
        Assert.Equal(0.15, TransitionPlanner.ManualSkipFade);
    }
}
