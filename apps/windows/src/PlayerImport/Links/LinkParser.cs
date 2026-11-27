// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/LinkParser.swift.
namespace PlayerImport;

public enum MusicService { Deezer, Spotify, AppleMusic, YouTube, Tidal, SoundCloud, Amazon }

public enum LinkKind
{
    Playlist, Album, Artist, Track,
    /// <summary>Il profilo di una persona, da cui si leggono le sue playlist pubbliche.</summary>
    User,
}

public static class LinkNames
{
    public static string DisplayName(this MusicService service) => service switch
    {
        MusicService.Deezer => "Deezer",
        MusicService.Spotify => "Spotify",
        MusicService.AppleMusic => "Apple Music",
        MusicService.YouTube => "YouTube Music",
        MusicService.Tidal => "Tidal",
        MusicService.SoundCloud => "SoundCloud",
        _ => "Amazon Music",
    };

    /// <summary>Il nome grezzo, lo stesso del Swift (<c>apple</c> per Apple Music).</summary>
    public static string RawValue(this MusicService service) => service switch
    {
        MusicService.Deezer => "deezer",
        MusicService.Spotify => "spotify",
        MusicService.AppleMusic => "apple",
        MusicService.YouTube => "youtube",
        MusicService.Tidal => "tidal",
        MusicService.SoundCloud => "soundcloud",
        _ => "amazon",
    };

    public static string RawValue(this LinkKind kind) => kind switch
    {
        LinkKind.Playlist => "playlist",
        LinkKind.Album => "album",
        LinkKind.Artist => "artist",
        LinkKind.Track => "track",
        _ => "user",
    };
}

/// <summary>Come si può leggere un link, se si può.</summary>
public abstract record LinkSupport
{
    LinkSupport() { }

    /// <summary>Le API pubbliche e ufficiali del servizio, senza chiavi.</summary>
    public sealed record PublicApiCase : LinkSupport;
    /// <summary>La pagina pubblica, quella che chiunque apre nel browser: risultato da riguardare, a volte parziale.</summary>
    public sealed record PublicPageCase : LinkSupport;
    /// <summary>Nessuna strada pulita: si suggerisce il file.</summary>
    public sealed record FileOnly(string Suggestion) : LinkSupport;

    public static readonly LinkSupport PublicApi = new PublicApiCase();
    public static readonly LinkSupport PublicPage = new PublicPageCase();
}

/// <summary>Un link riconosciuto e messo in forma canonica.</summary>
/// <param name="Storefront">Il negozio nazionale di Apple Music (<c>us</c>, <c>it</c>…).</param>
public sealed record ParsedLink(MusicService Service, LinkKind Kind, string Id, Uri CanonicalUrl, LinkSupport Support, string? Storefront = null)
{
    public bool IsReadable => Support is not LinkSupport.FileOnly;

    /// <summary>Cosa fare quando il link non si può leggere.</summary>
    public string? Suggestion => (Support as LinkSupport.FileOnly)?.Suggestion;
}

/// <summary>Riconosce i link di playlist, album, artisti e brani e li riporta a una forma sola.</summary>
public static class LinkParser
{
    /// <summary>Gli accorciatori che si possono solo seguire: l'indirizzo vero è dall'altra parte del rimando.</summary>
    internal static readonly HashSet<string> ShortLinkHosts = ["deezer.page.link", "dzr.page.link", "link.deezer.com", "spotify.link", "spotify.app.link"];

    /// <summary>Un indirizzo smontato nei suoi pezzi, col percorso ancora codificato.</summary>
    sealed record Components(string Text, string Host, List<string> Path, Dictionary<string, string> Query);

    public static ParsedLink? Parse(string text)
    {
        var trimmed = text.Trimmed();
        if (trimmed.Length == 0 || trimmed.Any(char.IsWhiteSpace)) return null;
        if (trimmed.StartsWith("spotify:", StringComparison.OrdinalIgnoreCase)) return SpotifyUri(trimmed);
        if (Split(trimmed) is not { } components) return null;
        var path = components.Path;
        var query = components.Query;

        return components.Host switch
        {
            "deezer.com" => Deezer(path),
            "open.spotify.com" or "play.spotify.com" => Spotify(path),
            "music.apple.com" or "geo.music.apple.com" or "embed.music.apple.com" or "beta.music.apple.com" => Apple(path, query),
            "youtube.com" or "music.youtube.com" or "youtu.be" => YouTube(components.Host, path, query),
            "tidal.com" or "listen.tidal.com" => Tidal(path),
            "soundcloud.com" => SoundCloud(path),
            var host => host.StartsWith("music.amazon.", StringComparison.Ordinal) ? Amazon(host, path) : null,
        };
    }

