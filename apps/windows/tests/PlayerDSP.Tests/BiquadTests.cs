// Traduzione di Packages/PlayerAudio/Tests/PlayerDSPTests/BiquadTests.swift.
using static PlayerDSP.Tests.Aiuti;

namespace PlayerDSP.Tests;

public class BiquadTests
{
    [Fact]
    public void CampanaAlCentroDàIlGuadagnoChiesto()
    {
        foreach (var rate in new[] { 22_050.0, 44_100, 48_000, 96_000, 192_000 })
        {
            foreach (var (f, g) in new[] { (100.0, 6.0), (1000, -9), (5000, 12), (250, -12), (60, 3.5) })
            {
                var c = BiquadCoefficients.Peaking(f, g, 1.414, rate);
                Assert.True(Math.Abs(c.FrequencyResponse(f, rate) - g) < 0.001);
                // Lontano dal centro la campana non tocca niente.
                Assert.True(Math.Abs(c.FrequencyResponse(f / 64, rate)) < 0.1);
            }
        }
    }

    [Fact]
    public void ScaffaliPienoDaUnaParteNullaDallAltra()
    {
        const double rate = 48_000;
        var low = BiquadCoefficients.LowShelf(200, 8, rate);
        Assert.True(Math.Abs(low.FrequencyResponse(5, rate) - 8) < 0.05);
        Assert.True(Math.Abs(low.FrequencyResponse(200, rate) - 4) < 0.05);
        Assert.True(Math.Abs(low.FrequencyResponse(15_000, rate)) < 0.05);
        var high = BiquadCoefficients.HighShelf(4000, -6, rate);
        Assert.True(Math.Abs(high.FrequencyResponse(23_900, rate) + 6) < 0.05);
        Assert.True(Math.Abs(high.FrequencyResponse(4000, rate) + 3) < 0.05);
        Assert.True(Math.Abs(high.FrequencyResponse(40, rate)) < 0.05);
    }

    [Fact]
    public void PassaBassoEPassaAltoTaglianoATreDecibel()
    {
        const double rate = 44_100;
        var lp = BiquadCoefficients.LowPass(1000, rate);
        Assert.True(Math.Abs(lp.FrequencyResponse(1000, rate) + 3.0103) < 0.01);
        Assert.True(Math.Abs(lp.FrequencyResponse(20, rate)) < 0.01);
        Assert.True(lp.FrequencyResponse(10_000, rate) < -35);
        var hp = BiquadCoefficients.HighPass(1000, rate);
        Assert.True(Math.Abs(hp.FrequencyResponse(1000, rate) + 3.0103) < 0.01);
        Assert.True(Math.Abs(hp.FrequencyResponse(20_000, rate)) < 0.01);
        Assert.True(hp.FrequencyResponse(100, rate) < -35);
    }

    [Fact]
    public void IlFiltroVeroFaQuelloCheDiceLaCurva()
    {
        // Un seno passa nel filtro: l'ampiezza che esce deve essere quella promessa dalla risposta calcolata.
        const double rate = 48_000;
        foreach (var (f, g) in new[] { (1000.0, 6.0), (125, -8), (8000, 10) })
        {
            var c = BiquadCoefficients.Peaking(f, g, 1.414, rate);
            foreach (var probe in new[] { f, f * 2, f / 2 })
            {
                var x = Sine(probe, 0.25, rate, 48_000);
                var filter = new Biquad(c);
                filter.Process(x, x.Length);
                // Tratto con un numero intero di cicli per tutte le frequenze provate.
                var measured = ToDecibels(Amplitude(x.AsSpan(24_000, 23_040), probe, rate) / 0.25);
                Assert.True(Math.Abs(measured - c.FrequencyResponse(probe, rate)) < 0.02);
            }
        }
    }

    [Fact]
    public void DueCanaliHannoMemorieSeparate()
    {
        var c = BiquadCoefficients.LowPass(500, 48_000);
        var filter = new Biquad(c);
        var a = Sine(300, 0.5, 48_000, 2000);
        var silence = new float[2000];
        filter.Process(a, 2000, channel: 0);
        filter.Process(silence, 2000, channel: 1);
        Assert.True(All(silence, v => v == 0));
        Assert.True(Peak(a.AsSpan(1000)) > 0.3);
        filter.Reset();
        var again = new float[100];
        filter.Process(again, 100, channel: 0);
        Assert.True(All(again, v => v == 0));
    }

    [Fact]
    public void PassoIntrecciato()
    {
        // Con passo 2 il filtro tocca solo un canale di un buffer intrecciato.
        var c = BiquadCoefficients.Peaking(1000, 6, 1, 48_000);
        var mono = Sine(1000, 0.3, 48_000, 4800);
        var interleaved = new float[9600];
        for (var i = 0; i < 4800; i++) { interleaved[2 * i] = mono[i]; interleaved[2 * i + 1] = 0.123f; }
        Biquad f1 = new(c), f2 = new(c);
        var plain = (float[])mono.Clone();
        f1.Process(plain, 4800);
        f2.Process(interleaved, 4800, stride: 2);
        var even = Enumerable.Range(0, 4800).Select(i => interleaved[2 * i]).ToArray();
        var odd = Enumerable.Range(0, 4800).Select(i => interleaved[2 * i + 1]).ToArray();
        Assert.Equal(plain, even);
        Assert.True(odd.All(v => v == 0.123f));
    }
}
