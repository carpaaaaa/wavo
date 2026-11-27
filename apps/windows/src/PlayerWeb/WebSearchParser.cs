// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebSearchParser.swift.
using System.Text.Json;
using System.Text.RegularExpressions;
using PlayerModels;

namespace PlayerWeb;

/// <summary>Una riga di brano come la dà la ricerca del sito.</summary>
public sealed record WebSongRow
{
    public required string VideoId { get; init; }
    public required string Title { get; init; }
    public IReadOnlyList<ArtistRef> Artists { get; init; } = [];
    public AlbumRef? Album { get; init; }
    public int? DurationMs { get; init; }
    public Uri? Artwork { get; init; }
    public bool Explicit { get; init; }
    /// <summary>Il tipo che il sito dà al video: <c>MUSIC_VIDEO_TYPE_ATV</c> è la traccia audio del brano.</summary>
    public string? Kind { get; init; }

    public bool IsAudioTrack => Kind == "MUSIC_VIDEO_TYPE_ATV";
    public string ArtistLine => string.Join(", ", Artists.Select(a => a.Name));

    /// <summary>Il brano per i cataloghi dell'app: chiave <c>yt:&lt;video&gt;</c>, e il video anche fra i riferimenti.</summary>
    public Track Track => new()
    {
        Key = TrackKey.Provider("yt", VideoId), Title = Title, Artists = Artists, Album = Album, DurationMs = DurationMs,
        Artwork = Artwork, Explicit = Explicit ? true : null, Refs = new Dictionary<string, string> { ["youtube"] = VideoId },
    };

    public bool Equals(WebSongRow? other) =>
        other is not null && VideoId == other.VideoId && Title == other.Title && Artists.SequenceEqual(other.Artists) &&
        Album == other.Album && DurationMs == other.DurationMs && Artwork == other.Artwork && Explicit == other.Explicit && Kind == other.Kind;

    public override int GetHashCode() => HashCode.Combine(VideoId, Title, DurationMs, Kind);
}

/// <summary>
/// Legge il JSON della ricerca del sito. Il formato non è un contratto: ogni passo è prudente, e una riga che non
/// si capisce si salta invece di far fallire tutto.
/// </summary>
public static class WebSearchParser
{
    /// <summary>
    /// Il filtro «brani» che il sito usava l'ultima volta che è stato letto (novembre 2026): vale finché una
    /// risposta non ne mostra uno diverso.
    /// </summary>
    public const string KnownSongsParams = "EgWKAQIIAWoSEAQQCRAFEAMQEBAKEBUQDhAR";
    /// <summary>Tutti i filtri «brani» cominciano così: è il pezzo che dice «solo brani», il resto sono opzioni.</summary>
    internal const string SongsParamsPrefix = "EgWKAQII";
    /// <summary>
    /// Traccia audio, video ufficiale, e «fonte ufficiale» (il brano caricato dall'artista o dall'etichetta, che
    /// per un po' non ha ancora la traccia audio). I video caricati da chiunque (<c>UGC</c>) no: spesso sono altre versioni.
    /// </summary>
    public static readonly IReadOnlySet<string> PlayableKinds =
        new HashSet<string> { "MUSIC_VIDEO_TYPE_ATV", "MUSIC_VIDEO_TYPE_OMV", "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC" };

    /// <summary>Le righe di brano di una risposta, nell'ordine del sito. <paramref name="kinds"/> nullo tiene ogni tipo di video (per le prove).</summary>
    public static List<WebSongRow> Songs(string json, IReadOnlySet<string>? kinds) => Songs(json, kinds, all: kinds is null);

    /// <summary>Le righe di brano che si possono suonare (tracce audio, video ufficiali, fonti ufficiali).</summary>
    public static List<WebSongRow> Songs(string json) => Songs(json, PlayableKinds, all: false);

    static List<WebSongRow> Songs(string json, IReadOnlySet<string>? kinds, bool all)
    {
        var rows = new List<WebSongRow>();
        if (Parse(json) is not { } root) return rows;
        var seen = new HashSet<string>();
        foreach (var section in Sections(root))
        {
            var items = Arr(Obj(section, "musicShelfRenderer"), "contents") ?? Arr(Obj(section, "itemSectionRenderer"), "contents") ?? [];
            foreach (var item in items)
            {
                if (Obj(item, "musicResponsiveListItemRenderer") is not { } renderer || Row(renderer) is not { } row) continue;
                // senza tipo si prende (le risposte filtrate lo hanno sempre); video caricati da chiunque e puntate no
                if (row.Kind is { } kind && !all && kinds is not null && !kinds.Contains(kind)) continue;
                if (seen.Add(row.VideoId)) rows.Add(row);
            }
        }
        return rows;
    }

