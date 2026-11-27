// Traduzione di Packages/PlayerAudio/Tests/PlayerDSPTests/LoudnessTests.swift.
using static PlayerDSP.Tests.Aiuti;

namespace PlayerDSP.Tests;

public class LoudnessTests
{
    /// <summary>Misura un seno uguale sui due canali, consegnato a pezzi di misura strana.</summary>
    private static LoudnessMeter Measure(double frequency, double dBFS, double rate, double seconds, int channels = 2,
                                         bool dualMono = true, int chunk = 1000)
    {
        var meter = new LoudnessMeter(rate, channels, dualMono);
        var frames = (int)(rate * seconds);
        var x = Sine(frequency, Math.Pow(10, dBFS / 20), rate, frames);
        RunMono(x, chunk, (p, n, _) => meter.Process(p, channels == 2 ? p : default, n));
        return meter;
    }

    [Fact]
    public void IFiltriA48kSonoQuelliDellaNorma()
    {
        // I coefficienti che ITU-R BS.1770 dà per 48 kHz: dai prototipi analogici devono uscire gli stessi.
        var s = KWeighting.Shelf(48_000);
        Assert.True(Math.Abs(s.B0 - 1.53512485958697) < 1e-9);
        Assert.True(Math.Abs(s.B1 + 2.69169618940638) < 1e-9);
        Assert.True(Math.Abs(s.B2 - 1.19839281085285) < 1e-9);
        Assert.True(Math.Abs(s.A1 + 1.69065929318241) < 1e-9);
        Assert.True(Math.Abs(s.A2 - 0.73248077421585) < 1e-9);
        var h = KWeighting.HighPass(48_000);
        Assert.True(h.B0 == 1 && h.B1 == -2 && h.B2 == 1);
        Assert.True(Math.Abs(h.A1 + 1.99004745483398) < 1e-9);
        Assert.True(Math.Abs(h.A2 - 0.99007225036621) < 1e-9);
    }

    [Fact]
    public void LaPesaturaÈLaStessaAOgniFrequenzaDiCampionamento()
    {
        // A 997 Hz la pesatura vale +0,691 dB: è il numero che la formula poi toglie.
        // Fra 22 e 192 kHz resta entro tre centesimi di dB (la piega dello scaffale vicino a Nyquist).
        Assert.True(Math.Abs(KWeighting.ResponseDB(997, 48_000) - 0.691) < 0.001);
        foreach (var rate in new[] { 22_050.0, 32_000, 44_100, 48_000, 88_200, 96_000, 192_000 })
        {
            Assert.True(Math.Abs(KWeighting.ResponseDB(997, rate) - 0.691) < 0.03, $"a {rate}");
            Assert.True(Math.Abs(KWeighting.ResponseDB(100, rate) - KWeighting.ResponseDB(100, 48_000)) < 0.02);
            Assert.True(Math.Abs(KWeighting.ResponseDB(5000, rate) - KWeighting.ResponseDB(5000, 48_000)) < 0.05);
        }
        Assert.True(KWeighting.ResponseDB(20, 48_000) < -10);
        Assert.True(Math.Abs(KWeighting.ResponseDB(10_000, 48_000) - 4) < 0.2);
    }

    [Fact]
    public void SenoAMeno23LeggeMeno23()
    {
        foreach (var rate in new[] { 44_100.0, 48_000, 96_000 })
        {
            foreach (var f in new[] { 997.0, 1000 })
            {
                var m = Measure(f, -23, rate, 5);
                Assert.True(Math.Abs(m.Integrated + 23) < 0.1, $"{f} Hz a {rate}: {m.Integrated}");
                Assert.True(Math.Abs(m.Momentary + 23) < 0.1);
                Assert.True(Math.Abs(m.ShortTerm + 23) < 0.1);
            }
        }
    }

    [Fact]
    public void SenoAMeno20LeggeMeno20()
    {
        foreach (var rate in new[] { 44_100.0, 48_000 })
        {
            var m = Measure(1000, -20, rate, 4);
            Assert.True(Math.Abs(m.Integrated + 20) < 0.1, $"a {rate}: {m.Integrated}");
        }
        // Altri livelli, stessa regola: tanto in dBFS, tanto in LUFS.
        Assert.True(Math.Abs(Measure(997, -33, 48_000, 3).Integrated + 33) < 0.1);
        Assert.True(Math.Abs(Measure(997, -1, 44_100, 3).Integrated + 1) < 0.1);
    }

    [Fact]
    public void IlSilenzioRestaSottoLaSoglia()
    {
        var meter = new LoudnessMeter(48_000, 2);
        var x = new float[96_000];
        RunMono(x, (p, n, _) => meter.Process(p, p, n));
        Assert.True(meter.Integrated < LoudnessMeter.AbsoluteGate);
        Assert.Equal(double.NegativeInfinity, meter.Integrated);
        // Anche un fruscio a -80 dBFS: sotto -70 LUFS non conta.
        var quiet = Measure(1000, -80, 48_000, 3);
        Assert.Equal(double.NegativeInfinity, quiet.Integrated);
        Assert.True(quiet.Momentary < -70);
    }

