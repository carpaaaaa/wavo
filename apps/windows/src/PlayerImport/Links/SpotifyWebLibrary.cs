// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/SpotifyWebLibrary.swift.
namespace PlayerImport;

/// <summary>
/// Chi sa rifare, dentro la pagina del lettore web di Spotify e con il suo permesso, una delle richieste che il lettore
/// fa da sé (<c>libraryV3</c>, <c>fetchPlaylist</c>, <c>fetchLibraryTracks</c>). Qui non si sa niente di viste web: su
/// Windows lo scrive l'app sopra WebView2.
/// </summary>
public interface ISpotifyWebQuerying
{
    /// <summary>
    /// <paramref name="patch"/> sono le variabili da cambiare rispetto alla richiesta vista (<c>uri</c>, <c>offset</c>,
    /// <c>limit</c>…), in JSON. <paramref name="teach"/> è la pagina del lettore da aprire se quella richiesta non si è
    /// ancora vista (il lettore la fa aprendola). Torna il JSON com'è. Un accesso mancante è
    /// <see cref="ImportException"/> con <see cref="ImportError.Unauthorized"/>.
    /// </summary>
    Task<byte[]> QueryAsync(string operation, string patch, string? teach, CancellationToken cancellationToken = default);
}

/// <summary>
/// La libreria di Spotify letta dalla pagina del lettore web, con l'accesso che la persona ha fatto lì.
///
/// Le API pubbliche rifiutano il permesso del lettore (rispondono «troppe richieste» anche alla prima): qui si chiedono
/// invece le stesse cose che chiede il lettore quando si apre la Libreria, una playlist o i brani piaciuti, pagina dopo
/// pagina. Le risposte si leggono cercando i pezzi per tipo (<c>__typename</c>: <c>Playlist</c>, <c>Track</c>,
/// <c>Album</c>, <c>Artist</c>) dovunque stiano, così un riordino dei contenitori non rompe la lettura.
/// </summary>
public sealed class SpotifyWebLibrary(ISpotifyWebQuerying transport) : ISpotifyLibraryReading
{
    const int PageSize = 50;
    const int MaxPages = 400;
    /// <summary>Quante richieste di conteggio insieme, per non mettere fretta al lettore.</summary>
    const int Parallel = 4;

    volatile Library? library;

    /// <summary>Quello che c'è nella Libreria, letto una volta.</summary>
    internal sealed class Library
    {
        public List<SpotifyWebApi.PlaylistSummary> Playlists { get; } = [];
        public int LikedCount { get; set; }
        public List<ImportedAlbum> Albums { get; } = [];
        public List<ImportedArtist> Artists { get; } = [];
    }

    // MARK: Letture

    public async Task<SpotifyWebApi.Overview> OverviewAsync(CancellationToken cancellationToken = default)
    {
        var read = await ReadLibraryAsync(cancellationToken).ConfigureAwait(false);
        // la Libreria non dice quanti brani ha ogni playlist: lo si chiede, una pagina da un brano ciascuna
        var counted = read.Playlists.ToList();
        async Task<(int Index, int? Count)> CountAsync(int index)
        {
            var id = counted[index].Id;
            try
            {
                var data = await transport.QueryAsync("fetchPlaylist", Patch(new() { ["uri"] = "spotify:playlist:" + id, ["offset"] = 0, ["limit"] = 1 }),
                    "/playlist/" + id, cancellationToken).ConfigureAwait(false);
                return (index, TotalCount(JsonTree.Parse(data)));
            }
            catch (Exception) when (!cancellationToken.IsCancellationRequested)
            {
                return (index, null);
            }
        }
        var start = 0;
        // la prima da sola: insegna al lettore la richiesta (apre la pagina della playlist), poi le altre a gruppi
        if (counted.Count > 0)
        {
            var (_, count) = await CountAsync(0).ConfigureAwait(false);
            counted[0] = counted[0] with { TrackCount = count };
            start = 1;
        }
        while (start < counted.Count)
        {
            var end = Math.Min(start + Parallel, counted.Count);
            var counts = await Task.WhenAll(Enumerable.Range(start, end - start).Select(CountAsync)).ConfigureAwait(false);
            foreach (var (index, count) in counts) counted[index] = counted[index] with { TrackCount = count };
            start = end;
        }
        return new SpotifyWebApi.Overview(read.LikedCount, counted, read.Albums.Count, read.Artists.Count, null, ReadsEveryPlaylist: true);
    }

