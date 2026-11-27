// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/LocalFileReader.swift, con quello che NAudio sa leggere.
//
// Sul Mac i tag li legge AVFoundation (ID3, MPEG-4, commenti Vorbis, copertina, ReplayGain, ISRC). Qui ci sono solo
// durata e formato (dal decodificatore) e, per i file che apre libsndfile, i tag di testo che lui espone (titolo,
// artista, album, numero di traccia). ReplayGain, ISRC, artista dell'album, disco e copertina restano vuoti: servirebbe
// una libreria di tag, che non è fra quelle scelte.
using NAudio.SoundFile;
using PlayerDSP;

namespace PlayerAudio;

/// <summary>Quello che si legge da un file di musica sul disco, per la libreria locale dell'app.</summary>
public sealed record LocalFileInfo
{
    public required string Path { get; init; }
    public string? Title { get; init; }
    public string? Artist { get; init; }
    public string? Album { get; init; }
    public string? AlbumArtist { get; init; }
    public int? TrackNumber { get; init; }
    public int? DiscNumber { get; init; }
    public double Duration { get; init; }
    /// <summary>Il codice internazionale della registrazione, quando il file lo porta.</summary>
    public string? Isrc { get; init; }
    /// <summary>I tag ReplayGain: guadagni in dB (relativi a -18 LUFS) e picchi lineari (1.0 = fondo scala).</summary>
    public double? ReplayGainTrackDB { get; init; }
    public double? ReplayGainAlbumDB { get; init; }
    public double? ReplayGainTrackPeak { get; init; }
    public double? ReplayGainAlbumPeak { get; init; }
    /// <summary>La copertina incorporata (PNG o JPEG), se c'è.</summary>
    public byte[]? Artwork { get; init; }
    public double? SampleRate { get; init; }
    public int? Channels { get; init; }

    /// <summary>Il titolo da mostrare: quello dei tag, o il nome del file.</summary>
    public string DisplayTitle => !string.IsNullOrEmpty(Title) ? Title : System.IO.Path.GetFileNameWithoutExtension(Path);

    /// <summary>Il volume del brano in LUFS ricavato dal tag ReplayGain, da passare al motore.</summary>
    public double? LoudnessLUFS => ReplayGainTrackDB is { } gain ? NormalizationGain.Lufs(fromReplayGainDB: gain) : null;

    /// <summary>Il volume dell'album in LUFS ricavato dal tag ReplayGain.</summary>
    public double? AlbumLoudnessLUFS => ReplayGainAlbumDB is { } gain ? NormalizationGain.Lufs(fromReplayGainDB: gain) : null;
}

/// <summary>Legge durata, formato e i tag che si possono di un file sul disco.</summary>
public static class LocalFileReader
{
    public sealed class NotAudioException(string message) : Exception(message);

    public static LocalFileInfo Read(string path, bool includeArtwork = true)
    {
        OpenedAudio audio;
        try { audio = AudioFileDecoder.Open(path); }
        catch (AudioFileDecoder.DecodeException e) { throw new NotAudioException(e.Message); }
        using (audio)
        {
            var info = new LocalFileInfo { Path = path, Duration = audio.Duration, SampleRate = audio.SampleRate, Channels = audio.Channels };
            if (audio.Stream is SoundFileReader sound && !sound.Tags.IsEmpty)
            {
                var tags = sound.Tags;
                info = info with
                {
                    Title = Blank(tags.Title),
                    Artist = Blank(tags.Artist),
                    Album = Blank(tags.Album),
                    TrackNumber = Index(tags.TrackNumber),
                };
            }
            return info;
        }
    }

    private static string? Blank(string? text) => string.IsNullOrWhiteSpace(text) ? null : text;

    /// <summary>Numero di traccia o di disco scritto come testo ("3" o "3/12").</summary>
    internal static int? Index(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var first = text.Split('/')[0].Trim();
        return int.TryParse(first, out var n) && n > 0 ? n : null;
    }

    /// <summary>Il primo numero in un testo come "-7.03 dB" o "0.988".</summary>
    internal static double? Number(string? text)
    {
        if (text is null) return null;
        var trimmed = text.Trim().Replace(',', '.');
        var prefix = new string(trimmed.TakeWhile(c => "+-.0123456789".Contains(c)).ToArray());
        return double.TryParse(prefix, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var value)
            ? value
            : null;
    }
}
