// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Notifications.swift.
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary>Il tipo di una notifica. Uno nuovo, che questo client non conosce ancora, resta com'è scritto.</summary>
[JsonConverter(typeof(OpenValueConverter<NotificationKind>))]
public readonly record struct NotificationKind(string RawValue) : IOpenValue<NotificationKind>
{
    public static NotificationKind Create(string rawValue) => new(rawValue);
    public static readonly NotificationKind FriendRequest = new("friend_request");
    public static readonly NotificationKind FriendAccepted = new("friend_accepted");
    public static readonly NotificationKind JamInvite = new("jam_invite");
    public static readonly NotificationKind PlaylistInvite = new("playlist_invite");
    public static readonly NotificationKind Badge = new("badge");
    public override string ToString() => RawValue;
}

/// <summary>I dettagli di una notifica, letti col loro tipo.</summary>
public abstract record NotificationPayload
{
    public sealed record FriendRequest(string RequestId) : NotificationPayload;
    public sealed record FriendAccepted : NotificationPayload;
    public sealed record JamInvite(string Code) : NotificationPayload;
    public sealed record PlaylistInvite(string PlaylistId, string Name) : NotificationPayload;
    public sealed record Badge(BadgeId Id, string? Season, int? Rank, int? Tier) : NotificationPayload;
    /// <summary>Un tipo che questo client non conosce, o dati che non hanno la forma attesa: restano in <see cref="AppNotification.Data"/>.</summary>
    public sealed record Unknown : NotificationPayload;
}

public sealed record AppNotification
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("kind")] public required NotificationKind Kind { get; init; }
    /// <summary>Chi l'ha fatta nascere; nullo per i badge.</summary>
    [JsonPropertyName("from")] public CompactUser? From { get; init; }
    [JsonPropertyName("data"), JsonConverter(typeof(LenientConverter<ValueMap<JsonValue>>))]
    public ValueMap<JsonValue> Data { get; init => field = value ?? ValueMap<JsonValue>.Empty; } = ValueMap<JsonValue>.Empty;
    [JsonPropertyName("created_at")] public required ServerTime CreatedAt { get; init; }
    [JsonPropertyName("read")] public bool Read { get; init; }

    [JsonIgnore]
    public NotificationPayload Payload
    {
        get
        {
            string? Text(string key) => Data.TryGetValue(key, out var value) ? value.StringValue : null;
            int? Number(string key) => Data.TryGetValue(key, out var value) ? value.IntValue : null;
            if (Kind == NotificationKind.FriendRequest)
                return Text("request_id") is { } id ? new NotificationPayload.FriendRequest(id) : new NotificationPayload.Unknown();
            if (Kind == NotificationKind.FriendAccepted)
                return new NotificationPayload.FriendAccepted();
            if (Kind == NotificationKind.JamInvite)
                return Text("code") is { } code ? new NotificationPayload.JamInvite(code) : new NotificationPayload.Unknown();
            if (Kind == NotificationKind.PlaylistInvite)
                return Text("playlist_id") is { } playlist ? new NotificationPayload.PlaylistInvite(playlist, Text("name") ?? "") : new NotificationPayload.Unknown();
            if (Kind == NotificationKind.Badge)
                return Text("badge_id") is { } badge
                    ? new NotificationPayload.Badge(BadgeId.Create(badge), Text("season"), Number("rank"), Number("tier"))
                    : new NotificationPayload.Unknown();
            return new NotificationPayload.Unknown();
        }
    }
}

/// <summary><c>GET /v1/notifications</c>: le più recenti per prime, e quante sono ancora da leggere.</summary>
public sealed record NotificationsPage
{
    [JsonPropertyName("items")] public ValueList<AppNotification> Items { get; init => field = value ?? []; } = [];
    [JsonPropertyName("next_cursor")] public string? NextCursor { get; init; }
    [JsonPropertyName("unread")] public int Unread { get; init; }
}
