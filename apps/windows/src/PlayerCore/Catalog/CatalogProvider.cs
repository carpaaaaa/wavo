// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Catalog/CatalogProvider.swift.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>Quello che torna da una ricerca: brani, album, artisti.</summary>
public sealed record SearchResults
{
    public IReadOnlyList<Track> Tracks { get; init; } = [];
    public IReadOnlyList<Album> Albums { get; init; } = [];
    public IReadOnlyList<Artist> Artists { get; init; } = [];

    public SearchResults() { }

    public SearchResults(IReadOnlyList<Track>? tracks = null, IReadOnlyList<Album>? albums = null, IReadOnlyList<Artist>? artists = null)
    {
        Tracks = tracks ?? []; Albums = albums ?? []; Artists = artists ?? [];
    }

    public bool IsEmpty => Tracks.Count == 0 && Albums.Count == 0 && Artists.Count == 0;

    public bool Equals(SearchResults? other) =>
        other is not null && Tracks.SequenceEqual(other.Tracks) && Albums.SequenceEqual(other.Albums, AlbumComparer.Instance) &&
        Artists.SequenceEqual(other.Artists, ArtistComparer.Instance);

    public override int GetHashCode() => HashCode.Combine(Tracks.Count, Albums.Count, Artists.Count);
}

/// <summary>Le classifiche del momento.</summary>
public sealed record Charts
{
    public IReadOnlyList<Track> Tracks { get; init; } = [];
    public IReadOnlyList<Album> Albums { get; init; } = [];
    public IReadOnlyList<Artist> Artists { get; init; } = [];

    public Charts() { }

    public Charts(IReadOnlyList<Track>? tracks = null, IReadOnlyList<Album>? albums = null, IReadOnlyList<Artist>? artists = null)
    {
        Tracks = tracks ?? []; Albums = albums ?? []; Artists = artists ?? [];
    }

    public bool Equals(Charts? other) =>
        other is not null && Tracks.SequenceEqual(other.Tracks) && Albums.SequenceEqual(other.Albums, AlbumComparer.Instance) &&
        Artists.SequenceEqual(other.Artists, ArtistComparer.Instance);

    public override int GetHashCode() => HashCode.Combine(Tracks.Count, Albums.Count, Artists.Count);
}

/// <summary>Album e artisti confrontati per valore, liste e dizionari compresi (in PlayerModels lo sono per riferimento).</summary>
internal sealed class AlbumComparer : IEqualityComparer<Album>
{
    public static readonly AlbumComparer Instance = new();

    public bool Equals(Album? a, Album? b) =>
        ReferenceEquals(a, b) || (a is not null && b is not null && a.Id == b.Id && a.Title == b.Title && a.Artists.SequenceEqual(b.Artists) &&
                                  a.Artwork == b.Artwork && a.Year == b.Year && a.TrackCount == b.TrackCount && a.Kind == b.Kind &&
                                  (a.Tracks is null ? b.Tracks is null : b.Tracks is not null && a.Tracks.SequenceEqual(b.Tracks)) &&
                                  Collections.SameMap(a.Refs, b.Refs));

    public int GetHashCode(Album a) => HashCode.Combine(a.Id, a.Title);
}

internal sealed class ArtistComparer : IEqualityComparer<Artist>
{
    public static readonly ArtistComparer Instance = new();

    public bool Equals(Artist? a, Artist? b) =>
        ReferenceEquals(a, b) || (a is not null && b is not null && a.Id == b.Id && a.Name == b.Name && a.Image == b.Image && a.Fans == b.Fans &&
                                  Collections.SameMap(a.Refs, b.Refs));

    public int GetHashCode(Artist a) => HashCode.Combine(a.Id, a.Name);
}

/// <summary>Un genere musicale del catalogo (Pop, Rock, Jazz…).</summary>
public sealed record Genre(
    [property: JsonPropertyName("id")] int Id,
    [property: JsonPropertyName("name")] string Name);

