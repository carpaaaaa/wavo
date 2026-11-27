// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/PlaylistsAPI.swift.
// Playlist: elenchi ordinati di brani, privati, col link o pubblici, anche a più mani.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record CreateBody(
        [property: JsonPropertyName("name")] string Name,
        [property: JsonPropertyName("description")] string? Description,
        [property: JsonPropertyName("visibility")] PlaylistVisibility? Visibility,
        [property: JsonPropertyName("collaborative")] bool? Collaborative,
        [property: JsonPropertyName("accent")] string? Accent);

    sealed record RemoveItemsBody([property: JsonPropertyName("item_ids")] ValueList<string> ItemIds);

    sealed record CopyBody([property: JsonPropertyName("name")] string? Name);

    /// <summary>Quanti brani accetta una chiamata a <see cref="AddPlaylistItemsAsync(string, IReadOnlyList{Track}, PlaylistPosition?, CancellationToken)"/>.</summary>
    public const int PlaylistItemsLimit = 500;

    /// <summary>Il peso massimo di una copertina di playlist: 4 MB.</summary>
    public const int PlaylistCoverMaxBytes = 4 * 1024 * 1024;

    /// <summary><c>GET /v1/playlists</c>: le mie, quelle a cui collaboro e quelle che seguo, dalla più aggiornata. A pagine.</summary>
    public Task<Page<Playlist>> PlaylistsAsync(string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        JsonAsync<Page<Playlist>>("GET", ["playlists"], query: Query(("cursor", cursor), ("limit", Text(limit))), cancellationToken: cancellationToken);

    /// <summary>
    /// <c>GET /v1/playlists/search?q=</c>: le playlist pubbliche per pezzo del nome o della descrizione, le più seguite prima,
    /// a pagine (20 di base, al massimo 50). Con meno di 2 caratteri l'elenco è vuoto, quindi si può chiamare a ogni tasto.
    /// Ogni voce ha <c>role</c> (per sapere se mostrare «segui») e <c>artwork</c> per quelle senza copertina.
    /// </summary>
    public Task<Page<Playlist>> SearchPlaylistsAsync(string text, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        JsonAsync<Page<Playlist>>("GET", ["playlists", "search"], query: Query(("q", text), ("cursor", cursor), ("limit", Text(limit))),
                                  cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/playlists/popular</c>: le playlist pubbliche più seguite degli altri, con almeno un brano. A pagine.</summary>
    public Task<Page<Playlist>> PopularPlaylistsAsync(string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        JsonAsync<Page<Playlist>>("GET", ["playlists", "popular"], query: Query(("cursor", cursor), ("limit", Text(limit))), cancellationToken: cancellationToken);

    /// <summary><c>POST /v1/playlists</c>.</summary>
    public async Task<Playlist> CreatePlaylistAsync(string name, string? description = null, PlaylistVisibility? visibility = null,
                                                    bool? collaborative = null, string? accent = null, CancellationToken cancellationToken = default) =>
        (await JsonAsync<PlaylistEnvelope>("POST", ["playlists"], body: new CreateBody(name, description, visibility, collaborative, accent),
                                           cancellationToken: cancellationToken).ConfigureAwait(false)).Playlist;

    /// <summary><c>GET /v1/playlists/:id</c>: la playlist e una pagina dei suoi brani (500 di base). <see cref="ApiErrorKind.NotFound"/> per chi non può vederla.</summary>
    public Task<PlaylistPage> PlaylistAsync(string id, string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        JsonAsync<PlaylistPage>("GET", ["playlists", id], query: Query(("cursor", cursor), ("limit", Text(limit))), cancellationToken: cancellationToken);

    /// <summary>La playlist con tutti i suoi brani, pagina dopo pagina.</summary>
    public async Task<PlaylistPage> FullPlaylistAsync(string id, CancellationToken cancellationToken = default)
    {
        var page = await PlaylistAsync(id, limit: 1000, cancellationToken: cancellationToken).ConfigureAwait(false);
        var items = new List<PlaylistItem>(page.Items);
        while (page.NextCursor is { } cursor)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var next = await PlaylistAsync(id, cursor, 1000, cancellationToken).ConfigureAwait(false);
            items.AddRange(next.Items);
            page = page with { NextCursor = next.NextCursor == cursor ? null : next.NextCursor };
        }
        return page with { Items = items.ToValueList() };
    }

    /// <summary><c>PATCH /v1/playlists/:id</c>: solo chi la possiede.</summary>
    public async Task<Playlist> UpdatePlaylistAsync(string id, PlaylistPatch patch, CancellationToken cancellationToken = default) =>
        (await JsonAsync<PlaylistEnvelope>("PATCH", ["playlists", id], body: patch, cancellationToken: cancellationToken).ConfigureAwait(false)).Playlist;

    /// <summary><c>DELETE /v1/playlists/:id</c>.</summary>
    public Task DeletePlaylistAsync(string id, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["playlists", id], cancellationToken: cancellationToken);

    /// <summary><c>PUT /v1/playlists/:id/cover</c>: un'immagine di al massimo 4 MB (<see cref="PlaylistCoverMaxBytes"/>).</summary>
    public async Task<MediaImage> UploadPlaylistCoverAsync(string id, byte[] data, string contentType, CancellationToken cancellationToken = default)
    {
        var reply = await PerformAsync("PUT", ["playlists", id, "cover"], body: new RequestBody.Raw(data, contentType),
                                       cancellationToken: cancellationToken).ConfigureAwait(false);
        var images = Decode<ValueMap<MediaImage>>(reply.Body, reply.Status);
        return images.TryGetValue("cover", out var image) ? image : throw ApiError.InvalidResponse(reply.Status, "missing cover");
    }

    /// <summary><c>DELETE /v1/playlists/:id/cover</c>.</summary>
    public Task DeletePlaylistCoverAsync(string id, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["playlists", id, "cover"], cancellationToken: cancellationToken);

    /// <summary>
    /// <c>POST /v1/playlists/:id/items</c>: aggiunge fino a 500 brani in fondo, in cima o dopo un brano. Senza
    /// <paramref name="position"/> vanno in fondo.
    /// </summary>
    public async Task<ValueList<PlaylistItem>> AddPlaylistItemsAsync(string id, IReadOnlyList<Track> tracks, PlaylistPosition? position = null,
                                                                      CancellationToken cancellationToken = default)
    {
        // Assente: in fondo. `null`: in cima. Un id: dopo quel brano.
        var body = new Dictionary<string, object?> { ["tracks"] = tracks.Select(Snapshot.Fitting).ToValueList() };
        switch (position)
        {
            case PlaylistPosition.Start: body["after_item"] = null; break;
            case PlaylistPosition.After after: body["after_item"] = after.ItemId; break;
        }
        return (await JsonAsync<PlaylistItemsEnvelope>("POST", ["playlists", id, "items"], body: body, cancellationToken: cancellationToken)
            .ConfigureAwait(false)).Items;
    }

    /// <summary>Tanti brani in fondo, a pezzi da 500 per non passare il limite di una chiamata.</summary>
    public async Task<ValueList<PlaylistItem>> AddAllPlaylistItemsAsync(string id, IReadOnlyList<Track> tracks, CancellationToken cancellationToken = default)
    {
        var added = new List<PlaylistItem>();
        for (var start = 0; start < tracks.Count; start += PlaylistItemsLimit)
        {
            var chunk = tracks.Skip(start).Take(PlaylistItemsLimit).ToList();
            added.AddRange(await AddPlaylistItemsAsync(id, chunk, cancellationToken: cancellationToken).ConfigureAwait(false));
        }
        return added.ToValueList();
    }

    /// <summary><c>DELETE /v1/playlists/:id/items</c>.</summary>
    public Task RemovePlaylistItemsAsync(string id, IEnumerable<string> itemIds, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["playlists", id, "items"], body: new RemoveItemsBody(itemIds.ToValueList()), cancellationToken: cancellationToken);

    /// <summary><c>POST /v1/playlists/:id/items/move</c>: sposta un brano dopo un altro, o in cima se <paramref name="after"/> manca.</summary>
    public Task MovePlaylistItemAsync(string id, string itemId, string? after = null, CancellationToken cancellationToken = default) =>
        SendAsync("POST", ["playlists", id, "items", "move"], body: new Dictionary<string, object?> { ["item_id"] = itemId, ["after_item"] = after },
                  cancellationToken: cancellationToken);

    /// <summary><c>PUT /v1/playlists/:id/collaborators/:user_id</c>: solo fra gli amici di chi la possiede (<c>not_friends</c>).</summary>
    public Task AddPlaylistCollaboratorAsync(string id, string userId, CancellationToken cancellationToken = default) =>
        SendAsync("PUT", ["playlists", id, "collaborators", userId], cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/playlists/:id/collaborators/:user_id</c>: chi la possiede toglie chi vuole; un collaboratore solo se stesso.</summary>
    public Task RemovePlaylistCollaboratorAsync(string id, string userId, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["playlists", id, "collaborators", userId], cancellationToken: cancellationToken);

    /// <summary><c>PUT /v1/playlists/:id/follow</c>: solo le playlist pubbliche degli altri (<c>not_public</c>, <c>own_playlist</c>).</summary>
    public Task FollowPlaylistAsync(string id, CancellationToken cancellationToken = default) =>
        SendAsync("PUT", ["playlists", id, "follow"], cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/playlists/:id/follow</c>.</summary>
    public Task UnfollowPlaylistAsync(string id, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["playlists", id, "follow"], cancellationToken: cancellationToken);

    /// <summary><c>POST /v1/playlists/:id/copy</c>: una copia privata, mia, di una playlist che posso vedere.</summary>
    public async Task<Playlist> CopyPlaylistAsync(string id, string? name = null, CancellationToken cancellationToken = default) =>
        (await JsonAsync<PlaylistEnvelope>("POST", ["playlists", id, "copy"], body: new CopyBody(name), cancellationToken: cancellationToken)
            .ConfigureAwait(false)).Playlist;
}
