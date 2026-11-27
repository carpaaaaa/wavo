// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/YouTubeLibrary.swift.
namespace PlayerImport;

/// <summary>
/// L'accesso a Google per leggere la libreria di YouTube (e quindi di YouTube Music), con l'app che la persona ha
/// registrato lei: client OAuth di tipo «Desktop app», PKCE, ritorno su 127.0.0.1. Solo lettura (<c>youtube.readonly</c>).
/// Per i client desktop Google chiede anche il «client secret», che in un'app sul computer non è un segreto vero.
/// </summary>
public sealed record GoogleAuth(string ClientId, string ClientSecret, string RedirectUri)
{
    public const string ReadScope = "https://www.googleapis.com/auth/youtube.readonly";
    const string AuthorizeEndpoint = "https://accounts.google.com/o/oauth2/v2/auth";
    const string TokenEndpoint = "https://oauth2.googleapis.com/token";

    /// <summary>Un client ID di Google finisce sempre così.</summary>
    public static bool LooksLikeClientId(string text)
    {
        var value = text.Trimmed();
        return value.EndsWith(".apps.googleusercontent.com", StringComparison.Ordinal) && value.Length > 40 && !value.Contains(' ');
    }

    public SpotifyAuth.Request? MakeRequest(string? verifier = null, string? state = null)
    {
        verifier ??= Pkce.MakeVerifier();
        state ??= Pkce.MakeState();
        var query = SpotifyAuth.FormEncode([
            ("client_id", ClientId), ("redirect_uri", RedirectUri), ("response_type", "code"),
            ("scope", ReadScope), ("code_challenge", Pkce.Challenge(verifier)), ("code_challenge_method", "S256"),
            ("state", state), ("prompt", "select_account"),
        ]);
        return Urls.Parse(AuthorizeEndpoint + "?" + query) is { } url ? new SpotifyAuth.Request(url, verifier, state) : null;
    }

    /// <summary>Il codice nel ritorno: stessa forma di Spotify (<c>code</c>, <c>state</c>, <c>error</c>).</summary>
    public string Code(Uri callback, string expectedState) => new SpotifyAuth(ClientId, RedirectUri).Code(callback, expectedState);

    public async Task<SpotifyToken> ExchangeAsync(string code, string verifier, HttpClient http, ClientIdentity identity, DateTimeOffset? now = null,
        CancellationToken cancellationToken = default)
    {
        var url = Urls.Parse(TokenEndpoint) ?? throw new ImportException(new ImportError.OAuth("bad endpoint"));
        var form = SpotifyAuth.FormEncode([
            ("code", code), ("client_id", ClientId), ("client_secret", ClientSecret), ("redirect_uri", RedirectUri),
            ("grant_type", "authorization_code"), ("code_verifier", verifier),
        ]);
        var response = await ImportHttp.PostFormAsync(http, url, identity, form, cancellationToken).ConfigureAwait(false);
        return SpotifyAuth.ReadToken(response, null, now ?? DateTimeOffset.UtcNow, 86_400);
    }
}

/// <summary>
/// Chi legge la libreria di YouTube Music per l'importazione: con le API ufficiali (<see cref="YouTubeLibrary"/>) o dalla
/// pagina del sito con l'accesso del lettore (<see cref="YouTubeMusicWebLibrary"/>). L'importazione non sa quale dei due
/// ha davanti.
/// </summary>
public interface IYouTubeLibraryReading
{
    Task<YouTubeLibrary.Overview> OverviewAsync(CancellationToken cancellationToken = default);
    Task<ImportBundle> PlaylistAsync(YouTubeLibrary.PlaylistSummary summary, CancellationToken cancellationToken = default);
    Task<ImportBundle> LikesAsync(YouTubeLibrary.Overview overview, CancellationToken cancellationToken = default);
}

/// <summary>
/// La libreria di YouTube della persona dalle YouTube Data API v3 ufficiali: le sue playlist (anche quelle fatte in
/// YouTube Music, che sono playlist di YouTube) e i video che le piacciono (i «mi piace» di YouTube Music ci finiscono
/// dentro, insieme a quelli dei video normali). Si legge soltanto. Ogni pagina di cinquanta voci costa un'unità della
/// quota del progetto (diecimila al giorno, di serie).
/// </summary>
public sealed class YouTubeLibrary : IYouTubeLibraryReading
{
    public sealed record PlaylistSummary(string Id, string Title, string? Description = null, int? ItemCount = null, Uri? ArtworkUrl = null);

