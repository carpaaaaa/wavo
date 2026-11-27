// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/RemoteTests.swift. Il server è un HttpMessageHandler finto
// dentro il client: la strada del codice è quella di un server vero, ma niente esce dalla macchina.
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class RemoteTests
{
    [Fact]
    public async Task UnFileRemotoSiSuonaConLeSueIntestazioni()
    {
        var server = new FakeServer();
        using var rig = new Rig(http: server.Client());
        var tone = Sine(1000, Math.Pow(10, -20.0 / 20), Rig.Rate, 3 * Rig.Rate);
        server.Serve("/music/tone.wav", Scratch.WavBytes([tone, tone], Rig.Rate), "audio/wav");
        var item = new EngineItem("remote", FakeServer.Address("/music/tone.wav"), new Dictionary<string, string> { ["X-Prova"] = "segreto-42" });

        await rig.Engine.Load(item);
        Assert.True(await rig.Until(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 1.0, 10));
        Assert.True(Math.Abs(rig.Engine.Duration - 3) < 0.01);
        Assert.NotEmpty(rig.Engine.BufferedRanges);
        rig.Engine.Pause();
        rig.Render(0.3);

        // Ogni richiesta portava l'intestazione del brano.
        var headers = server.ReceivedHeaders;
        Assert.NotEmpty(headers);
        Assert.All(headers, h => Assert.Equal("segreto-42", h.GetValueOrDefault("x-prova")));
        // La catena ha lavorato anche sul file remoto: esce il tono, al bit.
        var start = rig.StartIndex(0);
        Assert.Equal(tone[..30_000], rig.LeftArray[start..(start + 30_000)]);
    }

    [Fact]
    public async Task UnFileRemotoSiMisuraScaricandolo()
    {
        using var scratch = new Scratch();
        var tone = Sine(1000, Math.Pow(10, -20.0 / 20), 44_100, 4 * 44_100);
        var bytes = Scratch.WavBytes([tone, tone], 44_100);
        var server = new FakeServer();
        server.Serve("/tone.wav", bytes, "audio/wav");
        // Un indirizzo senza estensione: il formato lo dice il server.
        server.Serve("/stream/12345", bytes, "audio/wav");
        var cache = scratch.Url("cache");
        var analyzer = new LoudnessAnalyzer(cache, server.Client());

        var item = new EngineItem("remote-1", FakeServer.Address("/tone.wav"), new Dictionary<string, string> { ["Authorization"] = "Bearer abc" });
        var analysis = await analyzer.Analyze(item);
        Assert.True(Math.Abs(analysis.IntegratedLUFS!.Value + 20) < 0.2);
        Assert.Contains(server.ReceivedHeaders, h => h.GetValueOrDefault("authorization") == "Bearer abc");

        var bare = await analyzer.Analyze(FakeServer.Address("/stream/12345"), null, "remote-2");
        Assert.True(Math.Abs(bare.IntegratedLUFS!.Value + 20) < 0.2);

        // Il file scaricato era solo di passaggio.
        var downloads = Path.Combine(cache, "downloads");
        Assert.Empty(Directory.Exists(downloads) ? Directory.GetFiles(downloads) : []);
        // La seconda volta non si scarica più niente.
        var before = server.ReceivedRequests.Count;
        await analyzer.Analyze(item);
        Assert.Equal(before, server.ReceivedRequests.Count);

        // Un indirizzo che non c'è: errore, non una misura inventata.
        await Assert.ThrowsAnyAsync<Exception>(() => analyzer.Analyze(FakeServer.Address("/missing.wav"), null, "remote-3"));
        Assert.Null(await analyzer.Cached("remote-3"));
    }

    [Fact]
    public async Task UnIndirizzoRemotoCheNonRispondeFallisce()
    {
        var server = new FakeServer();
        using var rig = new Rig(http: server.Client());
        await rig.Engine.Load(new EngineItem("missing", FakeServer.Address("/nothing.mp3")));
        Assert.True(rig.Engine.State.IsFailed);
    }
}
