// Traduzione di Packages/PlayerAudio/Tests/PlayerDSPTests/AnalysisTests.swift.
using static PlayerDSP.Tests.Aiuti;

namespace PlayerDSP.Tests;

public class SpectrumTests
{
    [Fact]
    public void LaTrasformataTrovaLaRigaDelSeno()
    {
        var fft = new FFT(1024);
        foreach (var bin in new[] { 1, 17, 100, 300, 511 })
        {
            // Un seno con un numero intero di cicli nella finestra cade tutto in una riga.
            var re = Enumerable.Range(0, 1024).Select(i => (float)Math.Sin(2 * Math.PI * bin * i / 1024)).ToArray();
            var im = new float[1024];
            fft.Forward(re, im);
            var magnitude = Enumerable.Range(0, 512).Select(i => MathF.Sqrt(re[i] * re[i] + im[i] * im[i])).ToArray();
            var strongest = Array.IndexOf(magnitude, magnitude.Max());
            Assert.Equal(bin, strongest);
            Assert.True(MathF.Abs(magnitude[bin] - 512) < 0.05);
            var others = magnitude.Where((_, i) => i != bin).Max();
            Assert.True(others < 0.01);
        }
    }

    [Fact]
    public void UnImpulsoHaTutteLeRigheUguali()
    {
        var fft = new FFT(256);
        var re = new float[256];
        var im = new float[256];
        re[0] = 1;
        fft.Forward(re, im);
        Assert.True(re.All(v => MathF.Abs(v - 1) < 1e-5));
        Assert.True(im.All(v => MathF.Abs(v) < 1e-5));
    }

    [Fact]
    public void LEnergiaSiConserva()
    {
        // Teorema di Parseval: la somma dei quadrati nel tempo è quella in frequenza divisa per la misura.
        var fft = new FFT(512);
        var noise = new Noise(42);
        var re = noise.Samples(512);
        var im = new float[512];
        var energy = re.Sum(v => (double)v * v);
        fft.Forward(re, im);
        var spectral = re.Zip(im).Sum(p => (double)p.First * p.First + (double)p.Second * p.Second) / 512;
        Assert.True(Math.Abs(energy - spectral) / energy < 1e-4);
    }

    [Fact]
    public void LoSpettroAccendeLaBandaDelSeno()
    {
        foreach (var rate in new[] { 44_100.0, 48_000, 96_000 })
        {
            var analyzer = new SpectrumAnalyzer(rate);
            Assert.True(analyzer.BandCount == 32 && analyzer.FftSize == 1024);
            Assert.Equal(32, analyzer.BandFrequencies.Count);
            Assert.True(analyzer.BandFrequencies.Skip(1).Zip(analyzer.BandFrequencies).All(p => p.First > p.Second));
            foreach (var f in new[] { 1000.0, 4000, 250 })
            {
                var bands = analyzer.Analyze(Sine(f, 0.5, rate, 1024));
                var strongest = Array.IndexOf(bands, bands.Max());
                var nearest = Enumerable.Range(0, analyzer.BandFrequencies.Count)
                    .MinBy(i => Math.Abs(Math.Log(analyzer.BandFrequencies[i] / f)));
                Assert.True(Math.Abs(strongest - nearest) <= 1, $"{f} Hz a {rate}: banda {strongest}, attesa {nearest}");
                // Un seno a metà scala legge circa -6 dB.
                Assert.True(MathF.Abs(bands[strongest] + 6.02f) < 2.5);
                // Lontano dal seno non c'è niente.
                var far = bands.Where((_, i) => Math.Abs(i - nearest) > 10).DefaultIfEmpty(-200).Max();
                if (f >= 1000) Assert.True(far < -45);
            }
            var silent = analyzer.Analyze(new float[1024]);
            Assert.True(silent.All(v => v == Decibels.Floor));
        }
    }
}

public class LevelTests
{
    [Fact]
    public void PiccoELivelloMedioDiUnSeno()
    {
        var meter = new LevelMeter(48_000);
        var x = Sine(440, 0.5, 48_000, 96_000);
        RunMono(x, 1600, (p, n, _) => meter.Process(p, n));
        var level = meter.Level;
        Assert.True(MathF.Abs(level.PeakDB + 6.02f) < 0.2);
        Assert.True(MathF.Abs(level.RmsDB + 9.03f) < 0.2);
    }

