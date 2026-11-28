// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Client/APIClient.swift e HTTPTransport.swift. Al posto del
// trasporto di Swift c'è un HttpClient che si può dare da fuori (le prove ne danno uno con un gestore finto).
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Cosa è successo alla sessione: l'app lo osserva per mostrare l'accesso o il resto.</summary>
public abstract record SessionEvent
{
    /// <summary>Entrati (registrazione verificata, accesso, accesso dal browser, sessione ritrovata all'avvio).</summary>
    public sealed record SignedIn(PrivateUser User) : SessionEvent;
    /// <summary>Usciti per scelta: logout, password cambiata, account eliminato.</summary>
    public sealed record SignedOut : SessionEvent;
    /// <summary>Il server non riconosce più il token: la sessione è stata tolta da qui.</summary>
    public sealed record Expired : SessionEvent;
}

/// <summary>Chi vuole sapere dei cambi di sessione senza leggere il flusso. Il client lo tiene con un riferimento debole.</summary>
public interface IApiClientDelegate
{
    void SessionDidChange(ApiClient client, SessionEvent sessionEvent);
}

/// <summary>
/// Il client del server. Una richiesta per metodo, raggruppate per area nei file accanto. Tiene il token della
/// sessione (nel deposito che gli si dà) e l'ultimo profilo conosciuto di chi è entrato. Si può usare da più fili
/// insieme.
/// </summary>
public sealed partial class ApiClient : IDisposable
{
    /// <summary>Quanto aspetta una richiesta normale, e una che porta un'immagine (su una rete lenta serve di più).</summary>
    static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(30), UploadTimeout = TimeSpan.FromSeconds(120);

    readonly HttpClient http;
    readonly bool ownsHttp;
    readonly Lock gate = new();
    string? token;
    bool tokenLoaded;
    PrivateUser? user;
    WeakReference<IApiClientDelegate>? sessionDelegate;
    readonly Dictionary<Guid, AsyncStream<SessionEvent>> observers = [];

    /// <param name="baseUrl">L'indirizzo del server senza <c>/v1</c> (per esempio <c>https://api.example.com</c>).</param>
    /// <param name="httpClient">
    /// La rete. Di base un client senza cookie e senza cache: l'accesso è solo col token, e le risposte non si riusano.
    /// </param>
    /// <param name="store">Dove resta il token fra un avvio e l'altro; di base solo in memoria.</param>
    /// <param name="retry">Quando riprovare da solo una richiesta respinta per un motivo che passa; di base mai.</param>
    /// <param name="clock">Chi aspetta fra un tentativo e l'altro; di base l'orologio vero (le prove ne danno uno che non aspetta).</param>
    public ApiClient(Uri baseUrl, ClientIdentity identity, HttpClient? httpClient = null, ISessionStore? store = null,
                     RetryPolicy? retry = null, ICloudClock? clock = null)
    {
        BaseUrl = baseUrl; Identity = identity; Store = store ?? new InMemorySessionStore();
        Retry = retry ?? RetryPolicy.None; Clock = clock ?? SystemCloudClock.Shared;
        if (httpClient is null)
        {
            var handler = new SocketsHttpHandler
            {
                UseCookies = false,
                AutomaticDecompression = DecompressionMethods.All,
                PooledConnectionLifetime = TimeSpan.FromMinutes(5),
            };
            http = new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
            ownsHttp = true;
        }
        else
        {
            http = httpClient;
        }
    }

    public Uri BaseUrl { get; }
    public ClientIdentity Identity { get; }
    internal ISessionStore Store { get; }
    internal RetryPolicy Retry { get; }
    internal ICloudClock Clock { get; }

    public void Dispose()
    {
        if (ownsHttp) http.Dispose();
    }

    // Sessione

    /// <summary>L'ultimo profilo conosciuto di chi è entrato; nullo se non c'è una sessione o non è ancora stata letta.</summary>
    public PrivateUser? CurrentUser
    {
        get { lock (gate) return user; }
    }