    public async Task<ImportBundle> PlaylistAsync(SpotifyWebApi.PlaylistSummary summary, CancellationToken cancellationToken = default)
    {
        var (items, skipped) = await PagesAsync("fetchPlaylist", new() { ["uri"] = "spotify:playlist:" + summary.Id }, "/playlist/" + summary.Id,
            cancellationToken).ConfigureAwait(false);
        var bundle = new ImportBundle();
        bundle.Collections.Add(new ImportedCollection(summary.Name, CollectionKind.Playlist, ImportOrigin.SpotifyApi, description: summary.Description,
            items: items, declaredCount: summary.TrackCount, sourceUrl: Urls.Parse($"https://open.spotify.com/playlist/{summary.Id}"),
            artworkUrl: summary.ArtworkUrl));
        if (skipped > 0) bundle.Warnings.Add($"{summary.Name}: {skipped} entries that are not songs (episodes or removed items) were skipped.");
        return bundle;
    }

    public async Task<ImportBundle> LikedSongsAsync(CancellationToken cancellationToken = default)
    {
        var (items, skipped) = await PagesAsync("fetchLibraryTracks", [], "/collection/tracks", cancellationToken).ConfigureAwait(false);
        var bundle = new ImportBundle();
        if (items.Count > 0) bundle.Collections.Add(new ImportedCollection("Liked Songs", CollectionKind.Liked, ImportOrigin.SpotifyApi, items: items));
        if (skipped > 0) bundle.Warnings.Add($"Liked Songs: {skipped} entries that are not songs were skipped.");
        return bundle;
    }

    public async Task<ImportBundle> SavedAlbumsAsync(CancellationToken cancellationToken = default)
    {
        var albums = (await ReadLibraryAsync(cancellationToken).ConfigureAwait(false)).Albums;
        if (albums.Count == 0) return new ImportBundle();
        return new ImportBundle([new ImportedCollection("Saved Albums", CollectionKind.Albums, ImportOrigin.SpotifyApi, albums: albums.ToList())]);
    }

    public async Task<ImportBundle> FollowedArtistsAsync(CancellationToken cancellationToken = default)
    {
        var artists = (await ReadLibraryAsync(cancellationToken).ConfigureAwait(false)).Artists;
        if (artists.Count == 0) return new ImportBundle();
        return new ImportBundle([new ImportedCollection("Followed Artists", CollectionKind.Artists, ImportOrigin.SpotifyApi, artists: artists.ToList())]);
    }

    // MARK: Pagine

    async Task<Library> ReadLibraryAsync(CancellationToken cancellationToken)
    {
        if (library is { } known) return known;
        var read = new Library();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var offset = 0;
        for (var page = 0; page < MaxPages; page++)
        {
            var data = await transport.QueryAsync("libraryV3", Patch(new() { ["offset"] = offset, ["limit"] = PageSize, ["flatten"] = true }), "/",
                cancellationToken).ConfigureAwait(false);
            var tree = JsonTree.Parse(data);
            var entries = LibraryEntries(tree);
            foreach (var entry in entries)
            {
                if (!seen.Add(entry.Uri)) continue;
                switch (entry.Kind)
                {
                    case EntryKind.Playlist p: read.Playlists.Add(p.Summary); break;
                    case EntryKind.Liked l: read.LikedCount = l.Count; break;
                    case EntryKind.Album a: read.Albums.Add(a.Value); break;
                    case EntryKind.Artist r: read.Artists.Add(r.Value); break;
                }
            }
            var total = TotalCount(tree) ?? 0;
            offset += PageSize;
            if (entries.Count == 0 || offset >= total) break;
        }
        library = read;
        return read;
    }

    /// <summary>Tutte le pagine di brani di un'operazione, cinquanta per volta, fino al totale che dice la risposta.</summary>
    async Task<(List<ImportedTrack> Items, int Skipped)> PagesAsync(string operation, Dictionary<string, object> baseValues, string teach,
        CancellationToken cancellationToken)
    {
        var items = new List<ImportedTrack>();
        var skipped = 0;
        var offset = 0;
        var askedAgain = false;
        for (var page = 0; page < MaxPages; page++)
        {
            var patch = new Dictionary<string, object>(baseValues) { ["offset"] = offset, ["limit"] = PageSize };
            var tree = JsonTree.Parse(await transport.QueryAsync(operation, Patch(patch), teach, cancellationToken).ConfigureAwait(false));
            var read = Tracks(tree);
            var total = TotalCount(tree) ?? 0;
            // una pagina vuota prima del totale è un intoppo del lettore, non la fine: la si chiede di nuovo una volta,
            // poi si va avanti. Prima la lettura si fermava lì e la playlist arrivava monca, senza dirlo.
            if (read.Items.Count == 0 && read.Skipped == 0 && offset < total && !askedAgain)
            {
                askedAgain = true;
                continue;
            }
            askedAgain = false;
            items.AddRange(read.Items);
            skipped += read.Skipped;
            offset += PageSize;
            if (offset >= total) break;
        }
        return (items, skipped);
    }