public enum CatalogErrorKind
{
    /// <summary>Il catalogo non conosce quell'identificativo.</summary>
    NotFound,
    /// <summary>Il catalogo non sa fare quella domanda (le classifiche, per esempio).</summary>
    Unsupported,
    /// <summary>Troppe richieste: il catalogo chiede di rallentare.</summary>
    Quota,
    /// <summary>Un errore detto dal catalogo, col suo codice.</summary>
    Provider,
    /// <summary>Una risposta che non si è riusciti a leggere.</summary>
    BadResponse,
}

public sealed class CatalogError : Exception, IEquatable<CatalogError>
{
    public CatalogErrorKind Kind { get; }
    /// <summary>Il codice detto dal catalogo, per <see cref="CatalogErrorKind.Provider"/>.</summary>
    public int Code { get; }
    /// <summary>Il messaggio detto dal catalogo, per <see cref="CatalogErrorKind.Provider"/>.</summary>
    public string ProviderMessage { get; }

    public CatalogError(CatalogErrorKind kind, int code = 0, string providerMessage = "") : base($"Catalog error: {kind} {code} {providerMessage}".Trim())
    {
        Kind = kind; Code = code; ProviderMessage = providerMessage;
    }

    public static CatalogError NotFound => new(CatalogErrorKind.NotFound);
    public static CatalogError Unsupported => new(CatalogErrorKind.Unsupported);
    public static CatalogError Quota => new(CatalogErrorKind.Quota);
    public static CatalogError BadResponse => new(CatalogErrorKind.BadResponse);
    public static CatalogError Provider(int code, string message) => new(CatalogErrorKind.Provider, code, message);

    public bool Equals(CatalogError? other) => other is not null && Kind == other.Kind && Code == other.Code && ProviderMessage == other.ProviderMessage;
    public override bool Equals(object? obj) => Equals(obj as CatalogError);
    public override int GetHashCode() => HashCode.Combine(Kind, Code, ProviderMessage);
}

/// <summary>
/// Un catalogo: solo dati (titoli, copertine, anteprime), niente audio intero. Solo API pubbliche, senza chiavi.
///
/// Gli identificativi di album e artisti portano il prefisso del catalogo (<c>dz:302127</c>, <c>it:617154241</c>), così
/// chi li riceve sa a chi chiederli di nuovo; ogni catalogo accetta i suoi anche senza prefisso.
/// Per scriverne uno conviene partire da <see cref="CatalogProvider"/>, che ha già le risposte di serie.
/// </summary>
public interface ICatalogProvider
{
    /// <summary>Il nome del catalogo, uguale alla chiave che mette in <c>Track.Refs</c>.</summary>
    string Id { get; }
    /// <summary>Il prefisso dei suoi identificativi.</summary>
    string IdPrefix { get; }

    Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default);
    /// <summary>Solo i brani: costa una richiesta invece di tre.</summary>
    Task<IReadOnlyList<Track>> SearchTracksAsync(string query, int limit, CancellationToken cancellationToken = default);
    /// <summary>L'album coi suoi brani.</summary>
    Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default);
    Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default);
    Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default);
    Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default);
    /// <summary>Il brano con quel codice ISRC; <c>null</c> se il catalogo non lo ha (o non conosce i codici). Nel Swift: <c>track(isrc:)</c>.</summary>
    Task<Track?> TrackByIsrcAsync(string isrc, CancellationToken cancellationToken = default);
    Task<Charts> ChartsAsync(CancellationToken cancellationToken = default);
    /// <summary>Gli artisti vicini; vuoto dove il catalogo non lo sa.</summary>
    Task<IReadOnlyList<Artist>> RelatedArtistsAsync(string id, CancellationToken cancellationToken = default);
    /// <summary>
    /// Lo stesso brano riletto dal catalogo: codice ISRC e anteprima fresca (le anteprime scadono). <c>null</c> se il
    /// catalogo non lo riconosce.
    /// </summary>
    Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default);
    /// <summary>I generi del catalogo, senza «tutti».</summary>
    Task<IReadOnlyList<Genre>> GenresAsync(CancellationToken cancellationToken = default);
    /// <summary>Le classifiche di un genere: brani, album e artisti più ascoltati adesso.</summary>
    Task<Charts> GenreChartsAsync(int id, int limit, CancellationToken cancellationToken = default);
    /// <summary>I generi di un album (di solito uno solo). Vuoto dove il catalogo non lo sa. Nel Swift: <c>genres(ofAlbum:)</c>.</summary>
    Task<IReadOnlyList<Genre>> GenresOfAlbumAsync(string id, CancellationToken cancellationToken = default);
    /// <summary>La «radio» di un artista: brani suoi e di artisti vicini, già mescolati. Vuoto dove il catalogo non la ha.</summary>
    Task<IReadOnlyList<Track>> ArtistRadioAsync(string id, int limit, CancellationToken cancellationToken = default);
    /// <summary>I brani di una stazione del catalogo (una radio a tema, un mood): a ogni domanda una scelta diversa. Nel Swift: <c>stationTracks(id:limit:)</c>.</summary>
    Task<IReadOnlyList<Track>> StationTracksAsync(int id, int limit, CancellationToken cancellationToken = default);
}

