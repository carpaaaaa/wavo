// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Catalog/ITunesCatalog.swift.
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Il catalogo pubblico di itunes.apple.com: ricerca e schede (<c>/search</c>, <c>/lookup</c>), con anteprime che non
/// scadono. Non ha i codici ISRC, né classifiche, né artisti vicini, né le foto degli artisti. Tollera poche richieste:
/// ci si tiene a quindici al minuto.
/// </summary>
public sealed class ITunesCatalog : CatalogProvider
{
    public const string Host = "https://itunes.apple.com";
    public static readonly RateLimit RateLimit = RateLimit.PerMinute(15);

    public override string Id => "itunes";
    public override string IdPrefix => "it";

    readonly IHttpClient http;
    readonly ClientIdentity identity;
    readonly string country;

    /// <param name="country">Il negozio in cui cercare, con la sigla di due lettere del paese.</param>
    public ITunesCatalog(IHttpClient http, ClientIdentity identity, string country = "US", HostRateLimiter? limiter = null, Sleeper? sleep = null)
    {
        this.http = new PoliteHttpClient(http, limiter ?? new HostRateLimiter(), RateLimit, sleep: sleep ?? Pause.Sleep);
        this.identity = identity;
        this.country = country;
    }

    // Domande

    public override async Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default)
    {
        var songs = FindAsync(query, "song", limit, cancellationToken);
        var albums = FindAsync(query, "album", limit, cancellationToken);
        var artists = FindAsync(query, "musicArtist", limit, cancellationToken);
        await Task.WhenAll(songs, albums, artists).ConfigureAwait(false);
        return new SearchResults(songs.Result.Select(Track).OfType<Track>().ToList(),
            albums.Result.Select(i => Album(i)).OfType<Album>().ToList(),
            artists.Result.Select(Artist).OfType<Artist>().ToList());
    }

    public override async Task<IReadOnlyList<Track>> SearchTracksAsync(string query, int limit, CancellationToken cancellationToken = default) =>
        (await FindAsync(query, "song", limit, cancellationToken).ConfigureAwait(false)).Select(Track).OfType<Track>().ToList();

    public override async Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default)
    {
        var items = await LookupAsync(id, "song", 200, cancellationToken).ConfigureAwait(false);
        var head = items.FirstOrDefault(i => i.WrapperType == "collection") ?? throw CatalogError.NotFound;
        var songs = items.Where(i => i.WrapperType == "track" && (i.Kind ?? "song") == "song")
            .OrderBy(i => i.DiscNumber ?? 1).ThenBy(i => i.TrackNumber ?? 0);
        return Album(head, songs.Select(Track).OfType<Track>().ToList()) ?? throw CatalogError.BadResponse;
    }

    public override async Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default)
    {
        var items = await LookupAsync(id, null, null, cancellationToken).ConfigureAwait(false);
        return items.FirstOrDefault(i => i.WrapperType == "artist") is { } item && Artist(item) is { } artist ? artist : throw CatalogError.NotFound;
    }

    public override async Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default) =>
        (await LookupAsync(id, "song", limit, cancellationToken).ConfigureAwait(false)).Where(i => i.WrapperType == "track").Select(Track).OfType<Track>().ToList();

    public override async Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default) =>
        (await LookupAsync(id, "album", 200, cancellationToken).ConfigureAwait(false)).Where(i => i.WrapperType == "collection")
            .Select(i => Album(i)).OfType<Album>().ToList();

    public override async Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default)
    {
        var reference = track.Refs.TryGetValue(Id, out var r) ? r : (track.Key.StartsWith("it:", StringComparison.Ordinal) ? track.Key[3..] : null);
        if (reference is null) return null;
        try
        {
            var items = await LookupAsync(reference, null, null, cancellationToken).ConfigureAwait(false);
            return items.FirstOrDefault(i => i.WrapperType == "track") is { } item ? Track(item) : null;
        }
        catch (CatalogError e) when (e.Kind == CatalogErrorKind.NotFound)
        {
            return null;
        }
    }

    // Rete

    Task<List<Item>> FindAsync(string term, string entity, int limit, CancellationToken ct) =>
        FetchAsync("/search", ct, ("term", term), ("media", "music"), ("entity", entity), ("limit", limit.ToString(CultureInfo.InvariantCulture)), ("country", country));

    async Task<List<Item>> LookupAsync(string id, string? entity, int? limit, CancellationToken ct)
    {
        var raw = Bare(id);
        if (!Text.IsAsciiDigits(raw)) throw CatalogError.NotFound;
        var items = await FetchAsync("/lookup", ct, ("id", raw), ("media", "music"), ("entity", entity),
            ("limit", limit?.ToString(CultureInfo.InvariantCulture)), ("country", country)).ConfigureAwait(false);
        return items.Count == 0 ? throw CatalogError.NotFound : items;
    }

    async Task<List<Item>> FetchAsync(string path, CancellationToken ct, params (string, string?)[] query)
    {
        var url = Web.Url(Host + path, query) ?? throw HttpError.BadUrl;
        var response = await http.GetAsync(url, identity, cancellationToken: ct).ConfigureAwait(false);
        if (response.StatusCode is 403 or 429) throw CatalogError.Quota;
        if (response.StatusCode is < 200 or >= 300) throw HttpError.Status(response.StatusCode);
        try { return HttpClientExtensions.Decode<Answer>(response.Data).Results ?? throw CatalogError.BadResponse; }
        catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException) { throw CatalogError.BadResponse; }
    }

    // Dalle risposte ai modelli

    internal sealed class Answer
    {
        [JsonPropertyName("results"), JsonRequired] public List<Item>? Results { get; set; }
    }

    internal sealed class Item
    {
        [JsonPropertyName("wrapperType")] public string? WrapperType { get; set; }
        [JsonPropertyName("kind")] public string? Kind { get; set; }
        [JsonPropertyName("collectionType")] public string? CollectionType { get; set; }
        [JsonPropertyName("artistId")] public Loose? ArtistId { get; set; }
        [JsonPropertyName("collectionId")] public Loose? CollectionId { get; set; }
        [JsonPropertyName("trackId")] public Loose? TrackId { get; set; }
        [JsonPropertyName("artistName")] public string? ArtistName { get; set; }
        [JsonPropertyName("collectionName")] public string? CollectionName { get; set; }
        [JsonPropertyName("trackName")] public string? TrackName { get; set; }
        [JsonPropertyName("previewUrl")] public string? PreviewUrl { get; set; }
        [JsonPropertyName("artworkUrl100")] public string? ArtworkUrl100 { get; set; }
        [JsonPropertyName("artworkUrl60")] public string? ArtworkUrl60 { get; set; }
        [JsonPropertyName("trackTimeMillis")] public int? TrackTimeMillis { get; set; }
        [JsonPropertyName("trackExplicitness")] public string? TrackExplicitness { get; set; }
        [JsonPropertyName("releaseDate")] public string? ReleaseDate { get; set; }
        [JsonPropertyName("trackCount")] public int? TrackCount { get; set; }
        [JsonPropertyName("trackNumber")] public int? TrackNumber { get; set; }
        [JsonPropertyName("discNumber")] public int? DiscNumber { get; set; }
    }

    /// <summary>La copertina grande: l'indirizzo porta la misura nel nome, e il servizio la dà in qualunque misura si chieda.</summary>
    internal static Uri? Artwork(Item item)
    {
        if ((item.ArtworkUrl100 ?? item.ArtworkUrl60) is not { Length: > 0 } small) return null;
        var big = small.Replace("100x100bb", "600x600bb", StringComparison.Ordinal).Replace("60x60bb", "600x600bb", StringComparison.Ordinal);
        return Uri.TryCreate(big, UriKind.Absolute, out var url) ? url : null;
    }

    internal static Track? Track(Item item)
    {
        if (item.TrackId is not { } trackId || item.TrackName is not { Length: > 0 } title) return null;
        var id = trackId.String;
        var artist = item.ArtistName ?? "";
        return new Track
        {
            Key = TrackKey.Best(null, ("it", id), title, artist, item.TrackTimeMillis),
            Title = title,
            Artists = artist.Length == 0 ? [] : [new ArtistRef(artist, item.ArtistId is { } a ? $"it:{a.String}" : null)],
            Album = item.CollectionName is { } album ? new AlbumRef(album, item.CollectionId is { } c ? $"it:{c.String}" : null) : null,
            DurationMs = item.TrackTimeMillis,
            Artwork = Artwork(item),
            Explicit = item.TrackExplicitness is { } e ? e == "explicit" : null,
            Refs = new Dictionary<string, string> { ["itunes"] = id },
            Preview = item.PreviewUrl is { Length: > 0 } p && Uri.TryCreate(p, UriKind.Absolute, out var preview) ? preview : null,
        };
    }

    internal static Album? Album(Item item, IReadOnlyList<Track>? tracks = null)
    {
        if (item.CollectionId is not { } collectionId || item.CollectionName is not { } title) return null;
        var id = collectionId.String;
        var artist = item.ArtistName ?? "";
        // il tipo non c'è: i singoli e gli EP lo portano in coda al titolo
        var kind = title.EndsWith(" - Single", StringComparison.Ordinal) ? "single" : (title.EndsWith(" - EP", StringComparison.Ordinal) ? "ep" : "album");
        return new Album
        {
            Id = $"it:{id}",
            Title = title,
            Artists = artist.Length == 0 ? [] : [new ArtistRef(artist, item.ArtistId is { } a ? $"it:{a.String}" : null)],
            Artwork = Artwork(item),
            Year = DeezerCatalog.Year(item.ReleaseDate),
            TrackCount = item.TrackCount,
            Kind = kind,
            Tracks = tracks,
            Refs = new Dictionary<string, string> { ["itunes"] = id },
        };
    }

    internal static Artist? Artist(Item item)
    {
        if (item.ArtistId is not { } artistId || item.ArtistName is not { } name) return null;
        var id = artistId.String;
        return new Artist { Id = $"it:{id}", Name = name, Refs = new Dictionary<string, string> { ["itunes"] = id } };
    }
}
