// La rete finta di Support.swift: un HttpMessageHandler che risponde da un elenco e tiene quello che gli viene chiesto.
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

/// <summary>Una richiesta com'è partita: metodo, indirizzo, intestazioni e corpo, copiati subito (il messaggio poi sparisce).</summary>
sealed class RecordedRequest
{
    public required string Method { get; init; }
    public required Uri Url { get; init; }
    public required Dictionary<string, string> Headers { get; init; }
    /// <summary>Nullo se la richiesta non aveva corpo.</summary>
    public byte[]? Body { get; init; }

    /// <summary>Il percorso com'è scritto nell'indirizzo, ancora codificato.</summary>
    public string Path => Url.AbsolutePath;

    /// <summary>I parametri come sono scritti nell'indirizzo, senza il punto di domanda; nullo se non ce ne sono.</summary>
    public string? Query => Url.Query.Length > 1 ? Url.Query[1..] : null;

    public string? Header(string name) => Headers.TryGetValue(name, out var value) ? value : null;

    /// <summary>Il corpo JSON, come valore generico.</summary>
    public JsonValue Json() => Decode<JsonValue>(Body is null ? "null" : Encoding.UTF8.GetString(Body));
}

/// <summary>
/// Una rete finta: a ogni metodo e percorso le sue risposte, in ordine (l'ultima si ripete). Tiene quello che le
/// viene chiesto.
/// </summary>
sealed class FakeTransport(ManualClock? clock = null) : HttpMessageHandler
{
    sealed record Reply(int Status, byte[] Body, Dictionary<string, string> Headers, NetworkFailure? Error = null);

    readonly Lock gate = new();
    readonly Dictionary<string, List<Reply>> routes = [];
    /// <summary>Le rotte la cui unica risposta rimasta è già stata data (e si sta ripetendo).</summary>
    readonly HashSet<string> repeating = [];
    readonly List<RecordedRequest> log = [];
    readonly List<DateTimeOffset> stamps = [];

    /// <summary>L'ora di ogni richiesta, se c'è un orologio.</summary>
    public List<DateTimeOffset> Times
    {
        get { lock (gate) return [.. stamps]; }
    }

    void Add(string method, string path, Reply reply)
    {
        lock (gate)
        {
            var key = $"{method} {path}";
            // Una risposta aggiunta dopo che l'ultima si stava già ripetendo prende il suo posto.
            if (repeating.Remove(key)) routes[key] = [];
            if (!routes.TryGetValue(key, out var replies)) routes[key] = replies = [];
            replies.Add(reply);
        }
    }

    static Dictionary<string, string> JsonHeaders() => new(StringComparer.OrdinalIgnoreCase) { ["Content-Type"] = "application/json; charset=utf-8" };

    public void On(string method, string path, int status = 200, string json = "{}", Dictionary<string, string>? headers = null, string? fixture = null)
    {
        var all = JsonHeaders();
        foreach (var (name, value) in headers ?? []) all[name] = value;
        Add(method, path, new Reply(status, fixture is null ? Encoding.UTF8.GetBytes(json) : Fixture(fixture), all));
    }

    public void OnData(string method, string path, byte[] data, string contentType, int status = 200) =>
        Add(method, path, new Reply(status, data, new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase) { ["Content-Type"] = contentType }));

    /// <summary>Come se la rete non ci fosse.</summary>
    public void Fail(string method, string path, NetworkFailure code = NetworkFailure.NotConnectedToInternet) =>
        Add(method, path, new Reply(0, [], JsonHeaders(), code));

    public List<RecordedRequest> Requests
    {
        get { lock (gate) return [.. log]; }
    }

    public List<RecordedRequest> RequestsTo(string method, string path) => Requests.Where(r => r.Method == method && r.Path == path).ToList();

    public int Count(string method, string path) => RequestsTo(method, path).Count;

    public RecordedRequest? Last => Requests.LastOrDefault();

    /// <summary>I parametri decodificati, il primo per nome.</summary>
    public static Dictionary<string, string> QueryOf(RecordedRequest request)
    {
        var result = new Dictionary<string, string>();
        if (request.Query is not { } query) return result;
        foreach (var pair in query.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var parts = pair.Split('=', 2);
            var name = Uri.UnescapeDataString(parts[0]);
            if (!result.ContainsKey(name)) result[name] = parts.Length > 1 ? Uri.UnescapeDataString(parts[1]) : "";
        }
        return result;
    }

    /// <summary>L'eccezione che HttpClient lancerebbe davvero in quel caso.</summary>
    static Exception Failure(NetworkFailure code) => code switch
    {
        NetworkFailure.TimedOut => new TaskCanceledException("The request timed out.", new TimeoutException()),
        NetworkFailure.NotConnectedToInternet => new HttpRequestException(HttpRequestError.ConnectionError, "No network.",
                                                                          new SocketException((int)SocketError.NetworkUnreachable)),
        NetworkFailure.CannotFindHost => new HttpRequestException(HttpRequestError.NameResolutionError, "No host."),
        _ => new HttpRequestException(HttpRequestError.Unknown, "Network error."),
    };

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        // Le intestazioni come sono state scritte, senza che .NET le spezzi (lo User-Agent ha uno spazio dentro).
        foreach (var (name, values) in request.Headers.NonValidated) headers[name] = values.ToString();
        byte[]? body = null;
        if (request.Content is not null)
        {
            foreach (var (name, values) in request.Content.Headers.NonValidated) headers[name] = values.ToString();
            body = await request.Content.ReadAsByteArrayAsync(cancellationToken);
        }
        var recorded = new RecordedRequest { Method = request.Method.Method, Url = request.RequestUri!, Headers = headers, Body = body };

        Reply reply;
        lock (gate)
        {
            log.Add(recorded);
            if (clock is not null) stamps.Add(clock.Now());
            var key = $"{recorded.Method} {recorded.Path}";
            if (!routes.TryGetValue(key, out var replies) || replies.Count == 0)
            {
                reply = new Reply(404, Encoding.UTF8.GetBytes("""{"error":"not_found","message":"Not found."}"""), JsonHeaders());
            }
            else if (replies.Count > 1)
            {
                reply = replies[0];
                replies.RemoveAt(0);
            }
            else
            {
                repeating.Add(key);
                reply = replies[0];
            }
        }
        if (reply.Error is { } code) throw Failure(code);

        var response = new HttpResponseMessage((HttpStatusCode)reply.Status) { Content = new ByteArrayContent(reply.Body), RequestMessage = request };
        foreach (var (name, value) in reply.Headers)
            if (!response.Content.Headers.TryAddWithoutValidation(name, value)) response.Headers.TryAddWithoutValidation(name, value);
        return response;
    }
}

static class Clients
{
    /// <summary>Un client con la rete finta e, se serve, già una sessione.</summary>
    public static ApiClient MakeClient(FakeTransport transport, string? token = null, ISessionStore? store = null) =>
        new(TestBase, TestIdentity, new HttpClient(transport, disposeHandler: false), store ?? new InMemorySessionStore(token));
}
