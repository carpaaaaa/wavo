// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/LibraryAPI.swift.
// Libreria: brani piaciuti, album salvati, artisti seguiti.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record ImportBody(
        [property: JsonPropertyName("tracks")] ValueList<Track>? Tracks,
        [property: JsonPropertyName("albums")] ValueList<AlbumSnapshot>? Albums,
        [property: JsonPropertyName("artists")] ValueList<ArtistSnapshot>? Artists);

    /// <summary>Quante istantanee accetta in tutto una chiamata a <see cref="ImportLibraryAsync"/>.</summary>
    public const int LibraryImportLimit = 500;

    /// <summary>
    /// <c>GET /v1/library</c>: una pagina della libreria, in ordine di modifica. Senza <paramref name="since"/> c'è tutto quello che c'è;
    /// con <paramref name="since"/> quello che è cambiato dopo, comprese le cose tolte (<see cref="LibraryEntry.Removed"/>).
    /// </summary>
    public Task<Page<LibraryEntry>> LibraryAsync(LibraryKind? kind = null, ServerTime? since = null, string? cursor = null, int? limit = null,
                                                 CancellationToken cancellationToken = default) =>
        JsonAsync<Page<LibraryEntry>>("GET", ["library"], query: Query(
            ("kind", kind?.RawValue), ("since", since?.ToString()), ("cursor", cursor), ("limit", Text(limit))), cancellationToken: cancellationToken);

    /// <summary>Tutte le pagine di quello che è cambiato da <paramref name="since"/> (o tutta la libreria, se manca), e il prossimo <c>since</c>.</summary>
    public async Task<LibraryChanges> LibraryChangesAsync(LibraryKind? kind = null, ServerTime? since = null, CancellationToken cancellationToken = default)
    {
        var entries = await Pagination.CollectAsync(cursor => LibraryAsync(kind, since, cursor, 1000, cancellationToken),
                                                    cancellationToken: cancellationToken).ConfigureAwait(false);
        return new LibraryChanges(entries.ToValueList(), entries.Count > 0 ? entries[^1].UpdatedAt : since);
    }

    /// <summary>
    /// <c>PUT /v1/library/:kind/:key</c>: mette (o aggiorna) una cosa in libreria. La chiave dell'istantanea deve essere
    /// quella dell'indirizzo.
    /// </summary>
    public Task<LibraryEntry> PutLibraryAsync<TSnapshot>(LibraryKind kind, string key, TSnapshot snapshot, CancellationToken cancellationToken = default)
        where TSnapshot : notnull =>
        JsonAsync<LibraryEntry>("PUT", ["library", kind.RawValue, key], body: snapshot, cancellationToken: cancellationToken);

    /// <summary>Un brano fra i preferiti.</summary>
    public Task<LibraryEntry> SaveToLibraryAsync(Track track, CancellationToken cancellationToken = default) =>
        PutLibraryAsync(LibraryKind.Track, track.Key, Snapshot.Fitting(track), cancellationToken);

    /// <summary>Un album salvato.</summary>
    public Task<LibraryEntry> SaveToLibraryAsync(AlbumSnapshot album, CancellationToken cancellationToken = default) =>
        PutLibraryAsync(LibraryKind.Album, album.Key, album, cancellationToken);

    /// <summary>Un artista seguito.</summary>
    public Task<LibraryEntry> SaveToLibraryAsync(ArtistSnapshot artist, CancellationToken cancellationToken = default) =>
        PutLibraryAsync(LibraryKind.Artist, artist.Key, artist, cancellationToken);

    /// <summary><c>DELETE /v1/library/:kind/:key</c>.</summary>
    public Task RemoveFromLibraryAsync(LibraryKind kind, string key, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["library", kind.RawValue, key], cancellationToken: cancellationToken);

    /// <summary>
    /// <c>POST /v1/library/import</c>: fino a 500 istantanee in tutto, nell'ordine dato (l'ultima è la più recente).
    /// Quello che c'è già resta com'è. Restituisce quante sono nuove davvero.
    /// </summary>
    public async Task<int> ImportLibraryAsync(IReadOnlyList<Track>? tracks = null, IReadOnlyList<AlbumSnapshot>? albums = null,
                                              IReadOnlyList<ArtistSnapshot>? artists = null, CancellationToken cancellationToken = default)
    {
        var body = new ImportBody(
            tracks is { Count: > 0 } ? tracks.Select(Snapshot.Fitting).ToValueList() : null,
            albums is { Count: > 0 } ? albums.ToValueList() : null,
            artists is { Count: > 0 } ? artists.ToValueList() : null);
        return (await JsonAsync<ImportResult>("POST", ["library", "import"], body: body, cancellationToken: cancellationToken).ConfigureAwait(false)).Added;
    }

    /// <summary>Una libreria grande, a pezzi da 500 per non passare il limite di una chiamata. Restituisce quante sono nuove.</summary>
    public async Task<int> ImportAllLibraryAsync(IReadOnlyList<Track> tracks, CancellationToken cancellationToken = default)
    {
        var added = 0;
        for (var start = 0; start < tracks.Count; start += LibraryImportLimit)
            added += await ImportLibraryAsync(tracks.Skip(start).Take(LibraryImportLimit).ToList(), cancellationToken: cancellationToken).ConfigureAwait(false);
        return added;
    }
}
