// Traduzione di Packages/PlayerAudio/Tests/PlayerDSPTests/DynamicsTests.swift.
using static PlayerDSP.Tests.Aiuti;

namespace PlayerDSP.Tests;

public class LimiterTests
{
    static readonly float Ceiling = MathF.Pow(10, -1f / 20);

    [Fact]
    public void NessunCampioneSuperaIlTetto()
    {
        // Un seno spinto a +6 dB sopra il fondo scala, poi rumore forte: l'uscita non passa mai -1 dBFS.
        foreach (var rate in new[] { 44_100.0, 48_000, 96_000 })
        {
            foreach (var channels in new[] { 1, 2 })
            {
                var limiter = new Limiter(rate, channels);
                var noise = new Noise(3);
                var l = Concat(Sine(220, Math.Pow(10, 6.0 / 20), rate, (int)rate), noise.Samples((int)(rate / 2), 3));
                var r = l.Select(v => -v * 0.7f).ToArray();
                RunStereo(l, r, 441, (lp, rp, n, _) => limiter.Process(lp, channels == 2 ? rp : default, n));
                Assert.True(Peak(l) <= Ceiling);
                if (channels == 2) Assert.True(Peak(r) <= Ceiling);
                // E lavora davvero: il livello che esce resta vicino al tetto, non è un taglio a zero.
                Assert.True(Peak(l.AsSpan((int)(rate / 2))) > Ceiling * 0.95f);
            }
        }
    }

    [Fact]
    public void SottoIlTettoPassaIdenticoDopoIlRitardo()
    {
        const double rate = 48_000;
        var limiter = new Limiter(rate, 2);
        Assert.Equal(240, limiter.LatencyFrames);
        var noise = new Noise(11);
        var originalL = noise.Samples(30_000, 0.85f);
        var originalR = noise.Samples(30_000, 0.85f);
        float[] l = (float[])originalL.Clone(), r = (float[])originalR.Clone();
        RunStereo(l, r, 257, (lp, rp, n, _) => limiter.Process(lp, rp, n));
        var d = limiter.LatencyFrames;
        Assert.Equal(originalL[..(30_000 - d)], l[d..]);
        Assert.Equal(originalR[..(30_000 - d)], r[d..]);
        Assert.True(All(l.AsSpan(0, d), v => v == 0));
        Assert.Equal(0, limiter.GainReductionDB);
    }

    [Fact]
    public void DopoUnPiccoTornaTrasparente()
    {
        // Un colpo forte, poi segnale normale: passato il rilascio l'uscita torna identica all'entrata ritardata.
        const double rate = 48_000;
        var limiter = new Limiter(rate, 1);
        var noise = new Noise(5);
        var x = noise.Samples(2000, 4);
        var quiet = noise.Samples(96_000, 0.5f);
        x = Concat(x, quiet);
        var original = (float[])x.Clone();
        RunMono(x, (p, n, _) => limiter.Process(p, default, n));
        var d = limiter.LatencyFrames;
        Assert.True(Peak(x) <= Ceiling);
        // Subito dopo il colpo il guadagno è ancora basso.
        Assert.True(MathF.Abs(x[2000 + d + 100]) < MathF.Abs(original[2000 + 100]) * 0.9f || original[2000 + 100] == 0);
        Assert.Equal(original[60_000..(original.Length - d)], x[(60_000 + d)..]);
    }

    [Fact]
    public void IlGuadagnoScendePianoPrimaDelPicco()
    {
        // Segnale costante con un gradino più alto del tetto: guardando avanti, il guadagno comincia a scendere prima del
        // gradino e ci arriva senza salti.
        const double rate = 48_000;
        var limiter = new Limiter(rate, 1);
        var d = limiter.LatencyFrames;
        var x = Concat(Repeat(0.5f, 4000), Repeat(2.0f, 4000));
        RunMono(x, 100, (p, n, _) => limiter.Process(p, default, n));
        // Uscita divisa per l'entrata ritardata: è il guadagno applicato.
        var gain = Repeat(1, 8000);
        for (var i = d; i < 8000; i++) gain[i] = x[i] / (i - d < 4000 ? 0.5f : 2.0f);
        var target = Ceiling / 2;
        Assert.Equal(1, gain[4000 + d - 2 * d]);                      // lontano dal gradino: intatto
        Assert.True(gain[4000 + d - d / 2] < 0.9);                     // a metà finestra: già in discesa
        Assert.True(MathF.Abs(gain[4000 + d] - target) < 1e-4);        // sul gradino: arrivato
        var step = LargestStep(gain.AsSpan(d));
        Assert.True(step < (1 - target) / d * 1.2f);                   // discesa in linea retta lungo la finestra
    }

