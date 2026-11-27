// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/AudioFileDecoder.swift, riscritto su NAudio.
//
// Chi decodifica cosa (in quest'ordine):
// - WAV e AIFF: i lettori di NAudio.Core, codice gestito, su ogni sistema;
// - FLAC, Ogg Vorbis, Opus, MP3: libsndfile tramite NAudio.SoundFile, se la libreria nativa c'è (il pacchetto non la
//   porta: va messa accanto all'app, vedi SoundFileAvailable);
// - su Windows, per ultimo, Media Foundation: MP3, AAC/M4A e quello che il sistema sa aprire.
using NAudio.SoundFile;
using NAudio.Wave;

namespace PlayerAudio;

/// <summary>Un file audio decodificato in memoria: un array per canale.</summary>
public sealed record DecodedAudio(double SampleRate, float[][] Channels)
{
    public int Frames => Channels.Length > 0 ? Channels[0].Length : 0;
    public double Duration => SampleRate > 0 ? Frames / SampleRate : 0;

    /// <summary>Una copia con i suoi array: chi la elabora sul posto non tocca l'originale.</summary>
    public DecodedAudio Copy() => new(SampleRate, Channels.Select(c => (float[])c.Clone()).ToArray());

    public bool Equals(DecodedAudio? other) =>
        other is not null && SampleRate.Equals(other.SampleRate) && Channels.Length == other.Channels.Length &&
        Channels.Zip(other.Channels).All(p => p.First.AsSpan().SequenceEqual(p.Second));

    public override int GetHashCode() => HashCode.Combine(SampleRate, Channels.Length, Frames);
}

/// <summary>Legge un file audio più in fretta del tempo reale, senza suonarlo.</summary>
public static class AudioFileDecoder
{
    public enum DecodeErrorKind { NoAudioTrack, CannotRead }

    public sealed class DecodeException(DecodeErrorKind kind, string message) : Exception(message)
    {
        public DecodeErrorKind Kind { get; } = kind;
    }

    /// <summary>Il formato consegnato: la frequenza del file, al più due canali.</summary>
    public readonly record struct Format(double SampleRate, int Channels);

    /// <summary>Riceve un pezzo intrecciato in virgola mobile.</summary>
    public delegate void ChunkHandler(ReadOnlySpan<float> interleaved, int frames, Format format);

    /// <summary>
    /// Fa scorrere tutto il file e consegna a <paramref name="body"/> pezzi intrecciati in virgola mobile, alla frequenza
    /// del file. Più di due canali vengono ridotti a due (i primi due). Rende il formato consegnato.
    /// </summary>
    public static Format Read(string path, string? mimeType, ChunkHandler body)
    {
        using var audio = Open(path, mimeType);
        var format = new Format(audio.SampleRate, audio.OutputChannels);
        var buffer = new float[4096 * audio.OutputChannels];
        while (true)
        {
            int frames;
            try { frames = audio.Read(buffer, 4096); }
            catch (Exception e) when (e is not DecodeException) { throw new DecodeException(DecodeErrorKind.CannotRead, e.Message); }
            if (frames <= 0) break;
            body(buffer.AsSpan(0, frames * audio.OutputChannels), frames, format);
        }
        return format;
    }

    /// <summary>Decodifica tutto il file in memoria. Per file brevi (prove, resa fuori linea).</summary>
    public static DecodedAudio Decode(string path)
    {
        var left = new List<float>();
        var right = new List<float>();
        var format = Read(path, null, (samples, frames, f) =>
        {
            if (f.Channels == 1)
            {
                foreach (var s in samples[..frames]) left.Add(s);
            }
            else
            {
                for (var i = 0; i < frames; i++)
                {
                    left.Add(samples[2 * i]);
                    right.Add(samples[2 * i + 1]);
                }
            }
        });
        return new DecodedAudio(format.SampleRate, format.Channels == 1 ? [left.ToArray()] : [left.ToArray(), right.ToArray()]);
    }

    // libsndfile

    private static readonly Lazy<string?> SoundFileVersion = new(() =>
    {
        try { return SoundFileCapabilities.LibraryVersion; }
        catch (Exception) { return null; }
    });

    /// <summary>Vero se la libreria nativa libsndfile si è caricata (FLAC, Ogg, Opus, MP3 passano da lì).</summary>
    public static bool SoundFileAvailable => SoundFileVersion.Value is not null;

