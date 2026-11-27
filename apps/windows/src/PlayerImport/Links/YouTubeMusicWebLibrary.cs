// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/YouTubeMusicWebLibrary.swift.
using System.Text.RegularExpressions;

namespace PlayerImport;

/// <summary>
/// Chi sa chiedere al sito di YouTube Music una pagina della libreria, dall'interno della pagina vera e con l'accesso
/// che la persona ha fatto lì (lo stesso del lettore). Qui non si sa niente di viste web: su Windows lo scrive l'app
/// sopra WebView2.
/// </summary>
public interface IYouTubeMusicBrowsing
{
    /// <summary>
    /// La prima pagina di una sezione (<paramref name="browseId"/>: <c>FEmusic_liked_playlists</c>, <c>VL&lt;id playlist&gt;</c>)
    /// oppure la pagina dopo (<paramref name="continuation"/>). Torna il JSON del sito com'è. Un accesso mancante o
    /// scaduto è <see cref="ImportException"/> con <see cref="ImportError.Unauthorized"/>.
    /// </summary>
    Task<byte[]> BrowseJsonAsync(string? browseId, string? continuation, CancellationToken cancellationToken = default);
}

/// <summary>
/// La libreria di YouTube Music letta dalla pagina del sito, con l'accesso che la persona ha fatto nel lettore.
///
/// Si chiedono le stesse pagine che il sito chiede quando si apre la Libreria: l'elenco delle playlist
/// (<c>FEmusic_liked_playlists</c>), i brani di una playlist (<c>VL&lt;id&gt;</c>) e «Liked music» (<c>VLLM</c>), pagina
/// dopo pagina. Non servono chiavi né revisioni di Google, e c'è anche «Liked music», che le API ufficiali non danno.
///
/// Il JSON del sito cambia forma ogni tanto: qui si cercano i pezzi per nome dovunque stiano (le righe dei brani, le
/// tessere delle playlist, il seguito della pagina), così un riordino dei contenitori non rompe la lettura.
/// </summary>
public sealed class YouTubeMusicWebLibrary(IYouTubeMusicBrowsing transport) : IYouTubeLibraryReading
{
    public const string LikesId = "LM";
    public const string LikesTitle = "Liked music";
    /// <summary>Oltre questo numero di pagine ci si ferma: una libreria vera non ci arriva, un giro senza fine sì.</summary>
    const int MaxPages = 400;

    // MARK: Letture

    public async Task<YouTubeLibrary.Overview> OverviewAsync(CancellationToken cancellationToken = default)
    {
        var pages = new List<Dictionary<string, object?>> { await PageAsync("FEmusic_liked_playlists", null, cancellationToken).ConfigureAwait(false) };
        var seen = new HashSet<string>(StringComparer.Ordinal);
        while (pages.Count < MaxPages && Continuation(GridArea(pages[^1])) is { } next && seen.Add(next))
            pages.Add(await PageAsync(null, next, cancellationToken).ConfigureAwait(false));
        var playlists = new List<YouTubeLibrary.PlaylistSummary>();
        var ids = new HashSet<string>(StringComparer.Ordinal);
        foreach (var page in pages)
            foreach (var summary in Playlists(GridArea(page)))
                if (ids.Add(summary.Id)) playlists.Add(summary);
        if (playlists.Count == 0 && pages.Any(AsksToSignIn)) throw new ImportException(ImportError.Unauthorized);
        // «Liked music»: il numero sta nell'intestazione della sua pagina
        var likedCount = 0;
        try
        {
            var liked = await PageAsync("VL" + LikesId, null, cancellationToken).ConfigureAwait(false);
            likedCount = DeclaredCount(liked) ?? Tracks(Shelf(liked)).Items.Count;
        }
        catch (ImportException e) when (e.Error is ImportError.NotFoundCase)
        {
            likedCount = 0;
        }
        return new YouTubeLibrary.Overview(LikesId, likedCount, playlists, LikesTitle);
    }

    public Task<ImportBundle> PlaylistAsync(YouTubeLibrary.PlaylistSummary summary, CancellationToken cancellationToken = default) =>
        CollectionAsync(summary.Id, summary.Title, CollectionKind.Playlist, summary.Description, summary.ItemCount, summary.ArtworkUrl, cancellationToken);