    /// <param name="LikesId">La playlist dei «mi piace» (di solito <c>LL</c>).</param>
    /// <param name="LikedCount">Quante voci ha la playlist dei «mi piace».</param>
    /// <param name="LikesTitle">Il nome della riga dei «mi piace»: «Liked videos» con le API, «Liked music» dalla pagina del sito.</param>
    public sealed record Overview(string? LikesId, int LikedCount, IReadOnlyList<PlaylistSummary> Playlists, string LikesTitle = "Liked videos")
    {
        public bool Equals(Overview? other) =>
            other is not null && LikesId == other.LikesId && LikedCount == other.LikedCount && Playlists.SequenceEqual(other.Playlists)
            && LikesTitle == other.LikesTitle;

        public override int GetHashCode() => HashCode.Combine(LikesId, LikedCount, Playlists.Count, LikesTitle);
    }

    const string Host = "www.googleapis.com";
    const string Base = "https://www.googleapis.com/youtube/v3";
    const int MaxPages = 400;

    readonly HttpClient http;
    readonly ClientIdentity identity;
    readonly ISpotifyTokenSource tokens;
    readonly RequestPacer pacer;

    public YouTubeLibrary(HttpClient http, ClientIdentity identity, ISpotifyTokenSource tokens, ImportClock? clock = null)
    {
        this.http = http; this.identity = identity; this.tokens = tokens;
        pacer = new RequestPacer(5, clock ?? ImportClock.SystemClock);
    }

    // MARK: Letture

    /// <summary>Le playlist e il conto dei «mi piace», senza leggere le voci.</summary>
    public async Task<Overview> OverviewAsync(CancellationToken cancellationToken = default)
    {
        var channels = await GetAsync(Url("/channels", [("part", "contentDetails"), ("mine", "true")]), cancellationToken).ConfigureAwait(false);
        var channel = JsonTree.Dicts(channels.Get("items")).FirstOrDefault();
        var likesId = JsonTree.Text(JsonTree.Dict(JsonTree.Dict(channel.Get("contentDetails")).Get("relatedPlaylists")).Get("likes"));
        var likedCount = 0;
        if (likesId is { Length: > 0 })
        {
            // la playlist dei «mi piace» può non rispondere (account senza canale, o tenuta privata dal servizio)
            try
            {
                var page = await GetAsync(Url("/playlistItems", [("part", "id"), ("playlistId", likesId), ("maxResults", "1")]), cancellationToken)
                    .ConfigureAwait(false);
                likedCount = JsonTree.Int(JsonTree.Dict(page.Get("pageInfo")).Get("totalResults")) ?? 0;
            }
            catch (ImportException e) when (e.Error is ImportError.NotFoundCase)
            {
                likedCount = 0;
            }
        }
        var entries = await PagedAsync("/playlists", [("part", "snippet,contentDetails"), ("mine", "true"), ("maxResults", "50")], cancellationToken)
            .ConfigureAwait(false);
        var playlists = new List<PlaylistSummary>();
        foreach (var entry in entries)
        {
            if (JsonTree.Text(entry.Get("id")) is not { } id || JsonTree.Dict(entry.Get("snippet")) is not { } snippet
                || JsonTree.Text(snippet.Get("title")) is not { } title) continue;
            playlists.Add(new PlaylistSummary(id, title, JsonTree.Text(snippet.Get("description"))?.Trimmed().NilIfEmpty(),
                JsonTree.Int(JsonTree.Dict(entry.Get("contentDetails")).Get("itemCount")), Artwork(snippet.Get("thumbnails"))));
        }
        return new Overview(likesId, likedCount, playlists);
    }

    public Task<ImportBundle> PlaylistAsync(PlaylistSummary summary, CancellationToken cancellationToken = default) =>
        CollectionAsync(summary.Id, summary.Title, CollectionKind.Playlist, summary.Description, summary.ItemCount, summary.ArtworkUrl, cancellationToken);

    public async Task<ImportBundle> LikesAsync(Overview overview, CancellationToken cancellationToken = default)
    {
        if (overview.LikesId is not { } id) return new ImportBundle();
        return await CollectionAsync(id, overview.LikesTitle, CollectionKind.Liked, null, overview.LikedCount, null, cancellationToken).ConfigureAwait(false);
    }

    async Task<ImportBundle> CollectionAsync(string id, string name, CollectionKind kind, string? description, int? declared, Uri? artwork,
        CancellationToken cancellationToken)
    {
        var entries = await PagedAsync("/playlistItems", [("part", "snippet"), ("playlistId", id), ("maxResults", "50")], cancellationToken).ConfigureAwait(false);
        var items = new List<ImportedTrack>();
        var hidden = 0;
        foreach (var entry in entries)
        {
            if (Track(entry) is { } track) items.Add(track);
            else hidden++;
        }
        var bundle = new ImportBundle();
        bundle.Collections.Add(new ImportedCollection(name, kind, ImportOrigin.YouTubeApi, description: description, items: items, declaredCount: declared,
            sourceUrl: Urls.Parse($"https://music.youtube.com/playlist?list={id}"), artworkUrl: artwork));
        if (hidden > 0)
            bundle.Warnings.Add(hidden == 1 ? $"{name}: 1 video is private or was removed, so it was left out."
                : $"{name}: {hidden} videos are private or were removed, so they were left out.");
        return bundle;
    }

