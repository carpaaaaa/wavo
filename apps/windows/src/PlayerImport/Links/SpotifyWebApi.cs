// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/SpotifyWebAPI.swift.
namespace PlayerImport;

/// <summary>
/// Chi legge la libreria di Spotify per l'importazione: con le API pubbliche (<see cref="SpotifyWebApi"/>, app
/// registrata) o dalla pagina del lettore web con l'accesso fatto lì (<see cref="SpotifyWebLibrary"/>). L'importazione
/// non sa quale ha davanti.
/// </summary>
public interface ISpotifyLibraryReading
{
    Task<SpotifyWebApi.Overview> OverviewAsync(CancellationToken cancellationToken = default);
    Task<ImportBundle> PlaylistAsync(SpotifyWebApi.PlaylistSummary summary, CancellationToken cancellationToken = default);
    Task<ImportBundle> LikedSongsAsync(CancellationToken cancellationToken = default);
    Task<ImportBundle> SavedAlbumsAsync(CancellationToken cancellationToken = default);
    Task<ImportBundle> FollowedArtistsAsync(CancellationToken cancellationToken = default);
}

/// <summary>
/// Le API ufficiali di Spotify, col permesso che la persona ha dato alla propria app: playlist, brani e album salvati,
/// artisti seguiti. Si legge soltanto.
/// </summary>
public sealed class SpotifyWebApi : ISpotifyLibraryReading
{
    /// <summary>Una playlist nell'elenco, prima di leggerne i brani.</summary>
    /// <param name="ArtworkUrl">La copertina più grande che il servizio dà.</param>
    public sealed record PlaylistSummary(string Id, string Name, string? Description = null, string? Owner = null, int? TrackCount = null,
        bool IsCollaborative = false, Uri? ArtworkUrl = null)
    {
        /// <summary>L'identificativo di chi l'ha fatta.</summary>
        public string? OwnerId { get; init; }
    }

    /// <summary>
    /// Quello che c'è nella libreria, senza leggere i brani: i totali di preferiti, album e artisti e l'elenco delle
    /// playlist con copertina e numero di brani. Poi si leggono solo le raccolte scelte.
    /// </summary>
    /// <param name="UserId">Chi ha dato il permesso.</param>
    /// <param name="ReadsEveryPlaylist">Si leggono i brani di tutte le playlist, anche di quelle seguite (accesso dalla pagina di Spotify).</param>
    public sealed record Overview(int LikedCount, IReadOnlyList<PlaylistSummary> Playlists, int AlbumCount, int ArtistCount, string? UserId = null,
        bool ReadsEveryPlaylist = false)
    {
        /// <summary>
        /// Dal 2026 un'app in modalità sviluppo legge i brani solo delle playlist fatte dalla persona o a più mani: di
        /// quelle seguite dà solo il nome. Per quelle serve l'export dei dati. Con l'accesso dalla pagina si legge tutto.
        /// </summary>
        public bool CanReadTracks(PlaylistSummary playlist) =>
            ReadsEveryPlaylist || playlist.IsCollaborative || playlist.OwnerId is null || playlist.OwnerId == UserId;

        public bool Equals(Overview? other) =>
            other is not null && LikedCount == other.LikedCount && Playlists.SequenceEqual(other.Playlists) && AlbumCount == other.AlbumCount &&
            ArtistCount == other.ArtistCount && UserId == other.UserId && ReadsEveryPlaylist == other.ReadsEveryPlaylist;

        public override int GetHashCode() => HashCode.Combine(LikedCount, Playlists.Count, AlbumCount, ArtistCount, UserId);
    }

    const string Host = "api.spotify.com";
    const string Base = "https://api.spotify.com/v1";
    const int PageSize = 50;
    /// <summary>Oltre questa attesa non si resta appesi: si dice alla persona di riprovare più tardi.</summary>
    const double MaxRetryAfter = 120;
    const int MaxPages = 2000;