    /// <summary>Vero se c'è un token (anche prima di aver chiesto il profilo).</summary>
    public bool IsSignedIn => SessionToken() is not null;

    public void SetDelegate(IApiClientDelegate? value)
    {
        lock (gate) sessionDelegate = value is null ? null : new WeakReference<IApiClientDelegate>(value);
    }

    /// <summary>I cambi di sessione, da quando si chiama in poi. Ogni chiamata dà un flusso suo.</summary>
    public AsyncStream<SessionEvent> SessionEvents()
    {
        var id = Guid.NewGuid();
        var stream = new AsyncStream<SessionEvent>(16);
        stream.OnTermination = () => { lock (gate) observers.Remove(id); };
        lock (gate) observers[id] = stream;
        return stream;
    }

    void Emit(SessionEvent sessionEvent)
    {
        IApiClientDelegate? target = null;
        lock (gate)
        {
            foreach (var observer in observers.Values) observer.Yield(sessionEvent);
            sessionDelegate?.TryGetTarget(out target);
        }
        target?.SessionDidChange(this, sessionEvent);
    }

    internal string? SessionToken()
    {
        lock (gate)
        {
            if (!tokenLoaded)
            {
                try { token = Store.Load(); } catch { token = null; }
                tokenLoaded = true;
            }
            return token;
        }
    }

    /// <summary>Una sessione appena aperta: il token va nel deposito, il profilo in memoria, e chi osserva lo viene a sapere.</summary>
    internal void Adopt(string newToken, PrivateUser newUser)
    {
        Store.Save(newToken);
        lock (gate)
        {
            token = newToken;
            tokenLoaded = true;
            user = newUser;
        }
        Emit(new SessionEvent.SignedIn(newUser));
    }

    /// <summary>Toglie la sessione da qui. <paramref name="sessionEvent"/> nullo: senza avvisare (non c'era niente da togliere).</summary>
    internal void DropSession(SessionEvent? sessionEvent)
    {
        var had = SessionToken() is not null;
        try { Store.Clear(); } catch { }
        lock (gate)
        {
            token = null;
            tokenLoaded = true;
            user = null;
        }
        if (had && sessionEvent is not null) Emit(sessionEvent);
    }

    internal void Remember(PrivateUser newUser)
    {
        lock (gate) user = newUser;
    }

    /// <summary>Cambia il profilo ricordato, se c'è (dopo un collegamento a Discord o a Google).</summary>
    internal void UpdateRemembered(Func<PrivateUser, PrivateUser> change)
    {
        lock (gate)
        {
            if (user is not null) user = change(user);
        }
    }

    // Richieste

    /// <summary>Il corpo di una richiesta: JSON, o byte qualunque col loro tipo (un'immagine).</summary>
    internal abstract record RequestBody
    {
        public sealed record Json(byte[] Data) : RequestBody;
        public sealed record Raw(byte[] Data, string ContentType) : RequestBody;
    }

    /// <summary>Una risposta arrivata: lo stato, i byte e il tipo dichiarato.</summary>
    internal sealed record HttpReply(int Status, byte[] Body, string? ContentType);

    /// <summary>
    /// Manda una richiesta e restituisce la risposta se è andata bene; se no lancia l'errore col suo caso.
    /// <paramref name="authenticated"/>: serve il token (se manca non parte niente). <paramref name="expiresSession"/>: un 401 toglie la sessione.
    /// </summary>
    internal async Task<HttpReply> PerformAsync(string method, string[] segments, IEnumerable<(string Name, string? Value)>? query = null,
                                                RequestBody? body = null, bool authenticated = true, bool expiresSession = true,
                                                CancellationToken cancellationToken = default)
    {
        for (var tentativo = 0; ; tentativo++)
        {
            try
            {
                return await PerformOnceAsync(method, segments, query, body, authenticated, expiresSession, cancellationToken).ConfigureAwait(false);
            }
            catch (ApiError error) when (Retry.Wait(error, method, tentativo) is { } attesa)
            {
                await Clock.SleepAsync(attesa, cancellationToken).ConfigureAwait(false);
            }
        }
    }