    [Fact]
    public void IDueCanaliScendonoInsieme()
    {
        // Solo la sinistra supera il tetto: anche la destra viene abbassata della stessa quantità.
        const double rate = 48_000;
        var limiter = new Limiter(rate, 2);
        var l = Repeat(2.0f, 6000);
        var r = Repeat(0.25f, 6000);
        RunStereo(l, r, (lp, rp, n, _) => limiter.Process(lp, rp, n));
        Assert.True(MathF.Abs(l[5000] - Ceiling) < 1e-5);
        Assert.True(MathF.Abs(r[5000] - 0.25f * Ceiling / 2) < 1e-5);
    }

    [Fact]
    public void SpentoRitardaSoltanto()
    {
        var limiter = new Limiter(48_000, 1) { IsEnabled = false };
        var original = Sine(500, 3, 48_000, 5000);
        var x = (float[])original.Clone();
        RunMono(x, (p, n, _) => limiter.Process(p, default, n));
        var d = limiter.LatencyFrames;
        Assert.Equal(original[..(5000 - d)], x[d..]);
    }

    [Fact]
    public void SenzaRitardoNessunCampioneSuperaIlTetto()
    {
        foreach (var rate in new[] { 44_100.0, 48_000, 96_000 })
        {
            foreach (var block in new[] { 64, 480, 3779, 8208 })
            {
                var limiter = new Limiter(rate, 2, maxBlockFrames: 4096);
                var noise = new Noise(3);
                var l = Concat(Sine(220, Math.Pow(10, 6.0 / 20), rate, (int)rate), noise.Samples((int)(rate / 2), 3));
                var r = l.Select(v => v * 0.5f).ToArray();
                RunStereo(l, r, block, (lp, rp, n, _) => limiter.ProcessWithoutLatency(lp, rp, n));
                Assert.True(Peak(l) <= Ceiling);
                Assert.True(Peak(r) <= Ceiling);
                Assert.True(Peak(l.AsSpan((int)(rate / 2))) > Ceiling * 0.95f);
            }
        }
    }

    [Fact]
    public void SenzaRitardoSottoIlTettoPassaIdenticoSubito()
    {
        var limiter = new Limiter(44_100, 2);
        var noise = new Noise(21);
        var originalL = noise.Samples(20_000, 0.89f);
        var originalR = noise.Samples(20_000, 0.89f);
        float[] l = (float[])originalL.Clone(), r = (float[])originalR.Clone();
        RunStereo(l, r, 3779, (lp, rp, n, _) => limiter.ProcessWithoutLatency(lp, rp, n));
        Assert.Equal(originalL, l);
        Assert.Equal(originalR, r);
    }

    [Fact]
    public void SenzaRitardoGuardaAvantiDentroIlBlocco()
    {
        // Gradino a metà blocco: il guadagno comincia a scendere prima, come nel modo con ritardo.
        var limiter = new Limiter(48_000, 1);
        var x = Concat(Repeat(0.5f, 2000), Repeat(2.0f, 2000));
        limiter.ProcessWithoutLatency(x, default, 4000);
        Assert.Equal(0.5f, x[1000]);
        Assert.True(x[1990] < 0.5f);
        Assert.True(MathF.Abs(x[2000] - Ceiling) < 1e-5);
        var before = LargestStep(x.AsSpan(0, 2000));
        Assert.True(before < 0.5f / 240 * 1.2f);
        // Poi torna trasparente.
        var noise = new Noise(2);
        var quiet = noise.Samples(60_000, 0.5f);
        var y = (float[])quiet.Clone();
        RunMono(y, 4096, (p, n, _) => limiter.ProcessWithoutLatency(p, default, n));
        Assert.Equal(quiet[50_000..], y[50_000..]);
    }

    [Fact]
    public void IlTettoSiPuòDividere()
    {
        // Con una scala per campione il tetto vale solo in parte: serve quando due brani si sovrappongono.
        foreach (var delayed in new[] { true, false })
        {
            var limiter = new Limiter(48_000, 1);
            var x = Repeat(0.8f, 6000);
            var scale = Repeat(0.5f, 6000);
            if (delayed) limiter.Process(x, default, 6000, ceilingScale: scale);
            else limiter.ProcessWithoutLatency(x, default, 6000, ceilingScale: scale);
            Assert.True(MathF.Abs(x[5000] - Ceiling * 0.5f) < 1e-5);
            Assert.True(Peak(x.AsSpan(1000)) <= Ceiling * 0.5f + 1e-6f);
        }
    }

