// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/PulseAPI.swift.
using System.Globalization;
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary>
/// Il controllo periodico dell'app (<c>GET /v1/me/pulse</c>): le notifiche, gli amici in ascolto e i tempi decisi dal
/// server (src/cadence.js). Una richiesta sola al posto di due, e i tempi si possono allungare dal server senza un'app nuova.
/// </summary>
public sealed record Pulse
{
    sealed record Items
    {
        [JsonPropertyName("items")] public ValueList<ActivityEntry> Entries { get; init => field = value ?? []; } = [];
    }

    [JsonPropertyName("notifications")] public required NotificationsPage Notifications { get; init; }

    [JsonPropertyName("activity"), JsonInclude] Items ActivityItems { get; init; } = new();

    [JsonIgnore] public ValueList<ActivityEntry> Activity => ActivityItems.Entries;

    /// <summary>Chi sta seguendo la mia sessione (un server di prima non lo manda: nessuno).</summary>
    [JsonPropertyName("listeners")] public ListenersSummary Listeners { get; init => field = value ?? new(); } = new();

    /// <summary>Ogni quanti secondi rifare questo controllo, con la finestra davanti (<c>PULSE_SECONDS</c>, di base 120).</summary>
    [JsonPropertyName("pulse_seconds")] public int PulseSeconds { get; init; } = 120;

    /// <summary>Ogni quanti secondi, mentre suona e non cambia niente, ripetere la presenza (<c>PRESENCE_SECONDS</c>, di base 300).</summary>
    [JsonPropertyName("presence_seconds")] public int PresenceSeconds { get; init; } = 300;
}

public sealed partial class ApiClient
{
    /// <summary><c>GET /v1/me/pulse</c>: notifiche (fino a <paramref name="limit"/>), amici in ascolto e tempi.</summary>
    public Task<Pulse> PulseAsync(int limit = 20, CancellationToken cancellationToken = default) =>
        JsonAsync<Pulse>("GET", ["me", "pulse"], query: Query(("limit", limit.ToString(CultureInfo.InvariantCulture))), cancellationToken: cancellationToken);
}
