// Traduzione di Packages/PlayerAudio/Tests/PlayerDSPTests/ChainTests.swift.
using static PlayerDSP.Tests.Aiuti;
using Mode = PlayerDSP.ProcessingChain.LimiterMode;

namespace PlayerDSP.Tests;

public class ChainTests
{
    static readonly double[] Rates = [44_100, 48_000, 96_000];

    [Fact]
    public void CatenaNeutraÈTrasparente()
    {
        // Niente guadagno, niente dissolvenze, curva piatta, segnale sotto il tetto: esce quello che entra.
        foreach (var rate in Rates.Concat([22_050, 192_000]))
        {
            foreach (var channels in new[] { 1, 2 })
            {
                var noise = new Noise((ulong)rate + (ulong)channels);
                float[] originalL = noise.Samples(20_000, 0.8f), originalR = noise.Samples(20_000, 0.8f);

                var direct = new ProcessingChain(rate, channels, limiterMode: Mode.BlockBounded);
                Assert.Equal(0, direct.LatencyFrames);
                float[] l = (float[])originalL.Clone(), r = (float[])originalR.Clone();
                RunStereo(l, r, 3779, (lp, rp, n, pos) => direct.Process(lp, channels == 2 ? rp : default, n, pos));
                Assert.Equal(originalL, l);
                Assert.Equal(originalR, r);

                var delayed = new ProcessingChain(rate, channels, limiterMode: Mode.LookAhead);
                var d = delayed.LatencyFrames;
                Assert.Equal((int)Rounding.Nearest(rate * 0.005), d);
                l = (float[])originalL.Clone(); r = (float[])originalR.Clone();
                RunStereo(l, r, 512, (lp, rp, n, pos) => delayed.Process(lp, channels == 2 ? rp : default, n, pos));
                Assert.Equal(originalL[..(20_000 - d)], l[d..]);
                if (channels == 2) Assert.Equal(originalR[..(20_000 - d)], r[d..]);
            }
        }
    }

    [Fact]
    public void IlGuadagnoDiNormalizzazioneSiSente()
    {
        foreach (var rate in Rates)
        {
            foreach (var channels in new[] { 1, 2 })
            {
                var chain = new ProcessingChain(rate, channels, limiterMode: Mode.BlockBounded);
                chain.SetGain(-6);
                var l = Sine(1000, 0.5, rate, (int)rate);
                var r = (float[])l.Clone();
                var before = Rms(l);
                RunStereo(l, r, (lp, rp, n, pos) => chain.Process(lp, channels == 2 ? rp : default, n, pos));
                Assert.True(Math.Abs(ToDecibels(Rms(l) / before) + 6) < 0.01);
                if (channels == 2) Assert.True(Math.Abs(ToDecibels(Rms(r) / before) + 6) < 0.01);
            }
        }
    }

