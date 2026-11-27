// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Badges.swift.
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary>
/// L'id di un badge. Il server conosce solo gli id: nomi e descrizioni li mette il client. Un id che non si
/// conosce ancora resta com'è.
/// </summary>
[JsonConverter(typeof(OpenValueConverter<BadgeId>))]
public readonly record struct BadgeId(string RawValue) : IOpenValue<BadgeId>
{
    public static BadgeId Create(string rawValue) => new(rawValue);

    public static readonly BadgeId Founder = new("founder");
    public static readonly BadgeId FounderFriend = new("founder_friend");
    public static readonly BadgeId Contributor = new("contributor");
    public static readonly BadgeId Member = new("member");
    public static readonly BadgeId Supporter = new("supporter");
    public static readonly BadgeId EarlySupporter = new("early_supporter");
    public static readonly BadgeId SeasonChampion = new("season_champion");
    public static readonly BadgeId SeasonPodium = new("season_podium");
    public static readonly BadgeId SeasonTop10 = new("season_top10");
    public static readonly BadgeId Minutes100k = new("minutes_100k");
    public static readonly BadgeId Minutes10k = new("minutes_10k");
    public static readonly BadgeId Minutes1k = new("minutes_1k");
    public static readonly BadgeId Streak100 = new("streak_100");
    public static readonly BadgeId Streak30 = new("streak_30");
    public static readonly BadgeId Streak7 = new("streak_7");
    public static readonly BadgeId Curator = new("curator");
    public static readonly BadgeId Curator100 = new("curator_100");
    public static readonly BadgeId Curator1k = new("curator_1k");
    public static readonly BadgeId Host = new("host");
    public static readonly BadgeId Mover = new("mover");

    /// <summary>Il catalogo nell'ordine del server, dal più raro: è l'ordine in cui i profili li elencano.</summary>
    public static readonly ValueList<BadgeId> Catalogue =
    [
        Founder, FounderFriend, Contributor, Member, Supporter, EarlySupporter, SeasonChampion, SeasonPodium,
        SeasonTop10, Minutes100k, Minutes10k, Minutes1k, Streak100, Streak30, Streak7, Curator1k, Curator100, Curator, Host, Mover,
    ];

    /// <summary>Falso per un id arrivato da un server più nuovo di questo client.</summary>
    public bool IsKnown => Catalogue.Contains(this);

    /// <summary>I badge di stagione: portano la stagione e la posizione, e si possono avere più volte.</summary>
    public bool IsSeasonal => this == SeasonChampion || this == SeasonPodium || this == SeasonTop10;

    public override string ToString() => RawValue;
}

/// <summary>Un badge di un profilo. Quelli di stagione hanno <see cref="Season"/> e <see cref="Rank"/>; <c>member</c> ha <see cref="Tier"/>.</summary>
public sealed record Badge(
    [property: JsonPropertyName("id")] BadgeId Id,
    [property: JsonPropertyName("awarded_at")] ServerTime AwardedAt,
    [property: JsonPropertyName("season")] string? Season = null,
    [property: JsonPropertyName("rank")] int? Rank = null,
    [property: JsonPropertyName("tier")] int? Tier = null)
{
    /// <summary>Lo stesso badge può tornare una volta per stagione: questa è la chiave che li distingue.</summary>
    [JsonIgnore] public FeaturedBadge Featured => new(Id, Season);
}

/// <summary>Un badge messo in evidenza sul profilo: l'id e, per quelli di stagione, la stagione.</summary>
public sealed record FeaturedBadge(
    [property: JsonPropertyName("id")] BadgeId Id,
    [property: JsonPropertyName("season")] string? Season = null);

sealed record BadgeList
{
    [JsonPropertyName("badges")] public required ValueList<Badge> Badges { get; init; }
}
