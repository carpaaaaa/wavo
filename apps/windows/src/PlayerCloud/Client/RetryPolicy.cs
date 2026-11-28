// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Client/RetryPolicy.swift.
namespace PlayerCloud;

/// <summary>
/// Quando il client riprova da solo una richiesta respinta per un motivo che passa.
/// <list type="bullet">
/// <item>«Troppe richieste» (429): si aspetta quanto dice <c>Retry-After</c> (o <see cref="DefaultWait"/>) e si riprova
/// qualunque richiesta, perché un 429 vuol dire che il lavoro non è stato fatto. Le attese lunghe (troppi tentativi
/// d'accesso, cambi di nome) non si aspettano: l'errore va subito a chi ha chiesto.</item>
/// <item>Server in difficoltà (5xx): si riprova solo quello che si può ripetere senza effetti doppi (GET, HEAD, PUT,
/// DELETE).</item>
/// </list>
/// </summary>
/// <param name="Attempts">Quante volte si riprova, al massimo.</param>
/// <param name="DefaultWait">L'attesa dopo un 429 senza <c>Retry-After</c>, in secondi.</param>
/// <param name="MaxWait">Oltre questa attesa non si riprova.</param>
/// <param name="ServerBackoff">La prima attesa dopo un 5xx; raddoppia a ogni tentativo.</param>
public sealed record RetryPolicy(int Attempts, double DefaultWait, double MaxWait, double ServerBackoff)
{
    public static readonly RetryPolicy None = new(0, 0, 0, 0);

    /// <summary>
    /// Per l'app. Davanti al server c'è un limite per rete (60 richieste in 10 secondi, poi 10 secondi fermi), che
    /// risponde 429 senza <c>Retry-After</c>: 11 secondi bastano a uscirne.
    /// </summary>
    public static readonly RetryPolicy Standard = new(3, 11, 30, 1);

    /// <summary>Codici di 429 che non passano in pochi secondi.</summary>
    internal static readonly IReadOnlySet<string> LongLimits = new HashSet<string> { "too_many_attempts", "handle_change_limit" };

    static readonly string[] Repeatable = ["GET", "HEAD", "PUT", "DELETE"];

    /// <summary>I secondi da aspettare prima del tentativo <paramref name="attempt"/> + 1, o nullo se non si riprova.</summary>
    public double? Wait(ApiError error, string method, int attempt)
    {
        if (attempt >= Attempts) return null;
        switch (error.Kind)
        {
            case ApiErrorKind.RateLimited:
                if (error.Code is { } code && LongLimits.Contains(code)) return null;
                var wait = (error.RetryAfter ?? error.Failure?.RetryAfter) is { } retryAfter ? Math.Max(retryAfter, 1) : DefaultWait;
                return wait <= MaxWait ? wait : null;
            case ApiErrorKind.Server or ApiErrorKind.InvalidResponse:
                if (error.Status is not (>= 500 and <= 599) || !Repeatable.Contains(method.ToUpperInvariant())) return null;
                return ServerBackoff * Math.Pow(2, attempt);
            default:
                return null;
        }
    }
}
