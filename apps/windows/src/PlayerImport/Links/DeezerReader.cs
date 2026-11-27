// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/DeezerReader.swift.
namespace PlayerImport;

/// <summary>
/// Deezer dalle sue API pubbliche e ufficiali: playlist, album, artisti e profili pubblici si leggono senza chiavi.
/// Quello che è privato risponde con un errore, e lì ci si ferma.
/// </summary>
public sealed class DeezerReader
{
    /// <summary>Una playlist nell'elenco di un profilo, prima di leggerne i brani.</summary>
    /// <param name="IsLovedTracks">La playlist dei brani preferiti della persona.</param>
    public sealed record PlaylistSummary(string Id, string Title, int? TrackCount, bool IsLovedTracks, string? Creator, Uri? ArtworkUrl);

    const string Base = "https://api.deezer.com";
    const string Host = "api.deezer.com";
    /// <summary>Il servizio concede cinquanta richieste ogni cinque secondi: otto al secondo restano sotto.</summary>
    const double RequestsPerSecond = 8;
    /// <summary>Quanto si aspetta quando dice che la quota è finita.</summary>
    const double QuotaWait = 5;
    /// <summary>Un tetto alle pagine, perché una risposta sbagliata non faccia girare in tondo.</summary>
    const int MaxPages = 500;

    readonly HttpClient http;
    readonly ClientIdentity identity;
    readonly ImportClock clock;
    readonly RequestPacer pacer;
    readonly int pageSize;

    public DeezerReader(HttpClient http, ClientIdentity identity, ImportClock? clock = null, int pageSize = 100)
    {
        this.http = http; this.identity = identity; this.clock = clock ?? ImportClock.SystemClock;
        this.pageSize = Math.Max(1, Math.Min(pageSize, 100));
        pacer = new RequestPacer(RequestsPerSecond, this.clock);
    }

    // MARK: Letture

    public async Task<ImportedCollection> PlaylistAsync(string id, CancellationToken cancellationToken = default)
    {
        id = Numeric(id);
        var meta = await ObjectAsync(Url($"/playlist/{id}"), cancellationToken).ConfigureAwait(false);
        var declared = JsonTree.Int(meta.Get("nb_tracks"));
        var raw = JsonTree.Dicts(JsonTree.Dict(meta.Get("tracks")).Get("data"));
        // la risposta porta già i brani, ma non tutti quando sono tanti: allora si sfogliano le pagine
        if (raw.Count < (declared ?? 0) || (declared is null && raw.Count == 0))
            raw = await PagesAsync(Url($"/playlist/{id}/tracks", ("index", "0"), ("limit", pageSize.ToString(System.Globalization.CultureInfo.InvariantCulture))), cancellationToken).ConfigureAwait(false);
        var items = raw.Select(e => Track(e)).OfType<ImportedTrack>().ToList();
        return new ImportedCollection(
            name: JsonTree.Text(meta.Get("title")) ?? "Playlist",
            kind: JsonTree.Bool(meta.Get("is_loved_track")) == true ? CollectionKind.Liked : CollectionKind.Playlist,
            origin: ImportOrigin.DeezerApi,
            description: JsonTree.Text(meta.Get("description")),
            items: items,
            completeness: declared is int d && items.Count < d ? ImportCompleteness.Partial : ImportCompleteness.Complete,
            declaredCount: declared,
            sourceUrl: Urls.Parse($"https://www.deezer.com/playlist/{id}"),
            artworkUrl: Artwork(meta, "picture"));
    }

    /// <summary>Un album: la voce dell'album e, accanto, i suoi brani.</summary>
    public async Task<ImportedCollection> AlbumAsync(string id, CancellationToken cancellationToken = default)
    {
        id = Numeric(id);
        var meta = await ObjectAsync(Url($"/album/{id}"), cancellationToken).ConfigureAwait(false);
        var title = JsonTree.Text(meta.Get("title")) ?? "Album";
        var artist = JsonTree.Text(JsonTree.Dict(meta.Get("artist")).Get("name")) ?? "";
        var declared = JsonTree.Int(meta.Get("nb_tracks"));
        var raw = JsonTree.Dicts(JsonTree.Dict(meta.Get("tracks")).Get("data"));
        if (raw.Count < (declared ?? 0))
            raw = await PagesAsync(Url($"/album/{id}/tracks", ("index", "0"), ("limit", pageSize.ToString(System.Globalization.CultureInfo.InvariantCulture))), cancellationToken).ConfigureAwait(false);
        var link = Urls.Parse($"https://www.deezer.com/album/{id}");
        var entry = new ImportedAlbum(title, artist, declared, JsonTree.Text(meta.Get("release_date")), JsonTree.Text(meta.Get("upc")),
            SourceService: ImportService.Deezer, SourceId: id, SourceUrl: link);
        var items = raw.Select(e => Track(e, title)).OfType<ImportedTrack>().ToList();
        return new ImportedCollection(title, CollectionKind.Albums, ImportOrigin.DeezerApi, items: items, albums: [entry],
            completeness: declared is int d && items.Count < d ? ImportCompleteness.Partial : ImportCompleteness.Complete,
            declaredCount: declared, sourceUrl: link, artworkUrl: Artwork(meta, "cover"));
    }