    [Fact]
    public void LePartiPianoNonAbbassanoLaMisura()
    {
        // Dieci secondi a -23 e dieci a -40: la soglia relativa (10 LU sotto la media) scarta la parte piano.
        const double rate = 48_000;
        var meter = new LoudnessMeter(rate, 2);
        var loud = Sine(1000, Math.Pow(10, -23.0 / 20), rate, 480_000);
        var soft = Sine(1000, Math.Pow(10, -40.0 / 20), rate, 480_000);
        RunMono(loud, 4096, (p, n, _) => meter.Process(p, p, n));
        RunMono(soft, 4096, (p, n, _) => meter.Process(p, p, n));
        Assert.True(Math.Abs(meter.Integrated + 23) < 0.1, $"{meter.Integrated}");
        Assert.True(Math.Abs(meter.Momentary + 40) < 0.1);
    }

    [Fact]
    public void DueLivelliViciniFannoLaMediaDelleEnergie()
    {
        // -20 e -26 per lo stesso tempo, tutti e due dentro la soglia: media delle energie, cioè -22,03.
        const double rate = 48_000;
        var meter = new LoudnessMeter(rate, 2);
        var a = Sine(1000, Math.Pow(10, -20.0 / 20), rate, 480_000);
        var b = Sine(1000, Math.Pow(10, -26.0 / 20), rate, 480_000);
        RunMono(a, 4096, (p, n, _) => meter.Process(p, p, n));
        RunMono(b, 4096, (p, n, _) => meter.Process(p, p, n));
        var expected = 10 * Math.Log10((Math.Pow(10, -2.0) + Math.Pow(10, -2.6)) / 2);
        Assert.True(Math.Abs(meter.Integrated - expected) < 0.1, $"{meter.Integrated} contro {expected}");
    }

    [Fact]
    public void LaMisuraNonDipendeDaComeArrivanoIPezzi()
    {
        var a = Measure(997, -18, 44_100, 3, chunk: 1);
        var b = Measure(997, -18, 44_100, 3, chunk: 7919);
        var c = Measure(997, -18, 44_100, 3, chunk: 132_300);
        Assert.Equal(a.Integrated, b.Integrated);
        Assert.Equal(b.Integrated, c.Integrated);
        Assert.Equal(132_300, a.FramesProcessed);
    }

    [Fact]
    public void IlMonoContaComeDueCasseUguali()
    {
        var dual = Measure(997, -23, 48_000, 3, channels: 1, dualMono: true);
        Assert.True(Math.Abs(dual.Integrated + 23) < 0.1);
        var single = Measure(997, -23, 48_000, 3, channels: 1, dualMono: false);
        Assert.True(Math.Abs(single.Integrated + 26.01) < 0.1);
    }

    [Fact]
    public void BufferIntrecciato()
    {
        const double rate = 48_000;
        var meter = new LoudnessMeter(rate, 2);
        var mono = Sine(1000, Math.Pow(10, -20.0 / 20), rate, 144_000);
        var inter = new float[288_000];
        for (var i = 0; i < 144_000; i++) { inter[2 * i] = mono[i]; inter[2 * i + 1] = mono[i]; }
        meter.ProcessInterleaved(inter, 144_000);
        Assert.True(Math.Abs(meter.Integrated + 20) < 0.1);
    }

    [Fact]
    public void ResetRicominciaDaCapo()
    {
        var m = Measure(1000, -10, 48_000, 2);
        Assert.True(m.Integrated > -11);
        m.Reset();
        Assert.Equal(double.NegativeInfinity, m.Integrated);
        Assert.Equal(0, m.FramesProcessed);
        Assert.True(m.SamplePeakDB <= Decibels.Floor);
    }

    [Fact]
    public void IlPiccoVeroVedeFraICampioni()
    {
        // Un seno a un quarto della frequenza di campionamento, sfasato di 45 gradi: i campioni toccano solo 0,707 del
        // picco, ma l'onda vera arriva a 1. Il picco vero deve accorgersene.
        foreach (var rate in new[] { 44_100.0, 48_000 })
        {
            var x = Sine(rate / 4, 1, rate, 8000, Math.PI / 4);
            var meter = new TruePeakMeter();
            meter.Process(x, 8000);
            Assert.True(Math.Abs(ToDecibels(meter.SamplePeak) + 3.01) < 0.01);
            Assert.True(Math.Abs(ToDecibels(meter.TruePeak)) < 0.2, $"picco vero {ToDecibels(meter.TruePeak)} dB");
        }
        // Alle frequenze basse i due picchi coincidono, e il picco vero non è mai sotto quello dei campioni.
        var low = Sine(100, 0.5, 48_000, 9600);
        var lowMeter = new TruePeakMeter();
        lowMeter.Process(low, 9600);
        Assert.True(Math.Abs(ToDecibels(lowMeter.TruePeak) + 6.02) < 0.05);
        Assert.True(lowMeter.TruePeak >= lowMeter.SamplePeak);
    }