    [Fact]
    public void LeLancetteScendonoPiano()
    {
        var meter = new LevelMeter(48_000, peakFallDBPerSecond: 20, rmsSeconds: 0.3);
        var x = Sine(440, 1, 48_000, 48_000);
        RunMono(x, (p, n, _) => meter.Process(p, n));
        Assert.True(meter.Level.PeakDB > -0.5);
        // Mezzo secondo di silenzio: il picco scende di 10 dB, non di colpo.
        var silence = new float[24_000];
        RunMono(silence, (p, n, _) => meter.Process(p, n));
        Assert.True(MathF.Abs(meter.Level.PeakDB + 10) < 0.3);
        Assert.True(meter.Level.RmsDB < -9 && meter.Level.RmsDB > -20);
        // Senza audio (pausa) scendono lo stesso.
        meter.Decay(24_000);
        Assert.True(MathF.Abs(meter.Level.PeakDB + 20) < 0.3);
        meter.Decay(48_000 * 20);
        Assert.Equal(ChannelLevel.Silent, meter.Level);
        // Il picco sale subito.
        float[] click = [0.9f];
        meter.Process(click, 1);
        Assert.True(MathF.Abs(meter.Level.PeakDB + 0.915f) < 0.01);
    }

    [Fact]
    public void ConPassoDue()
    {
        var meter = new LevelMeter(48_000);
        var inter = new float[2000];
        for (var i = 0; i < 1000; i++) { inter[2 * i] = 0.25f; inter[2 * i + 1] = 1; }
        meter.Process(inter, 1000, stride: 2);
        Assert.True(MathF.Abs(meter.Peak - 0.25f) < 1e-6);
    }
}

public class SilenceTests
{
    [Fact]
    public void TrovaIlSilenzioInTestaEInCoda()
    {
        var detector = new SilenceDetector();
        var quiet = Repeat(0.0005f, 3000);           // -66 dBFS: sotto soglia
        var loud = Sine(440, 0.3, 48_000, 5000);
        var x = Concat(quiet, loud, new float[2000], quiet);
        RunMono(x, 700, (p, n, _) => detector.Process(p, default, n));
        Assert.Equal(13_000, detector.TotalFrames);
        // Il seno parte da zero: i primi campioni sono ancora sotto soglia.
        Assert.True(detector.LeadingFrames >= 3000 && detector.LeadingFrames < 3010);
        Assert.True(detector.TrailingFrames >= 5000 && detector.TrailingFrames < 5010);
        Assert.False(detector.IsAllSilent);
    }

    [Fact]
    public void TuttoSilenzio()
    {
        var detector = new SilenceDetector(-60);
        var x = Repeat(0.0009f, 4000);
        detector.Process(x, default, 4000);
        Assert.True(detector.IsAllSilent);
        Assert.Equal(4000, detector.LeadingFrames);
        Assert.Equal(0, detector.TrailingFrames);
        detector.Reset();
        Assert.Equal(0, detector.TotalFrames);
    }

    [Fact]
    public void LaSogliaÈAMeno60()
    {
        // Appena sopra -60 dBFS è suono, appena sotto è silenzio.
        float[] above = Repeat(0.00101f, 10), below = Repeat(0.00099f, 10);
        Assert.Equal(0, SilenceDetector.LeadingSilence(above, default, 10));
        Assert.Equal(10, SilenceDetector.LeadingSilence(below, default, 10));
        float[] mixed = [0, 0, 0.5f, 0, 0.5f, 0, 0, 0];
        Assert.Equal(2, SilenceDetector.LeadingSilence(mixed, default, 8));
        Assert.Equal(3, SilenceDetector.TrailingSilence(mixed, default, 8));
        // Basta un canale sopra soglia.
        float[] left = new float[6], right = [0, 0, 0, 0.2f, 0, 0];
        Assert.Equal(3, SilenceDetector.LeadingSilence(left, right, 6));
    }
}

public class AtomicsTests
{
    [Fact]
    public void SiPrendeSoloIlValorePiùNuovo()
    {
        foreach (var fallback in new[] { false, true })
        {
            var box = new LatestValue<int>(0, fallback);
            Assert.True(box.UsesFallback == fallback || box.UsesFallback);
            var value = -1;
            Assert.False(box.Take(ref value));
            Assert.Equal(-1, value);
            box.Publish(1);
            box.Publish(2);
            box.Publish(3);
            Assert.True(box.Take(ref value));
            Assert.Equal(3, value);
            Assert.False(box.Take(ref value));
            Assert.True(box.TryPublish(4));
            Assert.True(box.Take(ref value) && value == 4);
        }
    }

    private struct Pair
    {
        public long A;
        public long B;
    }

    [Fact]
    public async Task UnoScriveUnoLeggeSenzaPerdersi()
    {
        // Lo scrittore pubblica numeri crescenti; il lettore non deve mai vederne uno più vecchio dell'ultimo visto, né
        // un valore spezzato a metà, e alla fine deve arrivare l'ultimo.
        foreach (var fallback in new[] { false, true })
        {
            var box = new LatestValue<Pair>(new Pair(), fallback);
            var done = new Box<bool>(false);
            var reader = Task.Run(() =>
            {
                var ok = true;
                long last = 0;
                var value = new Pair();
                while (true)
                {
                    var finished = done.Value;
                    if (box.Take(ref value))
                    {
                        if (value.A != -value.B || value.A < last) ok = false;
                        last = value.A;
                    }
                    if (finished) break;
                }
                return (ok, last);
            }, TestContext.Current.CancellationToken);
            var writer = Task.Run(() =>
            {
                for (var i = 1; i <= 200_000; i++) box.Publish(new Pair { A = i, B = -i });
                done.Value = true;
            }, TestContext.Current.CancellationToken);
            await writer;
            var (fine, latest) = await reader;
            Assert.True(fine);
            Assert.Equal(200_000, latest);
        }
    }