    // MARK: Rete

    static Uri Url(string path, IEnumerable<(string Name, string? Value)> query) => Urls.Make(Base + path, query);

    async Task<Dictionary<string, object?>> GetAsync(Uri url, CancellationToken cancellationToken)
    {
        if (url.Scheme != "https" || url.Host != Host) throw new ImportException(new ImportError.ShapeChanged("a page link points outside the service"));
        bool force = false, refreshed = false;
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
                    if (refreshed) throw new ImportException(ImportError.Unauthorized);
                    refreshed = true; force = true;
                    break;
                case 403:
                    var failure = JsonTree.Dict(dict.Get("error"));
                    var reason = JsonTree.Text(JsonTree.Dicts(failure.Get("errors")).FirstOrDefault().Get("reason")) ?? "";
                    if (reason.Contains("quota", StringComparison.Ordinal) || reason == "rateLimitExceeded")
                        throw new ImportException(new ImportError.RateLimited(null));
                    if (reason is "accessNotConfigured" or "SERVICE_DISABLED")
                        throw new ImportException(new ImportError.Forbidden("Turn on YouTube Data API v3 in the Google Cloud project of your app."));
                    throw new ImportException(new ImportError.Forbidden(JsonTree.Text(failure.Get("message")) ?? "The account or the app is not allowed to read this."));
                case 404:
                    throw new ImportException(ImportError.NotFound);
                case 429:
                    throw new ImportException(new ImportError.RateLimited(null));
                default:
                    throw new ImportException(new ImportError.Http(response.Status, url.OriginalString));
            }
        }
    }

    /// <summary>Tutte le pagine, seguendo <c>nextPageToken</c>.</summary>
    async Task<List<Dictionary<string, object?>>> PagedAsync(string path, List<(string Name, string? Value)> query, CancellationToken cancellationToken)
    {
        var all = new List<Dictionary<string, object?>>();
        string? token = null;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        for (var page = 0; page < MaxPages; page++)
        {
            var items = token is null ? query : [.. query, ("pageToken", token)];
            var answer = await GetAsync(Url(path, items), cancellationToken).ConfigureAwait(false);
            all.AddRange(JsonTree.Dicts(answer.Get("items")));
            if (JsonTree.Text(answer.Get("nextPageToken")) is not { } next || !seen.Add(next)) break;
            token = next;
        }
        return all;
    }

    // MARK: Forme

    /// <summary>
    /// Una voce di playlist. Il canale di chi ha caricato il video (<c>videoOwnerChannelTitle</c>) è l'artista: i brani
    /// di YouTube Music stanno su canali «Artista - Topic». I video privati o tolti non hanno canale e restano fuori.
    /// </summary>
    internal static ImportedTrack? Track(Dictionary<string, object?> entry)
    {
        if (JsonTree.Dict(entry.Get("snippet")) is not { } snippet || JsonTree.Text(JsonTree.Dict(snippet.Get("resourceId")).Get("videoId")) is not { } id
            || JsonTree.Text(snippet.Get("videoOwnerChannelTitle")) is not { } owner
            || YouTubeTitles.Track(JsonTree.Text(snippet.Get("title")), owner) is not { } track) return null;
        return track with
        {
            SourceService = ImportService.YouTube,
            SourceId = id,
            SourceUrl = Urls.Parse($"https://music.youtube.com/watch?v={id}"),
            AddedAt = JsonTree.Text(snippet.Get("publishedAt")) is { } published ? ImportDates.Parse(published) : null,
        };
    }

    /// <summary>La miniatura più grande che c'è.</summary>
    internal static Uri? Artwork(object? thumbnails)
    {
        var all = JsonTree.Dict(thumbnails);
        foreach (var size in new[] { "maxres", "standard", "high", "medium", "default" })
            if (ImportArtwork.Checked(JsonTree.Text(JsonTree.Dict(all.Get(size)).Get("url"))) is { } url) return url;
        return null;
    }
}

/// <summary>Un permesso che non si rinnova: quello di Google senza accesso offline dura un'ora, e basta per un'importazione.</summary>
public sealed class FixedToken(SpotifyToken token) : ISpotifyTokenSource
{
    public Task<string> AccessTokenAsync(bool forceRefresh, CancellationToken cancellationToken = default)
    {
        if (forceRefresh || token.IsExpired()) throw new ImportException(ImportError.Unauthorized);
        return Task.FromResult(token.AccessToken);
    }
}