    /// <summary>Se è un link accorciato che va seguito, il suo indirizzo.</summary>
    public static Uri? ShortLink(string text)
    {
        if (Split(text.Trimmed()) is not { } components || !ShortLinkHosts.Contains(components.Host)) return null;
        return Urls.Parse(components.Text);
    }

    /// <summary>Come <see cref="Parse"/>, ma segue anche i link accorciati. Lancia se alla fine non c'è un link che si riconosce.</summary>
    public static async Task<ParsedLink> ResolveAsync(string text, HttpClient http, ClientIdentity identity, CancellationToken cancellationToken = default)
    {
        if (Parse(text) is { } link) return link;
        if (ShortLink(text) is not { } url) throw new ImportException(new ImportError.UnrecognizedLink(text.Trimmed()));
        // il client di rete di solito segue da sé; se no, si legge l'intestazione Location, per pochi salti
        for (var hop = 0; hop < 5; hop++)
        {
            var response = await ImportHttp.GetAsync(http, url, identity, "text/html,*/*", cancellationToken: cancellationToken).ConfigureAwait(false);
            if (Parse(response.FinalUrl.OriginalString) is { } final) return final;
            if (response.Status is < 300 or >= 400 || response.Header("Location") is not { } location
                || !Uri.TryCreate(url, location, out var next) || next.Scheme != "https") break;
            if (Parse(next.OriginalString) is { } jumped) return jumped;
            url = next;
        }
        throw new ImportException(new ImportError.UnrecognizedLink(text.Trimmed()));
    }

    // MARK: Pezzi

