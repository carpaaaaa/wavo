// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/StatsAPI.swift.
// Tempo di ascolto, classifica e stagioni; notifiche; badge dati a mano.
using System.Text.Json.Serialization;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record ReadBody([property: JsonPropertyName("up_to")] ServerTime? UpTo);

    sealed record BadgeBody(
        [property: JsonPropertyName("handle")] string Handle,
        [property: JsonPropertyName("badge")] BadgeId Badge,
        [property: JsonPropertyName("tier")] int? Tier);

    /// <summary><c>GET /v1/me/stats</c>: i propri numeri, sempre, anche per chi non sta in classifica.</summary>
    public Task<MyStats> MyStatsAsync(CancellationToken cancellationToken = default) =>
        JsonAsync<MyStats>("GET", ["me", "stats"], cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/users/:handle/stats</c>: la parte pubblica dei numeri di un altro.</summary>
    public Task<UserStats> UserStatsAsync(string handle, CancellationToken cancellationToken = default) =>
        JsonAsync<UserStats>("GET", ["users", HandleRules.Normalize(handle), "stats"], cancellationToken: cancellationToken);

    /// <summary>
    /// <c>GET /v1/leaderboard</c>: la classifica di una stagione. <paramref name="season"/> nullo: quella in corso; se no un mese
    /// passato <c>YYYY-MM</c>. <paramref name="limit"/> da 1 a 100 (di base 50).
    /// </summary>
    public Task<Leaderboard> LeaderboardAsync(string? season = null, LeaderboardScope scope = LeaderboardScope.Global, int? limit = null,
                                              CancellationToken cancellationToken = default) =>
        JsonAsync<Leaderboard>("GET", ["leaderboard"], query: Query(
            ("season", season ?? "current"), ("scope", scope == LeaderboardScope.Friends ? "friends" : "global"), ("limit", Text(limit))),
            cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/seasons</c>: le stagioni chiuse, dalla più recente, ognuna col campione e i primi dieci. A pagine.</summary>
    public Task<Page<ClosedSeason>> SeasonsAsync(string? cursor = null, int? limit = null, CancellationToken cancellationToken = default) =>
        JsonAsync<Page<ClosedSeason>>("GET", ["seasons"], query: Query(("cursor", cursor), ("limit", Text(limit))), cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/notifications</c>: le più recenti per prime. <paramref name="since"/>: solo quelle nate dopo quel momento.</summary>
    public Task<NotificationsPage> NotificationsAsync(ServerTime? since = null, string? cursor = null, int? limit = null,
                                                      CancellationToken cancellationToken = default) =>
        JsonAsync<NotificationsPage>("GET", ["notifications"], query: Query(("since", since?.ToString()), ("cursor", cursor), ("limit", Text(limit))),
                                     cancellationToken: cancellationToken);

    /// <summary><c>POST /v1/notifications/read</c>: segna come lette tutte quelle fino a <paramref name="upTo"/> (di base: fino a ora).</summary>
    public Task MarkNotificationsReadAsync(ServerTime? upTo = null, CancellationToken cancellationToken = default) =>
        SendAsync("POST", ["notifications", "read"], body: new ReadBody(upTo), cancellationToken: cancellationToken);

    /// <summary>
    /// <c>POST /v1/admin/badges</c>: dà un badge a mano. Solo gli amministratori (<see cref="ApiErrorKind.Forbidden"/> per gli altri) e solo
    /// <c>founder</c>, <c>founder_friend</c>, <c>contributor</c>, <c>supporter</c> e <c>member</c> (che vuole <paramref name="tier"/> 1, 2 o 3).
    /// </summary>
    public async Task<ValueList<Badge>> GrantBadgeAsync(string handle, BadgeId badge, int? tier = null, CancellationToken cancellationToken = default) =>
        (await JsonAsync<BadgeList>("POST", ["admin", "badges"], body: new BadgeBody(handle, badge, tier), cancellationToken: cancellationToken)
            .ConfigureAwait(false)).Badges;

    /// <summary><c>DELETE /v1/admin/badges</c>.</summary>
    public Task RevokeBadgeAsync(string handle, BadgeId badge, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["admin", "badges"], body: new BadgeBody(handle, badge, null), cancellationToken: cancellationToken);
}