    /// <summary>Il filtro «brani» che questa risposta propone fra i suoi tasti, se c'è.</summary>
    public static string? SongsFilterParams(string json)
    {
        if (Parse(json) is not { } root) return null;
        foreach (var list in SectionLists(root))
        {
            foreach (var chip in Arr(Obj(Obj(list, "header"), "chipCloudRenderer"), "chips") ?? [])
            {
                var endpoint = Obj(Obj(Obj(chip, "chipCloudChipRenderer"), "navigationEndpoint"), "searchEndpoint");
                if (Str(endpoint, "params") is { } p && p.StartsWith(SongsParamsPrefix, StringComparison.Ordinal))
                {
                    try { return Uri.UnescapeDataString(p); }
                    catch (UriFormatException) { return p; }
                }
            }
        }
        return null;
    }

    /// <summary>«5:55» → 355000, «1:02:03» → 3723000; <c>null</c> se non è una durata.</summary>
    public static int? DurationMs(string text)
    {
        var parts = text.Trim(' ', '\t').Split(':');
        if (parts.Length is < 2 or > 3) return null;
        var seconds = 0;
        for (var i = 0; i < parts.Length; i++)
        {
            var part = parts[i];
            if (part.Length == 0 || part.Length > (i == 0 ? 3 : 2) || !part.All(char.IsAsciiDigit)) return null;
            var value = int.Parse(part, System.Globalization.CultureInfo.InvariantCulture);
            if (i > 0 && value > 59) return null;
            seconds = seconds * 60 + value;
        }
        return seconds * 1000;
    }

    // Dentro la risposta: piccoli passi che danno null invece di rompersi.