    readonly HttpClient http;
    readonly ClientIdentity identity;
    readonly ISpotifyTokenSource tokens;
    readonly ImportClock clock;
    readonly RequestPacer pacer;
    /// <summary>Vero quando l'indirizzo nuovo dei brani di una playlist non esiste e si usa quello di prima.</summary>
    volatile bool usesOlderItemsPath;
    /// <summary>Vero con l'accesso fatto nella pagina di Spotify dentro l'app: lì si leggono anche le playlist seguite.</summary>
    readonly bool readsEveryPlaylist;

    public SpotifyWebApi(HttpClient http, ClientIdentity identity, ISpotifyTokenSource tokens, ImportClock? clock = null, bool readsEveryPlaylist = false)
    {
        this.http = http; this.identity = identity; this.tokens = tokens; this.clock = clock ?? ImportClock.SystemClock;
        this.readsEveryPlaylist = readsEveryPlaylist;
        pacer = new RequestPacer(5, this.clock);
    }

    // MARK: Letture

    /// <summary>Le playlist della persona: le sue e quelle che segue.</summary>
    public async Task<List<PlaylistSummary>> PlaylistsAsync(CancellationToken cancellationToken = default) =>
        (await PagedAsync(Url($"/me/playlists?limit={PageSize}&offset=0"), null, cancellationToken).ConfigureAwait(false))
        .Select(Summary).OfType<PlaylistSummary>().ToList();

    public async Task<ImportBundle> PlaylistAsync(PlaylistSummary summary, CancellationToken cancellationToken = default)
    {
        var id = Checked(summary.Id);
        var (items, episodes) = Tracks(await PlaylistEntriesAsync(id, cancellationToken).ConfigureAwait(false));
        var bundle = new ImportBundle();
        bundle.Collections.Add(new ImportedCollection(summary.Name, CollectionKind.Playlist, ImportOrigin.SpotifyApi, description: summary.Description,
            items: items, declaredCount: summary.TrackCount, sourceUrl: Urls.Parse($"https://open.spotify.com/playlist/{id}"), artworkUrl: summary.ArtworkUrl));
        if (episodes > 0) bundle.Warnings.Add($"{summary.Name}: {episodes} entries that are not songs (episodes or removed items) were skipped.");
        return bundle;
    }

    /// <summary>Una playlist dal suo identificativo, per esempio quello di un link.</summary>
    public async Task<ImportBundle> PlaylistAsync(string id, CancellationToken cancellationToken = default)
    {
        id = Checked(id);
        var meta = await GetAsync(Url($"/playlists/{id}?fields=id,name,description,collaborative,owner(display_name),images"), cancellationToken).ConfigureAwait(false);
        return await PlaylistAsync(Summary(meta) ?? new PlaylistSummary(id, "Playlist"), cancellationToken).ConfigureAwait(false);
    }

    public async Task<ImportBundle> LikedSongsAsync(CancellationToken cancellationToken = default)
    {
        var (items, episodes) = Tracks(await PagedAsync(Url($"/me/tracks?limit={PageSize}&offset=0"), null, cancellationToken).ConfigureAwait(false));
        var bundle = new ImportBundle();
        if (items.Count > 0) bundle.Collections.Add(new ImportedCollection("Liked Songs", CollectionKind.Liked, ImportOrigin.SpotifyApi, items: items));
        if (episodes > 0) bundle.Warnings.Add($"Liked Songs: {episodes} entries that are not songs were skipped.");
        return bundle;
    }

    public async Task<ImportBundle> SavedAlbumsAsync(CancellationToken cancellationToken = default)
    {
        var albums = (await PagedAsync(Url($"/me/albums?limit={PageSize}&offset=0"), null, cancellationToken).ConfigureAwait(false))
            .Select(Album).OfType<ImportedAlbum>().ToList();
        if (albums.Count == 0) return new ImportBundle();
        return new ImportBundle([new ImportedCollection("Saved Albums", CollectionKind.Albums, ImportOrigin.SpotifyApi, albums: albums)]);
    }

