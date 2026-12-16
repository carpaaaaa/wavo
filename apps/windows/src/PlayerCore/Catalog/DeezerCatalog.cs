// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Catalog/DeezerCatalog.swift.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Il catalogo pubblico di api.deezer.com: ricerca, album, artisti, classifiche, anteprime di trenta secondi.
///
/// Tre cose da sapere:
/// <list type="bullet">
/// <item>gli errori arrivano con stato 200, dentro <c>{"error": {...}}</c>: vanno cercati nel corpo;</item>
/// <item>l'errore 4 è «troppe richieste» (cinquanta ogni cinque secondi): si aspetta e si riprova una volta, e per non
/// arrivarci ci si tiene a otto al secondo;</item>
/// <item>le anteprime scadono dopo un quarto d'ora (<c>exp=</c> nell'indirizzo): un brano salvato ieri ne ha una morta,
/// e si rilegge con <see cref="RefreshAsync"/>.</item>
/// </list>
/// </summary>
public sealed class DeezerCatalog : CatalogProvider
{
    public const string Host = "https://api.deezer.com";
    public static readonly RateLimit RateLimit = RateLimit.PerSecond(8);

    public override string Id => "deezer";
    public override string IdPrefix => "dz";

    readonly IHttpClient http;
    readonly ClientIdentity identity;
    readonly Sleeper sleep;
    readonly double quotaWait;

    /// <param name="limiter">Il contatore delle richieste; chi ha più cataloghi sullo stesso servizio ne passa uno solo.</param>
    /// <param name="quotaWait">Quanto aspettare (in secondi) prima di riprovare dopo «troppe richieste».</param>
    public DeezerCatalog(IHttpClient http, ClientIdentity identity, HostRateLimiter? limiter = null, double quotaWait = 1.5, Sleeper? sleep = null)
    {
        this.sleep = sleep ?? Pause.Sleep;
        this.http = new PoliteHttpClient(http, limiter ?? new HostRateLimiter(), RateLimit, sleep: this.sleep);
        this.identity = identity;
        this.quotaWait = quotaWait;
    }

    // Domande

