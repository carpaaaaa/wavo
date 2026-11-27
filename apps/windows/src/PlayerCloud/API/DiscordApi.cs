// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/DiscordAPI.swift.
// Accesso con Discord. Il giro passa dal browser e finisce con un biglietto monouso che vale solo per chi conosce
// il segreto con cui il giro è partito. Qui non si apre nessun browser: il pacchetto dà l'indirizzo da aprire e
// riceve l'indirizzo con cui la pagina di ritorno riapre l'app (o il ritorno su 127.0.0.1, LoopbackReceiver).
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

namespace PlayerCloud;

/// <summary>
/// Il segreto dell'app e la sua impronta, come in PKCE: al server va solo l'impronta (<see cref="Challenge"/>), il segreto
/// (<see cref="Verifier"/>) si presenta alla fine insieme al biglietto.
/// </summary>
/// <param name="Verifier">Da 43 a 128 caratteri fra lettere, cifre e <c>-._~</c>.</param>
public sealed record Pkce(string Verifier)
{
    /// <summary>Un segreto nuovo: 32 byte a caso, 43 caratteri.</summary>
    public Pkce() : this(Base64Url.Encode(RandomNumberGenerator.GetBytes(32))) { }

    /// <summary>Lo SHA-256 del segreto in base64 per indirizzi, senza riempimento: 43 caratteri.</summary>
    public string Challenge => ChallengeFor(Verifier);

    public static string ChallengeFor(string verifier) => Base64Url.Encode(Sha256.Digest(Encoding.UTF8.GetBytes(verifier)));
}

/// <summary>Che giro è: entrare con un account esterno, o collegarlo a quello già aperto.</summary>
public enum DiscordAttemptKind
{
    /// <summary>Entrare (o creare l'account) con Discord o Google.</summary>
    SignIn,
    /// <summary>Collegare Discord o Google all'account già aperto.</summary>
    Link,
}

/// <summary>Un giro cominciato: l'indirizzo da aprire nel browser e il segreto da tenere finché l'app non viene riaperta.</summary>
public sealed record DiscordAttempt(DiscordAttemptKind Kind, Uri Url, string Verifier);

/// <summary>
/// L'indirizzo con cui la pagina di ritorno riapre l'app: <c>&lt;schema&gt;://accesso?ticket=…</c> dopo un accesso,
/// <c>&lt;schema&gt;://discord?ticket=…</c> dopo un collegamento.
/// </summary>
public sealed record DiscordCallback(DiscordAttemptKind Kind, string Ticket)
{
    public static DiscordCallback SignIn(string ticket) => new(DiscordAttemptKind.SignIn, ticket);
    public static DiscordCallback Link(string ticket) => new(DiscordAttemptKind.Link, ticket);

    public enum ParseErrorKind
    {
        /// <summary>Non è un indirizzo di ritorno di questo giro (schema o destinazione diversi).</summary>
        NotACallback,
        /// <summary>Manca il biglietto, o non ha la forma di un biglietto.</summary>
        MissingTicket,
        /// <summary>È il ritorno dell'altro giro: un accesso dove si aspettava un collegamento, o viceversa.</summary>
        UnexpectedKind,
    }

    public sealed class ParseError(ParseErrorKind kind) : Exception($"Not a valid sign-in callback ({kind}).")
    {
        public ParseErrorKind Kind { get; } = kind;
    }

    /// <param name="scheme">Se dato, l'indirizzo deve avere questo schema (quello dell'app).</param>
    public static DiscordCallback Parse(Uri url, string? scheme = null) => Parse(url.OriginalString, scheme);

