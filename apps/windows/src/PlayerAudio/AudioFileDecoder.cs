// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/AudioFileDecoder.swift, riscritto su NAudio.
//
// Il formato si riconosce dai primi byte, non dall'estensione (gli indirizzi delle sorgenti spesso non ne hanno).
// Chi decodifica cosa (in quest'ordine):
// - WAV e AIFF: i lettori di NAudio.Core, codice gestito, su ogni sistema;
// - Ogg Vorbis e Opus: NVorbis e Concentus, codice gestito, su ogni sistema (OggDecoders.cs);
// - su Windows Media Foundation, che è nel sistema: MP3, AAC/M4A, FLAC, ALAC e quello che il sistema sa aprire.
//   Niente librerie native da portare con l'app;
// - fuori da Windows (le prove e la build dal Mac) libsndfile tramite NAudio.SoundFile, se la libreria nativa c'è
//   (il pacchetto non la porta, vedi SoundFileAvailable): FLAC e MP3.
#if !WINDOWS
using NAudio.SoundFile;
#endif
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
    /// del file. Più di due canali si mescolano in due (<see cref="Downmix"/>). Rende il formato consegnato.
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

    // libsndfile (solo fuori da Windows)

#if WINDOWS
    /// <summary>Su Windows libsndfile non si usa: decodifica Media Foundation.</summary>
    public static bool SoundFileAvailable => false;

    public static string? SoundFileLibraryVersion => null;
