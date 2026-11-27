// Le prove dei decodificatori gestiti (Ogg Vorbis con NVorbis, Opus con Concentus) e del riconoscimento del formato dai
// primi byte. Girano su ogni sistema: niente librerie native, niente rete.
//
// L'Opus si scrive al momento con l'encoder di Concentus. Il Vorbis no (NVorbis sa solo leggere): Risorse/tono.ogg è un
// secondo di tono a 1 kHz e -20 dBFS, stereo a 44,1 kHz, fatto una volta con
//   ffmpeg -f lavfi -i "aevalsrc=0.1*sin(2*PI*1000*t)|0.1*sin(2*PI*1000*t):s=44100:d=1" -c:a vorbis -strict -2 -b:a 64k
//          -map_metadata -1 -metadata TITLE="Tono di prova" -metadata ARTIST="Prove" -fflags +bitexact -flags:a +bitexact tono.ogg
using System.Text;
using Concentus;
using Concentus.Enums;
using Concentus.Oggfile;
using PlayerDSP;
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class OggTests
{
    static string Vorbis => Path.Combine(AppContext.BaseDirectory, "Risorse", "tono.ogg");

    /// <summary>Un tono a 1 kHz e -20 dBFS in Opus, stereo, con qualche commento.</summary>
    static byte[] Opus(double seconds = 2, string? title = "Tono", int? r128 = null)
    {
        var frames = (int)(seconds * 48_000);
        var tone = Sine(1000, 0.1, 48_000, frames);
        var pcm = new float[frames * 2];
        for (var i = 0; i < frames; i++) pcm[2 * i] = pcm[2 * i + 1] = tone[i];
        var encoder = OpusCodecFactory.CreateEncoder(48_000, 2, OpusApplication.OPUS_APPLICATION_AUDIO, null);
        encoder.Bitrate = 128_000;
        var tags = new OpusTags();
        if (title is not null) tags.Fields["TITLE"] = title;
        tags.Fields["ARTIST"] = "Prove";
        if (r128 is { } gain) tags.Fields["R128_TRACK_GAIN"] = gain.ToString(System.Globalization.CultureInfo.InvariantCulture);
        using var memory = new MemoryStream();
        var writer = new OpusOggWriteStream(encoder, memory, tags, 48_000, 0, true);
        writer.WriteSamples(pcm, 0, pcm.Length);
        writer.Finish();
        return memory.ToArray();
    }

    /// <summary>Il pre-skip scritto nell'intestazione (l'encoder di Concentus scrive zero).</summary>
    static byte[] WithPreskip(byte[] file, ushort preskip)
    {
        var copy = (byte[])file.Clone();
        var head = 27 + copy[26];
        Assert.Equal("OpusHead", Encoding.ASCII.GetString(copy, head, 8));
        BitConverter.TryWriteBytes(copy.AsSpan(head + 10), preskip);
        return copy;
    }

    static float[] Left(DecodedAudio audio) => audio.Channels[0];

    [Fact]
    public void IlFormatoSiRiconosceDaiPrimiByte()
    {
        static byte[] Ogg(byte[] packet) => [.. "OggS"u8, 0, 2, .. new byte[20], 1, (byte)packet.Length, .. packet];
        Assert.Equal(AudioFileDecoder.Container.Wav, AudioFileDecoder.Sniff([.. "RIFF"u8, 0, 0, 0, 0, .. "WAVE"u8]));
        Assert.Equal(AudioFileDecoder.Container.Aiff, AudioFileDecoder.Sniff([.. "FORM"u8, 0, 0, 0, 0, .. "AIFC"u8]));
        Assert.Equal(AudioFileDecoder.Container.Flac, AudioFileDecoder.Sniff("fLaC\0\0\0\x22"u8));
        Assert.Equal(AudioFileDecoder.Container.OggOpus, AudioFileDecoder.Sniff(Ogg([.. "OpusHead"u8, 1, 2])));
        Assert.Equal(AudioFileDecoder.Container.OggVorbis, AudioFileDecoder.Sniff(Ogg([1, .. "vorbis"u8, 0])));
        Assert.Equal(AudioFileDecoder.Container.OggFlac, AudioFileDecoder.Sniff(Ogg([0x7F, .. "FLAC"u8, 1])));
        Assert.Equal(AudioFileDecoder.Container.Ogg, AudioFileDecoder.Sniff(Ogg([.. "Speex   "u8])));
        Assert.Equal(AudioFileDecoder.Container.Ogg, AudioFileDecoder.Sniff("OggS"u8));
        Assert.Equal(AudioFileDecoder.Container.Mp3, AudioFileDecoder.Sniff([.. "ID3"u8, 4, 0]));
        Assert.Equal(AudioFileDecoder.Container.Mp3, AudioFileDecoder.Sniff([0xFF, 0xFB, 0x90, 0x64]));
        Assert.Equal(AudioFileDecoder.Container.Aac, AudioFileDecoder.Sniff([0xFF, 0xF1, 0x50, 0x80]));
        Assert.Equal(AudioFileDecoder.Container.Mp4, AudioFileDecoder.Sniff([0, 0, 0, 0x20, .. "ftypM4A "u8]));
        Assert.Equal(AudioFileDecoder.Container.Unknown, AudioFileDecoder.Sniff("<html>"u8));
        // Il vero file di prova: Vorbis anche senza estensione.
        Assert.Equal(AudioFileDecoder.Container.OggVorbis, AudioFileDecoder.Sniff(File.ReadAllBytes(Vorbis).AsSpan(0, 512)));
        Assert.Equal(AudioFileDecoder.Container.OggOpus, AudioFileDecoder.Sniff(Opus(0.2).AsSpan(0, 64)));
    }

    [Fact]
    public void LeStradeDiDecodificaCiSonoSempre()
    {
        var backends = AudioFileDecoder.Backends();
        Assert.Contains("vorbis", backends);
        Assert.Contains("opus", backends);
#if WINDOWS
        Assert.Contains("mediafoundation", backends);
        Assert.False(AudioFileDecoder.SoundFileAvailable);
#endif
    }

    // Vorbis

    [Fact]
    public void UnVorbisSiLegge()
    {
        var decoded = AudioFileDecoder.Decode(Vorbis);
        Assert.Equal(44_100, decoded.SampleRate);
        Assert.Equal(2, decoded.Channels.Length);
        Assert.InRange(decoded.Frames, 44_100 - 64, 44_100 + 2048);
        var level = Amplitude(Left(decoded).AsSpan(4410, 22_050), 1000, 44_100);
        Assert.True(Math.Abs(ToDecibels(level / 0.1)) < 1, $"{ToDecibels(level):F2} dBFS");
        // la durata detta all'apertura è quella che esce
        using var audio = AudioFileDecoder.Open(Vorbis);
        Assert.Equal("vorbis", audio.Backend);
        Assert.True(Math.Abs(audio.Duration - decoded.Duration) < 1e-6);
    }

    [Fact]
    public void UnVorbisSaltaAlPuntoGiusto()
    {
        var decoded = AudioFileDecoder.Decode(Vorbis);
        using var audio = AudioFileDecoder.Open(Vorbis);
        audio.Seek(0.5);
        var buffer = new float[1024 * 2];
        Assert.Equal(1024, audio.Read(buffer, 1024));
        for (var i = 0; i < 1024; i += 97) Assert.True(Math.Abs(buffer[2 * i] - Left(decoded)[22_050 + i]) < 1e-4);
        // oltre la fine non resta niente, e tornando indietro si riparte
        audio.Seek(5);
        Assert.Equal(0, audio.Read(buffer, 1024));
        audio.Seek(0);
        Assert.Equal(1024, audio.Read(buffer, 1024));
    }

    [Fact]
    public void UnVorbisDaUnFlussoSenzaEstensione()
    {
        using var stream = new MemoryStream(File.ReadAllBytes(Vorbis));
        using var audio = AudioFileDecoder.Open(stream, null, null);
        Assert.Equal("vorbis", audio.Backend);
        Assert.True(audio.Duration > 0.99);
    }

    [Fact]
    public void UnVorbisCheSiScaricaNonChiedeLaFine()
    {
        // Lo scaricamento è a metà: la durata resta da sapere (il motore usa quella del catalogo), il suono no.
        using var stream = new Crescente(File.ReadAllBytes(Vorbis));
        using var audio = AudioFileDecoder.Open(stream, "audio/ogg", null);
        Assert.Equal(0, audio.Duration);
        Assert.True(stream.Highest < stream.Length, "the decoder read to the end");
        var buffer = new float[4096 * 2];
        long frames = 0;
        int got;
        while ((got = audio.Read(buffer, 4096)) > 0) frames += got;
        Assert.InRange(frames, 44_100 - 64, 44_100 + 2048);
    }

    [Fact]
    public void ITagDelVorbis()
    {
        var info = LocalFileReader.Read(Vorbis);
        Assert.Equal("Tono di prova", info.Title);
        Assert.Equal("Prove", info.Artist);
        Assert.Equal(2, info.Channels);
        Assert.True(info.Duration > 0.99);
    }

    [Fact]
    public async Task UnVorbisPassaDallaCatena()
    {
        using var rig = new Rig(new AudioSettings(new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 0, false), NormalizationTarget.Off));
        File.Copy(Vorbis, rig.Scratch.Url("tono"));
        await rig.Engine.Load(rig.Item("tono"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 0.9, 5));
        var level = Amplitude(rig.LeftArray.AsSpan(rig.StartIndex(0) + 11_025, 22_050), 1000, Rig.Rate);
        Assert.True(Math.Abs(ToDecibels(level / 0.1) - 6) < 1, $"{ToDecibels(level):F2} dBFS");
    }

    // Opus

    [Fact]
    public void UnOpusSiLegge()
    {
        using var scratch = new Scratch();
        var path = scratch.Url("tono.opus");
        File.WriteAllBytes(path, Opus());
        var decoded = AudioFileDecoder.Decode(path);
        Assert.Equal(48_000, decoded.SampleRate);
        Assert.Equal(2, decoded.Channels.Length);
        // L'encoder chiude l'ultima trama di 20 ms: qualche campione in più dei 96000 scritti.
        Assert.InRange(decoded.Frames, 96_000, 96_000 + 1920);
        var level = Amplitude(Left(decoded).AsSpan(4800, 48_000), 1000, 48_000);
        Assert.True(Math.Abs(ToDecibels(level / 0.1)) < 0.5, $"{ToDecibels(level):F2} dBFS");
        using var audio = AudioFileDecoder.Open(path);
        Assert.Equal("opus", audio.Backend);
        Assert.True(Math.Abs(audio.Duration - decoded.Duration) < 1e-6);
    }

    [Fact]
    public void IlPreSkipSiTogliePrecisoAlCampione()
    {
        using var scratch = new Scratch();
        var plain = scratch.Url("a.opus");
        var skipped = scratch.Url("b.opus");
        var file = Opus(1);
        File.WriteAllBytes(plain, file);
        File.WriteAllBytes(skipped, WithPreskip(file, 312));
        var a = AudioFileDecoder.Decode(plain);
        var b = AudioFileDecoder.Decode(skipped);
        Assert.Equal(a.Frames - 312, b.Frames);
        // gli stessi pacchetti con lo stesso decodificatore: gli stessi campioni, spostati di 312
        for (var i = 0; i < b.Frames; i += 101) Assert.Equal(Left(a)[i + 312], Left(b)[i]);
    }

    [Fact]
    public void UnOpusSaltaAlPuntoGiusto()
    {
        using var scratch = new Scratch();
        var path = scratch.Url("tono.opus");
        File.WriteAllBytes(path, Opus(3));
        var decoded = AudioFileDecoder.Decode(path);
        using var audio = AudioFileDecoder.Open(path);
        var buffer = new float[960 * 2];
        foreach (var seconds in new[] { 2.0, 0.5, 1.37, 0.01 })
        {
            audio.Seek(seconds);
            Assert.Equal(960, audio.Read(buffer, 960));
            var start = (int)Math.Round(seconds * 48_000);
            // dopo 80 ms di rincorsa il decodificatore è assestato: lo stesso tratto letto di fila
            for (var i = 0; i < 960; i += 37) Assert.True(Math.Abs(buffer[2 * i] - Left(decoded)[start + i]) < 0.01, $"{seconds} s, {i}");
        }
        audio.Seek(10);
        Assert.Equal(0, audio.Read(buffer, 960));
    }

    [Fact]
    public void UnOpusCheSiScaricaNonChiedeLaFine()
    {
        // L'encoder di Concentus fa pagine di 2,5 s: con 6 s l'apertura legge la prima pagina audio e si ferma lì.
        var file = Opus(6);
        using var stream = new Crescente(file);
        using var audio = AudioFileDecoder.Open(stream, null, null);
        Assert.Equal("opus", audio.Backend);
        Assert.Equal(0, audio.Duration);
        Assert.True(stream.Highest < file.Length / 2, $"read {stream.Highest} of {file.Length} bytes to open");
        var buffer = new float[4096 * 2];
        long frames = 0;
        int got;
        while ((got = audio.Read(buffer, 4096)) > 0) frames += got;
        Assert.InRange(frames, 288_000, 288_000 + 1920);
        // finito lo scaricamento, la durata si sa
        stream.Done = true;
        stream.Position = 0;
        using var again = AudioFileDecoder.Open(stream, null, null);
        Assert.Equal(frames / 48_000.0, again.Duration, 6);
    }

    [Fact]
    public void ITagDellOpusEIlGuadagnoR128()
    {
        using var scratch = new Scratch();
        var path = scratch.Url("tono.opus");
        // -1280/256 = -5 dB sotto i -23 LUFS: 0 dB in stile ReplayGain (-18 LUFS)
        File.WriteAllBytes(path, Opus(0.5, "Tono opus", r128: -1280));
        var info = LocalFileReader.Read(path);
        Assert.Equal("Tono opus", info.Title);
        Assert.Equal("Prove", info.Artist);
        Assert.Equal(0, info.ReplayGainTrackDB!.Value, 9);
        Assert.Equal(-18, info.LoudnessLUFS!.Value, 9);
    }

    [Fact]
    public async Task UnOpusPassaDallaCatenaEFinisceDaSolo()
    {
        using var rig = new Rig();
        File.WriteAllBytes(rig.Scratch.Url("tono"), Opus(1.5));
        await rig.Engine.Load(rig.Item("tono"));
        Assert.True(rig.RenderUntil(() => rig.Endings.Count > 0, 5));
        var level = Amplitude(rig.LeftArray.AsSpan(rig.StartIndex(0) + 11_025, 22_050), 1000, Rig.Rate);
        Assert.True(Math.Abs(ToDecibels(level / 0.1)) < 0.5, $"{ToDecibels(level):F2} dBFS");
    }

    [Fact]
    public void UnOggRovinatoLoDiceChiaro()
    {
        using var scratch = new Scratch();
        var path = scratch.Url("rotto.opus");
        var file = Opus(0.5);
        // l'intestazione Opus resta, la versione no
        var head = 27 + file[26];
        file[head + 8] = 0x20;
        File.WriteAllBytes(path, file);
        var error = Assert.Throws<AudioFileDecoder.DecodeException>(() => AudioFileDecoder.Decode(path));
        Assert.Equal(AudioFileDecoder.DecodeErrorKind.CannotRead, error.Kind);
        Assert.Contains("Opus", error.Message);
    }

    /// <summary>Un flusso che si sta scaricando: dice se è finito e ricorda fin dove è stato letto.</summary>
    sealed class Crescente(byte[] data) : MemoryStream(data, writable: false), IFlussoCheCresce
    {
        public bool Done { get; set; }
        public bool Completo => Done;
        public long Highest { get; private set; }

        // Read(Span) di un MemoryStream derivato passa di qui: basta questa.
        public override int Read(byte[] buffer, int offset, int count)
        {
            var n = base.Read(buffer, offset, count);
            Highest = Math.Max(Highest, Position);
            return n;
        }
    }
}