    public async Task<ImportBundle> FollowedArtistsAsync(CancellationToken cancellationToken = default)
    {
        var entries = await PagedAsync(Url($"/me/following?type=artist&limit={PageSize}"), "artists", cancellationToken).ConfigureAwait(false);
        var artists = new List<ImportedArtist>();
        foreach (var entry in entries)
        {
            if (JsonTree.Text(entry.Get("name")) is not { } name) continue;
            var id = JsonTree.Text(entry.Get("id"));
            artists.Add(new ImportedArtist(name, SourceService: id is null ? null : ImportService.Spotify, SourceId: id,
                SourceUrl: id is null ? null : Urls.Parse($"https://open.spotify.com/artist/{id}")));
        }
        if (artists.Count == 0) return new ImportBundle();
        return new ImportBundle([new ImportedCollection("Followed Artists", CollectionKind.Artists, ImportOrigin.SpotifyApi, artists: artists)]);
    }

    public async Task<Overview> OverviewAsync(CancellationToken cancellationToken = default)
    {
        var me = JsonTree.Text((await GetAsync(Url("/me"), cancellationToken).ConfigureAwait(false)).Get("id"));
        var liked = JsonTree.Int((await GetAsync(Url("/me/tracks?limit=1&offset=0"), cancellationToken).ConfigureAwait(false)).Get("total")) ?? 0;
        var playlists = await PlaylistsAsync(cancellationToken).ConfigureAwait(false);
        var albums = JsonTree.Int((await GetAsync(Url("/me/albums?limit=1&offset=0"), cancellationToken).ConfigureAwait(false)).Get("total")) ?? 0;
        var following = await GetAsync(Url("/me/following?type=artist&limit=1"), cancellationToken).ConfigureAwait(false);
        var artists = JsonTree.Int(JsonTree.Dict(following.Get("artists")).Get("total")) ?? 0;
        return new Overview(liked, playlists, albums, artists, me, readsEveryPlaylist);
    }

    /// <summary>Tutta la libreria. Un pezzo che non si legge diventa un avviso e non ferma gli altri; il permesso scaduto invece ferma tutto.</summary>
    public async Task<ImportBundle> LibraryAsync(IReadOnlySet<CollectionKind>? kinds = null, CancellationToken cancellationToken = default)
    {
        kinds ??= Enum.GetValues<CollectionKind>().ToHashSet();
        var bundle = new ImportBundle();
        if (kinds.Contains(CollectionKind.Liked)) bundle.Append(await SoftlyAsync("Liked Songs", () => LikedSongsAsync(cancellationToken)).ConfigureAwait(false));
        if (kinds.Contains(CollectionKind.Playlist))
            foreach (var summary in await PlaylistsAsync(cancellationToken).ConfigureAwait(false))
                bundle.Append(await SoftlyAsync(summary.Name, () => PlaylistAsync(summary, cancellationToken)).ConfigureAwait(false));
        if (kinds.Contains(CollectionKind.Albums)) bundle.Append(await SoftlyAsync("Saved Albums", () => SavedAlbumsAsync(cancellationToken)).ConfigureAwait(false));
        if (kinds.Contains(CollectionKind.Artists))
            bundle.Append(await SoftlyAsync("Followed Artists", () => FollowedArtistsAsync(cancellationToken)).ConfigureAwait(false));
        return bundle;
    }