    public override async Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default)
    {
        var tracks = SearchTracksAsync(query, limit, cancellationToken);
        var albums = FetchAsync<DZList<DZAlbum>>("/search/album", cancellationToken, ("q", query), ("limit", Num(limit)));
        var artists = FetchAsync<DZList<DZArtist>>("/search/artist", cancellationToken, ("q", query), ("limit", Num(limit)));
        await Task.WhenAll(tracks, albums, artists).ConfigureAwait(false);
        return new SearchResults(await tracks.ConfigureAwait(false),
            (albums.Result.Data ?? []).Select(a => Album(a)).OfType<Album>().ToList(),
            (artists.Result.Data ?? []).Select(Artist).OfType<Artist>().ToList());
    }

    public override async Task<IReadOnlyList<Track>> SearchTracksAsync(string query, int limit, CancellationToken cancellationToken = default)
    {
        var list = await FetchAsync<DZList<DZTrack>>("/search", cancellationToken, ("q", query), ("limit", Num(limit))).ConfigureAwait(false);
        return Tracks(list);
    }

    public override async Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default)
    {
        var raw = await FetchAsync<DZAlbum>($"/album/{Number(id)}", cancellationToken).ConfigureAwait(false);
        return Album(raw, withTracks: true) ?? throw CatalogError.BadResponse;
    }

    public override async Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default)
    {
        var raw = await FetchAsync<DZArtist>($"/artist/{Number(id)}", cancellationToken).ConfigureAwait(false);
        return Artist(raw) ?? throw CatalogError.BadResponse;
    }

    public override async Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default) =>
        Tracks(await FetchAsync<DZList<DZTrack>>($"/artist/{Number(id)}/top", cancellationToken, ("limit", Num(limit))).ConfigureAwait(false));

    /// <summary>Gli album di un artista. L'elenco non ripete l'artista: <c>Artists</c> resta vuoto, chi chiede sa già di chi sono.</summary>
    public override async Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default)
    {
        var artistId = Number(id);
        var list = await FetchAsync<DZList<DZAlbum>>($"/artist/{artistId}/albums", cancellationToken, ("limit", "100")).ConfigureAwait(false);
        return (list.Data ?? []).Select(a => Album(a)).OfType<Album>().ToList();
    }

    public override async Task<IReadOnlyList<Artist>> RelatedArtistsAsync(string id, CancellationToken cancellationToken = default)
    {
        var list = await FetchAsync<DZList<DZArtist>>($"/artist/{Number(id)}/related", cancellationToken).ConfigureAwait(false);
        return (list.Data ?? []).Select(Artist).OfType<Artist>().ToList();
    }

    public override async Task<Track?> TrackByIsrcAsync(string isrc, CancellationToken cancellationToken = default)
    {
        var code = new string(isrc.ToUpperInvariant().Where(char.IsAsciiLetterOrDigit).ToArray());
        if (code.Length != 12) return null;
        try
        {
            return Track(await FetchAsync<DZTrack>($"/track/isrc:{code}", cancellationToken).ConfigureAwait(false));
        }
        catch (CatalogError e) when (e.Kind == CatalogErrorKind.NotFound)
        {
            return null;
        }
    }

    /// <summary>Il brano col suo identificativo, completo di codice ISRC. Nel Swift: <c>track(id:)</c>.</summary>
    public async Task<Track?> TrackByIdAsync(string id, CancellationToken cancellationToken = default)
    {
        try
        {
            return Track(await FetchAsync<DZTrack>($"/track/{Number(id)}", cancellationToken).ConfigureAwait(false));
        }
        catch (CatalogError e) when (e.Kind == CatalogErrorKind.NotFound)
        {
            return null;
        }
    }

    public override async Task<Charts> ChartsAsync(CancellationToken cancellationToken = default) =>
        ChartsOf(await FetchAsync<DZChart>("/chart", cancellationToken).ConfigureAwait(false));

    static Charts ChartsOf(DZChart raw) =>
        new(Tracks(raw.Tracks),
            (raw.Albums?.Data ?? []).Select(a => Album(a)).OfType<Album>().ToList(),
            (raw.Artists?.Data ?? []).Select(Artist).OfType<Artist>().ToList());

    public override async Task<IReadOnlyList<Genre>> GenresAsync(CancellationToken cancellationToken = default)
    {
        var list = await FetchAsync<DZList<DZGenre>>("/genre", cancellationToken).ConfigureAwait(false);
        // il genere 0 è «tutti»: non è un genere
        return (list.Data ?? []).Select(Genre).OfType<Genre>().Where(g => g.Id != 0).ToList();
    }

    public override async Task<Charts> GenreChartsAsync(int id, int limit, CancellationToken cancellationToken = default) =>
        ChartsOf(await FetchAsync<DZChart>($"/chart/{id.ToString(CultureInfo.InvariantCulture)}", cancellationToken,
            ("limit", Num(Math.Max(1, Math.Min(limit, 100))))).ConfigureAwait(false));

    public override async Task<IReadOnlyList<Genre>> GenresOfAlbumAsync(string id, CancellationToken cancellationToken = default)
    {
        var raw = await FetchAsync<DZAlbum>($"/album/{Number(id)}", cancellationToken).ConfigureAwait(false);
        return (raw.Genres?.Data ?? []).Select(Genre).OfType<Genre>().Where(g => g.Id > 0).ToList();
    }

    public override async Task<IReadOnlyList<Track>> ArtistRadioAsync(string id, int limit, CancellationToken cancellationToken = default) =>
        Tracks(await FetchAsync<DZList<DZTrack>>($"/artist/{Number(id)}/radio", cancellationToken,
            ("limit", Num(Math.Max(1, Math.Min(limit, 100))))).ConfigureAwait(false));

    public override async Task<IReadOnlyList<Track>> StationTracksAsync(int id, int limit, CancellationToken cancellationToken = default) =>
        Tracks(await FetchAsync<DZList<DZTrack>>($"/radio/{id}/tracks", cancellationToken,
            ("limit", Num(Math.Max(1, Math.Min(limit, 100))))).ConfigureAwait(false));

    public override async Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default)
    {
        var reference = track.Refs.TryGetValue(Id, out var r) ? r : (track.Key.StartsWith("dz:", StringComparison.Ordinal) ? track.Key[3..] : null);
        if (reference is not null && await TrackByIdAsync(reference, cancellationToken).ConfigureAwait(false) is { } fresh) return fresh;
        if (track.Isrc is { } isrc) return await TrackByIsrcAsync(isrc, cancellationToken).ConfigureAwait(false);
        return null;
    }

    // Rete

    static string Num(int n) => n.ToString(CultureInfo.InvariantCulture);

    /// <summary>L'identificativo come numero: va in un percorso, quindi niente che non sia una cifra.</summary>
    string Number(string id)
    {
        var raw = Bare(id);
        return Text.IsAsciiDigits(raw) ? raw : throw CatalogError.NotFound;
    }

    async Task<T> FetchAsync<T>(string path, CancellationToken ct, params (string, string?)[] query)
    {
        var url = Web.Url(Host + path, query) ?? throw HttpError.BadUrl;
        var attempt = 0;
        while (true)
        {
            var response = await http.GetAsync(url, identity, cancellationToken: ct).ConfigureAwait(false);
            if (response.StatusCode is < 200 or >= 300) throw HttpError.Status(response.StatusCode);
            if (HttpClientExtensions.TryDecode<DZEnvelope>(response.Data)?.Error is { } error)
            {
                if (error.Code == 4 && attempt == 0)
                {
                    attempt++;
                    await sleep(quotaWait + Random.Shared.NextDouble() * 0.5, ct).ConfigureAwait(false);
                    continue;
                }
                throw error.Code switch
                {
                    4 => CatalogError.Quota,
                    800 => CatalogError.NotFound,
                    _ => CatalogError.Provider(error.Code ?? 0, error.Message ?? ""),
                };
            }
            try { return HttpClientExtensions.Decode<T>(response.Data); }
            catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException) { throw CatalogError.BadResponse; }
        }
    }

    // Dalle risposte ai modelli

    internal sealed class DZEnvelope
    {
        [JsonPropertyName("error")] public DZError? Error { get; set; }
    }

    internal sealed class DZError
    {
        [JsonPropertyName("type")] public string? Type { get; set; }
        [JsonPropertyName("message")] public string? Message { get; set; }
        [JsonPropertyName("code")] public int? Code { get; set; }
    }

    internal sealed class DZList<T>
    {
        [JsonPropertyName("data")] public List<T>? Data { get; set; }
        [JsonPropertyName("total")] public int? Total { get; set; }
    }

    internal sealed class DZArtist
    {
        [JsonPropertyName("id")] public Loose? Id { get; set; }
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("picture")] public string? Picture { get; set; }
        [JsonPropertyName("picture_medium")] public string? PictureMedium { get; set; }
        [JsonPropertyName("picture_big")] public string? PictureBig { get; set; }
        [JsonPropertyName("picture_xl")] public string? PictureXl { get; set; }
        [JsonPropertyName("nb_fan")] public int? NbFan { get; set; }
    }

    internal sealed class DZAlbum
    {
        [JsonPropertyName("id")] public Loose? Id { get; set; }
        [JsonPropertyName("title")] public string? Title { get; set; }
        [JsonPropertyName("cover")] public string? Cover { get; set; }
        [JsonPropertyName("cover_medium")] public string? CoverMedium { get; set; }
        [JsonPropertyName("cover_big")] public string? CoverBig { get; set; }
        [JsonPropertyName("cover_xl")] public string? CoverXl { get; set; }
        [JsonPropertyName("nb_tracks")] public int? NbTracks { get; set; }
        [JsonPropertyName("release_date")] public string? ReleaseDate { get; set; }
        [JsonPropertyName("record_type")] public string? RecordType { get; set; }
        [JsonPropertyName("artist")] public DZArtist? Artist { get; set; }
        [JsonPropertyName("contributors")] public List<DZArtist>? Contributors { get; set; }
        [JsonPropertyName("tracks")] public DZList<DZTrack>? Tracks { get; set; }
        /// <summary>Solo nella risposta di un album intero, non nelle liste.</summary>
        [JsonPropertyName("genres")] public DZList<DZGenre>? Genres { get; set; }
    }

    internal sealed class DZGenre
    {
        [JsonPropertyName("id")] public Loose? Id { get; set; }
        [JsonPropertyName("name")] public string? Name { get; set; }
    }

    internal sealed class DZTrack
    {
        [JsonPropertyName("id")] public Loose? Id { get; set; }
        [JsonPropertyName("title")] public string? Title { get; set; }
        [JsonPropertyName("isrc")] public string? Isrc { get; set; }
        [JsonPropertyName("duration")] public Loose? Duration { get; set; }
        [JsonPropertyName("explicit_lyrics")] public bool? ExplicitLyrics { get; set; }
        [JsonPropertyName("preview")] public string? Preview { get; set; }
        [JsonPropertyName("artist")] public DZArtist? Artist { get; set; }
        [JsonPropertyName("contributors")] public List<DZArtist>? Contributors { get; set; }
        [JsonPropertyName("album")] public DZAlbum? Album { get; set; }
    }

    internal sealed class DZChart
    {
        [JsonPropertyName("tracks")] public DZList<DZTrack>? Tracks { get; set; }
        [JsonPropertyName("albums")] public DZList<DZAlbum>? Albums { get; set; }
        [JsonPropertyName("artists")] public DZList<DZArtist>? Artists { get; set; }
    }

    /// <summary>Un indirizzo, se la stringa ne contiene uno.</summary>
    static Uri? Link(params string?[] candidates)
    {
        foreach (var candidate in candidates)
            if (candidate is { Length: > 0 } && Uri.TryCreate(candidate, UriKind.Absolute, out var url)) return url;
        return null;
    }

    static List<ArtistRef> Refs(IEnumerable<DZArtist?> artists) =>
        artists.Where(a => a?.Name is { Length: > 0 }).Select(a => new ArtistRef(a!.Name!, a.Id is { } id ? $"dz:{id.String}" : null)).ToList();

    static List<Track> Tracks(DZList<DZTrack>? list) => (list?.Data ?? []).Select(t => Track(t)).OfType<Track>().ToList();

    internal static Track? Track(DZTrack t, DZAlbum? parent = null)
    {
        if (t.Id is not { } idValue || t.Title is not { Length: > 0 } title) return null;
        var id = idValue.String;
        // i brani dentro un album non sempre ripetono l'album: allora vale quello che li contiene
        var album = t.Album ?? parent;
        var contributors = Refs(t.Contributors ?? []);
        var artists = contributors.Count == 0 ? Refs([t.Artist]) : contributors;
        int? durationMs = t.Duration?.Int is int seconds ? seconds * 1000 : null;
        var isrc = t.Isrc is { Length: > 0 } code ? code : null;
        return new Track
        {
            Key = TrackKey.Best(isrc, ("dz", id), title, artists.Count > 0 ? artists[0].Name : "", durationMs),
            Title = title,
            Artists = artists,
            Album = album?.Title is { } albumTitle ? new AlbumRef(albumTitle, album.Id is { } albumId ? $"dz:{albumId.String}" : null) : null,
            DurationMs = durationMs,
            Isrc = isrc,
            Artwork = Link(album?.CoverXl, album?.CoverBig, album?.CoverMedium, album?.Cover,
                parent?.CoverXl, parent?.CoverBig, parent?.CoverMedium, parent?.Cover),
            Explicit = t.ExplicitLyrics,
            Refs = new Dictionary<string, string> { ["deezer"] = id },
            Preview = Link(t.Preview),
        };
    }

    internal static Album? Album(DZAlbum a, bool withTracks = false)
    {
        if (a.Id is not { } idValue || a.Title is not { } title) return null;
        var id = idValue.String;
        var contributors = Refs(a.Contributors ?? []);
        return new Album
        {
            Id = $"dz:{id}",
            Title = title,
            Artists = contributors.Count == 0 ? Refs([a.Artist]) : contributors,
            Artwork = Link(a.CoverXl, a.CoverBig, a.CoverMedium, a.Cover),
            Year = Year(a.ReleaseDate),
            TrackCount = a.NbTracks,
            Kind = Kind(a.RecordType),
            Tracks = withTracks ? (a.Tracks?.Data ?? []).Select(t => Track(t, a)).OfType<Track>().ToList() : null,
            Refs = new Dictionary<string, string> { ["deezer"] = id },
        };
    }

    /// <summary>L'anno dalle prime quattro cifre della data.</summary>
    internal static int? Year(string? date) => date is null ? null : (int?)Text.Int(date.Length > 4 ? date[..4] : date);

    /// <summary>Il tipo dell'album coi nomi che usa il resto del lettore: qui le raccolte si chiamano «compile».</summary>
    internal static string? Kind(string? recordType) => recordType == "compile" ? "compilation" : recordType;

    internal static Genre? Genre(DZGenre g) =>
        g.Id?.Int is int id && g.Name is { Length: > 0 } name ? new Genre(id, name) : null;

    internal static Artist? Artist(DZArtist a)
    {
        if (a.Id is not { } idValue || a.Name is not { } name) return null;
        var id = idValue.String;
        return new Artist
        {
            Id = $"dz:{id}", Name = name, Image = Link(a.PictureXl, a.PictureBig, a.PictureMedium, a.Picture), Fans = a.NbFan,
            Refs = new Dictionary<string, string> { ["deezer"] = id },
        };
    }
}
