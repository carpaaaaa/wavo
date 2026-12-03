// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/LiveProfile.swift.
// Il profilo vivo: lo stato scritto che scade, la nota veloce di 24 ore, e per un amico cosa sta ascoltando e la
// stanza che ospita. Tutto facoltativo in lettura: un server più vecchio non manda niente di questo.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>
/// La nota veloce sopra la foto: poche parole (al massimo 60 caratteri) che durano 24 ore da quando si scrivono.
/// La scadenza la mette il server. La vedono gli amici e chi la scrive.
/// </summary>
public sealed record ProfileNote(
    string? Text = "",
    [property: JsonPropertyName("expires_at")] ServerTime? ExpiresAt = null,
    [property: JsonPropertyName("created_at")] ServerTime? CreatedAt = null)
{
    /// <summary>Il limite del server, in caratteri veri (un'emoji vale uno).</summary>
    public const int MaxCharacters = 60;
    /// <summary>Quanto dura, dal momento in cui si scrive.</summary>
    public static readonly TimeSpan Lifetime = TimeSpan.FromHours(24);

    [JsonPropertyName("text")] public string Text { get; init => field = value ?? ""; } = Text ?? "";

    /// <summary>Vero finché c'è del testo e non è scaduta.</summary>
    public bool IsActive(DateTimeOffset? now = null)
    {
        if (Text.Length == 0) return false;
        return ExpiresAt is not { } expires || expires.Date > (now ?? DateTimeOffset.UtcNow);
    }

    /// <summary>Questa nota se è ancora valida, altrimenti niente.</summary>
    public ProfileNote? IfActive(DateTimeOffset? now = null) => IsActive(now) ? this : null;
}

/// <summary>
/// Dove è arrivata una riproduzione adesso, da quello che ha detto l'ultima volta: la posizione di allora più il tempo
/// passato, solo se sta suonando, e mai oltre la fine del brano. Una stima senza chiedere niente al server.
/// </summary>
static class PlaybackEstimate
{
    public static int PositionMs(int positionMs, bool playing, ServerTime updatedAt, int? durationMs, DateTimeOffset now)
    {
        if (!playing) return positionMs;
        var elapsed = Math.Max(0, Coding.RoundedLong((now - updatedAt.Date).TotalMilliseconds));
        var position = positionMs + elapsed;
        return (int)(durationMs is int duration ? Math.Min(position, duration) : position);
    }
}

/// <summary>
/// Cosa sta ascoltando una persona, nel suo profilo (<c>now_playing</c>): solo per un amico che condivide. Gli stessi dati
/// di una voce di <c>GET /v1/friends/activity</c>, senza l'utente.
/// </summary>
public sealed record NowPlaying
{
    [JsonPropertyName("track"), JsonConverter(typeof(TolerantTrackConverter))] public required Track Track { get; init; }
    /// <summary>Falso se è in pausa o se l'ultimo aggiornamento è vecchio («ultimo ascolto»).</summary>
    [JsonPropertyName("playing")] public bool Playing { get; init; }
    /// <summary>Dov'era la riproduzione all'istante <see cref="UpdatedAt"/>.</summary>
    [JsonPropertyName("position_ms")] public int PositionMs { get; init; }
    [JsonPropertyName("context"), JsonConverter(typeof(LenientConverter<PresenceContext>))] public PresenceContext? Context { get; init; }
    [JsonPropertyName("updated_at")] public required ServerTime UpdatedAt { get; init; }

    /// <summary>
    /// Dove dovrebbe essere arrivato adesso: la posizione mandata più il tempo passato, solo se sta suonando, mai oltre
    /// la durata del brano.
    /// </summary>
    public int EstimatedPositionMs(DateTimeOffset? now = null) =>
        PlaybackEstimate.PositionMs(PositionMs, Playing, UpdatedAt, Track.DurationMs, now ?? DateTimeOffset.UtcNow);

    /// <summary>Vero se la stima è arrivata in fondo al brano (che si sappia quanto dura): oltre non c'è altro da muovere.</summary>
    public bool HasReachedEnd(DateTimeOffset? now = null) =>
        Playing && Track.DurationMs is int duration && EstimatedPositionMs(now) >= duration;
}

/// <summary>La stanza che una persona ospita adesso (<c>jam</c> nel suo profilo): basta il codice per entrare.</summary>
public sealed record JamHint([property: JsonPropertyName("code")] string Code);