    [Fact]
    public void ResetDimenticaTutto()
    {
        var limiter = new Limiter(48_000, 1);
        var loud = Repeat(3, 1000);
        RunMono(loud, (p, n, _) => limiter.Process(p, default, n));
        limiter.Reset();
        var x = Repeat(0.5f, 1000);
        RunMono(x, (p, n, _) => limiter.Process(p, default, n));
        Assert.True(All(x.AsSpan(0, 240), v => v == 0));
        Assert.True(All(x.AsSpan(240), v => v == 0.5f));
    }
}

public class FadeTests
{
    [Fact]
    public void LeCurveAPotenzaCostante()
    {
        // Chi esce e chi entra, sommati in potenza, fanno sempre uno.
        for (var i = 0; i <= 1000; i++)
        {
            var t = i / 1000.0;
            double a = FadeCurve.EqualPower.GainIn(t), b = FadeCurve.EqualPower.GainOut(t);
            Assert.True(Math.Abs(a * a + b * b - 1) < 1e-6);
            // Le curve lineari sommano a uno in ampiezza.
            Assert.True(Math.Abs((double)FadeCurve.Linear.GainIn(t) + FadeCurve.Linear.GainOut(t) - 1) < 1e-6);
        }
        Assert.True(FadeCurve.EqualPower.GainIn(0) == 0 && FadeCurve.EqualPower.GainIn(1) == 1);
        Assert.True(FadeCurve.EqualPower.GainOut(0) == 1 && MathF.Abs(FadeCurve.EqualPower.GainOut(1)) < 1e-7);
        Assert.True(FadeCurve.Linear.GainIn(-3) == 0 && FadeCurve.Linear.GainIn(9) == 1);
    }

    [Fact]
    public void DueBraniInDissolvenzaTengonoLaPotenza()
    {
        // Il primo esce negli ultimi 3 secondi, il secondo entra nei suoi primi 3: campione per campione, la somma dei
        // quadrati dei due guadagni resta uno.
        const double rate = 48_000;
        var length = (long)(3 * rate);
        var endOfFirst = (long)(10 * rate);
        var output = FadeEnvelope.WithFadeOut(new FadeSegment(endOfFirst - length, length, FadeCurve.EqualPower));
        var incoming = FadeEnvelope.WithFadeIn(new FadeSegment(0, length, FadeCurve.EqualPower));
        var worst = 0.0;
        for (long i = 0; i < length; i += 7)
        {
            double a = output.Gain(endOfFirst - length + i), b = incoming.Gain(i);
            worst = Math.Max(worst, Math.Abs(a * a + b * b - 1));
        }
        Assert.True(worst < 1e-6);
        Assert.Equal(1, output.Gain(0));
        Assert.Equal(0, output.Gain(endOfFirst + 5));
        Assert.Equal(1, incoming.Gain(length + 1));
        Assert.Equal(0, incoming.Gain(-1));
    }

    [Fact]
    public void LaParteDelTettoDuranteUnaSovrapposizione()
    {
        // Chi esce e chi entra si dividono il tetto in proporzione ai loro guadagni: le due parti sommate fanno sempre
        // uno, e a metà di una dissolvenza a potenza costante ognuno è a metà tetto (3 dB sotto il suo livello).
        const long length = 48_000;
        foreach (var curve in new[] { FadeCurve.EqualPower, FadeCurve.Linear })
        {
            var output = FadeEnvelope.WithFadeOut(new FadeSegment(100_000, length, curve));
            var incoming = FadeEnvelope.WithFadeIn(new FadeSegment(0, length, curve));
            for (long i = 0; i < length; i += 97)
            {
                float a = output.OverlapShare(100_000 + i), b = incoming.OverlapShare(i);
                Assert.True(MathF.Abs(a + b - 1) < 1e-6);
                // La parte non supera mai il guadagno: il limitatore non lascia passare più di quanto la dissolvenza concede.
                Assert.True(a <= output.Gain(100_000 + i) + 1e-6);
            }
            Assert.True(MathF.Abs(output.OverlapShare(100_000 + length / 2) - 0.5f) < 1e-4);
            Assert.Equal(1, output.OverlapShare(50_000));
            Assert.Equal(0, output.OverlapShare(100_000 + length + 1));
            Assert.Equal(1, incoming.OverlapShare(length + 5));
        }
        Assert.Equal(1, FadeEnvelope.Unity.OverlapShare(123));
        var mid = FadeEnvelope.WithFadeOut(new FadeSegment(0, length, FadeCurve.EqualPower));
        // A metà: guadagno 0,707, parte 0,5. La differenza sono i 3 dB di margine.
        Assert.True(Math.Abs(20 * Math.Log10((double)mid.Gain(length / 2) / mid.OverlapShare(length / 2)) - 3.01) < 0.01);
    }