    [Fact]
    public void IPicchiDelMisuratore()
    {
        var m = Measure(1000, -6, 48_000, 1);
        Assert.True(Math.Abs(m.SamplePeakDB + 6) < 0.05);
        Assert.True(Math.Abs(m.TruePeakDB + 6) < 0.1);
    }
}

public class NormalizationTests
{
    [Fact]
    public void ITraguardi()
    {
        Assert.Equal(-19, NormalizationTarget.Quiet.Lufs());
        Assert.Equal(-14, NormalizationTarget.Normal.Lufs());
        Assert.Equal(-11, NormalizationTarget.Loud.Lufs());
        Assert.Null(NormalizationTarget.Off.Lufs());
        Assert.True(NormalizationTarget.Loud.AllowsLimiter());
        Assert.False(NormalizationTarget.Normal.AllowsLimiter());
    }

    [Fact]
    public void GuadagnoUgualeTraguardoMenoMisura()
    {
        Assert.Equal(-6, NormalizationGain.GainDB(-8, 0.5, NormalizationTarget.Normal));
        Assert.Equal(-11, NormalizationGain.GainDB(-8, null, NormalizationTarget.Quiet));
        Assert.Equal(0, NormalizationGain.GainDB(-8, null, NormalizationTarget.Off));
        Assert.Equal(0, NormalizationGain.GainDB(double.NegativeInfinity, null, NormalizationTarget.Normal));
    }

    [Fact]
    public void GliAumentiSiFermanoSottoIlPicco()
    {
        // Brano piano con picco a -4 dBTP: per arrivare a -14 servirebbero +6, ma oltre +3 il picco passerebbe -1.
        Assert.Equal(3, NormalizationGain.GainDB(-20, -4, NormalizationTarget.Normal));
        // Con molto margine l'aumento è pieno.
        Assert.Equal(6, NormalizationGain.GainDB(-20, -12, NormalizationTarget.Normal));
        // Picco già sopra -1: nessun aumento, ma nemmeno un taglio non chiesto.
        Assert.Equal(0, NormalizationGain.GainDB(-20, -0.2, NormalizationTarget.Normal));
        // Picco sconosciuto: si suppone a zero, quindi nessun aumento.
        Assert.Equal(0, NormalizationGain.GainDB(-20, null, NormalizationTarget.Normal));
        // Il livello forte lascia fare al limitatore.
        Assert.Equal(9, NormalizationGain.GainDB(-20, -0.2, NormalizationTarget.Loud));
        // I tagli non hanno limiti di picco.
        Assert.Equal(-5, NormalizationGain.GainDB(-6, 1, NormalizationTarget.Loud));
    }

    [Fact]
    public void LeMisureAssurdeNonSiInseguono()
    {
        Assert.Equal(20, NormalizationGain.GainDB(-70, -60, NormalizationTarget.Loud));
        Assert.Equal(-30, NormalizationGain.GainDB(40, null, NormalizationTarget.Quiet));
    }

    [Fact]
    public void ReplayGain()
    {
        // Un guadagno di -7 rispetto a -18 LUFS vuol dire un brano a -11.
        Assert.Equal(-11, NormalizationGain.Lufs(fromReplayGainDB: -7));
        Assert.Equal(-7, NormalizationGain.ReplayGainDB(fromLUFS: -11));
        Assert.Equal(-23.4, NormalizationGain.Lufs(fromReplayGainDB: NormalizationGain.ReplayGainDB(fromLUFS: -23.4)));
        Assert.True(Math.Abs(NormalizationGain.PeakDB(fromLinear: 0.5) + 6.02) < 0.01);
    }

    [Fact]
    public void UnAlbumHaUnGuadagnoSolo()
    {
        // Un brano forte e uno piano dello stesso album: stesso guadagno per tutti e due, così il piano resta piano.
        var album = NormalizationGain.AlbumLUFS([(-8, 200), (-20, 200)]);
        Assert.NotNull(album);
        Assert.True(Math.Abs(album.Value - 10 * Math.Log10((Math.Pow(10, -0.8) + Math.Pow(10, -2.0)) / 2)) < 1e-9);
        var gain = NormalizationGain.GainDB(album.Value, 0, NormalizationTarget.Normal);
        Assert.True(gain < 0);
        Assert.NotEqual(gain, NormalizationGain.GainDB(-8, 0, NormalizationTarget.Normal));
        // Le durate pesano: un brano lungo conta di più.
        var longLoud = NormalizationGain.AlbumLUFS([(-8, 900), (-20, 100)]);
        Assert.NotNull(longLoud);
        Assert.True(longLoud.Value > album.Value);
        Assert.Null(NormalizationGain.AlbumLUFS([]));
        Assert.Null(NormalizationGain.AlbumLUFS([(double.NegativeInfinity, 100)]));
    }
}
