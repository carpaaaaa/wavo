// Ascoltare con qualcuno (server: src/session.js, docs/API.md «Listening along»): seguire la sua sessione senza stanza e
// senza poter aggiungere niente. Chi è ascoltato vede chi lo sta ascoltando, nel pulse e in GET /v1/me/listeners.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary><c>GET /v1/users/:handle/session</c>: cosa suona chi ascolto e a che punto, già portato ad adesso.</summary>
public sealed record ListeningSession
{
    [JsonPropertyName("host")] public required CompactUser Host { get; init; }
    [JsonPropertyName("track"), JsonConverter(typeof(TolerantTrackConverter))] public required Track Track { get; init; }
    /// <summary>Falso se è in pausa o se il suo ultimo aggiornamento è vecchio.</summary>
    [JsonPropertyName("playing")] public bool Playing { get; init; }
    /// <summary>Dov'è arrivato adesso, in millisecondi (il server ha già aggiunto il tempo passato).</summary>
    [JsonPropertyName("position_ms")] public int PositionMs { get; init; }
    [JsonPropertyName("context"), JsonConverter(typeof(LenientConverter<PresenceContext>))] public PresenceContext? Context { get; init; }
    [JsonPropertyName("updated_at")] public required ServerTime UpdatedAt { get; init; }
    /// <summary>Quante persone lo stanno ascoltando, io compreso.</summary>
    [JsonPropertyName("listeners")] public int Listeners { get; init; }
}

/// <summary>Una persona che mi sta ascoltando, e da quando.</summary>
public sealed record Listener(
    [property: JsonPropertyName("user")] CompactUser User,
    [property: JsonPropertyName("since")] ServerTime Since);

/// <summary>Chi mi sta ascoltando: il numero vero e le prime persone. Un server di prima non lo manda: nessuno.</summary>
public sealed record ListenersSummary
{
    [JsonPropertyName("count")] public int Count { get; init; }
    [JsonPropertyName("people")] public ValueList<Listener> People { get; init => field = value ?? []; } = [];
}

sealed record ListenersPage
{
    [JsonPropertyName("count")] public int Count { get; init; }
    [JsonPropertyName("items")] public ValueList<Listener> Items { get; init => field = value ?? []; } = [];
}

public sealed partial class ApiClient
{
    /// <summary>
    /// <c>GET /v1/users/:handle/session</c>: la sessione da seguire, e mi tiene fra chi ascolta (chiederla ogni 10-15 secondi).
    /// <see cref="ApiErrorKind.NotFound"/>, sempre uguale, quando non si può: non lo permette, non ascolta, c'è un blocco.
    /// </summary>
    public Task<ListeningSession> ListeningSessionAsync(string handle, CancellationToken cancellationToken = default) =>
        JsonAsync<ListeningSession>("GET", ["users", handle, "session"], cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/users/:handle/session</c>: smetto di ascoltare, ed esco subito dalla sua lista.</summary>
    public Task LeaveListeningSessionAsync(string handle, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["users", handle, "session"], cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/me/listeners</c>: chi mi sta ascoltando adesso, dal primo arrivato (fino a 50) e quanti sono.</summary>
    public async Task<ListenersSummary> ListenersAsync(CancellationToken cancellationToken = default)
    {
        var page = await JsonAsync<ListenersPage>("GET", ["me", "listeners"], cancellationToken: cancellationToken).ConfigureAwait(false);
        return new ListenersSummary { Count = page.Count, People = page.Items };
    }
}
