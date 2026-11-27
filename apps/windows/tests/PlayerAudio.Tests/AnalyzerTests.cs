// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/AnalyzerTests.swift.
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class AnalyzerTests
{
    [Fact]
    public void UnSenoAMeno20LeggeMeno20()
    {
        using var scratch = new Scratch();
        foreach (var rate in new[] { 44_100.0, 48_000 })
        {
            var path = scratch.WriteTone($"tone-{(int)rate}.wav", 1000, -20, 5, rate);
            var analysis = LoudnessAnalyzer.Measure(path);
            Assert.NotNull(analysis.IntegratedLUFS);
            Assert.True(Math.Abs(analysis.IntegratedLUFS.Value + 20) < 0.2, $"a {rate}: {analysis.IntegratedLUFS}");
            Assert.True(Math.Abs(analysis.SamplePeakDB + 20) < 0.1);
            Assert.True(Math.Abs(analysis.TruePeakDB + 20) < 0.2);
            Assert.True(Math.Abs(analysis.Duration - 5) < 0.001);
        }
    }

    [Fact]
    public void UnFileMonoContaComeDueCasse()
    {
        using var scratch = new Scratch();
        var path = scratch.WriteTone("mono.wav", 997, -23, 4, channels: 1);
        var analysis = LoudnessAnalyzer.Measure(path);
        Assert.True(Math.Abs(analysis.IntegratedLUFS!.Value + 23) < 0.2);
    }

    [Fact]
    public void IlSilenzioInTestaEInCodaVieneMisurato()
    {
        using var scratch = new Scratch();
        const double rate = 44_100;
        var tone = Sine(440, 0.3, rate, (int)(rate * 2), phase: 1);
        var samples = new float[(int)(rate * 0.5)].Concat(tone).Concat(new float[(int)(rate * 0.25)]).ToArray();
        var path = scratch.WriteWav("gaps.wav", [samples, samples], rate);
        var analysis = LoudnessAnalyzer.Measure(path);
        Assert.True(Math.Abs(analysis.LeadingSilence - 0.5) < 0.001);
        Assert.True(Math.Abs(analysis.TrailingSilence - 0.25) < 0.001);
        Assert.True(Math.Abs(analysis.Duration - 2.75) < 0.001);
        Assert.Equal(new TrackTiming(analysis.Duration, analysis.LeadingSilence, analysis.TrailingSilence), analysis.Timing);
        // Un file tutto muto: nessun volume da dichiarare.
        var silent = scratch.WriteWav("silent.wav", [new float[44_100]], rate);
        var nothing = LoudnessAnalyzer.Measure(silent);
        Assert.Null(nothing.IntegratedLUFS);
        Assert.Equal(1.0, nothing.LeadingSilence);
    }

    [Fact]
    public async Task LeMisureRestanoSuDisco()
    {
        using var scratch = new Scratch();
        var cache = scratch.Url("cache");
        var path = scratch.WriteTone("tone.wav", 1000, -14, 3);
        var analyzer = new LoudnessAnalyzer(cache);
        Assert.Null(await analyzer.Cached("brano-1"));
        var item = new EngineItem("brano-1", new Uri(path), albumId: "album-1");
        var first = await analyzer.Analyze(item);
        Assert.True(Math.Abs(first.IntegratedLUFS!.Value + 14) < 0.2);
        Assert.Equal("album-1", first.AlbumId);
        Assert.Equal(first, await analyzer.Cached("brano-1"));
        Assert.True(File.Exists(Path.Combine(cache, "loudness.json")));
        // Il file usa i nomi dei campi di Swift.
        var json = await File.ReadAllTextAsync(Path.Combine(cache, "loudness.json"), TestContext.Current.CancellationToken);
        Assert.Contains("\"integratedLUFS\"", json);
        Assert.Contains("\"albumID\"", json);

        // Un altro analizzatore sulla stessa cartella la ritrova senza rimisurare (il file audio non c'è più).
        File.Delete(path);
        var second = new LoudnessAnalyzer(cache);
        Assert.Equal(first, await second.Cached("brano-1"));
        Assert.Equal(first, await second.Analyze(item));

        // Una misura data da fuori (i tag del file, per esempio).
        var given = new TrackAnalysis(-9, -0.3, -0.5, 0, 0, 200, "album-1");
        await second.Store(given, "brano-2");
        var third = new LoudnessAnalyzer(cache);
        Assert.Equal(given, await third.Cached("brano-2"));

        // Il volume dell'album: media delle energie pesata sulle durate, picco più alto.
        var album = await third.AlbumLoudness("album-1");
        Assert.NotNull(album);
        var expected = 10 * Math.Log10((Math.Pow(10, first.IntegratedLUFS.Value / 10) * first.Duration + Math.Pow(10, -0.9) * 200) / (first.Duration + 200));
        Assert.True(Math.Abs(album.Value.Lufs - expected) < 1e-9);
        Assert.Equal(-0.3, album.Value.TruePeakDB);
        Assert.Null(await third.AlbumLoudness("sconosciuto"));

        await third.RemoveAll();
        Assert.Null(await new LoudnessAnalyzer(cache).Cached("brano-1"));
    }

    [Fact]
    public async Task DueRichiesteInsiemeFannoUnaMisuraSola()
    {
        using var scratch = new Scratch();
        var path = scratch.WriteTone("tone.wav", 1000, -18, 3);
        var analyzer = new LoudnessAnalyzer(scratch.Url("cache"));
        var a = analyzer.Analyze(new Uri(path), null, "k");
        var b = analyzer.Analyze(new Uri(path), null, "k");
        var results = await Task.WhenAll(a, b);
        Assert.Equal(results[0], results[1]);
    }

    [Fact]
    public void UnFileCheNonÈAudioDàErrore()
    {
        using var scratch = new Scratch();
        var path = scratch.Url("text.wav");
        File.WriteAllText(path, "niente audio qui");
        Assert.ThrowsAny<Exception>(() => LoudnessAnalyzer.Measure(path));
        Assert.ThrowsAny<Exception>(() => LoudnessAnalyzer.Measure(scratch.Url("missing.wav")));
    }

    [Fact]
    public void IlDecodificatoreRileggeQuelloCheÈStatoScritto()
    {
        using var scratch = new Scratch();
        var noise = new Noise(5);
        float[] left = noise.Samples(10_000, 0.5f), right = noise.Samples(10_000, 0.5f);
        var path = scratch.WriteWav("noise.wav", [left, right], 48_000);
        var decoded = AudioFileDecoder.Decode(path);
        Assert.Equal(48_000, decoded.SampleRate);
        Assert.Equal(left, decoded.Channels[0]);
        Assert.Equal(right, decoded.Channels[1]);
        Assert.Equal(10_000, decoded.Frames);
        Assert.True(Math.Abs(decoded.Duration - 10_000 / 48_000.0) < 1e-9);
    }
}
