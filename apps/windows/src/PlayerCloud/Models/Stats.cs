// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Stats.swift.
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary><c>GET /v1/me/stats</c>: il proprio tempo di ascolto. Lo accredita il server, il client non lo dichiara mai.</summary>
public sealed record MyStats
{
    public sealed record SeasonStats
    {
        /// <summary>La stagione: un mese di calendario in UTC, <c>YYYY-MM</c>.</summary>
        [JsonPropertyName("id")] public required string Id { get; init; }
        /// <summary>Il totale vero.</summary>
        [JsonPropertyName("seconds")] public required int Seconds { get; init; }
        /// <summary>Quello che conta in classifica: al massimo 12 ore per giorno UTC.</summary>
        [JsonPropertyName("counted_seconds")] public required int CountedSeconds { get; init; }
        /// <summary>Nullo per chi è fuori dalla classifica o non ha tempo contato.</summary>
        [JsonPropertyName("rank")] public int? Rank { get; init; }
    }

    public sealed record Day(
        // Il giorno UTC, `YYYY-MM-DD`.
        [property: JsonPropertyName("day")] string Date,
        [property: JsonPropertyName("seconds")] int Seconds)
    {
        [JsonIgnore] public string Id => Date;
    }

    [JsonPropertyName("total_seconds")] public required int TotalSeconds { get; init; }
    [JsonPropertyName("season")] public required SeasonStats Season { get; init; }
    /// <summary>Giorni UTC di fila con almeno 10 minuti; 0 dopo un giorno intero saltato.</summary>
    [JsonPropertyName("streak_days")] public required int StreakDays { get; init; }
    [JsonPropertyName("best_streak_days")] public required int BestStreakDays { get; init; }
    /// <summary>Gli ultimi 30 giorni UTC, dal più vecchio, zeri compresi.</summary>
    [JsonPropertyName("days")] public required ValueList<Day> Days { get; init; }
    /// <summary>Le stanze ospitate in cui sono entrate almeno 3 persone (il badge host). Nullo da un server più vecchio.</summary>
    [JsonPropertyName("rooms_hosted")] public int? RoomsHosted { get; init; }
    /// <summary>Le persone che seguono la mia playlist pubblica più seguita (i badge del curatore). Nullo da un server più vecchio.</summary>
    [JsonPropertyName("top_playlist_followers")] public int? TopPlaylistFollowers { get; init; }
}

/// <summary><c>GET /v1/users/:handle/stats</c>: i numeri pubblici di un altro. Tutti nulli se ha spento la classifica.</summary>
public sealed record UserStats
{
    public sealed record SeasonRank
    {
        [JsonPropertyName("id")] public required string Id { get; init; }
        [JsonPropertyName("rank")] public int? Rank { get; init; }
    }

    /// <summary>Ore intere ascoltate in tutto.</summary>
    [JsonPropertyName("total_hours")] public int? TotalHours { get; init; }
    [JsonPropertyName("season")] public required SeasonRank Season { get; init; }
}

/// <summary>Una stagione: un mese di calendario in UTC.</summary>
public sealed record Season
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("starts_at")] public required ServerTime StartsAt { get; init; }
    /// <summary>La fine, esclusa.</summary>
    [JsonPropertyName("ends_at")] public required ServerTime EndsAt { get; init; }
    /// <summary>Vero per una stagione passata: il risultato è quello fermato alla chiusura.</summary>
    [JsonPropertyName("final")] public required bool Final { get; init; }
}

/// <summary>Il bordo della scheda dei membri: <c>gold</c>, <c>shadow</c> o <c>neon</c> (un vecchio <c>dither</c> è <c>neon</c>).</summary>
public sealed record LookPlate([property: JsonPropertyName("style")] string Style);

/// <summary>
/// Come la persona veste il suo profilo, perché la voce si disegni come una piccola scheda: anello, effetto e carattere del
/// nome, tinte, bordo e banner. Le regole sono quelle del profilo, sui badge di oggi. <c>Plate</c>, gli stili dei membri
/// dell'anello e <c>Banner</c> li ha solo chi ha i bonus (<c>Member</c>): il server li toglie agli altri.
/// </summary>
public sealed record LeaderboardLook
{
    [JsonPropertyName("avatar_ring")] public AvatarRing? AvatarRing { get; init; }
    [JsonPropertyName("name_effect")] public NameEffect NameEffect { get; init; } = NameEffect.None;
    [JsonPropertyName("theme")] public ProfileTheme? Theme { get; init; }
    [JsonPropertyName("plate")] public LookPlate? Plate { get; init; }
    [JsonPropertyName("banner")] public MediaImage? Banner { get; init; }
    [JsonPropertyName("member")] public bool Member { get; init; }
}

public sealed record LeaderboardEntry
{
    [JsonPropertyName("rank")] public required int Rank { get; init; }
    [JsonPropertyName("user")] public required CompactUser User { get; init; }
    /// <summary>I secondi che contano.</summary>
    [JsonPropertyName("seconds")] public required int Seconds { get; init; }
    /// <summary>L'aspetto della persona; nullo da un server che non lo manda (la voce si disegna come prima).</summary>
    [JsonPropertyName("look")] public LeaderboardLook? Look { get; init; }

    [JsonIgnore] public string Id => User.Id;
}

/// <summary><c>GET /v1/leaderboard</c>.</summary>
public sealed record Leaderboard
{
    public sealed record Mine
    {
        [JsonPropertyName("rank")] public required int Rank { get; init; }
        [JsonPropertyName("seconds")] public required int Seconds { get; init; }
    }

    [JsonPropertyName("season")] public required Season Season { get; init; }
    [JsonPropertyName("entries")] public required ValueList<LeaderboardEntry> Entries { get; init; }
    /// <summary>La propria posizione, anche fuori dai primi; nulla se non si è in classifica.</summary>
    [JsonPropertyName("me")] public Mine? Me { get; init; }
}

/// <summary>Fra chi si fa la classifica.</summary>
public enum LeaderboardScope
{
    Global,
    /// <summary>Chi chiede e i suoi amici, in ordine fra loro.</summary>
    Friends,
}

/// <summary>Una stagione chiusa, col campione e i primi dieci (<c>GET /v1/seasons</c>).</summary>
public sealed record ClosedSeason
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("starts_at")] public required ServerTime StartsAt { get; init; }
    [JsonPropertyName("ends_at")] public required ServerTime EndsAt { get; init; }
    [JsonPropertyName("final")] public required bool Final { get; init; }
    [JsonPropertyName("closed_at")] public required ServerTime ClosedAt { get; init; }
    [JsonPropertyName("champion")] public LeaderboardEntry? Champion { get; init; }
    [JsonPropertyName("top")] public required ValueList<LeaderboardEntry> Top { get; init; }
}
