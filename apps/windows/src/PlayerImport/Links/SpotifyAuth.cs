// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Links/SpotifyAuth.swift.
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

namespace PlayerImport;

/// <summary>La prova PKCE (RFC 7636): chi chiede il codice dimostra dopo di essere lo stesso che l'ha chiesto, senza segreti nell'app.</summary>
public static class Pkce
{
    /// <summary>Un verificatore casuale di 64 caratteri, dall'alfabeto ammesso.</summary>
    public static string MakeVerifier() => Base64Url(RandomNumberGenerator.GetBytes(48));

    /// <summary>Il valore che torna indietro col codice: serve a riconoscere la propria richiesta.</summary>
    public static string MakeState() => Base64Url(RandomNumberGenerator.GetBytes(16));

    /// <summary>La sfida S256: SHA-256 del verificatore, in base64 per indirizzi e senza riempimento.</summary>
    public static string Challenge(string verifier) => Base64Url(ImportDigest.Sha256(Encoding.UTF8.GetBytes(verifier)));

    internal static string Base64Url(byte[] data) => Convert.ToBase64String(data).Replace('+', '-').Replace('/', '_').Replace("=", "");
}

/// <summary>Il permesso che la persona ha dato alla propria app.</summary>
public sealed record SpotifyToken(
    [property: JsonPropertyName("accessToken")] string AccessToken,
    [property: JsonPropertyName("refreshToken")] string? RefreshToken,
    [property: JsonPropertyName("expiresAt")] DateTimeOffset ExpiresAt,
    [property: JsonPropertyName("scope")] string? Scope = null)
{
    /// <summary>Scaduto, o a meno di un minuto dalla scadenza.</summary>
    public bool IsExpired(DateTimeOffset? now = null) => (ExpiresAt - (now ?? DateTimeOffset.UtcNow)).TotalSeconds < 60;
}

/// <summary>
/// L'accesso ufficiale di Spotify con il codice di autorizzazione e PKCE. L'identificativo dell'app è quello che la
/// persona ha creato per sé nel pannello degli sviluppatori: qui non ce n'è nessuno, e nessun segreto.
/// </summary>
public sealed record SpotifyAuth(string ClientId, string RedirectUri, IReadOnlyList<string>? Scopes = null)
{
    /// <summary>Solo leggere: playlist (anche private e condivise), brani e album salvati, artisti seguiti.</summary>
    public static readonly IReadOnlyList<string> ReadScopes = ["playlist-read-private", "playlist-read-collaborative", "user-library-read", "user-follow-read"];
    const string AuthorizeEndpoint = "https://accounts.spotify.com/authorize";
    const string TokenEndpoint = "https://accounts.spotify.com/api/token";

    public IReadOnlyList<string> Scopes { get; init; } = Scopes ?? ReadScopes;

    /// <summary>Quello che serve per aprire la pagina di consenso e, al ritorno, chiudere il giro.</summary>
    public sealed record Request(Uri Url, string Verifier, string State);

    public Request? MakeRequest(string? verifier = null, string? state = null)
    {
        verifier ??= Pkce.MakeVerifier();
        state ??= Pkce.MakeState();
        // i valori si codificano per intero: l'indirizzo di ritorno ha dentro «:» e «/»
        var query = FormEncode([
            ("client_id", ClientId), ("response_type", "code"), ("redirect_uri", RedirectUri),
            ("code_challenge_method", "S256"), ("code_challenge", Pkce.Challenge(verifier)),
            ("scope", string.Join(" ", Scopes)), ("state", state),
        ]);
        return Urls.Parse(AuthorizeEndpoint + "?" + query) is { } url ? new Request(url, verifier, state) : null;
    }

    /// <summary>Il codice dentro l'indirizzo di ritorno. Un <c>state</c> diverso da quello mandato vuol dire che non è la nostra richiesta.</summary>
    public string Code(Uri callback, string expectedState)
    {
        var items = Urls.QueryItems(callback.OriginalString);
        string? Value(string name) => items.FirstOrDefault(i => i.Name == name).Value;
        if (Value("error") is { } failure)
            throw new ImportException(new ImportError.OAuth(failure == "access_denied" ? "access was not granted" : failure));
        if (Value("state") != expectedState) throw new ImportException(new ImportError.OAuth("the answer does not belong to this request"));
        if (Value("code") is not { Length: > 0 } code) throw new ImportException(new ImportError.OAuth("the answer carries no code"));
        return code;
    }

    /// <summary>Scambia il codice col permesso.</summary>
    public Task<SpotifyToken> ExchangeAsync(string code, string verifier, HttpClient http, ClientIdentity identity, DateTimeOffset? now = null,
        CancellationToken cancellationToken = default) =>
        TokenAsync([("grant_type", "authorization_code"), ("code", code), ("redirect_uri", RedirectUri), ("client_id", ClientId), ("code_verifier", verifier)],
            null, http, identity, now ?? DateTimeOffset.UtcNow, cancellationToken);

