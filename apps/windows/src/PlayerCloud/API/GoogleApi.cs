// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/GoogleAPI.swift.
using System.Text.Json.Serialization;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record GoogleLinkFinish(
        [property: JsonPropertyName("ticket")] string Ticket,
        [property: JsonPropertyName("verifier")] string Verifier);

    sealed record GoogleLinked
    {
        [JsonPropertyName("google")] public required bool Google { get; init; }
    }

    /// <summary>
    /// Comincia l'accesso con Google: l'indirizzo da aprire nel browser (<c>GET /v1/auth/google/start</c>) e il segreto da
    /// tenere. Nessuna richiesta parte da qui. Il ritorno è lo stesso dell'accesso con Discord: il biglietto si scambia con
    /// <see cref="ExchangeDiscordTicketAsync"/>, che chiama <c>POST /v1/auth/exchange</c>, comune ai due accessi.
    /// Con <paramref name="returnPort"/> il server riporta il browser su <c>http://127.0.0.1:&lt;porta&gt;/callback</c> (<see cref="LoopbackReceiver"/>).
    /// </summary>
    public DiscordAttempt StartGoogleSignIn(Pkce? pkce = null, int? returnPort = null) => StartSignIn("google", pkce ?? new Pkce(), returnPort);

    /// <summary>
    /// Comincia il collegamento di Google all'account già aperto (<c>POST /v1/me/google/link/start</c>): l'indirizzo da
    /// aprire nel browser e il segreto da tenere. Con <paramref name="returnPort"/> il server riporta il biglietto all'app.
    /// </summary>
    public async Task<DiscordAttempt> StartGoogleLinkAsync(Pkce? pkce = null, int? returnPort = null, CancellationToken cancellationToken = default)
    {
        pkce ??= new Pkce();
        var result = await JsonAsync<LinkUrl>("POST", ["me", "google", "link", "start"], body: new ChallengeBody(pkce.Challenge, returnPort),
                                              cancellationToken: cancellationToken).ConfigureAwait(false);
        return new DiscordAttempt(DiscordAttemptKind.Link, result.Url, pkce.Verifier);
    }

    /// <summary>Chiude il collegamento (<c>POST /v1/me/google/link/finish</c>). Codice <c>google_taken</c> se quel Google è di un altro account.</summary>
    public async Task FinishGoogleLinkAsync(string ticket, string verifier, CancellationToken cancellationToken = default)
    {
        await JsonAsync<GoogleLinked>("POST", ["me", "google", "link", "finish"], body: new GoogleLinkFinish(ticket, verifier),
                                      cancellationToken: cancellationToken).ConfigureAwait(false);
        UpdateRemembered(user => user with { GoogleConnected = true });
    }

    /// <summary><c>DELETE /v1/me/google</c>: scollega Google. Codice <c>last_sign_in_method</c> se è l'unico modo per entrare.</summary>
    public async Task UnlinkGoogleAsync(CancellationToken cancellationToken = default)
    {
        await SendAsync("DELETE", ["me", "google"], cancellationToken: cancellationToken).ConfigureAwait(false);
        UpdateRemembered(user => user with { GoogleConnected = false });
    }
}
