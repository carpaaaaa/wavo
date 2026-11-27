// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Jam.swift.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Cosa possono fare gli ospiti di una stanza. Chi la ospita può sempre tutto.</summary>
public sealed record JamSettings(
    // Gli ospiti possono proporre brani (di base sì).
    [property: JsonPropertyName("guests_can_add")] bool GuestsCanAdd = true,
    // Gli ospiti possono comandare la riproduzione (di base no).
    [property: JsonPropertyName("guests_can_control")] bool GuestsCanControl = false);

/// <summary><c>POST /v1/jams</c>: la stanza appena aperta.</summary>
public sealed record JamCreated
{
    /// <summary>6 caratteri senza quelli che si confondono; si accetta anche in minuscolo.</summary>
    [JsonPropertyName("code")] public required string Code { get; init; }
    [JsonPropertyName("host")] public required CompactUser Host { get; init; }
    [JsonPropertyName("settings")] public required JamSettings Settings { get; init; }
}

/// <summary>Una persona presente in una stanza.</summary>
public sealed record JamPerson
{
    [JsonPropertyName("user_id")] public required string UserId { get; init; }
    [JsonPropertyName("handle")] public required string Handle { get; init; }
    [JsonPropertyName("display_name")] public required string DisplayName { get; init; }
    [JsonPropertyName("avatar")] public MediaImage? Avatar { get; init; }
    [JsonPropertyName("accent")] public string? Accent { get; init; }
    [JsonPropertyName("joined_at")] public required ServerTime JoinedAt { get; init; }

    [JsonIgnore] public string Id => UserId;
    [JsonIgnore] public CompactUser Compact => new(UserId, Handle, DisplayName, Avatar, Accent);
}

/// <summary><c>GET /v1/jams/:code</c>: chi ospita, chi c'è e cosa suona. Basta avere il codice.</summary>
public sealed record JamInfo
{
    [JsonPropertyName("code")] public required string Code { get; init; }
    [JsonPropertyName("host")] public CompactUser? Host { get; init; }
    [JsonPropertyName("settings")] public JamSettings Settings { get; init => field = value ?? new(); } = new();
    [JsonPropertyName("people")] public ValueList<JamPerson> People { get; init => field = value ?? []; } = [];
    [JsonPropertyName("track"), JsonConverter(typeof(TolerantTrackConverter))] public Track? Track { get; init; }
    [JsonPropertyName("playing")] public bool Playing { get; init; }
}

/// <summary>Il biglietto monouso che apre il WebSocket di una stanza: vale 30 secondi.</summary>
public sealed record JamTicket
{
    [JsonPropertyName("ticket")] public required string Ticket { get; init; }
    [JsonPropertyName("expires_at")] public required ServerTime ExpiresAt { get; init; }
}

sealed record JamInvited
{
    [JsonPropertyName("invited")] public required ValueList<string> Invited { get; init; }
}

/// <summary>Il tempo di una stanza: la posizione era <see cref="PositionMs"/> all'istante <see cref="At"/> del server.</summary>
public sealed record JamCurrent(
    [property: JsonPropertyName("item_id")] string ItemId,
    // La posizione può arrivare con la virgola (la fine esatta di un brano): qui vale al millisecondo.
    [property: JsonPropertyName("position_ms"), JsonConverter(typeof(RoundedIntConverter))] int PositionMs,
    [property: JsonPropertyName("at")] ServerTime At,
    [property: JsonPropertyName("playing")] bool Playing = false);

/// <summary>Lo stato intero di una stanza: il server lo manda a tutti a ogni cambiamento, con una revisione più alta.</summary>
public sealed record JamState
{
    [JsonPropertyName("rev")] public required int Rev { get; init; }
    [JsonPropertyName("server_time")] public required ServerTime ServerTime { get; init; }
    [JsonPropertyName("host_id")] public required string HostId { get; init; }
    [JsonPropertyName("settings")] public JamSettings Settings { get; init => field = value ?? new(); } = new();
    /// <summary>Da chi è nella stanza da più tempo.</summary>
    [JsonPropertyName("people")] public ValueList<JamPerson> People { get; init => field = value ?? []; } = [];
    [JsonPropertyName("queue")] public ValueList<PlaylistItem> Queue { get; init => field = value ?? []; } = [];
    /// <summary>Nullo finché non è partito niente.</summary>
    [JsonPropertyName("current")] public JamCurrent? Current { get; init; }

    /// <summary>L'elemento della coda che sta suonando (o è fermo), se c'è.</summary>
    [JsonIgnore] public PlaylistItem? CurrentItem => Current is { } current ? Queue.FirstOrDefault(item => item.Id == current.ItemId) : null;

    public bool IsHost(string userId) => HostId == userId;

    /// <summary>Vero se questa persona può comandare la riproduzione.</summary>
    public bool CanControl(string userId) => IsHost(userId) || Settings.GuestsCanControl;

    /// <summary>Vero se questa persona può aggiungere brani.</summary>
    public bool CanAdd(string userId) => IsHost(userId) || Settings.GuestsCanAdd;
}