#else
    private static readonly Lazy<string?> SoundFileVersion = new(() =>
    {
        try { return SoundFileCapabilities.LibraryVersion; }
        catch (Exception) { return null; }
    });

    /// <summary>Vero se la libreria nativa libsndfile si è caricata (FLAC e MP3 passano da lì, fuori da Windows).</summary>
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
#endif

    /// <summary>Le strade di decodifica disponibili qui, per le diagnosi e per il rapporto.</summary>
    public static IReadOnlyList<string> Backends()
    {
        var list = new List<string> { "wav", "aiff", "vorbis", "opus" };
        if (SoundFileAvailable) list.Add($"libsndfile {SoundFileLibraryVersion}");
#if WINDOWS
        list.Add("mediafoundation");
#endif
        return list;
    }

    // Apertura

    /// <summary>Quanti byte guardare per riconoscere il formato: la prima pagina Ogg e il suo primo pacchetto ci stanno.</summary>
    internal const int HeadLength = 512;

    internal enum Container { Unknown, Wav, Aiff, Flac, Ogg, OggVorbis, OggOpus, OggFlac, Mp3, Aac, Mp4 }

    /// <summary>Il formato dai primi byte. Per l'Ogg conta il primo pacchetto: «OpusHead», «\x01vorbis» o «\x7FFLAC».</summary>
    internal static Container Sniff(ReadOnlySpan<byte> head)
    {
        static bool At(ReadOnlySpan<byte> h, int offset, string tag) =>
            h.Length >= offset + tag.Length && h.Slice(offset, tag.Length).SequenceEqual(System.Text.Encoding.ASCII.GetBytes(tag));
        if ((At(head, 0, "RIFF") || At(head, 0, "RF64")) && At(head, 8, "WAVE")) return Container.Wav;
        if (At(head, 0, "FORM") && (At(head, 8, "AIFF") || At(head, 8, "AIFC"))) return Container.Aiff;
        if (At(head, 0, "fLaC")) return Container.Flac;
        if (At(head, 0, "OggS"))
        {
            if (head.Length < 27) return Container.Ogg;
            var first = 27 + head[26];
            if (At(head, first, "OpusHead")) return Container.OggOpus;
            if (head.Length > first && head[first] == 0x01 && At(head, first + 1, "vorbis")) return Container.OggVorbis;
            if (head.Length > first && head[first] == 0x7F && At(head, first + 1, "FLAC")) return Container.OggFlac;
            return Container.Ogg;
        }
        if (At(head, 0, "ID3")) return Container.Mp3;
        // La sincronia di una trama MPEG: con lo strato a zero è AAC in ADTS, se no MP3.
        if (head.Length >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0) return (head[1] & 0x06) == 0 ? Container.Aac : Container.Mp3;
        if (At(head, 4, "ftyp")) return Container.Mp4;
        return Container.Unknown;
    }

    /// <summary>Il nome del formato nei messaggi.</summary>
    internal static string Name(Container container) => container switch
    {
        Container.Wav => "WAV",
        Container.Aiff => "AIFF",
        Container.Flac => "FLAC",
        Container.Ogg => "OGG",
        Container.OggVorbis => "Ogg Vorbis",
        Container.OggOpus => "Opus",
        Container.OggFlac => "Ogg FLAC",
        Container.Mp3 => "MP3",
        Container.Aac => "AAC",
        Container.Mp4 => "MP4",
        _ => "audio",
    };

    /// <summary>Apre un file sul disco.</summary>
    internal static OpenedAudio Open(string path, string? mimeType = null)
    {
        if (!File.Exists(path)) throw new DecodeException(DecodeErrorKind.CannotRead, "the file does not exist");
        var head = new byte[HeadLength];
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
        if (container == Container.OggVorbis &&
            Try(() => FromDecoded(VorbisDecodificato.Apri(File.OpenRead(path), possiedi: true), "vorbis"), problems) is { } vorbis) return vorbis;
        if (container == Container.OggOpus &&
            Try(() => FromDecoded(OpusDecodificato.Apri(File.OpenRead(path), possiedi: true), "opus"), problems) is { } opus) return opus;
#if WINDOWS
        if (Try(() => FromWave(new MediaFoundationReader(path, new MediaFoundationReader.MediaFoundationReaderSettings { RequestFloatOutput = true }),
                               "mediafoundation"), problems) is { } mf) return mf;
#else
        if (SoundFileAvailable && Try(() => FromSoundFile(new SoundFileReader(path)), problems) is { } sndfile) return sndfile;
#endif
        throw NothingOpened(container, problems);
    }

    /// <summary>Apre un flusso (un file che si sta scaricando). Il flusso resta di chi l'ha dato.</summary>
    internal static OpenedAudio Open(Stream stream, string? mimeType, string? nameHint)
    {
        var head = new byte[HeadLength];
        var got = stream.ReadAtLeast(head, head.Length, throwOnEndOfStream: false);
        stream.Position = 0;
        var container = Sniff(head.AsSpan(0, got));
        var problems = new List<string>();

        if (container == Container.Wav && Try(() => FromWave(new WaveFileReader(stream), "wav"), problems, stream) is { } wav) return wav;
        if (container == Container.Aiff && Try(() => FromWave(new AiffFileReader(stream), "aiff"), problems, stream) is { } aiff) return aiff;
        if (container == Container.OggVorbis &&
            Try(() => FromDecoded(VorbisDecodificato.Apri(stream, possiedi: false), "vorbis"), problems, stream) is { } vorbis) return vorbis;
        if (container == Container.OggOpus &&
            Try(() => FromDecoded(OpusDecodificato.Apri(stream, possiedi: false), "opus"), problems, stream) is { } opus) return opus;
#if WINDOWS
        if (Try(() => FromWave(new StreamMediaFoundationReader(stream, new MediaFoundationReader.MediaFoundationReaderSettings { RequestFloatOutput = true },
                                                               mimeType, nameHint), "mediafoundation"), problems, stream) is { } mf) return mf;
#else
        if (SoundFileAvailable && Try(() => FromSoundFile(new SoundFileReader(stream)), problems, stream) is { } sndfile) return sndfile;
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
        return new DecodeException(DecodeErrorKind.CannotRead, $"cannot decode {Name(container)}: {why}");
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

    /// <summary>Un decodificatore gestito: è già un flusso di campioni in virgola mobile.</summary>
    private static OpenedAudio FromDecoded(FlussoDecodificato decoded, string backend)
    {
        if (decoded.Canali < 1)
        {
            decoded.Dispose();
            throw new InvalidDataException("no audio channels");
        }
        return new OpenedAudio(backend, decoded, decoded);
    }

#if !WINDOWS
    private static OpenedAudio FromSoundFile(SoundFileReader reader)
    {
        if (reader.WaveFormat.Channels < 1)
        {
            reader.Dispose();
            throw new InvalidDataException("no audio channels");
        }
        return new OpenedAudio("libsndfile", reader, reader);
    }
#endif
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
    private readonly (float Left, float Right)[]? downmix;
    private float[] scratch = [];

    public OpenedAudio(string backend, WaveStream stream, ISampleProvider samples)
    {
        Backend = backend;
        Stream = stream;
        this.samples = samples;
        SampleRate = samples.WaveFormat.SampleRate;
        Channels = samples.WaveFormat.Channels;
        // Vorbis e Opus mettono il centro al secondo posto; gli altri seguono l'ordine di WAVE_FORMAT_EXTENSIBLE.
        if (Channels > 2) downmix = Downmix.Matrix(Channels, vorbisOrder: backend is "vorbis" or "opus");
        double seconds;
        try { seconds = stream.TotalTime.TotalSeconds; } catch { seconds = 0; }
        Duration = double.IsFinite(seconds) && seconds > 0 ? seconds : 0;
    }

    /// <summary>Legge fino a <paramref name="frames"/> campioni intrecciati in <paramref name="destination"/>. Zero: fine del file.</summary>
    public int Read(Span<float> destination, int frames)
    {
        if (frames <= 0) return 0;
        if (Channels <= 2 || downmix is not { } matrix) return ReadFully(destination[..(frames * Channels)]) / Channels;
        // Più di due canali: si mescolano in due con la matrice (centro e dietro a -3 dB, il canale dei bassi fuori).
        var needed = frames * Channels;
        if (scratch.Length < needed) scratch = new float[needed];
        var got = ReadFully(scratch.AsSpan(0, needed)) / Channels;
        for (var i = 0; i < got; i++)
        {
            float left = 0, right = 0;
            var frame = scratch.AsSpan(i * Channels, Channels);
            for (var c = 0; c < frame.Length; c++)
            {
                left += frame[c] * matrix[c].Left;
                right += frame[c] * matrix[c].Right;
            }
            destination[2 * i] = left;
            destination[2 * i + 1] = right;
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

/// <summary>
/// Come si portano a stereo i file con più di due canali: la matrice solita (ITU) con centro e canali dietro e di lato
/// a -3 dB nel loro lato, il centro dietro a -6 dB nei due, il canale dei bassi (LFE) fuori, poi tutto scalato perché la
/// somma di un lato non superi uno (un segnale uguale su tutti i canali esce allo stesso livello, senza tagli).
/// </summary>
internal static class Downmix
{
    private enum Speaker { FrontLeft, FrontRight, FrontCenter, LowFrequency, BackLeft, BackRight, SideLeft, SideRight, BackCenter, Other }

    private const float Half = 0.70710677f;

    /// <summary>La disposizione di serie per quel numero di canali (le maschere di serie di WAVE_FORMAT_EXTENSIBLE, o quelle di Vorbis).</summary>
    private static Speaker[] Layout(int channels, bool vorbisOrder)
    {
        Speaker[] known = vorbisOrder
            ? channels switch
            {
                3 => [Speaker.FrontLeft, Speaker.FrontCenter, Speaker.FrontRight],
                4 => [Speaker.FrontLeft, Speaker.FrontRight, Speaker.BackLeft, Speaker.BackRight],
                5 => [Speaker.FrontLeft, Speaker.FrontCenter, Speaker.FrontRight, Speaker.BackLeft, Speaker.BackRight],
                6 => [Speaker.FrontLeft, Speaker.FrontCenter, Speaker.FrontRight, Speaker.BackLeft, Speaker.BackRight, Speaker.LowFrequency],
                7 => [Speaker.FrontLeft, Speaker.FrontCenter, Speaker.FrontRight, Speaker.SideLeft, Speaker.SideRight, Speaker.BackCenter, Speaker.LowFrequency],
                _ => [Speaker.FrontLeft, Speaker.FrontCenter, Speaker.FrontRight, Speaker.SideLeft, Speaker.SideRight, Speaker.BackLeft, Speaker.BackRight, Speaker.LowFrequency],
            }
            : channels switch
            {
                3 => [Speaker.FrontLeft, Speaker.FrontRight, Speaker.FrontCenter],
                4 => [Speaker.FrontLeft, Speaker.FrontRight, Speaker.BackLeft, Speaker.BackRight],
                5 => [Speaker.FrontLeft, Speaker.FrontRight, Speaker.FrontCenter, Speaker.BackLeft, Speaker.BackRight],
                6 => [Speaker.FrontLeft, Speaker.FrontRight, Speaker.FrontCenter, Speaker.LowFrequency, Speaker.BackLeft, Speaker.BackRight],
                7 => [Speaker.FrontLeft, Speaker.FrontRight, Speaker.FrontCenter, Speaker.LowFrequency, Speaker.BackCenter, Speaker.SideLeft, Speaker.SideRight],
                _ => [Speaker.FrontLeft, Speaker.FrontRight, Speaker.FrontCenter, Speaker.LowFrequency, Speaker.BackLeft, Speaker.BackRight, Speaker.SideLeft, Speaker.SideRight],
            };
        // Oltre gli otto canali la posizione non si sa: vanno nel mezzo, come il centro.
        return [.. known.Take(channels), .. Enumerable.Repeat(Speaker.Other, Math.Max(channels - known.Length, 0))];
    }

    /// <summary>Per ogni canale del file, quanto va a sinistra e quanto a destra.</summary>
    public static (float Left, float Right)[] Matrix(int channels, bool vorbisOrder = false)
    {
        var matrix = Layout(channels, vorbisOrder).Select(speaker => speaker switch
        {
            Speaker.FrontLeft => (1f, 0f),
            Speaker.FrontRight => (0f, 1f),
            Speaker.FrontCenter or Speaker.Other => (Half, Half),
            Speaker.BackLeft or Speaker.SideLeft => (Half, 0f),
            Speaker.BackRight or Speaker.SideRight => (0f, Half),
            Speaker.BackCenter => (0.5f, 0.5f),
            _ => (0f, 0f),
        }).ToArray();
        var widest = Math.Max(matrix.Sum(m => m.Item1), matrix.Sum(m => m.Item2));
        if (widest > 1) matrix = matrix.Select(m => (m.Item1 / widest, m.Item2 / widest)).ToArray();
        return matrix;
    }
}
