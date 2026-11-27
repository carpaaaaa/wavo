// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Files/SourceRef.swift.
namespace PlayerImport;

/// <summary>
/// L'identificativo di un brano nel servizio da cui viene, ricavato da quello che un file porta con sé: un indirizzo,
/// una sigla <c>spotify:track:…</c> o un codice nudo in una colonna che dice di chi è.
/// </summary>
internal sealed record SourceRef(string Service, string Id, Uri? Url)
{
    public static SourceRef? Track(string raw, string? hint = null)
    {
        var value = raw.Trimmed();
        if (value.Length == 0) return null;
        if (LinkParser.Parse(value) is { Kind: LinkKind.Track } link && ServiceName(link.Service) is { } service)
            return new SourceRef(service, link.Id, link.CanonicalUrl);
        if (hint is null || !value.All(c => c.IsAsciiLetterOrDigit() || c is '_' or '-')) return null;
        return hint switch
        {
            ImportService.Spotify when value.Length == 22 => new SourceRef(hint, value, Urls.Parse($"https://open.spotify.com/track/{value}")),
            ImportService.Deezer when value.All(char.IsAsciiDigit) => new SourceRef(hint, value, Urls.Parse($"https://www.deezer.com/track/{value}")),
            ImportService.Itunes when value.All(char.IsAsciiDigit) => new SourceRef(hint, value, null),
            ImportService.YouTube when value.Length == 11 => new SourceRef(hint, value, Urls.Parse($"https://music.youtube.com/watch?v={value}")),
            _ => null,
        };
    }

    public static string? ServiceName(MusicService service) => service switch
    {
        MusicService.Spotify => ImportService.Spotify,
        MusicService.Deezer => ImportService.Deezer,
        MusicService.AppleMusic => ImportService.Itunes,
        MusicService.YouTube => ImportService.YouTube,
        _ => null,
    };

    /// <summary>Il servizio che il nome di una colonna lascia intendere («Spotify ID», «Deezer - id»…).</summary>
    public static string? Hint(string key)
    {
        if (key.Contains("spotify", StringComparison.Ordinal)) return ImportService.Spotify;
        if (key.Contains("deezer", StringComparison.Ordinal)) return ImportService.Deezer;
        if (key.Contains("applemusic", StringComparison.Ordinal) || key.Contains("itunes", StringComparison.Ordinal)) return ImportService.Itunes;
        if (key.Contains("youtube", StringComparison.Ordinal)) return ImportService.YouTube;
        return null;
    }
}