    /// <summary>Un tentativo solo: la richiesta nasce ogni volta da capo, perché un messaggio già partito non si rimanda.</summary>
    async Task<HttpReply> PerformOnceAsync(string method, string[] segments, IEnumerable<(string Name, string? Value)>? query,
                                           RequestBody? body, bool authenticated, bool expiresSession, CancellationToken cancellationToken)
    {
        string? used = null;
        if (authenticated) used = SessionToken() ?? throw ApiError.NotSignedIn;
        using var request = Request(BaseUrl, Identity, method, segments, query, body, used);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(body is RequestBody.Raw ? UploadTimeout : RequestTimeout);

        int status;
        byte[] data;
        string? contentType;
        string? retryAfter;
        try
        {
            using var response = await http.SendAsync(request, HttpCompletionOption.ResponseContentRead, timeout.Token).ConfigureAwait(false);
            data = await response.Content.ReadAsByteArrayAsync(timeout.Token).ConfigureAwait(false);
            status = (int)response.StatusCode;
            contentType = response.Content.Headers.TryGetValues("Content-Type", out var types) ? types.FirstOrDefault() : null;
            retryAfter = response.Headers.TryGetValues("Retry-After", out var waits) ? waits.FirstOrDefault() : null;
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested && timeout.IsCancellationRequested)
        {
            throw ApiError.NetworkDown(NetworkFailure.TimedOut);
        }
        catch (Exception error) when (error is not ApiError)
        {
            var mapped = ApiError.FromTransport(error, cancellationToken);
            if (ReferenceEquals(mapped, error)) throw;
            throw mapped;
        }

        if (status is < 200 or >= 300)
        {
            var error = ApiError.From(data, status, retryAfter);
            // Il token non vale più: via la sessione, ma solo se nel frattempo non ne è arrivata un'altra.
            if (error.Kind == ApiErrorKind.Unauthorized && expiresSession && used is not null && used == SessionToken())
                DropSession(new SessionEvent.Expired());
            throw error;
        }
        return new HttpReply(status, data, contentType);
    }

    internal async Task<T> JsonAsync<T>(string method, string[] segments, IEnumerable<(string Name, string? Value)>? query = null,
                                        object? body = null, bool authenticated = true, CancellationToken cancellationToken = default)
    {
        var reply = await PerformAsync(method, segments, query, JsonBody(body), authenticated, cancellationToken: cancellationToken).ConfigureAwait(false);
        return Decode<T>(reply.Body, reply.Status);
    }

    /// <summary>Per le rotte che rispondono senza corpo (204) o con un corpo che non serve.</summary>
    internal async Task SendAsync(string method, string[] segments, IEnumerable<(string Name, string? Value)>? query = null,
                                  object? body = null, bool authenticated = true, CancellationToken cancellationToken = default)
    {
        await PerformAsync(method, segments, query, JsonBody(body), authenticated, cancellationToken: cancellationToken).ConfigureAwait(false);
    }

    static RequestBody? JsonBody(object? body) => body is null ? null : new RequestBody.Json(Coding.EncodeObject(body));

    internal static T Decode<T>(byte[] data, int status)
    {
        try
        {
            return JsonSerializer.Deserialize<T>(data, Json.Options) ?? throw new JsonException("The response is null.");
        }
        catch (Exception error) when (error is JsonException or FormatException or InvalidOperationException or NotSupportedException or ArgumentException)
        {
            throw ApiError.InvalidResponse(status, error.Message);
        }
    }

    // Indirizzi

    /// <summary>
    /// Solo lettere, cifre e <c>-._~</c>: tutto il resto di un pezzo di percorso si codifica (una chiave come
    /// <c>isrc:ABC/1</c> deve restare un pezzo solo).
    /// </summary>
    internal static string EncodeSegment(string segment)
    {
        // Un pezzo fatto solo di punti cambierebbe il percorso: si codifica anche quello.
        if (segment == ".") return "%2E";
        if (segment == "..") return "%2E%2E";
        return PercentEncode(segment);
    }