    public Task<ImportBundle> LikesAsync(YouTubeLibrary.Overview overview, CancellationToken cancellationToken = default) =>
        CollectionAsync(overview.LikesId ?? LikesId, overview.LikesTitle, CollectionKind.Liked, null, overview.LikedCount, null, cancellationToken);

    async Task<ImportBundle> CollectionAsync(string id, string name, CollectionKind kind, string? description, int? declared, Uri? artwork,
        CancellationToken cancellationToken)
    {
        var current = await PageAsync("VL" + id, null, cancellationToken).ConfigureAwait(false);
        var items = new List<ImportedTrack>();
        var hidden = 0;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        for (var page = 0; page < MaxPages; page++)
        {
            var shelf = Shelf(current);
            var read = Tracks(shelf);
            items.AddRange(read.Items);
            hidden += read.Hidden;
            if (Continuation(shelf) is not { } next || !seen.Add(next)) break;
            current = await PageAsync(null, next, cancellationToken).ConfigureAwait(false);
        }
        var bundle = new ImportBundle();
        bundle.Collections.Add(new ImportedCollection(name, kind, ImportOrigin.YouTubeWeb, description: description, items: items, declaredCount: declared,
            sourceUrl: Urls.Parse($"https://music.youtube.com/playlist?list={id}"), artworkUrl: artwork));
        if (hidden > 0)
            bundle.Warnings.Add(hidden == 1 ? $"{name}: 1 song is no longer available, so it was left out."
                : $"{name}: {hidden} songs are no longer available, so they were left out.");
        return bundle;
    }

    async Task<Dictionary<string, object?>> PageAsync(string? browseId, string? continuation, CancellationToken cancellationToken) =>
        Object(await transport.BrowseJsonAsync(browseId, continuation, cancellationToken).ConfigureAwait(false));

    static Dictionary<string, object?> Object(byte[] data)
    {
        if (JsonTree.Dict(JsonTree.Parse(data)) is not { } dict) throw new ImportException(new ImportError.ShapeChanged("the answer is not a JSON object"));
        if (JsonTree.Dict(dict.Get("error")) is { } error)
        {
            var code = JsonTree.Int(error.Get("code"));
            if (code is 401 or 403) throw new ImportException(ImportError.Unauthorized);
            if (code == 404) throw new ImportException(ImportError.NotFound);
            throw new ImportException(new ImportError.ServiceError("YouTube Music", code, JsonTree.Text(error.Get("message")) ?? "error"));
        }
        return dict;
    }

    // MARK: Forme (statiche, per le prove)

    /// <summary>La zona delle tessere delle playlist: la griglia della prima pagina o il seguito di una pagina dopo.</summary>
    internal static object GridArea(Dictionary<string, object?> page) =>
        First(["gridRenderer", "gridContinuation", "appendContinuationItemsAction", "musicShelfRenderer", "musicShelfContinuation"], page) ?? (object)page;

    /// <summary>
    /// La zona dei brani di una playlist: lo scaffale della prima pagina o il seguito di una pagina dopo. Le sezioni di
    /// consigli sotto la playlist stanno fuori di qui, e i loro seguiti non si seguono.
    /// </summary>
    internal static object Shelf(Dictionary<string, object?> page) =>
        First(["musicPlaylistShelfRenderer", "musicPlaylistShelfContinuation", "appendContinuationItemsAction", "musicShelfRenderer",
            "musicShelfContinuation"], page) ?? (object)page;

    /// <summary>
    /// Le playlist fra le tessere (vista a griglia) o le righe (vista a elenco) della Libreria. «Liked music» e «Episodes
    /// for later» restano fuori: la prima ha la sua riga, la seconda non è musica.
    /// </summary>
    internal static List<YouTubeLibrary.PlaylistSummary> Playlists(object area)
    {
        var playlists = new List<YouTubeLibrary.PlaylistSummary>();
        foreach (var card in Renderers(["musicTwoRowItemRenderer", "musicResponsiveListItemRenderer"], area))
        {
            if (BrowseId(card) is not { } browseId || !browseId.StartsWith("VL", StringComparison.Ordinal)) continue;
            var id = browseId[2..];
            if (id.Length == 0 || id == LikesId || id == "SE" || Title(card) is not { } title) continue;
            var subtitle = Texts(card.Get("subtitle")).Concat(Texts(FlexColumn(card, 1)));
            playlists.Add(new YouTubeLibrary.PlaylistSummary(id, title, null, LastNumber(string.Join(" ", subtitle)), Thumbnail(card)));
        }
        return playlists;
    }

