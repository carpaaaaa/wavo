// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/FriendsAPI.swift.
// Amicizie e blocchi; cosa ascoltano gli amici e cosa ascolto io.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record HandleBody([property: JsonPropertyName("handle")] string Handle);

    sealed record UserIdBody([property: JsonPropertyName("user_id")] string UserId);

    sealed record PresenceBody(
        [property: JsonPropertyName("track")] Track Track,
        [property: JsonPropertyName("position_ms")] int PositionMs,
        [property: JsonPropertyName("playing")] bool Playing,
        [property: JsonPropertyName("context")] PresenceContext? Context);

    /// <summary><c>GET /v1/friends</c>: amici, richieste ricevute, richieste mandate.</summary>
    public Task<FriendsOverview> FriendsAsync(CancellationToken cancellationToken = default) =>
        JsonAsync<FriendsOverview>("GET", ["friends"], cancellationToken: cancellationToken);

    /// <summary>
    /// <c>POST /v1/friends/requests</c>: chiede l'amicizia. Se l'altro aveva già chiesto, si diventa amici subito.
    /// <see cref="ApiErrorKind.Forbidden"/> con codice <c>requests_closed</c> se quella persona non accetta richieste.
    /// </summary>
    public Task<FriendRequestOutcome> RequestFriendAsync(string handle, CancellationToken cancellationToken = default) =>
        JsonAsync<FriendRequestOutcome>("POST", ["friends", "requests"], body: new HandleBody(handle), cancellationToken: cancellationToken);

    /// <summary><c>POST /v1/friends/requests/:id/accept</c>.</summary>
    public async Task<Friend> AcceptFriendRequestAsync(string id, CancellationToken cancellationToken = default) =>
        (await JsonAsync<FriendEnvelope>("POST", ["friends", "requests", id, "accept"], cancellationToken: cancellationToken).ConfigureAwait(false)).Friend;

    /// <summary><c>POST /v1/friends/requests/:id/decline</c>: la richiesta sparisce, nessuno viene avvisato.</summary>
    public Task DeclineFriendRequestAsync(string id, CancellationToken cancellationToken = default) =>
        SendAsync("POST", ["friends", "requests", id, "decline"], cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/friends/requests/:id</c>: ritira una richiesta mandata.</summary>
    public Task WithdrawFriendRequestAsync(string id, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["friends", "requests", id], cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/friends/:user_id</c>: toglie un amico (e le collaborazioni alle playlist fra i due).</summary>
    public Task RemoveFriendAsync(string userId, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["friends", userId], cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/blocks</c>.</summary>
    public async Task<ValueList<BlockedUser>> BlocksAsync(CancellationToken cancellationToken = default) =>
        (await JsonAsync<ItemList<BlockedUser>>("GET", ["blocks"], cancellationToken: cancellationToken).ConfigureAwait(false)).Items;

    /// <summary><c>POST /v1/blocks</c>: blocca. Toglie l'amicizia e nasconde tutto nei due versi.</summary>
    public Task BlockAsync(string userId, CancellationToken cancellationToken = default) =>
        SendAsync("POST", ["blocks"], body: new UserIdBody(userId), cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/blocks/:user_id</c>: l'amicizia non torna da sola.</summary>
    public Task UnblockAsync(string userId, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["blocks", userId], cancellationToken: cancellationToken);

    /// <summary>
    /// <c>PUT /v1/me/presence</c>: dice cosa sta suonando. Da chiamare ai cambi e ogni tanto mentre suona: da queste
    /// chiamate il server conta il tempo di ascolto (lo fa <see cref="PresenceReporter"/>).
    /// </summary>
    public Task<PresenceResult> PutPresenceAsync(Track track, int positionMs, bool playing, PresenceContext? context = null,
                                                 CancellationToken cancellationToken = default) =>
        JsonAsync<PresenceResult>("PUT", ["me", "presence"], body: new PresenceBody(Snapshot.Fitting(track), Math.Max(0, positionMs), playing, context),
                                  cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/me/presence</c>: smette di condividere adesso e ferma l'orologio dell'ascolto.</summary>
    public Task ClearPresenceAsync(CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["me", "presence"], cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/friends/activity</c>: cosa ascoltano (o hanno ascoltato per ultimo) gli amici che condividono.</summary>
    public async Task<ValueList<ActivityEntry>> FriendsActivityAsync(CancellationToken cancellationToken = default) =>
        (await JsonAsync<ItemList<ActivityEntry>>("GET", ["friends", "activity"], cancellationToken: cancellationToken).ConfigureAwait(false)).Items;
}
