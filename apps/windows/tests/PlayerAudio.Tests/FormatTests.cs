// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/TapTests.swift (la catena lavora su quello che esce dal
// decodificatore), più le prove dei formati: quali si leggono qui e quali no, e cosa si dice quando manca un pezzo.
#if !WINDOWS
using NAudio.SoundFile;
#endif
using NAudio.Wave;
using PlayerDSP;
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class FormatTests
{
    const double Rate = Rig.Rate;

    [Fact]
    public async Task LaCatenaLavoraInVirgolaMobileELasciaIlFileComÈ()
    {
        // Curva piatta, niente guadagno, sotto il tetto: dal motore esce il file com'è, al bit (sul Mac il primo campione
        // si perdeva nella rincorsa del tap; qui no).
        using var rig = new Rig();
        var tone = Sine(1000, Math.Pow(10, -20.0 / 20), Rate, (int)(2.5 * Rate));
        rig.Scratch.WriteWav("tone.wav", [tone, tone], Rate);
        await rig.Engine.Load(rig.Item("tone.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 1.0, 5));
        rig.Engine.Pause();
        rig.Render(0.3);
        Assert.Equal(Rate, rig.Engine.SampleRate);
        var start = rig.StartIndex(0);
        Assert.Equal(tone[..40_000], rig.LeftArray[start..(start + 40_000)]);
    }

    [Fact]
    public async Task LEqualizzatoreAlzaDiSeiDecibel()
    {
        using var rig = new Rig(new AudioSettings(new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 0, false), NormalizationTarget.Off));
        rig.Scratch.WriteTone("tone.wav", 1000, -20, 2.5);
        await rig.Engine.Load(rig.Item("tone.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.5, 5));
        // Mezzo secondo dopo la partenza i filtri sono a regime: si misura su 441 cicli interi.
        var level = Amplitude(rig.LeftArray.AsSpan(rig.StartIndex(0) + 22_050, 44_100), 1000, Rate);
        Assert.True(Math.Abs(ToDecibels(level / Math.Pow(10, -20.0 / 20)) - 6) < 0.3);
    }

    [Fact]
    public void IWavInteriA16E24BitSiLeggono()
    {
        using var scratch = new Scratch();
        var tone = Sine(440, 0.5, 48_000, 48_000);
        foreach (var bits in new[] { 16, 24 })
        {
            var path = scratch.Url($"pcm{bits}.wav");
            using (var writer = new WaveFileWriter(path, new WaveFormat(48_000, bits, 1)))
                writer.WriteSamples(tone, 0, tone.Length);
            var decoded = AudioFileDecoder.Decode(path);
            Assert.Equal(48_000, decoded.SampleRate);
            Assert.Single(decoded.Channels);
            Assert.Equal(tone.Length, decoded.Frames);
            // Scrivendo NAudio moltiplica per 32767 e tronca, leggendo divide per 32768: al più due passi di differenza.
            var step = 2.0 / (1 << (bits - 1));
            for (var i = 0; i < tone.Length; i++) Assert.True(Math.Abs(decoded.Channels[0][i] - tone[i]) <= step);
        }
    }

    [Fact]
    public void UnAiffSiLegge()
    {
        using var scratch = new Scratch();
        var tone = Sine(440, 0.5, 44_100, 22_050);
        var path = scratch.Url("tone.aiff");
        var pcm = new byte[tone.Length * 2 * 2];
        for (var i = 0; i < tone.Length; i++)
        {
            var v = (short)Math.Round(tone[i] * 32767);
            BitConverter.TryWriteBytes(pcm.AsSpan(i * 4), v);
            BitConverter.TryWriteBytes(pcm.AsSpan(i * 4 + 2), v);
        }
        using (var source = new RawSourceWaveStream(new MemoryStream(pcm), new WaveFormat(44_100, 16, 2)))
            AiffFileWriter.CreateAiffFile(path, source);
        var decoded = AudioFileDecoder.Decode(path);
        Assert.Equal(2, decoded.Channels.Length);
        Assert.Equal(tone.Length, decoded.Frames);
        Assert.True(Math.Abs(decoded.Channels[1][1000] - tone[1000]) < 1e-4);
    }

    [Fact]
    public void UnFileA48kSuUnMotoreA44kTieneDurataEAltezza()
    {
        // Il ricampionatore sta prima della catena: la durata resta quella, la nota pure, e a fine file si svuota.
        using var scratch = new Scratch();
        var path = scratch.WriteTone("hi.wav", 1000, -6, 2, 48_000);
        using var pipeline = new StereoPipeline(AudioFileDecoder.Open(path), 44_100);
        var output = new List<float>();
        var buffer = new float[1024 * 2];
        int got;
        while ((got = pipeline.Read(buffer, 1024)) > 0) output.AddRange(buffer.AsSpan(0, got * 2).ToArray());
        var frames = output.Count / 2;
        Assert.True(Math.Abs(frames - 88_200) <= 2, $"{frames} campioni");
        var left = Enumerable.Range(0, frames).Select(i => output[2 * i]).ToArray();
        Assert.True(Math.Abs(ToDecibels(Amplitude(left.AsSpan(22_050, 44_100), 1000, 44_100) / Math.Pow(10, -6.0 / 20))) < 0.1);
        // Il punto d'arrivo dopo un salto è quello chiesto: lo stesso tratto letto di fila e dopo un salto coincide.
        pipeline.Seek(1.0);
        var after = new float[2048];
        pipeline.Read(after, 1024);
        Assert.True(Math.Abs(after[400] - output[2 * (44_100 + 200)]) < 0.02);
    }

    [Fact]
    public void SeiCanaliSiMescolanoInDue()
    {
        // FL FR FC LFE BL BR = 0,1 ... 0,6: a sinistra FL + 0,707 FC + 0,707 BL, a destra FR + 0,707 FC + 0,707 BR, il
        // canale dei bassi fuori, tutto diviso per la somma di un lato (1 + 2 × 0,707).
        using var scratch = new Scratch();
        var channels = Enumerable.Range(0, 6).Select(c => Enumerable.Repeat((c + 1) / 10f, 1000).ToArray()).ToArray();
        var path = scratch.WriteWav("six.wav", channels, 44_100);
        var decoded = AudioFileDecoder.Decode(path);
        Assert.Equal(2, decoded.Channels.Length);
        var half = Math.Sqrt(0.5);
        var scale = 1 + 2 * half;
        Assert.All(decoded.Channels[0], v => Assert.Equal((0.1 + half * 0.3 + half * 0.5) / scale, v, 5));
        Assert.All(decoded.Channels[1], v => Assert.Equal((0.2 + half * 0.3 + half * 0.6) / scale, v, 5));
    }

    [Fact]
    public async Task UnFlacCheNonSiLeggeLoDiceChiaro()
    {
        // Le strade di decodifica di questa macchina: WAV e AIFF ci sono sempre. Fuori da Windows senza libsndfile il
        // FLAC non ha chi lo legge; su Windows lo prova Media Foundation, che un FLAC rotto non lo apre.
        Assert.Contains("wav", AudioFileDecoder.Backends());
        Assert.Contains("aiff", AudioFileDecoder.Backends());
        if (AudioFileDecoder.SoundFileAvailable) Assert.Skip($"libsndfile {AudioFileDecoder.SoundFileLibraryVersion} is installed here");
        using var rig = new Rig();
        // L'intestazione di un FLAC vero e poco altro: si riconosce il formato, e si dice cosa manca.
        File.WriteAllBytes(rig.Scratch.Url("song.flac"), [.. "fLaC"u8, 0, 0, 0, 34, .. new byte[64]]);
        var error = Assert.Throws<AudioFileDecoder.DecodeException>(() => AudioFileDecoder.Decode(rig.Scratch.Url("song.flac")));
        Assert.Equal(AudioFileDecoder.DecodeErrorKind.CannotRead, error.Kind);
        Assert.Contains("FLAC", error.Message);
        await rig.Engine.Load(rig.Item("song.flac"));
        Assert.True(rig.Engine.State.IsFailed);
        Assert.Contains("FLAC", rig.Engine.State.Message);
    }

#if !WINDOWS
    [Fact]
    public async Task UnFileFlacPassaDaLibsndfile()
    {
        if (!AudioFileDecoder.SoundFileSupports(SoundFileMajorFormat.Flac))
            Assert.Skip("libsndfile is not installed here: outside Windows FLAC and MP3 need it (see AudioFileDecoder)");
        using var rig = new Rig(new AudioSettings(new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 0, false), NormalizationTarget.Off));
        var tone = Sine(1000, Math.Pow(10, -20.0 / 20), 48_000, 3 * 48_000);
        var path = rig.Scratch.Url("tone.flac");
        var wav = rig.Scratch.WriteWav("source.wav", [tone, tone], 48_000);
        using (var source = new WaveFileReader(wav))
            SoundFileWriter.CreateSoundFile(path, source, SoundFileMajorFormat.Flac, null);
        await rig.Engine.Load(rig.Item("tone.flac"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.5, 5));
        var level = Amplitude(rig.LeftArray.AsSpan(rig.StartIndex(0) + 22_050, 22_050), 1000, Rate);
        Assert.True(Math.Abs(ToDecibels(level / Math.Pow(10, -20.0 / 20)) - 6) < 0.3);
        // E si misura: un tono a 1 kHz a -20 dBFS legge -20 LUFS.
        var analysis = LoudnessAnalyzer.Measure(path);
        Assert.True(Math.Abs(analysis.IntegratedLUFS!.Value + 20) < 0.2);
    }
#endif

    // Media Foundation: solo sul bersaglio Windows (su Windows le prove girano anche lì). Il file si scrive con gli
    // encoder del sistema; se il sistema non ne ha uno (una edizione N senza Media Feature Pack) la prova si salta.

    [Theory]
    [InlineData("mp3")]
    [InlineData("aac")]
    [InlineData("flac")]
    [InlineData("alac")]
    public async Task UnFileCompressoPassaDaMediaFoundation(string format)
    {
#if WINDOWS
        using var rig = new Rig();
        var tone = Sine(1000, Math.Pow(10, -20.0 / 20), 44_100, 3 * 44_100);
        var path = rig.Scratch.Url("tono");
        var pcm = new byte[tone.Length * 4];
        for (var i = 0; i < tone.Length; i++)
        {
            var v = (short)Math.Round(tone[i] * 32767);
            BitConverter.TryWriteBytes(pcm.AsSpan(i * 4), v);
            BitConverter.TryWriteBytes(pcm.AsSpan(i * 4 + 2), v);
        }
        try
        {
            using var source = new RawSourceWaveStream(new MemoryStream(pcm), new WaveFormat(44_100, 16, 2));
            using var encoded = File.Create(path);
            switch (format)
            {
                case "mp3": MediaFoundationEncoder.EncodeToMp3(source, encoded, 192_000); break;
                case "aac": MediaFoundationEncoder.EncodeToAac(source, encoded, 192_000); break;
                case "flac":
                    encoded.Dispose();
                    MediaFoundationEncoder.EncodeToFlac(source, path);
                    break;
                default:
                    var type = MediaFoundationEncoder.GetOutputMediaTypes(NAudio.MediaFoundation.AudioSubtypes.MFAudioFormat_ALAC)
                                   .FirstOrDefault(t => t.SampleRate == 44_100 && t.ChannelCount == 2 && t.BitsPerSample == 16)
                               ?? throw new NotSupportedException("no ALAC encoder");
                    encoded.Dispose();
                    using (var encoder = new MediaFoundationEncoder(type)) encoder.Encode(path + ".m4a", source);
                    File.Move(path + ".m4a", path, overwrite: true);
                    break;
            }
        }
        catch (Exception e) when (e is not Xunit.Sdk.XunitException)
        {
            Assert.Skip($"no {format} encoder on this Windows: {e.Message}");
        }
        // Dal file e da un flusso (come uno scaricamento), senza estensione: lo apre Media Foundation.
        var decoded = AudioFileDecoder.Decode(path);
        Assert.True(Math.Abs(decoded.Duration - 3) < 0.1, $"{decoded.Duration} s");
        var level = Amplitude(decoded.Channels[0].AsSpan(22_050, 44_100), 1000, decoded.SampleRate);
        Assert.True(Math.Abs(ToDecibels(level / Math.Pow(10, -20.0 / 20))) < 0.5, $"{ToDecibels(level):F2} dBFS");
        using (var stream = File.OpenRead(path))
        using (var audio = AudioFileDecoder.Open(stream, null, null))
        {
            Assert.Equal("mediafoundation", audio.Backend);
            Assert.True(audio.Duration > 2.9);
        }
        await rig.Engine.Load(rig.Item("tono"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.5, 5));
#else
        await Task.CompletedTask;
        Assert.Skip($"{format} decodes through Media Foundation, only on the Windows target");
#endif
    }
    [Fact]
    public void UnFileASeiCanaliSiMescolaInStereo()
    {
        // 5.1 nell'ordine di WAVE_FORMAT_EXTENSIBLE (FL FR FC LFE BL BR): davanti muti, il centro a 1 kHz, i bassi a
        // 50 Hz, dietro a sinistra 3 kHz. Prima si tenevano i primi due canali e usciva silenzio.
        using var scratch = new Scratch();
        const int rate = 48_000;
        var frames = rate;
        var silent = new float[frames];
        var centre = Aiuti.Sine(1000, 0.5, rate, frames);
        var lfe = Aiuti.Sine(50, 0.5, rate, frames);
        var backLeft = Aiuti.Sine(3000, 0.25, rate, frames);
        var path = scratch.WriteWav("surround.wav", [silent, silent, centre, lfe, backLeft, silent], rate);
        var decoded = AudioFileDecoder.Decode(path);
        Assert.Equal(2, decoded.Channels.Length);
        float[] left = decoded.Channels[0], right = decoded.Channels[1];
        // la somma di un lato (1 + 0,707 + 0,707) si riporta a uno
        var scale = 1 / (1 + 2 * Math.Sqrt(0.5));
        var centreLevel = 0.5 * Math.Sqrt(0.5) * scale;
        Assert.Equal(centreLevel, Aiuti.Amplitude(left, 1000, rate), 3);
        Assert.Equal(centreLevel, Aiuti.Amplitude(right, 1000, rate), 3);
        Assert.Equal(0.25 * Math.Sqrt(0.5) * scale, Aiuti.Amplitude(left, 3000, rate), 3);
        Assert.True(Aiuti.Amplitude(right, 3000, rate) < 1e-4);
        // il canale dei bassi resta fuori
        Assert.True(Aiuti.Amplitude(left, 50, rate) < 1e-4);
        Assert.True(Aiuti.Amplitude(right, 50, rate) < 1e-4);
    }

    [Fact]
    public void LaMatriceNonTagliaMai()
    {
        // Per ogni disposizione la somma di un lato sta sotto uno; Vorbis ha il centro al secondo posto.
        for (var channels = 3; channels <= 10; channels++)
            foreach (var vorbis in new[] { false, true })
            {
                var matrix = Downmix.Matrix(channels, vorbis);
                Assert.Equal(channels, matrix.Length);
                Assert.True(matrix.Sum(m => m.Left) <= 1.0001f && matrix.Sum(m => m.Right) <= 1.0001f);
            }
        Assert.Equal(Downmix.Matrix(6)[2], Downmix.Matrix(6, vorbisOrder: true)[1]);
        Assert.Equal((0f, 0f), Downmix.Matrix(6)[3]);
        Assert.Equal((0f, 0f), Downmix.Matrix(6, vorbisOrder: true)[5]);
    }
}