    /// <param name="scheme">Se dato, l'indirizzo deve avere questo schema (quello dell'app).</param>
    public static DiscordCallback Parse(string url, string? scheme = null)
    {
        var colon = url.IndexOf(':');
        if (colon <= 0) throw new ParseError(ParseErrorKind.NotACallback);
        if (scheme is not null && !string.Equals(url[..colon], scheme, StringComparison.OrdinalIgnoreCase)) throw new ParseError(ParseErrorKind.NotACallback);
        var rest = url[(colon + 1)..];
        var hash = rest.IndexOf('#');
        if (hash >= 0) rest = rest[..hash];
        var question = rest.IndexOf('?');
        var query = question >= 0 ? rest[(question + 1)..] : null;
        var hierarchy = question >= 0 ? rest[..question] : rest;

        // `schema://accesso?…` di norma; qualche sistema consegna `schema:accesso?…` o `schema:///accesso?…`.
        string? host = null;
        var path = hierarchy;
        if (hierarchy.StartsWith("//", StringComparison.Ordinal))
        {
            var authority = hierarchy[2..];
            var slash = authority.IndexOf('/');
            host = slash < 0 ? authority : authority[..slash];
            path = slash < 0 ? "" : authority[slash..];
        }
        var destination = !string.IsNullOrEmpty(host) ? host : path.Split('/', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? "";
        Func<string, DiscordCallback> make = destination.ToLowerInvariant() switch
        {
            "accesso" => SignIn,
            "discord" => Link,
            _ => throw new ParseError(ParseErrorKind.NotACallback),
        };
        var ticket = QueryValue(query, "ticket");
        if (ticket is null || !IsTicket(ticket)) throw new ParseError(ParseErrorKind.MissingTicket);
        return make(ticket);
    }

    /// <summary>Il primo valore di un parametro, decodificato.</summary>
    internal static string? QueryValue(string? query, string name)
    {
        if (query is null) return null;
        foreach (var pair in query.Split('&'))
        {
            var parts = pair.Split('=', 2);
            if (Unescape(parts[0]) == name) return parts.Length > 1 ? Unescape(parts[1]) : "";
        }
        return null;
    }

    static string Unescape(string text)
    {
        try { return Uri.UnescapeDataString(text); }
        catch (UriFormatException) { return text; }
    }

    /// <summary><c>atk_</c> più 32 caratteri base32, come li fa il server.</summary>
    internal static bool IsTicket(string text) =>
        text.StartsWith("atk_", StringComparison.Ordinal) && text.Length == 36 && text[4..].All(c => c is >= 'a' and <= 'z' or >= '2' and <= '7');
}

/// <summary>Com'è andato l'accesso dal browser.</summary>
/// <param name="NeedsHandleReview">
/// Vero per un account appena nato: l'handle l'ha proposto il server, e la persona lo sceglie (o lo conferma)
/// con <c>UpdateProfileAsync(new ProfilePatch { Handle = … })</c> senza che conti fra i cambi.
/// </param>
public sealed record DiscordSignIn(PrivateUser User, bool NeedsHandleReview);

public sealed partial class ApiClient
{
    sealed record ChallengeBody(
        [property: JsonPropertyName("challenge")] string Challenge,
        [property: JsonPropertyName("return_port")] int? ReturnPort);

    sealed record ExchangeBody(
        [property: JsonPropertyName("ticket")] string Ticket,
        [property: JsonPropertyName("verifier")] string Verifier,
        [property: JsonPropertyName("device")] string? Device);

    sealed record LinkUrl
    {
        [JsonPropertyName("url")] public required Uri Url { get; init; }
    }

    sealed record ExchangeResult
    {
        [JsonPropertyName("session_token")] public required string SessionToken { get; init; }
        [JsonPropertyName("user")] public required PrivateUser User { get; init; }
        [JsonPropertyName("needs_handle_review")] public bool? NeedsHandleReview { get; init; }
    }

    sealed record LinkResult
    {
        [JsonPropertyName("discord")] public required DiscordAccount Discord { get; init; }
    }

    /// <summary>L'indirizzo di partenza di un accesso dal browser: la challenge, il dispositivo e, se c'è, la porta del ritorno.</summary>
    DiscordAttempt StartSignIn(string provider, Pkce pkce, int? returnPort)
    {
        var query = new List<(string Name, string? Value)> { ("challenge", pkce.Challenge), ("device", Identity.Device) };
        if (returnPort is int port) query.Add(("return_port", port.ToString(CultureInfo.InvariantCulture)));
        return new DiscordAttempt(DiscordAttemptKind.SignIn, Url(BaseUrl, ["auth", provider, "start"], query), pkce.Verifier);
    }

    /// <summary>
    /// Comincia l'accesso con Discord: l'indirizzo da aprire nel browser (<c>GET /v1/auth/discord/start</c>) e il
    /// segreto da tenere. Nessuna richiesta parte da qui. Con <paramref name="returnPort"/> il server riporta il browser su
    /// <c>http://127.0.0.1:&lt;porta&gt;/callback</c> (<see cref="LoopbackReceiver"/>).
    /// </summary>
    public DiscordAttempt StartDiscordSignIn(Pkce? pkce = null, int? returnPort = null) => StartSignIn("discord", pkce ?? new Pkce(), returnPort);

