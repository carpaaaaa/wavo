// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/LocalFileReader.swift, con quello che NAudio sa leggere.
//
// Sul Mac i tag li legge AVFoundation (ID3, MPEG-4, commenti Vorbis, copertina, ReplayGain, ISRC). Qui ci sono
// durata e formato (dal decodificatore); per Ogg Vorbis e Opus i commenti del file (titolo, artisti, album, numeri,
// ISRC, ReplayGain e il guadagno R128 dell'Opus); fuori da Windows, per i file che apre libsndfile, i tag di testo che
// lui espone (titolo, artista, album, numero di traccia). Per MP3, M4A e FLAC su Windows niente tag e niente copertina:
// servirebbe una libreria di tag, che non è fra quelle scelte.
#if !WINDOWS
using NAudio.SoundFile;
#endif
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
            if (audio.Stream is FlussoDecodificato { Commenti.Count: > 0 } ogg) info = WithComments(info, ogg.Commenti);
#if !WINDOWS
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
#endif
            return info;
        }
    }

    /// <summary>I commenti in stile Vorbis (chiavi in maiuscolo) nei campi del file.</summary>
    internal static LocalFileInfo WithComments(LocalFileInfo info, IReadOnlyDictionary<string, string> comments)
    {
        string? Get(params string[] keys) => keys.Select(k => comments.TryGetValue(k, out var v) ? Blank(v) : null).FirstOrDefault(v => v is not null);
        var trackGain = Number(Get("REPLAYGAIN_TRACK_GAIN"));
        var albumGain = Number(Get("REPLAYGAIN_ALBUM_GAIN"));
        // L'Opus scrive il guadagno R128 in 1/256 di dB, riferito a -23 LUFS: in stile ReplayGain (-18 LUFS) sono 5 dB in più.
        if (trackGain is null && Number(Get("R128_TRACK_GAIN")) is { } r128Track) trackGain = r128Track / 256 + 5;
        if (albumGain is null && Number(Get("R128_ALBUM_GAIN")) is { } r128Album) albumGain = r128Album / 256 + 5;
        return info with
        {
            Title = Get("TITLE"),
            Artist = Get("ARTIST"),
            Album = Get("ALBUM"),
            AlbumArtist = Get("ALBUMARTIST", "ALBUM ARTIST"),
            TrackNumber = Index(Get("TRACKNUMBER")),
            DiscNumber = Index(Get("DISCNUMBER")),
            Isrc = Get("ISRC"),
            ReplayGainTrackDB = trackGain,
            ReplayGainAlbumDB = albumGain,
            ReplayGainTrackPeak = Number(Get("REPLAYGAIN_TRACK_PEAK")),
            ReplayGainAlbumPeak = Number(Get("REPLAYGAIN_ALBUM_PEAK")),
        };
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