    /// <summary>La versione di libsndfile caricata, se c'è.</summary>
    public static string? SoundFileLibraryVersion => SoundFileVersion.Value;

    /// <summary>Vero se la libsndfile caricata sa leggere quel formato.</summary>
    public static bool SoundFileSupports(SoundFileMajorFormat format)
    {
        if (!SoundFileAvailable) return false;
        try { return SoundFileCapabilities.IsFormatSupported(format); }
        catch (Exception) { return false; }
    }

    /// <summary>Le strade di decodifica disponibili qui, per le diagnosi e per il rapporto.</summary>
    public static IReadOnlyList<string> Backends()
    {
        var list = new List<string> { "wav", "aiff" };
        if (SoundFileAvailable) list.Add($"libsndfile {SoundFileLibraryVersion}");
#if WINDOWS
        list.Add("mediafoundation");
#endif
        return list;
    }

    // Apertura

    internal enum Container { Unknown, Wav, Aiff, Flac, Ogg, Mp3, Mp4 }

    internal static Container Sniff(ReadOnlySpan<byte> head)
    {
        static bool At(ReadOnlySpan<byte> h, int offset, string tag) =>
            h.Length >= offset + tag.Length && h.Slice(offset, tag.Length).SequenceEqual(System.Text.Encoding.ASCII.GetBytes(tag));
        if ((At(head, 0, "RIFF") || At(head, 0, "RF64")) && At(head, 8, "WAVE")) return Container.Wav;
        if (At(head, 0, "FORM") && (At(head, 8, "AIFF") || At(head, 8, "AIFC"))) return Container.Aiff;
        if (At(head, 0, "fLaC")) return Container.Flac;
        if (At(head, 0, "OggS")) return Container.Ogg;
        if (At(head, 0, "ID3") || (head.Length >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0)) return Container.Mp3;
        if (At(head, 4, "ftyp")) return Container.Mp4;
        return Container.Unknown;
    }

    /// <summary>Apre un file sul disco.</summary>
    internal static OpenedAudio Open(string path, string? mimeType = null)
    {
        if (!File.Exists(path)) throw new DecodeException(DecodeErrorKind.CannotRead, "the file does not exist");
        var head = new byte[12];
        int got;
        try
        {
            using var probe = File.OpenRead(path);
            got = probe.ReadAtLeast(head, head.Length, throwOnEndOfStream: false);
        }
        catch (Exception e) { throw new DecodeException(DecodeErrorKind.CannotRead, e.Message); }
        var container = Sniff(head.AsSpan(0, got));
        var problems = new List<string>();

        if (container == Container.Wav && Try(() => FromWave(new WaveFileReader(path), "wav"), problems) is { } wav) return wav;
        if (container == Container.Aiff && Try(() => FromWave(new AiffFileReader(path), "aiff"), problems) is { } aiff) return aiff;
        if (SoundFileAvailable && Try(() => FromSoundFile(new SoundFileReader(path), null), problems) is { } sndfile) return sndfile;
#if WINDOWS
        if (Try(() => FromWave(new MediaFoundationReader(path, new MediaFoundationReader.MediaFoundationReaderSettings { RequestFloatOutput = true }),
                               "mediafoundation"), problems) is { } mf) return mf;
#endif
        throw NothingOpened(container, problems);
    }

    /// <summary>Apre un flusso (un file che si sta scaricando). Il flusso resta di chi l'ha dato.</summary>
    internal static OpenedAudio Open(Stream stream, string? mimeType, string? nameHint)
    {
        var head = new byte[12];
        var got = stream.ReadAtLeast(head, head.Length, throwOnEndOfStream: false);
        stream.Position = 0;
        var container = Sniff(head.AsSpan(0, got));
        var problems = new List<string>();

        if (container == Container.Wav && Try(() => FromWave(new WaveFileReader(stream), "wav"), problems, stream) is { } wav) return wav;
        if (container == Container.Aiff && Try(() => FromWave(new AiffFileReader(stream), "aiff"), problems, stream) is { } aiff) return aiff;
        if (SoundFileAvailable && Try(() => FromSoundFile(new SoundFileReader(stream), null), problems, stream) is { } sndfile) return sndfile;
#if WINDOWS
        if (Try(() => FromWave(new StreamMediaFoundationReader(stream, new MediaFoundationReader.MediaFoundationReaderSettings { RequestFloatOutput = true },
                                                               mimeType, nameHint), "mediafoundation"), problems, stream) is { } mf) return mf;
#endif
        throw NothingOpened(container, problems);
    }

