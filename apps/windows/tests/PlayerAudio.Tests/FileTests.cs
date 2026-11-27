// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/FileTests.swift (tag del file e impostazioni salvate).
// Non portate: la prova dei tag di un M4A (lo costruiva AVFoundation, e qui i tag MPEG-4 non si leggono) e le tre di
// NowPlayingBridge (i controlli multimediali li fa il progetto di piattaforma).
using System.Text.Json;
using PlayerDSP;
using PlayerModels;

namespace PlayerAudio.Tests;

public class LocalFileTests
{
    [Fact]
    public void UnWavSenzaTagDàDurataFormatoENomeDelFile()
    {
        using var scratch = new Scratch();
        var path = scratch.WriteTone("Un brano qualunque.wav", 440, -12, 1.5, 48_000);
        var info = LocalFileReader.Read(path);
        Assert.True(Math.Abs(info.Duration - 1.5) < 0.001);
        Assert.Equal(48_000, info.SampleRate);
        Assert.Equal(2, info.Channels);
        Assert.Null(info.Title);
        Assert.Equal("Un brano qualunque", info.DisplayTitle);
        Assert.Null(info.Artwork);
        Assert.Null(info.Isrc);
        Assert.Null(info.LoudnessLUFS);
    }

    [Fact]
    public void INumeriNeiTag()
    {
        Assert.Equal(-7.03, LocalFileReader.Number("-7.03 dB"));
        Assert.Equal(2.5, LocalFileReader.Number("+2.5 dB"));
        Assert.Equal(0.988553, LocalFileReader.Number(" 0.988553 "));
        Assert.Equal(-6.2, LocalFileReader.Number("-6,2 dB"));
        Assert.Null(LocalFileReader.Number("dB"));
        Assert.Null(LocalFileReader.Number(null));
        Assert.Equal(3, LocalFileReader.Index("3/12"));
        Assert.Null(LocalFileReader.Index("0"));
    }

    [Fact]
    public void DalTagReplayGainAlVolume()
    {
        var info = new LocalFileInfo { Path = "/tmp/x.flac", Duration = 100, ReplayGainTrackDB = -7, ReplayGainAlbumDB = -5.5 };
        Assert.Equal(-11, info.LoudnessLUFS);
        Assert.Equal(-12.5, info.AlbumLoudnessLUFS);
        // Col traguardo normale (-14) quel brano viene abbassato di 3 dB.
        Assert.Equal(-3, NormalizationGain.GainDB(info.LoudnessLUFS!.Value, null, NormalizationTarget.Normal));
    }

    [Fact]
    public void UnFileCheNonÈMusica()
    {
        using var scratch = new Scratch();
        var path = scratch.Url("note.txt");
        File.WriteAllText(path, "ciao");
        Assert.ThrowsAny<Exception>(() => LocalFileReader.Read(path));
    }
}

public class SettingsTests
{
    [Fact]
    public void LeImpostazioniSiSalvanoESiRileggono()
    {
        var settings = new AudioSettings(new EQSettings(true, [1, 2, 3], -2, false), NormalizationTarget.Loud, albumMode: true,
                                         crossfadeSeconds: 7.5, smartCrossfade: false, trimSilence: true, limiterEnabled: false, mono: true,
                                         rememberEQPerDevice: true);
        settings = settings.RememberingEQ("cuffie", new EQSettings(true, [4]));
        var data = JsonSerializer.Serialize(settings, Json.Options);
        Assert.Equal(settings, JsonSerializer.Deserialize<AudioSettings>(data, Json.Options));
        // I nomi dei campi e dei valori sono quelli di Swift.
        Assert.Contains("\"normalization\":\"loud\"", data);
        Assert.Contains("\"deviceEQ\"", data);
        Assert.Contains("\"crossfadeSeconds\":7.5", data);
    }

    [Fact]
    public void UnFileVecchioOIncompletoSiLeggeLoStesso()
    {
        var partial = JsonSerializer.Deserialize<AudioSettings>("""{"normalization":"quiet","crossfadeSeconds":30}""", Json.Options)!;
        Assert.Equal(NormalizationTarget.Quiet, partial.Normalization);
        Assert.Equal(12, partial.CrossfadeSeconds);
        Assert.Equal(EQSettings.Flat, partial.Eq);
        Assert.True(partial.LimiterEnabled && partial.SmartCrossfade && !partial.TrimSilence && !partial.Mono);
        Assert.Equal(new AudioSettings(), JsonSerializer.Deserialize<AudioSettings>("{}", Json.Options));
    }

    [Fact]
    public void IValoriDiSerie()
    {
        var settings = new AudioSettings();
        Assert.Equal(NormalizationTarget.Normal, settings.Normalization);
        Assert.Equal(0, settings.CrossfadeSeconds);
        Assert.True(settings.LimiterEnabled);
        Assert.True(!settings.RememberEQPerDevice && settings.DeviceEQ.Count == 0);
    }

    [Fact]
    public void IlBranoDelMotore()
    {
        var url = new Uri("https://example.invalid/a.mp3");
        var item = new EngineItem("x", url, new Dictionary<string, string> { ["Authorization"] = "Bearer t" }, 200, -9, "al", isPreview: true);
        Assert.True(item.Id == "x" && item.Headers["Authorization"] == "Bearer t" && item.IsPreview);
        Assert.NotEqual(item, new EngineItem("x", url));
        Assert.Empty(new EngineItem("y", url).Headers);
        // Dal brano trovato da una sorgente, come fa il lettore.
        var playable = new Playable { Url = url, SourceId = "audius", DurationMs = 31_000, LoudnessLufs = -10, IsPreview = true, Mime = "audio/mpeg" };
        var fromPlayable = EngineItem.From(playable, "k", albumId: "al");
        Assert.Equal(31, fromPlayable.DurationHint);
        Assert.Equal(-10, fromPlayable.LoudnessLUFS);
        Assert.True(fromPlayable.IsPreview && fromPlayable.Mime == "audio/mpeg" && fromPlayable.AlbumId == "al");
    }
}