    /// <summary>Rinnova il permesso scaduto. Se la risposta non porta un nuovo codice di rinnovo, resta buono quello vecchio.</summary>
    public Task<SpotifyToken> RefreshAsync(SpotifyToken token, HttpClient http, ClientIdentity identity, DateTimeOffset? now = null,
        CancellationToken cancellationToken = default)
    {
        if (token.RefreshToken is not { } refreshToken) throw new ImportException(ImportError.Unauthorized);
        return TokenAsync([("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", ClientId)],
            refreshToken, http, identity, now ?? DateTimeOffset.UtcNow, cancellationToken);
    }

    async Task<SpotifyToken> TokenAsync((string, string)[] form, string? previousRefresh, HttpClient http, ClientIdentity identity, DateTimeOffset now,
        CancellationToken cancellationToken)
    {
        var url = Urls.Parse(TokenEndpoint) ?? throw new ImportException(new ImportError.OAuth("bad endpoint"));
        var response = await ImportHttp.PostFormAsync(http, url, identity, FormEncode(form), cancellationToken).ConfigureAwait(false);
        return ReadToken(response, previousRefresh, now, 31_536_000);
    }

    /// <summary>La risposta di un servizio di accesso: il permesso, o l'errore che ha scritto.</summary>
    internal static SpotifyToken ReadToken(HttpAnswer response, string? previousRefresh, DateTimeOffset now, long maxLifetime)
    {
        var dict = JsonTree.Dict(JsonTree.Parse(response.Body)) ?? [];
        if (!response.IsSuccess)
        {
            var reason = string.Join(": ", new[] { JsonTree.Text(dict.Get("error")), JsonTree.Text(dict.Get("error_description")) }.OfType<string>());
            throw new ImportException(new ImportError.OAuth(reason.Length == 0 ? $"HTTP {response.Status}" : reason));
        }
        if (JsonTree.Text(dict.Get("access_token")) is not { } access) throw new ImportException(new ImportError.OAuth("the answer carries no access token"));
        var lifetime = Math.Min(Math.Max(JsonTree.Long(dict.Get("expires_in")) ?? 3600, 0), maxLifetime);
        return new SpotifyToken(access, JsonTree.Text(dict.Get("refresh_token")) ?? previousRefresh, now.AddSeconds(lifetime), JsonTree.Text(dict.Get("scope")));
    }

    /// <summary>Chiave=valore uniti da «&amp;», con tutto codificato tranne lettere, cifre e «-._~».</summary>
    internal static string FormEncode(IEnumerable<(string Name, string Value)> pairs)
    {
        static string Encode(string text)
        {
            var sb = new StringBuilder();
            foreach (var b in Encoding.UTF8.GetBytes(text))
            {
                var c = (char)b;
                if (b < 128 && (char.IsAsciiLetterOrDigit(c) || c is '-' or '.' or '_' or '~')) sb.Append(c);
                else sb.Append('%').Append(b.ToString("X2", System.Globalization.CultureInfo.InvariantCulture));
            }
            return sb.ToString();
        }
        return string.Join("&", pairs.Select(p => $"{Encode(p.Name)}={Encode(p.Value)}"));
    }
}

/// <summary>Chi dà il permesso da mandare con le richieste, e lo rinnova quando serve.</summary>
public interface ISpotifyTokenSource
{
    Task<string> AccessTokenAsync(bool forceRefresh, CancellationToken cancellationToken = default);
}

/// <summary>
/// Un permesso preso da una sessione aperta altrove (la pagina del servizio dentro l'app, con l'accesso fatto lì): chi
/// lo passa sa anche rinnovarlo, quando <c>forceRefresh</c> lo chiede dopo un rifiuto.
/// </summary>
public sealed class SessionToken(Func<bool, CancellationToken, Task<string>> provide) : ISpotifyTokenSource
{
    public Task<string> AccessTokenAsync(bool forceRefresh, CancellationToken cancellationToken = default) => provide(forceRefresh, cancellationToken);
}

/// <summary>Tiene il permesso, lo rinnova alla scadenza e avvisa quando cambia, così l'app lo può conservare al sicuro.</summary>
public sealed class SpotifySession(SpotifyAuth auth, SpotifyToken token, HttpClient http, ClientIdentity identity,
    Func<SpotifyToken, Task>? onChange = null) : ISpotifyTokenSource
{
    readonly object gate = new();
    Task<SpotifyToken>? refreshing;
    SpotifyToken token = token;

    public SpotifyToken Token { get { lock (gate) return token; } }

    public async Task<string> AccessTokenAsync(bool forceRefresh, CancellationToken cancellationToken = default)
    {
        Task<SpotifyToken> task;
        lock (gate)
        {
            if (!forceRefresh && !token.IsExpired()) return token.AccessToken;
            // due richieste che arrivano insieme aspettano lo stesso rinnovo
            task = refreshing ??= Task.Run(RefreshAsync, CancellationToken.None);
        }
        var fresh = await task.WaitAsync(cancellationToken).ConfigureAwait(false);
        return fresh.AccessToken;
    }

    async Task<SpotifyToken> RefreshAsync()
    {
        try
        {
            SpotifyToken current;
            lock (gate) current = token;
            var fresh = await auth.RefreshAsync(current, http, identity).ConfigureAwait(false);
            lock (gate) token = fresh;
            if (onChange is not null) await onChange(fresh).ConfigureAwait(false);
            return fresh;
        }
        finally
        {
            lock (gate) refreshing = null;
        }
    }
}