    static string PercentEncode(string text)
    {
        var result = new StringBuilder(text.Length);
        foreach (var b in Encoding.UTF8.GetBytes(text))
        {
            var c = (char)b;
            if (c is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9' or '-' or '.' or '_' or '~') result.Append(c);
            else result.Append('%').Append(b.ToString("X2"));
        }
        return result.ToString();
    }

    /// <summary>La base senza la barra in fondo, ancora codificata: schema, host, porta e percorso.</summary>
    static string Root(Uri baseUrl) => baseUrl.GetLeftPart(UriPartial.Authority) + baseUrl.AbsolutePath.TrimEnd('/');

    /// <summary>L'indirizzo di una rotta: la base, <c>/v1</c>, i pezzi codificati e i parametri (quelli nulli non partono).</summary>
    internal static Uri Url(Uri baseUrl, IEnumerable<string> segments, IEnumerable<(string Name, string? Value)>? query = null)
    {
        var text = new StringBuilder(Root(baseUrl)).Append("/v1");
        foreach (var segment in segments) text.Append('/').Append(EncodeSegment(segment));
        var present = (query ?? []).Where(item => item.Value is not null).ToList();
        if (present.Count > 0)
            text.Append('?').Append(string.Join('&', present.Select(item => PercentEncode(item.Name) + "=" + PercentEncode(item.Value!))));
        return Exact(text.ToString());
    }

    /// <summary>
    /// Un indirizzo preso com'è scritto: di suo .NET riaprirebbe i punti codificati e toglierebbe <c>/%2E%2E</c> dal
    /// percorso, e una chiave fatta di punti finirebbe su un'altra rotta.
    /// </summary>
    internal static Uri Exact(string text) => new(text, new UriCreationOptions { DangerousDisablePathAndQueryCanonicalization = true });

    /// <summary>Parametri facoltativi di un indirizzo: quelli nulli non partono.</summary>
    internal static (string Name, string? Value)[] Query(params (string Name, string? Value)[] pairs) => pairs;

    internal static HttpRequestMessage Request(Uri baseUrl, ClientIdentity identity, string method, string[] segments,
                                               IEnumerable<(string Name, string? Value)>? query, RequestBody? body, string? token)
    {
        var request = new HttpRequestMessage(new HttpMethod(method), Url(baseUrl, segments, query));
        request.Headers.TryAddWithoutValidation("User-Agent", identity.UserAgent);
        request.Headers.TryAddWithoutValidation("Accept", "application/json");
        if (token is not null) request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {token}");
        switch (body)
        {
            case RequestBody.Json json:
                request.Content = new ByteArrayContent(json.Data);
                request.Content.Headers.TryAddWithoutValidation("Content-Type", "application/json");
                break;
            case RequestBody.Raw raw:
                request.Content = new ByteArrayContent(raw.Data);
                request.Content.Headers.TryAddWithoutValidation("Content-Type", raw.ContentType);
                break;
        }
        return request;
    }

    /// <summary>L'indirizzo intero di un'immagine del server (<c>GET /v1/media/:key</c>): pubblico, senza token, in cache per un anno.</summary>
    public Uri MediaUrl(MediaImage image)
    {
        if (Uri.TryCreate(image.Url, UriKind.Absolute, out var absolute) && !string.IsNullOrEmpty(absolute.Scheme) && !image.Url.StartsWith('/'))
            return absolute;
        return Exact(Root(BaseUrl) + (image.Url.StartsWith('/') ? image.Url : "/" + image.Url));
    }

    sealed record Health
    {
        [System.Text.Json.Serialization.JsonPropertyName("ok")] public required bool Ok { get; init; }
    }

    /// <summary><c>GET /v1/health</c>: vero se il server risponde.</summary>
    public async Task<bool> HealthAsync(CancellationToken cancellationToken = default) =>
        (await JsonAsync<Health>("GET", ["health"], authenticated: false, cancellationToken: cancellationToken).ConfigureAwait(false)).Ok;
}