    /// <summary>
    /// Finisce l'accesso: dall'indirizzo che ha riaperto l'app prende il biglietto e lo scambia con una sessione
    /// (<c>POST /v1/auth/exchange</c>). Il biglietto vale 60 secondi e una volta sola: <see cref="ApiErrorKind.InvalidTicket"/> se non vale più.
    /// </summary>
    public Task<DiscordSignIn> FinishDiscordSignInAsync(Uri callback, DiscordAttempt attempt, string? scheme = null, CancellationToken cancellationToken = default)
    {
        var parsed = DiscordCallback.Parse(callback, scheme);
        if (attempt.Kind != DiscordAttemptKind.SignIn || parsed.Kind != DiscordAttemptKind.SignIn)
            throw new DiscordCallback.ParseError(DiscordCallback.ParseErrorKind.UnexpectedKind);
        return ExchangeDiscordTicketAsync(parsed.Ticket, attempt.Verifier, cancellationToken);
    }

    /// <summary><c>POST /v1/auth/exchange</c>: il biglietto diventa una sessione (vale per Discord e per Google).</summary>
    public async Task<DiscordSignIn> ExchangeDiscordTicketAsync(string ticket, string verifier, CancellationToken cancellationToken = default)
    {
        var result = await JsonAsync<ExchangeResult>("POST", ["auth", "exchange"], body: new ExchangeBody(ticket, verifier, Identity.Device),
                                                     authenticated: false, cancellationToken: cancellationToken).ConfigureAwait(false);
        Adopt(result.SessionToken, result.User);
        return new DiscordSignIn(result.User, result.NeedsHandleReview ?? result.User.NeedsHandleReview);
    }

    /// <summary>
    /// Comincia il collegamento di Discord all'account già aperto (<c>POST /v1/me/discord/link/start</c>): l'indirizzo
    /// da aprire nel browser e il segreto da tenere. <see cref="ApiErrorKind.NotConfigured"/> se il server non ha Discord.
    /// </summary>
    public async Task<DiscordAttempt> StartDiscordLinkAsync(Pkce? pkce = null, int? returnPort = null, CancellationToken cancellationToken = default)
    {
        pkce ??= new Pkce();
        var result = await JsonAsync<LinkUrl>("POST", ["me", "discord", "link", "start"], body: new ChallengeBody(pkce.Challenge, returnPort),
                                              cancellationToken: cancellationToken).ConfigureAwait(false);
        return new DiscordAttempt(DiscordAttemptKind.Link, result.Url, pkce.Verifier);
    }

    /// <summary>
    /// Finisce il collegamento: dall'indirizzo che ha riaperto l'app prende il biglietto e lo presenta con la
    /// sessione e il segreto (<c>POST /v1/me/discord/link/finish</c>). Vale solo per l'account che ha cominciato.
    /// <see cref="ApiErrorKind.InvalidTicket"/> se il biglietto non vale più, codice <c>discord_taken</c> se quel Discord è di un altro account.
    /// </summary>
    public Task<DiscordAccount> FinishDiscordLinkAsync(Uri callback, DiscordAttempt attempt, string? scheme = null, CancellationToken cancellationToken = default)
    {
        var parsed = DiscordCallback.Parse(callback, scheme);
        if (attempt.Kind != DiscordAttemptKind.Link || parsed.Kind != DiscordAttemptKind.Link)
            throw new DiscordCallback.ParseError(DiscordCallback.ParseErrorKind.UnexpectedKind);
        return FinishDiscordLinkAsync(parsed.Ticket, attempt.Verifier, cancellationToken);
    }

    /// <summary><c>POST /v1/me/discord/link/finish</c>.</summary>
    public async Task<DiscordAccount> FinishDiscordLinkAsync(string ticket, string verifier, CancellationToken cancellationToken = default)
    {
        var account = (await JsonAsync<LinkResult>("POST", ["me", "discord", "link", "finish"], body: new ExchangeBody(ticket, verifier, null),
                                                   cancellationToken: cancellationToken).ConfigureAwait(false)).Discord;
        UpdateRemembered(user => user with { Discord = account });
        return account;
    }

    /// <summary><c>DELETE /v1/me/discord</c>: scollega Discord. Codice <c>last_sign_in_method</c> se è l'unico modo per entrare.</summary>
    public async Task UnlinkDiscordAsync(CancellationToken cancellationToken = default)
    {
        await SendAsync("DELETE", ["me", "discord"], cancellationToken: cancellationToken).ConfigureAwait(false);
        UpdateRemembered(user => user with { Discord = null, Privacy = user.Privacy with { ShowDiscord = false } });
    }
}
