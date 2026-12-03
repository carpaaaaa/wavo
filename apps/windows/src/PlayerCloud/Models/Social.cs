// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Social.swift.
using System.Diagnostics.CodeAnalysis;
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Un amico: un utente compatto più da quando lo è. Nel JSON l'utente e <c>since</c> stanno nello stesso oggetto.</summary>
public sealed record Friend : CompactUser
{
    [JsonPropertyName("since")] public required ServerTime Since { get; init; }
    /// <summary>Lo stato scritto dell'amico e la sua nota veloce (<c>GET /v1/friends</c>); nulli se non ci sono o sono scaduti.</summary>
    [JsonPropertyName("status")] public ProfileStatus? Status { get; init; }
    [JsonPropertyName("note")] public ProfileNote? Note { get; init; }

    public Friend() { }

    [SetsRequiredMembers]
    public Friend(CompactUser user, ServerTime since, ProfileStatus? status = null, ProfileNote? note = null)
        : base(user.Id, user.Handle, user.DisplayName, user.Avatar, user.Accent)
    {
        Since = since; Status = status; Note = note;
    }
}

/// <summary>Una richiesta di amicizia aperta. <see cref="User"/> è l'altra persona.</summary>
public sealed record FriendRequest
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("user")] public required CompactUser User { get; init; }
    [JsonPropertyName("created_at")] public required ServerTime CreatedAt { get; init; }
}

/// <summary><c>GET /v1/friends</c>: gli amici, le richieste ricevute e quelle mandate.</summary>
public sealed record FriendsOverview
{
    [JsonPropertyName("friends")] public ValueList<Friend> Friends { get; init => field = value ?? []; } = [];
    [JsonPropertyName("incoming")] public ValueList<FriendRequest> Incoming { get; init => field = value ?? []; } = [];
    [JsonPropertyName("outgoing")] public ValueList<FriendRequest> Outgoing { get; init => field = value ?? []; } = [];
}

/// <summary>Cosa è successo chiedendo l'amicizia: la richiesta aspetta, oppure l'altro aveva già chiesto e ora si è amici.</summary>
[JsonConverter(typeof(FriendRequestOutcomeConverter))]
public abstract record FriendRequestOutcome
{
    public sealed record Pending(FriendRequest Request) : FriendRequestOutcome;
    public sealed record Friends(Friend Friend) : FriendRequestOutcome;
}

sealed class FriendRequestOutcomeConverter : JsonConverter<FriendRequestOutcome>
{
    public override FriendRequestOutcome Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        using var document = JsonDocument.ParseValue(ref reader);
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object) throw new JsonException("Expected an object.");
        if (root.TryGetProperty("friend", out var friend) && friend.ValueKind != JsonValueKind.Null)
            return new FriendRequestOutcome.Friends(friend.Deserialize<Friend>(options)!);
        if (!root.TryGetProperty("request", out var request)) throw new JsonException("Missing request.");
        return new FriendRequestOutcome.Pending(request.Deserialize<FriendRequest>(options) ?? throw new JsonException("Missing request."));
    }

    public override void Write(Utf8JsonWriter writer, FriendRequestOutcome value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        switch (value)
        {
            case FriendRequestOutcome.Friends friends:
                writer.WriteString("status", "friends");
                writer.WritePropertyName("friend");
                JsonSerializer.Serialize(writer, friends.Friend, options);
                break;
            case FriendRequestOutcome.Pending pending:
                writer.WriteString("status", "pending");
                writer.WritePropertyName("request");
                JsonSerializer.Serialize(writer, pending.Request, options);
                break;
        }
        writer.WriteEndObject();
    }
}

sealed record FriendEnvelope
{
    [JsonPropertyName("friend")] public required Friend Friend { get; init; }
}

/// <summary>Un account bloccato.</summary>
public sealed record BlockedUser
{
    [JsonPropertyName("user")] public required CompactUser User { get; init; }
    [JsonPropertyName("created_at")] public required ServerTime CreatedAt { get; init; }

    [JsonIgnore] public string Id => User.Id;
}

// Ascolto

[JsonConverter(typeof(OpenValueConverter<ContextKind>))]
public readonly record struct ContextKind(string RawValue) : IOpenValue<ContextKind>
{
    public static ContextKind Create(string rawValue) => new(rawValue);
    public static readonly ContextKind Playlist = new("playlist");
    public static readonly ContextKind Album = new("album");
    public static readonly ContextKind Artist = new("artist");
    public static readonly ContextKind Jam = new("jam");
    public static readonly ContextKind Library = new("library");
    public override string ToString() => RawValue;
}

/// <summary>Da dove viene quello che suona: una playlist, un album, un artista, una stanza, la libreria.</summary>
public sealed record PresenceContext(
    [property: JsonPropertyName("kind")] ContextKind Kind,
    [property: JsonPropertyName("id")] string? Id = null,
    [property: JsonPropertyName("name")] string? Name = null);

/// <summary>Cosa ascolta (o ha ascoltato per ultimo) un amico. Oltre i 2 minuti senza aggiornamenti <see cref="Playing"/> è falso.</summary>
public sealed record ActivityEntry
{
    [JsonPropertyName("user")] public required CompactUser User { get; init; }
    [JsonPropertyName("track"), JsonConverter(typeof(TolerantTrackConverter))] public required Track Track { get; init; }
    [JsonPropertyName("playing")] public bool Playing { get; init; }
    [JsonPropertyName("position_ms")] public int PositionMs { get; init; }
    [JsonPropertyName("context"), JsonConverter(typeof(LenientConverter<PresenceContext>))] public PresenceContext? Context { get; init; }
    [JsonPropertyName("updated_at")] public required ServerTime UpdatedAt { get; init; }
    /// <summary>Lo stato scritto e la nota veloce di chi ascolta; nulli se non ci sono o sono scaduti.</summary>
    [JsonPropertyName("status")] public ProfileStatus? Status { get; init; }
    [JsonPropertyName("note")] public ProfileNote? Note { get; init; }

    [JsonIgnore] public string Id => User.Id;

    /// <summary>Dove dovrebbe essere arrivato adesso, se sta suonando: la posizione mandata più il tempo passato da allora.</summary>
    public int EstimatedPositionMs(DateTimeOffset? now = null) =>
        PlaybackEstimate.PositionMs(PositionMs, Playing, UpdatedAt, Track.DurationMs, now ?? DateTimeOffset.UtcNow);

    /// <summary>Lo stesso ascolto nella forma del profilo (senza l'utente).</summary>
    [JsonIgnore] public NowPlaying NowPlaying => new() { Track = Track, Playing = Playing, PositionMs = PositionMs, Context = Context, UpdatedAt = UpdatedAt };
}

/// <summary>
/// La risposta di <c>PUT /v1/me/presence</c>: falso quando la condivisione è spenta o c'è una sessione privata (il tempo
/// di ascolto si conta lo stesso).
/// </summary>
public sealed record PresenceResult(
    [property: JsonPropertyName("shared")] bool Shared,
    // Ogni quanti secondi ripetere la presenza mentre suona, deciso dal server (nullo dai server di prima).
    [property: JsonPropertyName("presence_seconds")] int? PresenceSeconds = null);