    [Fact]
    public void LInviluppoNonFaGradini()
    {
        // Su un segnale costante il passo fra due campioni non supera quello della curva.
        const double rate = 44_100;
        var length = (long)(0.15 * rate);
        foreach (var curve in new[] { FadeCurve.Linear, FadeCurve.EqualPower })
        {
            var env = new FadeEnvelope(new FadeSegment(1000, length, curve), new FadeSegment(20_000, length, curve));
            var x = Repeat(1, 30_000);
            RunMono(x, 777, (p, n, position) => env.Apply(p, default, n, position));
            var jump = LargestStep(x);
            Assert.True(jump < Math.PI / 2 / length * 1.05);
            Assert.True(All(x.AsSpan(0, 1000), v => v == 0));
            Assert.True(All(x.AsSpan(1000 + (int)length, 20_000 - 1000 - (int)length), v => v == 1));
            Assert.True(All(x.AsSpan(20_000 + (int)length), v => v == 0));
        }
    }

    [Fact]
    public void FuoriDalleDissolvenzeNonToccaNiente()
    {
        var env = new FadeEnvelope(new FadeSegment(0, 100), new FadeSegment(5000, 100));
        Assert.True(env.IsUnity(100, 4900));
        Assert.False(env.IsUnity(99, 10));
        Assert.False(env.IsUnity(4990, 20));
        Assert.True(FadeEnvelope.Unity.IsUnity(-50, 1_000_000));
        var noise = new Noise();
        var original = noise.Samples(2000);
        var x = (float[])original.Clone();
        RunMono(x, (p, n, position) => env.Apply(p, default, n, 1000 + position));
        Assert.Equal(original, x);
    }

    [Fact]
    public void IntrecciatoEStereo()
    {
        var env = FadeEnvelope.WithFadeIn(new FadeSegment(0, 100, FadeCurve.Linear));
        var inter = Repeat(1, 400);
        env.Apply(inter, inter.AsSpan(1), 200, 0, stride: 2);
        Assert.True(inter[0] == 0 && inter[1] == 0);
        Assert.True(MathF.Abs(inter[100] - 0.5f) < 1e-6 && MathF.Abs(inter[101] - 0.5f) < 1e-6);
        Assert.True(inter[398] == 1 && inter[399] == 1);
    }

    [Fact]
    public void LaRampaControIClicDuraDieciMillisecondi()
    {
        var ramp = new AntiClickRamp(48_000);
        Assert.Equal(480, ramp.RampFrames);
        Assert.True(ramp.IsIdle);
        var noise = new Noise();
        var original = noise.Samples(1000);
        var x = (float[])original.Clone();
        RunMono(x, (p, n, _) => ramp.Process(p, default, n));
        Assert.Equal(original, x);

        ramp.FadeIn();
        var ones = Repeat(1, 2000);
        RunMono(ones, 100, (p, n, _) => ramp.Process(p, default, n));
        Assert.True(ones[0] < 0.01);
        Assert.True(MathF.Abs(ones[239] - 0.5f) < 0.01);
        Assert.True(All(ones.AsSpan(480), v => v == 1));
        Assert.True(LargestStep(ones) < 1f / 480 * 1.01f);
        Assert.True(ramp.IsIdle);

        ramp.FadeOut();
        var more = Repeat(1, 1000);
        RunMono(more, 64, (p, n, _) => ramp.Process(p, default, n));
        Assert.True(All(more.AsSpan(600), v => v == 0));
        Assert.True(LargestStep(more) < 1f / 480 * 1.01f);
    }

    [Fact]
    public void LaCodaSfumaAZero()
    {
        var ramp = new AntiClickRamp(44_100);
        var x = Repeat(1, 2000);
        ramp.FadeOutTail(x, default, 2000);
        Assert.True(All(x.AsSpan(0, 2000 - 441), v => v == 1));
        Assert.Equal(0, x[1999]);
        Assert.True(LargestStep(x) < 1f / 441 * 1.01f);
        // Tratto più corto della rampa: sfuma lo stesso, su quello che c'è.
        var shortRun = Repeat(1, 50);
        ramp.FadeOutTail(shortRun, default, 50);
        Assert.True(shortRun[49] == 0 && shortRun[0] < 1 && shortRun[0] > 0.9f);
    }
}