    [Fact]
    public void LEqualizzatoreDellaCatena()
    {
        foreach (var rate in Rates)
        {
            foreach (var channels in new[] { 1, 2 })
            {
                var chain = new ProcessingChain(rate, channels, limiterMode: Mode.BlockBounded) { IsLimiterEnabled = false };
                chain.SetEQ(new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 0, false));
                chain.Reset();
                var frames = (int)rate * 2;
                var l = Sine(1000, 0.3, rate, frames);
                var r = (float[])l.Clone();
                RunStereo(l, r, (lp, rp, n, pos) => chain.Process(lp, channels == 2 ? rp : default, n, pos));
                // Finestra di un secondo: mille cicli interi a qualunque frequenza di campionamento.
                var tail = l.AsSpan(frames - (int)rate);
                Assert.True(Math.Abs(ToDecibels(Amplitude(tail, 1000, rate) / 0.3) - 6) < 0.2);
                if (channels == 2) Assert.True(Math.Abs(ToDecibels(Amplitude(r.AsSpan(frames - (int)rate), 1000, rate) / 0.3) - 6) < 0.2);
            }
        }
    }

    [Fact]
    public void IlLimitatoreChiudeLaCatena()
    {
        // Guadagno +12 su un segnale già forte, più una curva che alza: in fondo c'è il limitatore, e nulla passa il tetto.
        var ceiling = MathF.Pow(10, -1f / 20);
        foreach (var rate in Rates)
        {
            foreach (var mode in new[] { Mode.LookAhead, Mode.BlockBounded })
            {
                var chain = new ProcessingChain(rate, 2, limiterMode: mode);
                chain.SetGain(12);
                chain.SetEQ(new EQSettings(true, [6, 6, 6, 0, 0, 0, 0, 0, 6, 6], 0, false));
                chain.Reset();
                var noise = new Noise(77);
                float[] l = noise.Samples((int)rate, 0.7f), r = noise.Samples((int)rate, 0.7f);
                RunStereo(l, r, 4096, (lp, rp, n, pos) => chain.Process(lp, rp, n, pos));
                Assert.True(Peak(l) <= ceiling);
                Assert.True(Peak(r) <= ceiling);
                Assert.True(Peak(l) > ceiling * 0.9f);
            }
        }
    }

    [Fact]
    public void LOrdineÈGuadagnoDissolvenzaEqualizzatoreLimitatore()
    {
        const double rate = 48_000;
        var ceiling = MathF.Pow(10, -1f / 20);
        // L'equalizzatore sta prima del limitatore: una curva che porta il segnale sopra il tetto viene tenuta a bada.
        // (Se il limitatore stesse prima, 0,5 alzato di 12 dB uscirebbe a 1,99.)
        var boosted = new ProcessingChain(rate, 1, limiterMode: Mode.BlockBounded);
        boosted.SetEQ(new EQSettings(true, [12, 12], 0, false));
        boosted.Reset();
        var x = Sine(40, 0.5, rate, 48_000);
        RunMono(x, (p, n, pos) => boosted.Process(p, default, n, pos));
        Assert.True(Peak(x) <= ceiling);
        Assert.True(Peak(x.AsSpan(24_000)) > ceiling * 0.95f);

        // Il guadagno sta in testa: +20 dB su un segnale a metà scala, e in fondo il tetto tiene lo stesso.
        var loud = new ProcessingChain(rate, 1, limiterMode: Mode.BlockBounded);
        loud.SetGain(20);
        var y = Sine(500, 0.5, rate, 24_000);
        RunMono(y, (p, n, pos) => loud.Process(p, default, n, pos));
        Assert.True(Peak(y) <= ceiling);

        // La dissolvenza sta prima dell'equalizzatore: un taglio netto dell'inviluppo esce arrotondato dai filtri, non
        // come gradino. E finita la dissolvenza il deck tace del tutto.
        var faded = new ProcessingChain(rate, 1, limiterMode: Mode.BlockBounded) { IsLimiterEnabled = false };
        faded.SetEQ(new EQSettings(true, [12], 0, false));
        faded.Reset();
        faded.Fade = FadeEnvelope.WithFadeIn(new FadeSegment(24_000, 1, FadeCurve.Linear));
        var z = Repeat(0.2f, 96_000);
        RunMono(z, (p, n, pos) => faded.Process(p, default, n, pos));
        Assert.True(All(z.AsSpan(0, 24_000), v => v == 0));
        // Subito dopo il taglio lo scaffale basso non ha ancora alzato niente; a regime alza di 12 dB.
        Assert.True(MathF.Abs(z[24_002] - 0.2f) < 0.02);
        Assert.True(MathF.Abs(z[95_999] - 0.2f * MathF.Pow(10, 12f / 20)) < 0.005);
        Assert.True(z[24_480] > z[24_002] && z[24_480] < z[95_999]);

        var ending = new ProcessingChain(rate, 1, limiterMode: Mode.BlockBounded);
        ending.SetEQ(new EQSettings(true, [12], 0, false));
        ending.Reset();
        ending.Fade = FadeEnvelope.WithFadeOut(new FadeSegment(48_000, 4800, FadeCurve.EqualPower));
        var w = Sine(40, 0.2, rate, 96_000);
        RunMono(w, (p, n, pos) => ending.Process(p, default, n, pos));
        Assert.True(Peak(w.AsSpan(40_000, 8000)) > 0.3);
        Assert.True(All(w.AsSpan(52_800), v => v == 0));
    }

    [Fact]
    public void DueCateneInDissolvenzaNonSuperanoIlTettoNemmenoSommate()
    {
        // Due deck, ognuno con la sua catena, lo stesso segnale troppo forte e in fase: è il caso peggiore per una somma
        // fatta a valle. Sommando le due uscite il tetto tiene.
        const double rate = 48_000;
        var ceiling = MathF.Pow(10, -1f / 20);
        foreach (var mode in new[] { Mode.BlockBounded, Mode.LookAhead })
        {
            const long length = 96_000;
            var a = new ProcessingChain(rate, 1, limiterMode: mode);
            var b = new ProcessingChain(rate, 1, limiterMode: mode);
            a.SetGain(9); b.SetGain(9);
            a.Reset(); b.Reset();
            a.Fade = FadeEnvelope.WithFadeOut(new FadeSegment(24_000, length, FadeCurve.EqualPower));
            b.Fade = FadeEnvelope.WithFadeIn(new FadeSegment(0, length, FadeCurve.EqualPower));
            var source = Sine(300, 0.9, rate, 24_000 + (int)length + 24_000);
            var outA = (float[])source.Clone();
            var outB = source[24_000..];
            RunMono(outA, 4096, (p, n, pos) => a.Process(p, default, n, pos));
            RunMono(outB, 4096, (p, n, pos) => b.Process(p, default, n, pos));
            var sum = (float[])outA.Clone();
            for (var i = 0; i < outB.Length; i++) sum[24_000 + i] += outB[i];
            Assert.True(Peak(sum) <= ceiling + 1e-4f, $"somma a {Peak(sum)}");
            // Prima e dopo la sovrapposizione ogni deck usa tutto il tetto.
            Assert.True(Peak(outA.AsSpan(10_000, 10_000)) > ceiling * 0.99f);
            Assert.True(Peak(outB.AsSpan((int)length + 10_000)) > ceiling * 0.99f);
        }
    }

    [Fact]
    public void IlGuadagnoScivolaInCinqueSecondi()
    {
        // Il volume di un brano si scopre a metà ascolto: ci si arriva in cinque secondi, senza gradini.
        const double rate = 44_100;
        var chain = new ProcessingChain(rate, 1, limiterMode: Mode.BlockBounded);
        var x = Repeat(0.5f, (int)(rate * 7));
        var asked = false;
        RunMono(x, 3779, (p, n, pos) =>
        {
            if (pos >= 44_100 && !asked) { chain.SetGain(-8, glideSeconds: 5); asked = true; }
            chain.Process(p, default, n, pos);
        });
        Assert.Equal(0.5f, x[40_000]);
        var final = 0.5f * MathF.Pow(10, -8f / 20);
        Assert.True(MathF.Abs(x[^1] - final) < 1e-6);
        // A metà strada è a metà dei dB.
        var startIndex = Array.FindIndex(x, v => v != 0.5f);
        var mid = startIndex + (int)(rate * 2.5);
        Assert.True(Math.Abs(ToDecibels(x[mid] / 0.5) + 4) < 0.05);
        Assert.True(LargestStep(x) < 1e-5);
        Assert.Equal(-8, chain.GainCurrentDB);
    }

    [Fact]
    public void IntrecciatoEPlanareDannoLoStessoRisultato()
    {
        foreach (var rate in Rates)
        {
            var settings = new EQSettings(true, [4, 2, 0, -3, 0, 5, 0, 2, 0, 3], -1, true);
            var planar = new ProcessingChain(rate, 2, limiterMode: Mode.BlockBounded);
            var inter = new ProcessingChain(rate, 2, limiterMode: Mode.BlockBounded);
            foreach (var chain in new[] { planar, inter })
            {
                chain.SetEQ(settings); chain.SetGain(3); chain.Reset();
                chain.Fade = new FadeEnvelope(new FadeSegment(0, 5000), new FadeSegment(12_000, 3000));
            }
            var noise = new Noise(1234);
            float[] srcL = noise.Samples(16_384, 0.9f), srcR = noise.Samples(16_384, 0.9f);
            float[] l = (float[])srcL.Clone(), r = (float[])srcR.Clone();
            RunStereo(l, r, 4096, (lp, rp, n, pos) => planar.ProcessPlanar(lp[..n], rp[..n], pos));
            var mixed = new float[32_768];
            for (var i = 0; i < 16_384; i++) { mixed[2 * i] = srcL[i]; mixed[2 * i + 1] = srcR[i]; }
            for (var offset = 0; offset < 16_384; offset += 4096)
                inter.ProcessInterleaved(mixed.AsSpan(offset * 2, 4096 * 2), offset);
            Assert.Equal(l, Enumerable.Range(0, 16_384).Select(i => mixed[2 * i]).ToArray());
            Assert.Equal(r, Enumerable.Range(0, 16_384).Select(i => mixed[2 * i + 1]).ToArray());
        }
    }

    [Fact]
    public void IlMonoSommaIDueCanali()
    {
        var chain = new ProcessingChain(48_000, 2, limiterMode: Mode.BlockBounded) { IsMono = true };
        chain.Reset();
        float[] l = Repeat(0.6f, 4000), r = Repeat(-0.2f, 4000);
        RunStereo(l, r, (lp, rp, n, pos) => chain.Process(lp, rp, n, pos));
        Assert.True(l.All(v => MathF.Abs(v - 0.2f) < 1e-6));
        Assert.True(r.All(v => MathF.Abs(v - 0.2f) < 1e-6));
        // Spegnerlo a metà ascolto non fa gradini: torna stereo in 20 ms.
        chain.IsMono = false;
        float[] l2 = Repeat(0.6f, 4000), r2 = Repeat(-0.2f, 4000);
        RunStereo(l2, r2, (lp, rp, n, pos) => chain.Process(lp, rp, n, pos));
        Assert.True(LargestStep(l2) < 0.4f / 960 * 1.1f);
        Assert.True(l2[3999] == 0.6f && r2[3999] == -0.2f);
    }

    [Fact]
    public void ResetERampaControIClic()
    {
        const double rate = 48_000;
        var chain = new ProcessingChain(rate, 1, limiterMode: Mode.LookAhead);
        chain.SetEQ(new EQSettings(true, [10, 10], 0, false));
        chain.Reset();
        var loud = Sine(50, 0.9, rate, 48_000);
        RunMono(loud, (p, n, pos) => chain.Process(p, default, n, pos));
        chain.Reset();
        // Dopo il reset il silenzio resta silenzio: niente code dei filtri né del ritardo.
        var silence = new float[4800];
        RunMono(silence, (p, n, pos) => chain.Process(p, default, n, pos));
        Assert.True(silence.All(v => v == 0));

        // La ripartenza dopo un salto: da zero al pieno in 10 ms.
        var plain = new ProcessingChain(rate, 1, limiterMode: Mode.BlockBounded);
        Assert.Equal(480, plain.AntiClickFrames);
        plain.BeginAntiClickFadeIn();
        var ones = Repeat(0.5f, 2000);
        RunMono(ones, 128, (p, n, pos) => plain.Process(p, default, n, pos));
        Assert.True(ones[0] < 0.01);
        Assert.True(All(ones.AsSpan(480), v => v == 0.5f));
        Assert.True(LargestStep(ones) < 0.5f / 480 * 1.01f);
    }

    [Fact]
    public async Task LeImpostazioniArrivanoAncheDaUnAltroThread()
    {
        // SetEQ è l'unica porta aperta agli altri thread: la si usa mentre la catena elabora.
        var chain = new ProcessingChain(48_000, 2, limiterMode: Mode.BlockBounded);
        var done = new Box<bool>(false);
        var control = Task.Run(() =>
        {
            for (var i = 0; i < 500; i++) chain.SetEQ(new EQSettings(true, [(float)(i % 12)], 0, true));
            chain.SetEQ(EQSettings.Flat);
            done.Value = true;
        }, TestContext.Current.CancellationToken);
        var audio = Task.Run(() =>
        {
            var ok = true;
            float[] l = new float[4096], r = new float[4096];
            long position = 0;
            while (!done.Value)
            {
                Array.Fill(l, 0.25f);
                Array.Fill(r, 0.25f);
                chain.Process(l, r, 4096, position);
                position += 4096;
                if (!l.All(v => float.IsFinite(v) && MathF.Abs(v) <= 1)) ok = false;
            }
            return ok;
        }, TestContext.Current.CancellationToken);
        await control;
        Assert.True(await audio);
    }
}