    public async Task<ImportedCollection> ArtistAsync(string id, CancellationToken cancellationToken = default)
    {
        id = Numeric(id);
        var meta = await ObjectAsync(Url($"/artist/{id}"), cancellationToken).ConfigureAwait(false);
        var name = JsonTree.Text(meta.Get("name")) ?? throw new ImportException(new ImportError.ShapeChanged("artist without a name"));
        var link = Urls.Parse($"https://www.deezer.com/artist/{id}");
        var entry = new ImportedArtist(name, SourceService: ImportService.Deezer, SourceId: id, SourceUrl: link);
        return new ImportedCollection(name, CollectionKind.Artists, ImportOrigin.DeezerApi, artists: [entry], sourceUrl: link);
    }

    /// <summary>Un brano solo, con tutto quello che la scheda completa porta (codice ISRC e tutti gli artisti).</summary>
    public async Task<ImportedTrack> TrackAsync(string id, CancellationToken cancellationToken = default)
    {
        id = Numeric(id);
        var meta = await ObjectAsync(Url($"/track/{id}"), cancellationToken).ConfigureAwait(false);
        return Track(meta) ?? throw new ImportException(new ImportError.ShapeChanged("track without a title"));
    }

    /// <summary>Le playlist pubbliche di un profilo.</summary>
    public async Task<List<PlaylistSummary>> PlaylistsOfUserAsync(string id, CancellationToken cancellationToken = default)
    {
        id = Numeric(id);
        var raw = await PagesAsync(Url($"/user/{id}/playlists", ("index", "0"), ("limit", pageSize.ToString(System.Globalization.CultureInfo.InvariantCulture))), cancellationToken).ConfigureAwait(false);
        var summaries = new List<PlaylistSummary>();
        foreach (var entry in raw)
        {
            if (JsonTree.Id(entry.Get("id")) is not { } playlistId || JsonTree.Text(entry.Get("title")) is not { } title) continue;
            summaries.Add(new PlaylistSummary(playlistId, title, JsonTree.Int(entry.Get("nb_tracks")), JsonTree.Bool(entry.Get("is_loved_track")) == true,
                JsonTree.Text(JsonTree.Dict(entry.Get("creator")).Get("name")), Artwork(entry, "picture")));
        }
        return summaries;
    }

    /// <summary>Tutto quello che un profilo mostra in pubblico. Una playlist che non si legge diventa un avviso, non ferma le altre.</summary>
    public async Task<ImportBundle> UserAsync(string id, CancellationToken cancellationToken = default)
    {
        var bundle = new ImportBundle();
        foreach (var summary in await PlaylistsOfUserAsync(id, cancellationToken).ConfigureAwait(false))
        {
            try
            {
                var collection = await PlaylistAsync(summary.Id, cancellationToken).ConfigureAwait(false);
                bundle.Collections.Add(collection);
                if (collection.Completeness == ImportCompleteness.Partial)
                    bundle.Warnings.Add($"{collection.Name}: only {collection.Items.Count} of {collection.DeclaredCount ?? 0} tracks could be read.");
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception e)
            {
                bundle.Warnings.Add($"{summary.Title}: could not be read ({e.Message})");
            }
        }
        if (bundle.Collections.Count == 0 && bundle.Warnings.Count == 0) bundle.Warnings.Add("This profile shows no public playlists.");
        return bundle;
    }

    // MARK: Rete

    static Uri Url(string path, params (string Name, string? Value)[] query)
    {
        try { return Urls.Make(Base + path, query); }
        catch (ImportException) { throw new ImportException(new ImportError.InvalidId(path)); }
    }