    static async Task<ImportBundle> SoftlyAsync(string name, Func<Task<ImportBundle>> work)
    {
        try
        {
            return await work().ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (ImportException e) when (e.Error is ImportError.UnauthorizedCase)
        {
            throw;
        }
        catch (Exception e)
        {
            return new ImportBundle(warnings: [$"{name}: could not be read ({e.Message})"]);
        }
    }

    // MARK: Rete

    static Uri Url(string path) => Urls.Parse(Base + path) ?? throw new ImportException(new ImportError.InvalidId(path));

    /// <summary>Una risposta aperta. Il permesso parte solo verso il servizio: un indirizzo che porta altrove non si segue.</summary>
    async Task<Dictionary<string, object?>> GetAsync(Uri url, CancellationToken cancellationToken)
    {
        if (url.Scheme != "https" || url.Host != Host) throw new ImportException(new ImportError.ShapeChanged("a page link points outside the service"));
        bool refreshed = false, force = false;
        var waits = 0;
        while (true)
        {
            await pacer.WaitAsync(cancellationToken).ConfigureAwait(false);
            var token = await tokens.AccessTokenAsync(force, cancellationToken).ConfigureAwait(false);
            force = false;
            var response = await ImportHttp.GetAsync(http, url, identity, headers: new Dictionary<string, string> { ["Authorization"] = $"Bearer {token}" },
                cancellationToken: cancellationToken).ConfigureAwait(false);
            var dict = JsonTree.Dict(JsonTree.Parse(response.Body));
            switch (response.Status)
            {
                case >= 200 and < 300:
                    return dict ?? throw new ImportException(new ImportError.ShapeChanged("the answer is not a JSON object"));
                case 401:
                    // il permesso è scaduto a metà: si rinnova una volta
                    if (refreshed) throw new ImportException(ImportError.Unauthorized);
                    refreshed = true; force = true;
                    break;
                case 403:
                    throw new ImportException(new ImportError.Forbidden(JsonTree.Text(JsonTree.Dict(dict.Get("error")).Get("message"))
                        ?? "The account or the app is not allowed to read this."));
                case 404:
                    throw new ImportException(ImportError.NotFound);
                case 429:
                    // il servizio dice quanti secondi aspettare
                    var wait = response.RetryAfter ?? 2;
                    if (waits >= 3 || wait > MaxRetryAfter) throw new ImportException(new ImportError.RateLimited(wait));
                    waits++;
                    await clock.Sleep(Math.Max(wait, 0), cancellationToken).ConfigureAwait(false);
                    break;
                default:
                    throw new ImportException(new ImportError.Http(response.Status, url.OriginalString));
            }
        }
    }

    /// <summary>Tutte le pagine di una lista, seguendo <c>next</c>.</summary>
    async Task<List<Dictionary<string, object?>>> PagedAsync(Uri first, string? container, CancellationToken cancellationToken)
    {
        var all = new List<Dictionary<string, object?>>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        Uri? next = first;
        while (next is not null && seen.Count < MaxPages && seen.Add(next.AbsoluteUri))
        {
            var page = await GetAsync(next, cancellationToken).ConfigureAwait(false);
            if (container is not null) page = JsonTree.Dict(page.Get(container)) ?? [];
            all.AddRange(JsonTree.Dicts(page.Get("items")));
            next = Urls.Parse(JsonTree.Text(page.Get("next")));
        }
        return all;
    }

    /// <summary>I brani di una playlist. L'indirizzo è cambiato da <c>/tracks</c> a <c>/items</c>: si prova il nuovo, e se non c'è, il vecchio.</summary>
    async Task<List<Dictionary<string, object?>>> PlaylistEntriesAsync(string id, CancellationToken cancellationToken)
    {
        var query = $"?limit={PageSize}&offset=0";
        if (!usesOlderItemsPath)
        {
            try
            {
                return await PagedAsync(Url($"/playlists/{id}/items" + query), null, cancellationToken).ConfigureAwait(false);
            }
            catch (ImportException e) when (e.Error is ImportError.NotFoundCase)
            {
                var entries = await PagedAsync(Url($"/playlists/{id}/tracks" + query), null, cancellationToken).ConfigureAwait(false);
                usesOlderItemsPath = true;
                return entries;
            }
        }
        return await PagedAsync(Url($"/playlists/{id}/tracks" + query), null, cancellationToken).ConfigureAwait(false);
    }

    // MARK: Forme

    internal static string Checked(string id)
    {
        var value = id.Trimmed();
        if (value.Length == 0 || value.Length > 64 || !value.All(c => c.IsAsciiLetterOrDigit())) throw new ImportException(new ImportError.InvalidId(id));
        return value;
    }

    internal static PlaylistSummary? Summary(Dictionary<string, object?> entry)
    {
        if (JsonTree.Text(entry.Get("id")) is not { } id || JsonTree.Text(entry.Get("name")) is not { } name) return null;
        // il conteggio sta sotto «items» nella forma nuova e sotto «tracks» in quella di prima
        var count = JsonTree.Int(JsonTree.Dict(entry.Get("items")).Get("total")) ?? JsonTree.Int(JsonTree.Dict(entry.Get("tracks")).Get("total"));
        var owner = JsonTree.Dict(entry.Get("owner"));
        return new PlaylistSummary(id, name, JsonTree.Text(entry.Get("description")), JsonTree.Text(owner.Get("display_name")), count,
            JsonTree.Bool(entry.Get("collaborative")) == true, Artwork(entry.Get("images"))) { OwnerId = JsonTree.Text(owner.Get("id")) };
    }

    /// <summary>La prima figura di un elenco <c>images</c> (il servizio mette la più grande per prima).</summary>
    internal static Uri? Artwork(object? images) =>
        JsonTree.Dicts(images).Select(i => ImportArtwork.Checked(JsonTree.Text(i.Get("url")))).FirstOrDefault(u => u is not null);

    /// <summary>I brani di una lista di voci, e quante non erano canzoni.</summary>
    internal static (List<ImportedTrack> Items, int Skipped) Tracks(List<Dictionary<string, object?>> entries)
    {
        var items = new List<ImportedTrack>();
        var skipped = 0;
        foreach (var entry in entries)
        {
            if (Track(entry) is { } track) items.Add(track);
            else skipped++;
        }
        return (items, skipped);
    }

    /// <summary>Una voce di playlist o di libreria. Il brano sta sotto <c>item</c> nella forma nuova e sotto <c>track</c> in quella di prima.</summary>
    internal static ImportedTrack? Track(Dictionary<string, object?> entry)
    {
        if ((JsonTree.Dict(entry.Get("item")) ?? JsonTree.Dict(entry.Get("track"))) is not { } raw || (JsonTree.Text(raw.Get("type")) ?? "track") != "track"
            || JsonTree.Text(raw.Get("name")) is not { } title) return null;
        var names = JsonTree.Dicts(raw.Get("artists")).Select(a => JsonTree.Text(a.Get("name"))).OfType<string>();
        var track = new ImportedTrack(title, artists: names) with
        {
            Album = JsonTree.Text(JsonTree.Dict(raw.Get("album")).Get("name")),
            DurationMs = ImportText.PlausibleMs(JsonTree.Long(raw.Get("duration_ms"))),
            // il codice ISRC c'è solo se il servizio lo concede all'app: quando manca resta l'identificativo
            Isrc = ImportText.Isrc(JsonTree.Text(JsonTree.Dict(raw.Get("external_ids")).Get("isrc"))),
            AddedAt = JsonTree.Text(entry.Get("added_at")) is { } added ? ImportDates.Parse(added) : null,
        };
        // un file locale messo in playlist non ha identificativo
        if (JsonTree.Text(raw.Get("id")) is { } id && JsonTree.Bool(raw.Get("is_local")) != true)
            track = track with { SourceService = ImportService.Spotify, SourceId = id, SourceUrl = Urls.Parse($"https://open.spotify.com/track/{id}") };
        return track;
    }

    internal static ImportedAlbum? Album(Dictionary<string, object?> entry)
    {
        if ((JsonTree.Dict(entry.Get("album")) ?? JsonTree.Dict(entry.Get("item"))) is not { } raw || JsonTree.Text(raw.Get("name")) is not { } title) return null;
        var id = JsonTree.Text(raw.Get("id"));
        return new ImportedAlbum(title, string.Join(", ", JsonTree.Dicts(raw.Get("artists")).Select(a => JsonTree.Text(a.Get("name"))).OfType<string>()),
            JsonTree.Int(raw.Get("total_tracks")), JsonTree.Text(raw.Get("release_date")), JsonTree.Text(JsonTree.Dict(raw.Get("external_ids")).Get("upc")),
            JsonTree.Text(entry.Get("added_at")) is { } added ? ImportDates.Parse(added) : null,
            id is null ? null : ImportService.Spotify, id, id is null ? null : Urls.Parse($"https://open.spotify.com/album/{id}"));
    }
}