    // MARK: Forme (statiche, per le prove)

    internal abstract record EntryKind
    {
        public sealed record Playlist(SpotifyWebApi.PlaylistSummary Summary) : EntryKind;
        public sealed record Liked(int Count) : EntryKind;
        public sealed record Album(ImportedAlbum Value) : EntryKind;
        public sealed record Artist(ImportedArtist Value) : EntryKind;
    }

    internal sealed record Entry(string Uri, EntryKind Kind);

    static string LastSegment(string uri) => uri.Split(':')[^1];

    /// <summary>
    /// Le voci della Libreria: playlist, «Liked Songs» (col numero), album e artisti. Le cartelle si aprono da sole
    /// chiedendo la Libreria «piatta»; se il lettore non lo sa fare, le playlist dentro le cartelle restano fuori.
    /// </summary>
    internal static List<Entry> LibraryEntries(object? page)
    {
        var entries = new List<Entry>();
        foreach (var dict in Objects(["Playlist", "PseudoPlaylist", "Album", "Artist"], page))
        {
            if (JsonTree.Text(dict.Get("uri")) is not { } uri || JsonTree.Text(dict.Get("__typename")) is not { } type) continue;
            switch (type)
            {
                case "PseudoPlaylist":
                    if (!uri.EndsWith(":collection:tracks", StringComparison.Ordinal) && !uri.EndsWith(":collection", StringComparison.Ordinal)) continue;
                    entries.Add(new Entry(uri, new EntryKind.Liked(JsonTree.Int(dict.Get("count")) ?? 0)));
                    break;
                case "Playlist":
                {
                    if (!uri.StartsWith("spotify:playlist:", StringComparison.Ordinal) || JsonTree.Text(dict.Get("name"))?.Trimmed().NilIfEmpty() is not { } name) continue;
                    var id = uri["spotify:playlist:".Length..];
                    var owner = JsonTree.Dict(JsonTree.Dict(dict.Get("ownerV2")).Get("data"));
                    entries.Add(new Entry(uri, new EntryKind.Playlist(new SpotifyWebApi.PlaylistSummary(id, name,
                        JsonTree.Text(dict.Get("description"))?.Trimmed().NilIfEmpty(), JsonTree.Text(owner.Get("name")), null, false, Image(dict.Get("images"))))));
                    break;
                }
                case "Album":
                {
                    if (JsonTree.Text(dict.Get("name"))?.Trimmed().NilIfEmpty() is not { } title) continue;
                    var id = LastSegment(uri);
                    entries.Add(new Entry(uri, new EntryKind.Album(new ImportedAlbum(title, string.Join(", ", Names(dict.Get("artists"))),
                        SourceService: ImportService.Spotify, SourceId: id, SourceUrl: Urls.Parse($"https://open.spotify.com/album/{id}")))));
                    break;
                }
                case "Artist":
                {
                    if (JsonTree.Text(JsonTree.Dict(dict.Get("profile")).Get("name"))?.Trimmed().NilIfEmpty() is not { } name) continue;
                    var id = LastSegment(uri);
                    entries.Add(new Entry(uri, new EntryKind.Artist(new ImportedArtist(name, SourceService: ImportService.Spotify, SourceId: id,
                        SourceUrl: Urls.Parse($"https://open.spotify.com/artist/{id}")))));
                    break;
                }
            }
        }
        return entries;
    }

    static readonly HashSet<string> Wrappers = ["TrackResponseWrapper", "EpisodeResponseWrapper", "NotFound", "RestrictedContent", "UnknownTypeResponseWrapper"];