    /// <summary>Una risposta, già aperta. Il servizio scrive gli errori dentro una risposta 200: vanno cercati lì.</summary>
    async Task<Dictionary<string, object?>> ObjectAsync(Uri url, CancellationToken cancellationToken)
    {
        var retried = false;
        while (true)
        {
            await pacer.WaitAsync(cancellationToken).ConfigureAwait(false);
            var response = await ImportHttp.GetAsync(http, url, identity, cancellationToken: cancellationToken).ConfigureAwait(false);
            if (!response.IsSuccess)
            {
                if (response.Status == 404) throw new ImportException(ImportError.NotFound);
                if (response.Status == 429) throw new ImportException(new ImportError.RateLimited(null));
                throw new ImportException(new ImportError.Http(response.Status, url.OriginalString));
            }
            if (JsonTree.Dict(JsonTree.Parse(response.Body)) is not { } dict)
                throw new ImportException(new ImportError.ShapeChanged("the answer is not a JSON object"));
            if (JsonTree.Dict(dict.Get("error")) is not { } failure) return dict;
            var code = JsonTree.Int(failure.Get("code"));
            // quota finita o servizio occupato: si aspetta e si riprova una volta sola
            if (code is 4 or 700 && !retried)
            {
                retried = true;
                await clock.Sleep(QuotaWait, cancellationToken).ConfigureAwait(false);
                continue;
            }
            throw new ImportException(code switch
            {
                4 => new ImportError.RateLimited(QuotaWait),
                800 => ImportError.NotFound,
                200 or 300 => ImportError.NotPublic,
                _ => new ImportError.ServiceError("Deezer", code, JsonTree.Text(failure.Get("message")) ?? "unknown error"),
            });
        }
    }

    /// <summary>Tutte le pagine di una lista, seguendo <c>next</c> finché c'è. Si segue solo se resta sullo stesso servizio.</summary>
    async Task<List<Dictionary<string, object?>>> PagesAsync(Uri first, CancellationToken cancellationToken)
    {
        var all = new List<Dictionary<string, object?>>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        Uri? next = first;
        while (next is not null && seen.Count < MaxPages && seen.Add(next.AbsoluteUri))
        {
            var page = await ObjectAsync(next, cancellationToken).ConfigureAwait(false);
            all.AddRange(JsonTree.Dicts(page.Get("data")));
            next = Urls.Parse(JsonTree.Text(page.Get("next"))) is { Scheme: "https", Host: Host } url ? url : null;
        }
        return all;
    }

    // MARK: Forme

    /// <summary>La figura grande di una playlist (<c>picture_xl</c>) o di un album (<c>cover_xl</c>), poi le più piccole.</summary>
    internal static Uri? Artwork(Dictionary<string, object?> entry, string field)
    {
        foreach (var size in new[] { "_xl", "_big", "_medium", "" })
            if (ImportArtwork.Checked(JsonTree.Text(entry.Get(field + size))) is { } url) return url;
        return null;
    }

    internal static string Numeric(string id)
    {
        var value = id.Trimmed();
        if (value.Length == 0 || value.Length > 20 || !value.All(char.IsAsciiDigit)) throw new ImportException(new ImportError.InvalidId(id));
        return value;
    }

    internal static ImportedTrack? Track(Dictionary<string, object?> entry, string? fallbackAlbum = null)
    {
        if (JsonTree.Id(entry.Get("id")) is not { } id || JsonTree.Text(entry.Get("title")) is not { } title) return null;
        // la scheda completa elenca tutti gli artisti; nelle liste c'è solo il principale
        var names = JsonTree.Dicts(entry.Get("contributors")).Select(c => JsonTree.Text(c.Get("name"))).OfType<string>().ToList();
        if (names.Count == 0 && JsonTree.Text(JsonTree.Dict(entry.Get("artist")).Get("name")) is { } main) names = [main];
        var added = JsonTree.Long(entry.Get("time_add")) is long seconds && seconds > 0 && seconds < 100_000_000_000 ? ImportDates.FromUnix(seconds) : null;
        return new ImportedTrack(title, artists: names) with
        {
            Album = JsonTree.Text(JsonTree.Dict(entry.Get("album")).Get("title")) ?? fallbackAlbum,
            DurationMs = JsonTree.Long(entry.Get("duration")) is long duration ? ImportText.PlausibleMs((double)duration * 1000) : null,
            Isrc = ImportText.Isrc(JsonTree.Text(entry.Get("isrc"))),
            AddedAt = added,
            SourceService = ImportService.Deezer,
            SourceId = id,
            SourceUrl = Urls.Parse($"https://www.deezer.com/track/{id}"),
        };
    }
}