    /// <summary>
    /// Smonta un indirizzo come <c>URLComponents</c>: schema http o https (aggiunto se manca), host in minuscolo senza
    /// «www.» o «m.», percorso codificato com'è scritto, voci della domanda decodificate (vince la prima).
    /// </summary>
    static Components? Split(string text)
    {
        if (text.Length == 0) return null;
        var withScheme = text.Contains("://", StringComparison.Ordinal) ? text : "https://" + text;
        var schemeEnd = withScheme.IndexOf("://", StringComparison.Ordinal);
        var scheme = withScheme[..schemeEnd].ToLowerInvariant();
        if (scheme is not ("https" or "http")) return null;
        if (!Uri.TryCreate(withScheme, UriKind.Absolute, out _)) return null;

        var rest = withScheme[(schemeEnd + 3)..];
        var authorityEnd = rest.IndexOfAny(['/', '?', '#']);
        var authority = authorityEnd < 0 ? rest : rest[..authorityEnd];
        var tail = authorityEnd < 0 ? "" : rest[authorityEnd..];
        var at = authority.LastIndexOf('@');
        var hostPort = at < 0 ? authority : authority[(at + 1)..];
        var colon = hostPort.LastIndexOf(':');
        var host = (colon >= 0 && !hostPort.EndsWith(']') ? hostPort[..colon] : hostPort).ToLowerInvariant();
        if (host.Length == 0) return null;
        foreach (var prefix in new[] { "www.", "m." })
            if (host.StartsWith(prefix, StringComparison.Ordinal)) host = host[prefix.Length..];

        var fragment = tail.IndexOf('#');
        if (fragment >= 0) tail = tail[..fragment];
        var question = tail.IndexOf('?');
        var pathText = question < 0 ? tail : tail[..question];
        var path = pathText.Split('/', StringSplitOptions.RemoveEmptyEntries).ToList();
        var query = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var (name, value) in Urls.QueryItems(withScheme))
            query.TryAdd(name, value ?? "");
        return new Components(withScheme, host, path, query);
    }

    static bool IsDigits(string text) => text.Length > 0 && text.All(c => c.IsAsciiDigit());

    static bool IsToken(string text) => text.Length > 0 && text.All(c => c.IsAsciiLetterOrDigit() || c is '-' or '_' or '.');

    static ParsedLink? Link(MusicService service, LinkKind kind, string id, string address, LinkSupport support, string? storefront = null) =>
        Urls.Parse(address) is { } url ? new ParsedLink(service, kind, id, url, support, storefront) : null;

    const string FileRoute = "Export the playlist to a file (CSV, M3U or a text list) and import that file instead.";

    static LinkSupport FileOnly(MusicService service) => service switch
    {
        MusicService.YouTube => new LinkSupport.FileOnly(
            "YouTube Music has no way to read a playlist from a link without signing in. Export your data with Google Takeout and import those files instead."),
        _ => new LinkSupport.FileOnly($"{service.DisplayName()} has no way to read this from a link without signing in. {FileRoute}"),
    };

    // MARK: Servizi

    static readonly Dictionary<string, LinkKind> DeezerKinds = new()
    {
        ["playlist"] = LinkKind.Playlist, ["album"] = LinkKind.Album, ["artist"] = LinkKind.Artist, ["track"] = LinkKind.Track, ["profile"] = LinkKind.User,
    };

    static ParsedLink? Deezer(List<string> path)
    {
        // davanti può esserci la lingua: /fr/playlist/…
        var index = path.FindIndex(p => DeezerKinds.ContainsKey(p.ToLowerInvariant()));
        if (index < 0 || index > 1 || index + 1 >= path.Count || !IsDigits(path[index + 1])) return null;
        var kindName = path[index].ToLowerInvariant();
        var id = path[index + 1];
        return Link(MusicService.Deezer, DeezerKinds[kindName], id, $"https://www.deezer.com/{kindName}/{id}", LinkSupport.PublicApi);
    }

    static readonly Dictionary<string, LinkKind> SpotifyKinds = new()
    {
        ["playlist"] = LinkKind.Playlist, ["album"] = LinkKind.Album, ["artist"] = LinkKind.Artist, ["track"] = LinkKind.Track,
    };

    static ParsedLink? SpotifyLink(string kindName, string id)
    {
        if (!SpotifyKinds.TryGetValue(kindName, out var kind) || id.Length != 22 || !id.All(c => c.IsAsciiLetterOrDigit())) return null;
        // la pagina pubblica mostra playlist e album; artisti e brani da soli no
        var support = kind is LinkKind.Playlist or LinkKind.Album
            ? LinkSupport.PublicPage
            : new LinkSupport.FileOnly("Only playlist and album links can be read from Spotify. Paste a playlist link, or import your account data export.");
        return Link(MusicService.Spotify, kind, id, $"https://open.spotify.com/{kindName}/{id}", support);
    }

    static ParsedLink? Spotify(List<string> path)
    {
        var parts = path.ToList();
        if (parts.Count > 0 && parts[0].ToLowerInvariant().StartsWith("intl-", StringComparison.Ordinal)) parts.RemoveAt(0);
        if (parts.Count > 0 && parts[0].ToLowerInvariant() == "embed") parts.RemoveAt(0);
        // forma vecchia: /user/<nome>/playlist/<id>
        if (parts.Count >= 4 && parts[0].ToLowerInvariant() == "user") parts.RemoveRange(0, 2);
        if (parts.Count < 2) return null;
        return SpotifyLink(parts[0].ToLowerInvariant(), parts[1]);
    }

    static ParsedLink? SpotifyUri(string text)
    {
        var parts = text.Split(':', StringSplitOptions.RemoveEmptyEntries).ToList();
        if (parts.Count == 0 || parts[0].ToLowerInvariant() != "spotify") return null;
        parts.RemoveAt(0);
        if (parts.Count >= 4 && parts[0].ToLowerInvariant() == "user") parts.RemoveRange(0, 2);
        if (parts.Count != 2) return null;
        return SpotifyLink(parts[0].ToLowerInvariant(), parts[1]);
    }

    static readonly LinkSupport AppleFileOnly = new LinkSupport.FileOnly(
        "Only playlist and album links can be read from Apple Music. Paste a playlist link, or export your library to a file and import that.");

    static ParsedLink? Apple(List<string> path, Dictionary<string, string> query)
    {
        var parts = path.ToList();
        var storefront = "us";
        if (parts.Count > 0 && parts[0].Length == 2 && parts[0].All(c => c.IsAscii() && char.IsLetter(c)))
        {
            storefront = parts[0].ToLowerInvariant();
            parts.RemoveAt(0);
        }
        if (parts.Count < 2) return null;
        var id = parts[^1];
        if (!IsToken(id)) return null;
        var slug = parts.Count >= 3 && IsAppleSlug(parts[1]) ? parts[1] + "/" : "";
        var kindName = parts[0].ToLowerInvariant();
        var root = $"https://music.apple.com/{storefront}";
        switch (kindName)
        {
            case "playlist":
                if (!id.StartsWith("pl.", StringComparison.Ordinal)) return null;
                return Link(MusicService.AppleMusic, LinkKind.Playlist, id, $"{root}/playlist/{slug}{id}", LinkSupport.PublicPage, storefront);
            case "album":
                if (!IsDigits(id)) return null;
                // «?i=» indica un brano dentro l'album
                if (query.TryGetValue("i", out var track) && IsDigits(track))
                    return Link(MusicService.AppleMusic, LinkKind.Track, track, $"{root}/song/{track}", AppleFileOnly, storefront);
                return Link(MusicService.AppleMusic, LinkKind.Album, id, $"{root}/album/{slug}{id}", LinkSupport.PublicPage, storefront);
            case "artist" or "song":
                if (!IsDigits(id)) return null;
                return Link(MusicService.AppleMusic, kindName == "artist" ? LinkKind.Artist : LinkKind.Track, id, $"{root}/{kindName}/{slug}{id}",
                    AppleFileOnly, storefront);
            default:
                return null;
        }
    }

    /// <summary>La parte leggibile dell'indirizzo, che Apple accetta anche codificata.</summary>
    static bool IsAppleSlug(string text) => text.Length is > 0 and <= 200 && !text.Contains('?') && !text.Contains('#');

    static ParsedLink? YouTube(string host, List<string> path, Dictionary<string, string> query)
    {
        var music = host == "music.youtube.com";
        var root = music ? "https://music.youtube.com" : "https://www.youtube.com";
        ParsedLink? Make(LinkKind kind, string id, string address) =>
            IsToken(id) ? Link(MusicService.YouTube, kind, id, address, FileOnly(MusicService.YouTube)) : null;
        if (query.TryGetValue("list", out var list) && list.Length > 0) return Make(LinkKind.Playlist, list, $"{root}/playlist?list={list}");
        if (host == "youtu.be" && path.Count > 0) return Make(LinkKind.Track, path[0], $"{root}/watch?v={path[0]}");
        if (query.TryGetValue("v", out var video) && video.Length > 0) return Make(LinkKind.Track, video, $"{root}/watch?v={video}");
        if (path.Count == 0) return null;
        var first = path[0];
        if (first == "channel" && path.Count >= 2) return Make(LinkKind.Artist, path[1], $"{root}/channel/{path[1]}");
        if (first == "browse" && path.Count >= 2) return Make(LinkKind.Album, path[1], $"{root}/browse/{path[1]}");
        if (first.StartsWith('@') && first.Length > 1)
        {
            var handle = first[1..];
            return Make(LinkKind.Artist, handle, $"{root}/@{handle}");
        }
        return null;
    }

    static ParsedLink? Tidal(List<string> path)
    {
        var parts = path.ToList();
        if (parts.Count > 0 && parts[0].ToLowerInvariant() == "browse") parts.RemoveAt(0);
        if (parts.Count < 2 || !SpotifyKinds.TryGetValue(parts[0].ToLowerInvariant(), out var kind) || !IsToken(parts[1])) return null;
        return Link(MusicService.Tidal, kind, parts[1], $"https://tidal.com/browse/{parts[0].ToLowerInvariant()}/{parts[1]}", FileOnly(MusicService.Tidal));
    }

    static readonly HashSet<string> SoundCloudReserved = ["discover", "search", "you", "stream", "upload", "charts", "pages", "settings", "people", "tags", "feed"];
    static readonly HashSet<string> SoundCloudPages = ["tracks", "albums", "sets", "reposts", "likes", "popular-tracks"];

    static ParsedLink? SoundCloud(List<string> path)
    {
        if (path.Count == 0 || !IsToken(path[0]) || SoundCloudReserved.Contains(path[0].ToLowerInvariant())) return null;
        var user = path[0];
        LinkKind kind;
        string id;
        if (path.Count == 1)
        {
            kind = LinkKind.Artist; id = user;
        }
        else if (path[1].ToLowerInvariant() == "sets" && path.Count >= 3 && IsToken(path[2]))
        {
            kind = LinkKind.Playlist; id = $"{user}/sets/{path[2]}";
        }
        else if (path.Count == 2 && IsToken(path[1]) && !SoundCloudPages.Contains(path[1].ToLowerInvariant()))
        {
            kind = LinkKind.Track; id = $"{user}/{path[1]}";
        }
        else
        {
            return null;
        }
        return Link(MusicService.SoundCloud, kind, id, $"https://soundcloud.com/{id}", FileOnly(MusicService.SoundCloud));
    }

    static readonly Dictionary<string, LinkKind> AmazonKinds = new()
    {
        ["playlists"] = LinkKind.Playlist, ["user-playlists"] = LinkKind.Playlist, ["albums"] = LinkKind.Album, ["artists"] = LinkKind.Artist,
        ["tracks"] = LinkKind.Track,
    };

    static ParsedLink? Amazon(string host, List<string> path)
    {
        if (path.Count < 2 || !AmazonKinds.TryGetValue(path[0].ToLowerInvariant(), out var kind) || !IsToken(path[1])) return null;
        return Link(MusicService.Amazon, kind, path[1], $"https://{host}/{path[0].ToLowerInvariant()}/{path[1]}", FileOnly(MusicService.Amazon));
    }
}