    /// <summary>I brani di una pagina (di playlist o dei piaciuti), e quante voci non erano brani (episodi, voci tolte).</summary>
    internal static (List<ImportedTrack> Items, int Skipped) Tracks(object? page)
    {
        var items = new List<ImportedTrack>();
        var skipped = 0;
        foreach (var wrapper in Objects(Wrappers, page))
        {
            if (JsonTree.Text(wrapper.Get("__typename")) != "TrackResponseWrapper" || Track(JsonTree.Dict(wrapper.Get("data"))) is not { } track)
            {
                skipped++;
                continue;
            }
            items.Add(track);
        }
        // i piaciuti possono stare in un'altra busta: se non ce n'è, si prendono i brani direttamente
        if (items.Count == 0 && skipped == 0) items = Objects(["Track"], page).Select(Track).OfType<ImportedTrack>().ToList();
        return (items, skipped);
    }

    internal static ImportedTrack? Track(Dictionary<string, object?>? data)
    {
        if (data is null || JsonTree.Text(data.Get("__typename")) != "Track" || JsonTree.Text(data.Get("name"))?.Trimmed().NilIfEmpty() is not { } title) return null;
        var artists = Names(data.Get("artists"));
        if (artists.Count == 0) return null;
        var album = JsonTree.Text(JsonTree.Dict(data.Get("albumOfTrack")).Get("name"))?.Trimmed().NilIfEmpty();
        var duration = JsonTree.Int(JsonTree.Dict(data.Get("trackDuration")).Get("totalMilliseconds"))
            ?? JsonTree.Int(JsonTree.Dict(data.Get("duration")).Get("totalMilliseconds"));
        var id = JsonTree.Text(data.Get("uri")) is { } uri ? LastSegment(uri) : null;
        return new ImportedTrack(title, artists: artists, album: album, durationMs: duration, sourceService: ImportService.Spotify, sourceId: id,
            sourceUrl: id is null ? null : Urls.Parse($"https://open.spotify.com/track/{id}"));
    }

    /// <summary>Il totale che la risposta dichiara (<c>totalCount</c>), il primo che si incontra.</summary>
    internal static int? TotalCount(object? page)
    {
        if (page is Dictionary<string, object?> dict)
        {
            if (JsonTree.Int(dict.Get("totalCount")) is int count) return count;
            foreach (var key in dict.Keys.Order(StringComparer.Ordinal))
                if (TotalCount(dict[key]) is int found) return found;
        }
        else if (page is List<object?> list)
        {
            foreach (var value in list)
                if (TotalCount(value) is int found) return found;
        }
        return null;
    }

    /// <summary>Gli oggetti con uno dei <c>__typename</c> dati, in ordine; dentro uno trovato non si scende.</summary>
    internal static List<Dictionary<string, object?>> Objects(HashSet<string> types, object? node)
    {
        var found = new List<Dictionary<string, object?>>();
        void Visit(object? value)
        {
            if (value is Dictionary<string, object?> dict)
            {
                if (JsonTree.Text(dict.Get("__typename")) is { } type && types.Contains(type)) { found.Add(dict); return; }
                foreach (var key in dict.Keys.Order(StringComparer.Ordinal)) Visit(dict[key]);
            }
            else if (value is List<object?> list)
            {
                foreach (var item in list) Visit(item);
            }
        }
        Visit(node);
        return found;
    }

    /// <summary>I nomi in <c>{"items":[{"profile":{"name":…}}]}</c>.</summary>
    static List<string> Names(object? list) =>
        (JsonTree.Array(JsonTree.Dict(list).Get("items")) ?? [])
        .Select(i => JsonTree.Text(JsonTree.Dict(JsonTree.Dict(i).Get("profile")).Get("name"))?.Trimmed().NilIfEmpty()).OfType<string>().ToList();

    /// <summary>L'immagine più grande in <c>{"items":[{"sources":[{"url":…,"width":…}]}]}</c>.</summary>
    static Uri? Image(object? images)
    {
        var sources = (JsonTree.Array(JsonTree.Dict(images).Get("items")) ?? [])
            .SelectMany(i => JsonTree.Array(JsonTree.Dict(i).Get("sources")) ?? []).Select(JsonTree.Dict).OfType<Dictionary<string, object?>>()
            .OrderByDescending(s => JsonTree.Int(s.Get("width")) ?? 0);
        foreach (var source in sources)
            if (ImportArtwork.Checked(JsonTree.Text(source.Get("url"))) is { } url) return url;
        return null;
    }

    /// <summary>Le variabili in JSON compatto, con le chiavi in ordine.</summary>
    internal static string Patch(Dictionary<string, object> values) =>
        JsonTree.Compact(values.ToDictionary(p => p.Key, p => (object?)p.Value, StringComparer.Ordinal));
}
