// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/HTTP.swift. In Swift la rete passa da un protocollo
// HTTPClient; qui da un HttpClient che l'app passa (e che le prove sostituiscono con un HttpMessageHandler finto).
using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Text;

namespace PlayerImport;

/// <summary>Chi fa le richieste: il nome non sta nel codice, lo passa l'app.</summary>
public sealed record ClientIdentity(string Name, string Version, Uri? Homepage = null)
{
    /// <summary>La firma che accompagna ogni richiesta. Dice chi siamo: non si finge un browser né l'app di un altro.</summary>
    public string UserAgent
    {
        get
        {
            static string Token(string text)
            {
                var cleaned = new string(text.Select(c => c < 128 && (char.IsLetterOrDigit(c) || c is '-' or '.' or '_') ? c : '-').ToArray());
                return cleaned.Length == 0 ? "client" : cleaned;
            }
            var agent = $"{Token(Name)}/{Token(Version)}";
            if (Homepage is not null) agent += $" (+{Homepage.OriginalString})";
            return agent;
        }
    }
}

/// <summary>La rete: il client di serie e le richieste fatte come le fa il Swift.</summary>
public static class ImportHttp
{
    static readonly Lazy<HttpClient> SharedClient = new(() => CreateClient());

    /// <summary>
    /// Un client senza biscotti, senza credenziali salvate e senza memoria delle risposte: di chi usa l'app non parte
    /// niente. Segue i rimandi da sé.
    /// </summary>
    public static HttpClient CreateClient(TimeSpan? timeout = null)
    {
        var handler = new SocketsHttpHandler
        {
            UseCookies = false,
            Credentials = null,
            PreAuthenticate = false,
            AllowAutoRedirect = true,
            MaxAutomaticRedirections = 10,
            AutomaticDecompression = DecompressionMethods.All,
        };
        return new HttpClient(handler) { Timeout = timeout ?? TimeSpan.FromSeconds(30) };
    }

    /// <summary>Il client di serie, uno per tutta l'app.</summary>
    public static HttpClient Shared => SharedClient.Value;

    /// <summary>Manda una richiesta e legge la risposta intera. Gli errori di rete diventano <see cref="ImportError.Transport"/>.</summary>
    internal static async Task<HttpAnswer> SendAsync(HttpClient http, HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var url = request.RequestUri!;
        try
        {
            using var response = await http.SendAsync(request, HttpCompletionOption.ResponseContentRead, cancellationToken).ConfigureAwait(false);
            var body = await response.Content.ReadAsByteArrayAsync(cancellationToken).ConfigureAwait(false);
            var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var (name, values) in response.Headers) headers[name] = string.Join(", ", values);
            foreach (var (name, values) in response.Content.Headers) headers[name] = string.Join(", ", values);
            return new HttpAnswer((int)response.StatusCode, body, headers, response.RequestMessage?.RequestUri ?? url);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException)
        {
            // fermata dal tempo massimo del client, non da chi aspetta
            throw new ImportException(new ImportError.Transport("the request timed out"));
        }
        catch (HttpRequestException e)
        {
            throw new ImportException(new ImportError.Transport(e.Message));
        }
        finally
        {
            request.Dispose();
        }
    }

    internal static Task<HttpAnswer> GetAsync(HttpClient http, Uri url, ClientIdentity identity, string accept = "application/json",
        IReadOnlyDictionary<string, string>? headers = null, CancellationToken cancellationToken = default)
    {
        var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.TryAddWithoutValidation("User-Agent", identity.UserAgent);
        request.Headers.TryAddWithoutValidation("Accept", accept);
        if (headers is not null)
            foreach (var (name, value) in headers) request.Headers.TryAddWithoutValidation(name, value);
        return SendAsync(http, request, cancellationToken);
    }

    /// <summary>Un modulo in POST, col corpo già codificato e il tipo senza «charset» (come lo manda il Mac).</summary>
    internal static Task<HttpAnswer> PostFormAsync(HttpClient http, Uri url, ClientIdentity identity, string form, CancellationToken cancellationToken)
    {
        var request = new HttpRequestMessage(HttpMethod.Post, url);
        request.Headers.TryAddWithoutValidation("Accept", "application/json");
        request.Headers.TryAddWithoutValidation("User-Agent", identity.UserAgent);
        request.Content = new ByteArrayContent(Encoding.UTF8.GetBytes(form));
        request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/x-www-form-urlencoded");
        return SendAsync(http, request, cancellationToken);
    }
}

/// <summary>Una risposta letta per intero.</summary>
internal sealed record HttpAnswer(int Status, byte[] Body, IReadOnlyDictionary<string, string> Headers, Uri FinalUrl)
{
    public bool IsSuccess => Status is >= 200 and < 300;

    public string? Header(string name) => Headers.TryGetValue(name, out var value) ? value : null;

    public string Text => Encoding.UTF8.GetString(Body);