    /// <summary>I brani di uno scaffale, e quanti non si possono più ascoltare (grigi, senza video).</summary>
    internal static (List<ImportedTrack> Items, int Hidden) Tracks(object shelf)
    {
        var items = new List<ImportedTrack>();
        var hidden = 0;
        foreach (var row in Renderers(["musicResponsiveListItemRenderer"], shelf))
        {
            if (Track(row) is { } track) items.Add(track);
            else hidden++;
        }
        return (items, hidden);
    }

    /// <summary>
    /// Una riga della playlist: titolo, artisti (le parti che portano a un artista o a un canale), album, durata, video.
    /// Una riga grigia (tolta, privata, non nel paese) non diventa un brano.
    /// </summary>
    internal static ImportedTrack? Track(Dictionary<string, object?> row)
    {
        if (JsonTree.Text(row.Get("musicItemRendererDisplayPolicy")) == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT") return null;
        if (VideoId(row) is not { } videoId || Texts(FlexColumn(row, 0)).FirstOrDefault()?.Trimmed().NilIfEmpty() is not { } title) return null;
        var second = Runs(FlexColumn(row, 1));
        // le parti che portano alla pagina di un artista: allora è un brano del catalogo e il titolo è già pulito
        var artists = second.Where(r => PageType(r) == "MUSIC_PAGE_TYPE_ARTIST").Select(r => JsonTree.Text(r.Get("text"))?.Trimmed().NilIfEmpty())
            .OfType<string>().ToList();
        var album = Runs(FlexColumn(row, 2)).FirstOrDefault(r => BrowseIdOfRun(r)?.StartsWith("MPRE", StringComparison.Ordinal) == true) is { } albumRun
            ? JsonTree.Text(albumRun.Get("text"))?.Trimmed().NilIfEmpty() : null;
        var duration = Texts(FixedColumn(row, 0)).FirstOrDefault() is { } text ? DurationMs(text) : null;
        ImportedTrack track;
        if (artists.Count > 0)
        {
            track = new ImportedTrack(title, artists: artists, album: album, durationMs: duration);
        }
        else
        {
            // un video caricato da un canale: la riga dice «Canale • 1,2 Mln di visualizzazioni», conta il primo pezzo, e
            // «Artista - Titolo» si separa come con le API
            var line = string.Concat(second.Select(r => JsonTree.Text(r.Get("text"))).OfType<string>());
            if (line.Split(" \u2022 ")[0].Trimmed().NilIfEmpty() is not { } channel || YouTubeTitles.Track(title, channel) is not { } guessed) return null;
            track = guessed with { Album = album, DurationMs = duration };
        }
        return track with
        {
            SourceService = ImportService.YouTube,
            SourceId = videoId,
            SourceUrl = Urls.Parse($"https://music.youtube.com/watch?v={videoId}"),
        };
    }

    static readonly Regex Abbreviated = new(@"\d[\d.,]*\s?[KMBkmb]\b|\d[\d.,]*\s?(?:Mln|mln|Mrd|mila|Md)\b", RegexOptions.CultureInvariant);

    /// <summary>
    /// Il numero di brani scritto nell'intestazione della pagina: «8.8M views • 248 tracks • 19 hours» dà 248,
    /// «1.234 brani • oltre 60 ore» dà 1234. Le visualizzazioni (numeri abbreviati, «views») si saltano; il conto dei
    /// brani viene prima della durata.
    /// </summary>
    internal static int? DeclaredCount(Dictionary<string, object?> page)
    {
        if (First(["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer", "musicEditablePlaylistDetailHeaderRenderer"], page) is not { } header
            || First(["secondSubtitle"], header) is not { } second) return null;
        foreach (var text in Texts(second))
        {
            var lower = text.ToLowerInvariant();
            if (lower.Contains("view", StringComparison.Ordinal) || lower.Contains("visualizz", StringComparison.Ordinal)
                || lower.Contains("vues", StringComparison.Ordinal) || lower.Contains("aufrufe", StringComparison.Ordinal)) continue;
            if (Abbreviated.IsMatch(text)) continue;
            if (FirstNumber(text) is int number) return number;
        }
        return null;
    }

    /// <summary>
    /// Il seguito della pagina, dentro la zona data: la forma vecchia (<c>nextContinuationData</c>) o quella nuova
    /// (<c>continuationItemRenderer</c> con il suo comando).
    /// </summary>
    internal static string? Continuation(object area)
    {
        if (First(["nextContinuationData"], area) is { } data && JsonTree.Text(data.Get("continuation")) is { } token) return token;
        if (First(["continuationItemRenderer"], area) is { } item && First(["continuationCommand"], item) is { } command
            && JsonTree.Text(command.Get("token")) is { } next) return next;
        return null;
    }

    /// <summary>La pagina chiede di entrare: il sito l'ha servita a chi non ha fatto l'accesso.</summary>
    internal static bool AsksToSignIn(Dictionary<string, object?> page) => First(["signInEndpoint"], page) is not null;

    // MARK: Aiuti

    /// <summary>Il primo oggetto sotto una delle chiavi date, visitando in ordine e in profondità.</summary>
    internal static Dictionary<string, object?>? First(string[] keys, object? node)
    {
        if (node is Dictionary<string, object?> dict)
        {
            foreach (var key in keys)
                if (dict.Get(key) is Dictionary<string, object?> found) return found;
            foreach (var value in OrderedValues(dict))
                if (First(keys, value) is { } found) return found;
        }
        else if (node is List<object?> list)
        {
            foreach (var value in list)
                if (First(keys, value) is { } found) return found;
        }
        return null;
    }

    /// <summary>Tutti gli oggetti sotto le chiavi date, in ordine; dentro uno trovato non si scende (niente doppioni).</summary>
    internal static List<Dictionary<string, object?>> Renderers(string[] keys, object? node)
    {
        var output = new List<Dictionary<string, object?>>();
        void Visit(object? value)
        {
            if (value is Dictionary<string, object?> dict)
            {
                var matched = false;
                foreach (var key in keys)
                {
                    if (dict.Get(key) is Dictionary<string, object?> found) { output.Add(found); matched = true; }
                }
                if (matched) return;
                foreach (var child in OrderedValues(dict)) Visit(child);
            }
            else if (value is List<object?> list)
            {
                foreach (var child in list) Visit(child);
            }
        }
        Visit(node);
        return output;
    }

    static readonly string[] Priority = ["contents", "items", "continuationItems", "header"];

    /// <summary>
    /// I valori di un oggetto in un ordine fisso: le chiavi del sito che contano (<c>contents</c> prima di
    /// <c>continuations</c>) vengono prima delle altre, poi le altre in ordine alfabetico, come sul Mac.
    /// </summary>
    static IEnumerable<object?> OrderedValues(Dictionary<string, object?> dict) =>
        dict.Keys.OrderBy(k => Array.IndexOf(Priority, k) is var i and >= 0 ? i : Priority.Length).ThenBy(k => k, StringComparer.Ordinal)
            .Select(k => dict[k]).ToList();

    internal static List<Dictionary<string, object?>> Runs(object? text)
    {
        if (JsonTree.Dict(text) is not { } dict) return [];
        if (dict.Get("runs") is List<object?> runs) return runs.OfType<Dictionary<string, object?>>().ToList();
        if (JsonTree.Text(dict.Get("simpleText")) is { } simple) return [new Dictionary<string, object?> { ["text"] = simple }];
        return [];
    }

    internal static List<string> Texts(object? text) => Runs(text).Select(r => JsonTree.Text(r.Get("text"))).OfType<string>().ToList();

    static object? FlexColumn(Dictionary<string, object?> row, int index)
    {
        var columns = row.Get("flexColumns") as List<object?> ?? [];
        if (index >= columns.Count) return null;
        return JsonTree.Dict(JsonTree.Dict(columns[index]).Get("musicResponsiveListItemFlexColumnRenderer")).Get("text");
    }

    static object? FixedColumn(Dictionary<string, object?> row, int index)
    {
        var columns = row.Get("fixedColumns") as List<object?> ?? [];
        if (index >= columns.Count) return null;
        return JsonTree.Dict(JsonTree.Dict(columns[index]).Get("musicResponsiveListItemFixedColumnRenderer")).Get("text");
    }

    static string? Title(Dictionary<string, object?> card) =>
        (Texts(card.Get("title")).FirstOrDefault() ?? Texts(FlexColumn(card, 0)).FirstOrDefault())?.Trimmed().NilIfEmpty();

    static string? BrowseId(Dictionary<string, object?> card)
    {
        if (JsonTree.Text(JsonTree.Dict(JsonTree.Dict(card.Get("navigationEndpoint")).Get("browseEndpoint")).Get("browseId")) is { } id) return id;
        foreach (var run in Runs(card.Get("title")).Concat(Runs(FlexColumn(card, 0))))
            if (BrowseIdOfRun(run) is { } found) return found;
        return null;
    }

    static string? BrowseIdOfRun(Dictionary<string, object?> run) =>
        JsonTree.Text(JsonTree.Dict(JsonTree.Dict(run.Get("navigationEndpoint")).Get("browseEndpoint")).Get("browseId"));

    /// <summary>Dove porta un pezzo di testo: la pagina di un artista, di un canale, di un album.</summary>
    static string? PageType(Dictionary<string, object?> run)
    {
        if (JsonTree.Dict(JsonTree.Dict(run.Get("navigationEndpoint")).Get("browseEndpoint")) is not { } endpoint) return null;
        return JsonTree.Text(JsonTree.Dict(JsonTree.Dict(endpoint.Get("browseEndpointContextSupportedConfigs")).Get("browseEndpointContextMusicConfig"))
            .Get("pageType"));
    }

    static string? VideoId(Dictionary<string, object?> row)
    {
        if (JsonTree.Text(JsonTree.Dict(row.Get("playlistItemData")).Get("videoId")) is { Length: > 0 } id) return id;
        if (First(["watchEndpoint"], row) is { } watch && JsonTree.Text(watch.Get("videoId")) is { Length: > 0 } fromWatch) return fromWatch;
        return null;
    }

    static Uri? Thumbnail(Dictionary<string, object?> card)
    {
        if (First(["musicThumbnailRenderer"], card) is not { } renderer
            || JsonTree.Dict(renderer.Get("thumbnail")).Get("thumbnails") is not List<object?> list) return null;
        // la più grande è l'ultima; gli indirizzi senza schema («//lh3…») si completano
        for (var i = list.Count - 1; i >= 0; i--)
        {
            if (JsonTree.Text(JsonTree.Dict(list[i]).Get("url")) is not { } text) continue;
            if (text.StartsWith("//", StringComparison.Ordinal)) text = "https:" + text;
            if (ImportArtwork.Checked(text) is { } url) return url;
        }
        return null;
    }

    /// <summary>«3:45» o «1:02:03» in millisecondi.</summary>
    internal static int? DurationMs(string text)
    {
        var parts = text.Trimmed().Split(':', StringSplitOptions.RemoveEmptyEntries).Select(Numbers.ParseLong).ToList();
        if (parts.Count is < 2 or > 3 || parts.Any(p => p is null)) return null;
        var seconds = parts.Aggregate(0L, (total, part) => total * 60 + part!.Value);
        return seconds is > 0 and < int.MaxValue / 1000 ? (int)seconds * 1000 : null;
    }

    /// <summary>Il primo numero di un testo, con i separatori delle migliaia di ogni lingua («1.234», «1,234», «1 234»).</summary>
    internal static int? FirstNumber(string text) => AllNumbers(text).Select(n => (int?)n).FirstOrDefault();

    /// <summary>L'ultimo numero di un testo: nelle tessere delle playlist il conto dei brani viene per ultimo.</summary>
    internal static int? LastNumber(string text) => AllNumbers(text).Select(n => (int?)n).LastOrDefault();

    // cifre, eventualmente separate da un punto, una virgola o uno spazio (anche quello stretto) seguiti da tre cifre
    static readonly Regex NumberPattern = new(@"\d{1,3}(?:[.,\u00A0\u202F ]\d{3})+|\d+", RegexOptions.CultureInvariant);

    static List<int> AllNumbers(string text) =>
        NumberPattern.Matches(text).Select(m => PlayerImport.Numbers.ParseInt(new string(m.Value.Where(char.IsNumber).ToArray())))
            .OfType<int>().ToList();
}