    private static OpenedAudio? Try(Func<OpenedAudio> open, List<string> problems, Stream? rewind = null)
    {
        try { return open(); }
        catch (Exception e)
        {
            problems.Add(e.Message);
            if (rewind is { CanSeek: true }) rewind.Position = 0;
            return null;
        }
    }

    private static DecodeException NothingOpened(Container container, List<string> problems)
    {
        // Un contenitore conosciuto che nessuno apre è un formato che qui manca; il resto non è audio.
        if (container is Container.Unknown) return new DecodeException(DecodeErrorKind.NoAudioTrack, "not an audio file that can be decoded here");
        var why = problems.Count > 0 ? problems[^1] : "no decoder for this format on this system";
        return new DecodeException(DecodeErrorKind.CannotRead, $"cannot decode {container.ToString().ToUpperInvariant()}: {why}");
    }

    private static OpenedAudio FromWave(WaveStream stream, string backend)
    {
        try
        {
            var samples = stream.ToSampleProvider();
            if (samples.WaveFormat.Channels < 1) throw new InvalidDataException("no audio channels");
            return new OpenedAudio(backend, stream, samples);
        }
        catch
        {
            stream.Dispose();
            throw;
        }
    }

    private static OpenedAudio FromSoundFile(SoundFileReader reader, string? unused)
    {
        if (reader.WaveFormat.Channels < 1)
        {
            reader.Dispose();
            throw new InvalidDataException("no audio channels");
        }
        return new OpenedAudio("libsndfile", reader, reader);
    }
}

/// <summary>Un file aperto: campioni in virgola mobile alla frequenza del file, al più due canali in uscita.</summary>
internal sealed class OpenedAudio : IDisposable
{
    public string Backend { get; }
    public int SampleRate { get; }
    /// <summary>I canali del file.</summary>
    public int Channels { get; }
    /// <summary>I canali consegnati: uno o due.</summary>
    public int OutputChannels => Math.Min(Channels, 2);
    public double Duration { get; }
    public WaveStream Stream { get; }
    private readonly ISampleProvider samples;
    private float[] scratch = [];

    public OpenedAudio(string backend, WaveStream stream, ISampleProvider samples)
    {
        Backend = backend;
        Stream = stream;
        this.samples = samples;
        SampleRate = samples.WaveFormat.SampleRate;
        Channels = samples.WaveFormat.Channels;
        double seconds;
        try { seconds = stream.TotalTime.TotalSeconds; } catch { seconds = 0; }
        Duration = double.IsFinite(seconds) && seconds > 0 ? seconds : 0;
    }

    /// <summary>Legge fino a <paramref name="frames"/> campioni intrecciati in <paramref name="destination"/>. Zero: fine del file.</summary>
    public int Read(Span<float> destination, int frames)
    {
        if (frames <= 0) return 0;
        if (Channels <= 2) return ReadFully(destination[..(frames * Channels)]) / Channels;
        // Più di due canali: si tengono i primi due (la disposizione degli altri dipende dal formato).
        var needed = frames * Channels;
        if (scratch.Length < needed) scratch = new float[needed];
        var got = ReadFully(scratch.AsSpan(0, needed)) / Channels;
        for (var i = 0; i < got; i++)
        {
            destination[2 * i] = scratch[i * Channels];
            destination[2 * i + 1] = scratch[i * Channels + 1];
        }
        return got;
    }

    private int ReadFully(Span<float> buffer)
    {
        var total = 0;
        while (total < buffer.Length)
        {
            var n = samples.Read(buffer[total..]);
            if (n <= 0) break;
            total += n;
        }
        // Un pezzo di campione a metà non si consegna.
        return total - total % Math.Max(Channels, 1);
    }

    /// <summary>Va a un punto del file, in secondi.</summary>
    public void Seek(double seconds)
    {
        var frame = (long)PlayerDSP.Rounding.Nearest(Math.Max(seconds, 0) * SampleRate);
        var align = Math.Max(Stream.WaveFormat.BlockAlign, 1);
        var bytes = frame * align;
        if (Stream.Length > 0) bytes = Math.Min(bytes, Stream.Length - Stream.Length % align);
        Stream.Position = bytes;
    }

    public void Dispose() => Stream.Dispose();
}