    /// <summary>I secondi di <c>Retry-After</c>, quando il servizio li scrive come numero.</summary>
    public double? RetryAfter => Numbers.ParseDouble(Header("Retry-After")?.Trimmed());
}

/// <summary>
/// Gli indirizzi con la loro domanda, codificata come la codifica <c>URLComponents</c>: «=», «&amp;», «#» e gli spazi sì,
/// «:», «/», «?», «+» e la virgola no. Le prove riconoscono gli indirizzi carattere per carattere.
/// </summary>
internal static class Urls
{
    const string QueryAllowed = "-._~!$'()*+,;:@/?";

    public static string EncodeQueryComponent(string text)
    {
        var sb = new StringBuilder(text.Length);
        foreach (var b in Encoding.UTF8.GetBytes(text))
        {
            var c = (char)b;
            if (b < 128 && (char.IsAsciiLetterOrDigit(c) || QueryAllowed.Contains(c))) sb.Append(c);
            else sb.Append('%').Append(b.ToString("X2", System.Globalization.CultureInfo.InvariantCulture));
        }
        return sb.ToString();
    }

    public static string Query(IEnumerable<(string Name, string? Value)> items) =>
        string.Join("&", items.Select(item => item.Value is null
            ? EncodeQueryComponent(item.Name)
            : EncodeQueryComponent(item.Name) + "=" + EncodeQueryComponent(item.Value)));

    /// <summary>Un indirizzo assoluto, o <c>null</c> se il testo non lo è.</summary>
    public static Uri? Parse(string? text)
    {
        if (string.IsNullOrEmpty(text)) return null;
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri)) return null;
        // su Mac e Linux .NET prende un percorso «/a/b» per un file: in Swift non è un indirizzo assoluto
        if (uri.IsFile && !text.StartsWith("file:", StringComparison.OrdinalIgnoreCase)) return null;
        return uri;
    }

    public static Uri Make(string text) => Parse(text) ?? throw new ImportException(new ImportError.InvalidId(text));

    public static Uri Make(string baseAndPath, IEnumerable<(string Name, string? Value)> query)
    {
        var items = query.ToList();
        return Make(items.Count == 0 ? baseAndPath : baseAndPath + "?" + Query(items));
    }

    /// <summary>Le voci della domanda di un indirizzo, già decodificate (come <c>URLComponents.queryItems</c>).</summary>
    public static List<(string Name, string? Value)> QueryItems(string url)
    {
        var start = url.IndexOf('?');
        if (start < 0) return [];
        var end = url.IndexOf('#', start);
        var query = end < 0 ? url[(start + 1)..] : url[(start + 1)..end];
        if (query.Length == 0) return [];
        var items = new List<(string, string?)>();
        foreach (var part in query.Split('&'))
        {
            var equal = part.IndexOf('=');
            if (equal < 0) items.Add((Unescape(part), null));
            else items.Add((Unescape(part[..equal]), Unescape(part[(equal + 1)..])));
        }
        return items;
    }

    static string Unescape(string text)
    {
        try { return Uri.UnescapeDataString(text); }
        catch (UriFormatException) { return text; }
    }

    /// <summary>L'ultimo pezzo del percorso, decodificato (come <c>lastPathComponent</c>).</summary>
    public static string LastPathComponent(Uri url)
    {
        var parts = url.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries);
        return parts.Length == 0 ? (url.AbsolutePath.StartsWith('/') ? "/" : "") : Unescape(parts[^1]);
    }
}

/// <summary>L'orologio e l'attesa, sostituibili nelle prove per non aspettare davvero.</summary>
/// <param name="Now">Secondi da un punto qualunque, che non tornano mai indietro.</param>
/// <param name="Sleep">Aspetta tanti secondi.</param>
public sealed record ImportClock(Func<double> Now, Func<double, CancellationToken, Task> Sleep)
{
    static readonly Stopwatch Uptime = Stopwatch.StartNew();

    public static ImportClock SystemClock { get; } = new(
        () => Uptime.Elapsed.TotalSeconds,
        (seconds, cancellationToken) =>
            // mai più di un giorno, qualunque cosa chieda un servizio
            seconds > 0 ? Task.Delay(TimeSpan.FromSeconds(Math.Min(seconds, 86_400)), cancellationToken) : Task.CompletedTask);
}

/// <summary>Distanzia le richieste verso un servizio: tante al secondo e non di più, anche se partono insieme.</summary>
internal sealed class RequestPacer(double perSecond, ImportClock clock)
{
    readonly double interval = perSecond > 0 ? 1 / perSecond : 0;
    readonly object gate = new();
    double nextSlot;

    public Task WaitAsync(CancellationToken cancellationToken)
    {
        double now, slot;
        lock (gate)
        {
            now = clock.Now();
            slot = Math.Max(now, nextSlot);
            // il posto si prenota prima di dormire: chi arriva nel frattempo si mette dietro
            nextSlot = slot + interval;
        }
        return slot > now ? clock.Sleep(slot - now, cancellationToken) : Task.CompletedTask;
    }
}