    [Fact]
    public void IlByteAtomico()
    {
        foreach (var fallback in new[] { false, true })
        {
            var cell = AtomicByte.Make(5, fallback);
            Assert.Equal((byte)5, cell.TryLoad());
            Assert.Equal(5, cell.Exchange(9));
            Assert.Equal((byte)9, cell.TryExchange(2));
            Assert.Equal((byte)2, cell.TryLoad());
            Assert.Equal(fallback, cell.UsesFallback);
        }
    }
}

public class TapeRingTests
{
    [Fact]
    public void SiRileggeQuelloCheÈStatoScritto()
    {
        var ring = new TapeRing(4000, 2);
        Assert.Equal(4096, ring.Capacity);
        var ramp = Enumerable.Range(0, 3000).Select(i => (float)i).ToArray();
        var negative = ramp.Select(v => -v).ToArray();
        ring.Write(ramp, negative, 3000, 13_000);
        float[] l = new float[100], r = new float[100];
        // La posizione 12.500 del brano è il campione 2500 del nastro.
        Assert.True(ring.Read(12_500, 100, l, r));
        Assert.Equal(Enumerable.Range(2400, 100).Select(i => (float)i), l);
        Assert.Equal(Enumerable.Range(2400, 100).Select(i => -(float)i), r);
        // Un tratto che non è ancora stato scritto, o mai scritto, non si legge.
        Assert.False(ring.Read(13_001, 100, l, default));
        Assert.False(ring.Read(10_050, 100, l, default));
        Assert.Equal(3000, ring.LatestHead().Written);
    }

    [Fact]
    public void IlNastroGiraEIlVecchioSparisce()
    {
        var ring = new TapeRing(1024, 1);
        long position = 0;
        for (var chunk = 0; chunk < 10; chunk++)
        {
            var data = Enumerable.Range(0, 700).Select(i => (float)(chunk * 700 + i)).ToArray();
            position += 700;
            ring.Write(data, default, 700, position);
        }
        var output = new float[512];
        var end = ring.ReadLatest(512, output, default);
        Assert.Equal(7000, end);
        Assert.Equal(Enumerable.Range(6488, 512).Select(i => (float)i), output);
        // Troppo indietro: è già stato sovrascritto.
        Assert.False(ring.Read(5000, 512, output, default));
        Assert.True(ring.Read(6900, 512, output, default));
        Assert.Equal(6899, output[^1]);
    }

    [Fact]
    public void ScrittoreELettoreInsieme()
    {
        // Mentre uno scrive una rampa, l'altro prende fotografie: quelle accettate devono essere pezzi di rampa interi.
        // Due thread veri e non Task.Run: sui server con pochi core il pool è occupato dalle altre prove e chi legge
        // partiva quando chi scrive aveva già finito (zero fotografie). Chi scrive aspetta che chi legge sia partito.
        foreach (var fallback in new[] { false, true })
        {
            var ring = new TapeRing(8192, 1, fallback);
            var done = new Box<bool>(false);
            using var lettoreInPiedi = new ManualResetEventSlim(false);
            int good = 0, bad = 0;
            var reader = new Thread(() =>
            {
                var output = new float[256];
                lettoreInPiedi.Set();
                while (!done.Value)
                {
                    if (ring.ReadLatest(256, output, default) is not { } end) continue;
                    var whole = output[255] == end - 1;
                    for (var i = 1; i < 256; i++) if (output[i] != output[i - 1] + 1) whole = false;
                    if (whole) good++; else bad++;
                }
            }) { IsBackground = true, Name = "lettore" };
            var writer = new Thread(() =>
            {
                lettoreInPiedi.Wait(TimeSpan.FromSeconds(10));
                long next = 0;
                var chunk = new float[480];
                // Fino a 2^24 un numero intero sta esatto in un float.
                while (next < 8_000_000)
                {
                    for (var i = 0; i < 480; i++) chunk[i] = next + i;
                    next += 480;
                    ring.Write(chunk, default, 480, next);
                    // Come il thread audio vero, che scrive un blocco ogni pochi millisecondi: una piccola pausa fra
                    // un blocco e l'altro.
                    Thread.SpinWait(400);
                }
                done.Value = true;
            }) { IsBackground = true, Name = "scrittore" };
            reader.Start();
            writer.Start();
            Assert.True(writer.Join(TimeSpan.FromSeconds(60)), "chi scrive non ha finito");
            Assert.True(reader.Join(TimeSpan.FromSeconds(10)), "chi legge non si è fermato");
            Assert.Equal(0, bad);
            Assert.True(good > 0, $"nessuna fotografia buona (fallback: {fallback})");
        }
    }
}