/// <summary>Un catalogo con le risposte di serie del protocollo Swift: chi lo estende scrive solo quello che sa fare.</summary>
public abstract class CatalogProvider : ICatalogProvider
{
    public abstract string Id { get; }
    public abstract string IdPrefix { get; }

    public abstract Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default);

    public virtual async Task<IReadOnlyList<Track>> SearchTracksAsync(string query, int limit, CancellationToken cancellationToken = default) =>
        (await SearchAsync(query, limit, cancellationToken).ConfigureAwait(false)).Tracks;

    public abstract Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default);
    public abstract Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default);
    public abstract Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default);
    public abstract Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default);

    public virtual Task<Track?> TrackByIsrcAsync(string isrc, CancellationToken cancellationToken = default) => Task.FromResult<Track?>(null);
    public virtual Task<Charts> ChartsAsync(CancellationToken cancellationToken = default) => Task.FromException<Charts>(CatalogError.Unsupported);
    public virtual Task<IReadOnlyList<Artist>> RelatedArtistsAsync(string id, CancellationToken cancellationToken = default) =>
        Task.FromResult<IReadOnlyList<Artist>>([]);
    public virtual Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default) => Task.FromResult<Track?>(null);
    public virtual Task<IReadOnlyList<Genre>> GenresAsync(CancellationToken cancellationToken = default) => Task.FromResult<IReadOnlyList<Genre>>([]);
    public virtual Task<Charts> GenreChartsAsync(int id, int limit, CancellationToken cancellationToken = default) =>
        Task.FromException<Charts>(CatalogError.Unsupported);
    public virtual Task<IReadOnlyList<Genre>> GenresOfAlbumAsync(string id, CancellationToken cancellationToken = default) =>
        Task.FromResult<IReadOnlyList<Genre>>([]);
    public virtual Task<IReadOnlyList<Track>> ArtistRadioAsync(string id, int limit, CancellationToken cancellationToken = default) =>
        Task.FromResult<IReadOnlyList<Track>>([]);
    public virtual Task<IReadOnlyList<Track>> StationTracksAsync(int id, int limit, CancellationToken cancellationToken = default) =>
        Task.FromResult<IReadOnlyList<Track>>([]);

    /// <summary>L'identificativo senza il prefisso del catalogo.</summary>
    internal string Bare(string id) => id.StartsWith(IdPrefix + ":", StringComparison.Ordinal) ? id[(IdPrefix.Length + 1)..] : id;

    internal string Prefixed(string id) => $"{IdPrefix}:{id}";
}

public static class CatalogProviderExtensions
{
    /// <summary>
    /// Completa un brano che non ha il codice ISRC (le ricerche non sempre lo danno): se il catalogo lo riconosce
    /// torna quello riletto, se no quello di prima.
    /// </summary>
    public static async Task<Track> EnrichAsync(this ICatalogProvider catalog, Track track, CancellationToken cancellationToken = default)
    {
        if (track.Isrc is { Length: >= 12 }) return track;
        return await catalog.RefreshAsync(track, cancellationToken).ConfigureAwait(false) ?? track;
    }
}