    static JsonElement? Parse(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            return doc.RootElement.ValueKind == JsonValueKind.Object ? doc.RootElement.Clone() : null;
        }
        catch (JsonException) { return null; }
    }

    internal static JsonElement? Obj(JsonElement? e, string key) =>
        e is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Object ? v : null;

    internal static List<JsonElement>? Arr(JsonElement? e, string key) =>
        e is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Array
            ? v.EnumerateArray().ToList() : null;

    internal static string? Str(JsonElement? e, string key) =>
        e is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    static int? Int(JsonElement? e, string key) =>
        e is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out var n) ? n : null;

    internal static List<JsonElement> SectionLists(JsonElement root)
    {
        var contents = Obj(root, "contents");
        var lists = new List<JsonElement>();
        foreach (var tab in Arr(Obj(contents, "tabbedSearchResultsRenderer"), "tabs") ?? [])
            if (Obj(Obj(Obj(tab, "tabRenderer"), "content"), "sectionListRenderer") is { } list) lists.Add(list);
        if (Obj(contents, "sectionListRenderer") is { } direct) lists.Add(direct);
        return lists;
    }

    internal static IEnumerable<JsonElement> Sections(JsonElement root) =>
        SectionLists(root).SelectMany(l => (IEnumerable<JsonElement>?)Arr(l, "contents") ?? []);

    static List<JsonElement> Runs(JsonElement column) =>
        Arr(Obj(Obj(column, "musicResponsiveListItemFlexColumnRenderer"), "text"), "runs") ?? [];

    static string Text(IEnumerable<JsonElement> runs) => string.Concat(runs.Select(r => Str(r, "text")).Where(t => t is not null));

    internal static WebSongRow? Row(JsonElement renderer)
    {
        var columns = Arr(renderer, "flexColumns") ?? [];
        if (columns.Count == 0) return null;
        var titleRuns = Runs(columns[0]);
        var title = Text(titleRuns).Trim();
        var watch = titleRuns.Count > 0 ? Obj(Obj(titleRuns[0], "navigationEndpoint"), "watchEndpoint") : null;
        var id = Str(Obj(renderer, "playlistItemData"), "videoId") ?? Str(watch, "videoId");
        if (id is not { } videoId || !WebSite.IsVideoId(videoId) || title.Length == 0) return null;
        var kind = Str(Obj(Obj(watch, "watchEndpointMusicSupportedConfigs"), "watchEndpointMusicConfig"), "musicVideoType");

        var artists = new List<ArtistRef>();
        AlbumRef? album = null;
        int? duration = null;
        if (columns.Count > 1)
        {
            // la seconda colonna è «artisti • album • durata», a pezzi separati da un punto
            var groups = new List<List<JsonElement>> { new() };
            foreach (var run in Runs(columns[1]))
            {
                if (Str(run, "text")?.Trim(' ', '\t') == "•") groups.Add([]);
                else groups[^1].Add(run);
            }
            var pieces = groups.Where(g => g.Count > 0).Select(Piece).ToList();
            // nelle risposte non filtrate manca la durata e il primo pezzo è il tipo («Song», «Video»): non è un artista
            if (!pieces.Any(p => p.DurationMs is not null) && pieces.Count > 1 && pieces[0].Artists.Count == 0 && pieces[0].Album is null)
                pieces.RemoveAt(0);
            var artistsTaken = false;
            foreach (var piece in pieces)
            {
                if (piece.DurationMs is int ms) { duration = ms; continue; }
                if (piece.Album is { } linked) { album = linked; continue; }
                if (piece.Artists.Count > 0) { artists.AddRange(piece.Artists); artistsTaken = true; continue; }
                if (piece.Text.Length == 0 || LooksLikeCount(piece.Text)) continue;
                // pezzi senza collegamento: il primo sono gli artisti, quello dopo l'album
                if (!artistsTaken)
                {
                    artists = SplitArtists(piece.Text).Select(n => new ArtistRef(n)).ToList();
                    artistsTaken = true;
                }
                else if (album is null)
                {
                    album = new AlbumRef(piece.Text);
                }
            }
        }
        return new WebSongRow
        {
            VideoId = videoId, Title = title, Artists = artists, Album = album, DurationMs = duration,
            Artwork = Artwork(renderer), Explicit = IsExplicit(renderer), Kind = kind,
        };
    }

    internal sealed class PieceInfo
    {
        public string Text = "";
        public List<ArtistRef> Artists = [];
        public AlbumRef? Album;
        public int? DurationMs;
    }

    /// <summary>Un pezzo della seconda colonna: una durata, un album col suo collegamento, degli artisti, o testo e basta.</summary>
    static PieceInfo Piece(List<JsonElement> group)
    {
        var whole = Text(group).Trim(' ', '\t');
        var piece = new PieceInfo { Text = whole };
        if (DurationMs(whole) is int ms) { piece.DurationMs = ms; return piece; }
        var loose = new List<string>();
        foreach (var run in group)
        {
            if (Str(run, "text") is not { } name) continue;
            var browse = Obj(Obj(run, "navigationEndpoint"), "browseEndpoint");
            if (Str(browse, "browseId") is not { } browseId) { loose.Add(name); continue; }
            var page = Str(Obj(Obj(browse, "browseEndpointContextSupportedConfigs"), "browseEndpointContextMusicConfig"), "pageType");
            if (page == "MUSIC_PAGE_TYPE_ALBUM" || browseId.StartsWith("MPRE", StringComparison.Ordinal))
                piece.Album = new AlbumRef(name, browseId);
            else if (page is "MUSIC_PAGE_TYPE_ARTIST" or "MUSIC_PAGE_TYPE_USER_CHANNEL" || browseId.StartsWith("UC", StringComparison.Ordinal))
                piece.Artists.Add(new ArtistRef(name, browseId));
            else
                loose.Add(name);
        }
        // accanto ad artisti con la loro pagina ce ne possono essere senza: sono i nomi rimasti fra una virgola e l'altra
        if (piece.Artists.Count > 0) piece.Artists.AddRange(SplitArtists(string.Concat(loose)).Select(n => new ArtistRef(n)));
        return piece;
    }

    internal static List<string> SplitArtists(string text) =>
        text.Replace(" & ", ", ").Split(',').Select(s => s.Trim(' ', '\t')).Where(s => s.Length > 0).ToList();

    static readonly Regex CountPattern = new(@"^[\d.,]+\s?[KMBkmb]?\s", RegexOptions.CultureInvariant);
    static readonly Regex SizePattern = new(@"=w\d+-h\d+", RegexOptions.CultureInvariant);

    /// <summary>«2.7B plays», «30M views»: un conteggio, non un album.</summary>
    internal static bool LooksLikeCount(string text) => CountPattern.IsMatch(text);

    static bool IsExplicit(JsonElement renderer) =>
        (Arr(renderer, "badges") ?? []).Any(b => Str(Obj(Obj(b, "musicInlineBadgeRenderer"), "icon"), "iconType") == "MUSIC_EXPLICIT_BADGE");

    static Uri? Artwork(JsonElement renderer)
    {
        var thumbnails = Arr(Obj(Obj(Obj(renderer, "thumbnail"), "musicThumbnailRenderer"), "thumbnail"), "thumbnails") ?? [];
        if (thumbnails.Count == 0) return null;
        var best = thumbnails[0];
        foreach (var t in thumbnails) if ((Int(t, "width") ?? 0) > (Int(best, "width") ?? 0)) best = t;
        if (Str(best, "url") is not { } address) return null;
        // le copertine arrivano piccole (60 e 120 punti): lo stesso indirizzo le dà più grandi cambiando la misura
        address = SizePattern.Replace(address, "=w544-h544", 1);
        return Uri.TryCreate(address, UriKind.Absolute, out var url) ? url : null;
    }
}
