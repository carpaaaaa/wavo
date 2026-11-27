// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Net/HTTPClient.swift.
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>
/// Una richiesta, come <c>URLRequest</c>: un valore che si può mandare più volte (dopo un 429 si riprova la stessa).
/// </summary>
public sealed record HttpRequest(Uri Url)
{
    public string Method { get; init; } = "GET";
    public IReadOnlyDictionary<string, string> Headers { get; init; } = new Dictionary<string, string>();
    /// <summary>Il tempo massimo, in secondi (come <c>timeoutInterval</c>, di serie 60).</summary>
    public double Timeout { get; init; } = 60;

    /// <summary>Il valore di un'intestazione, senza badare alle maiuscole.</summary>
    public string? Header(string name) => HttpResponse.Find(Headers, name);
}

/// <summary>Una risposta HTTP: lo stato, il corpo e le intestazioni.</summary>
public sealed record HttpResponse(Uri Url, int StatusCode, byte[] Data, IReadOnlyDictionary<string, string> Headers)
{
    public HttpResponse(Uri url, int statusCode, byte[] data) : this(url, statusCode, data, new Dictionary<string, string>()) { }

    /// <summary>Il valore di un'intestazione, senza badare alle maiuscole.</summary>
    public string? Header(string name) => Find(Headers, name);

    public string Body => Encoding.UTF8.GetString(Data);

    internal static string? Find(IReadOnlyDictionary<string, string> headers, string name)
    {
        if (headers.TryGetValue(name, out var v)) return v;
        foreach (var (k, value) in headers) if (string.Equals(k, name, StringComparison.OrdinalIgnoreCase)) return value;
        return null;
    }
}

/// <summary>Tutta la rete passa da qui: così le prove girano su risposte finte, senza rete, e l'app può mettere la sua.</summary>
public interface IHttpClient
{
    Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellationToken = default);
}

public enum HttpErrorKind
{
    /// <summary>La risposta non è HTTP.</summary>
    NotHttp,
    /// <summary>L'indirizzo non si è potuto costruire.</summary>
    BadUrl,
    /// <summary>Il server ha risposto, ma non con un successo.</summary>
    Status,
}

/// <summary>Gli errori della rete detti da qui (non quelli del sistema, che passano come sono).</summary>
public sealed class HttpError : Exception, IEquatable<HttpError>
{
    public HttpErrorKind Kind { get; }
    /// <summary>Lo stato della risposta, per <see cref="HttpErrorKind.Status"/>.</summary>
    public int StatusCode { get; }

    public HttpError(HttpErrorKind kind, int statusCode = 0) : base(kind == HttpErrorKind.Status ? $"HTTP status {statusCode}" : kind.ToString())
    {
        Kind = kind; StatusCode = statusCode;
    }

    public static HttpError NotHttp => new(HttpErrorKind.NotHttp);
    public static HttpError BadUrl => new(HttpErrorKind.BadUrl);
    public static HttpError Status(int code) => new(HttpErrorKind.Status, code);

    public bool Equals(HttpError? other) => other is not null && Kind == other.Kind && StatusCode == other.StatusCode;
    public override bool Equals(object? obj) => Equals(obj as HttpError);
    public override int GetHashCode() => HashCode.Combine(Kind, StatusCode);
}

/// <summary>
/// La rete vera, sopra un <see cref="System.Net.Http.HttpClient"/> dato da fuori (le prove ne passano uno con un
/// <see cref="HttpMessageHandler"/> finto). Il tempo massimo è quello di ogni richiesta.
/// </summary>
public sealed class SystemHttpClient : IHttpClient
{
    static readonly Lazy<HttpClient> Shared = new(() => new HttpClient(new SocketsHttpHandler
    {
        AutomaticDecompression = System.Net.DecompressionMethods.All,
    })
    {
        Timeout = System.Threading.Timeout.InfiniteTimeSpan,
    });

    readonly HttpClient client;

    /// <param name="client">La rete da usare; di serie una condivisa da tutto il processo.</param>
    public SystemHttpClient(HttpClient? client = null) { this.client = client ?? Shared.Value; }

    public async Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellationToken = default)
    {
        using var message = new HttpRequestMessage(new HttpMethod(request.Method), request.Url);
        foreach (var (name, value) in request.Headers) message.Headers.TryAddWithoutValidation(name, value);
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        if (request.Timeout > 0) deadline.CancelAfter(TimeSpan.FromSeconds(request.Timeout));
        try
        {
            using var response = await client.SendAsync(message, HttpCompletionOption.ResponseContentRead, deadline.Token).ConfigureAwait(false);
            var data = await response.Content.ReadAsByteArrayAsync(deadline.Token).ConfigureAwait(false);
            var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (var h in response.Headers) headers[h.Key] = string.Join(", ", h.Value);
            foreach (var h in response.Content.Headers) headers[h.Key] = string.Join(", ", h.Value);
            return new HttpResponse(response.RequestMessage?.RequestUri ?? request.Url, (int)response.StatusCode, data, headers);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            // il tempo della richiesta è finito: è un errore della rete, non un annullamento di chi aspettava
            throw new TimeoutException($"The request to {request.Url.Host} timed out.");
        }
    }
}

public static class HttpClientExtensions
{
    /// <summary>Una richiesta di lettura che si presenta con l'identità data.</summary>
    public static Task<HttpResponse> GetAsync(this IHttpClient http, Uri url, ClientIdentity? identity,
        IReadOnlyDictionary<string, string>? headers = null, double timeout = 15, CancellationToken cancellationToken = default)
    {
        var all = new Dictionary<string, string> { ["Accept"] = "application/json" };
        if (identity is not null) all["User-Agent"] = identity.UserAgent;
        if (headers is not null) foreach (var (name, value) in headers) all[name] = value;
        return http.SendAsync(new HttpRequest(url) { Method = "GET", Headers = all, Timeout = timeout }, cancellationToken);
    }

    /// <summary>La risposta letta come JSON; uno stato che non è un successo diventa <see cref="HttpError"/>.</summary>
    internal static async Task<T> JsonAsync<T>(this IHttpClient http, Uri url, ClientIdentity? identity,
        IReadOnlyDictionary<string, string>? headers = null, CancellationToken cancellationToken = default)
    {
        var response = await http.GetAsync(url, identity, headers, cancellationToken: cancellationToken).ConfigureAwait(false);
        if (response.StatusCode is < 200 or >= 300) throw HttpError.Status(response.StatusCode);
        return Decode<T>(response.Data);
    }

    /// <summary>Il JSON letto con le regole di tutto il client; un corpo che non è del tipo atteso lancia.</summary>
    internal static T Decode<T>(byte[] data) =>
        JsonSerializer.Deserialize<T>(data, Json.Options) ?? throw new JsonException("Empty JSON.");

    /// <summary>Come <see cref="Decode{T}"/>, ma <c>null</c> invece di un errore (<c>try?</c>).</summary>
    internal static T? TryDecode<T>(byte[] data) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(data, Json.Options); } catch (Exception e) when (e is JsonException or NotSupportedException or ArgumentException) { return null; }
    }
}

/// <summary>Come si costruiscono gli indirizzi: un posto solo, così la stessa svista non torna in ogni servizio.</summary>
internal static class Web
{
    /// <summary>
    /// I caratteri che <c>URLComponents</c> lascia in chiaro nei valori della domanda (provato col Swift): lettere,
    /// cifre e <c>-._~!$'()*,/:;?@</c>. Il «+» qui non c'è: i server lo leggono come uno spazio, e va codificato.
    /// </summary>
    static bool PlainInQuery(char c) => char.IsAsciiLetterOrDigit(c) || "-._~!$'()*,/:;?@".Contains(c);

    static bool PlainInSegment(char c) => char.IsAsciiLetterOrDigit(c) || "-._~".Contains(c);

    static string Encode(string s, Func<char, bool> plain)
    {
        var sb = new StringBuilder(s.Length);
        foreach (var b in Encoding.UTF8.GetBytes(s))
        {
            var c = (char)b;
            if (b < 0x80 && plain(c)) sb.Append(c);
            else sb.Append('%').Append(b.ToString("X2", CultureInfo.InvariantCulture));
        }
        return sb.ToString();
    }

    /// <summary>Un indirizzo con la sua domanda. I valori <c>null</c> si saltano.</summary>
    internal static Uri? Url(string basis, params (string Name, string? Value)[] query)
    {
        var items = query.Where(q => q.Value is not null).ToList();
        var text = basis;
        if (items.Count > 0)
            text = basis + "?" + string.Join("&", items.Select(q => Encode(q.Name, PlainInQuery) + "=" + Encode(q.Value!, PlainInQuery)));
        return Uri.TryCreate(text, UriKind.Absolute, out var url) ? url : null;
    }

    /// <summary>Un pezzo di percorso: tutto quello che non è lettera, cifra o <c>-._~</c> si codifica, anche <c>/</c> e <c>%</c>.</summary>
    internal static string Segment(string s) => Encode(s, PlainInSegment);

    /// <summary>Un percorso di più pezzi: le barre restano, il resto si codifica.</summary>
    internal static string Path(string s) => string.Join("/", s.Split('/').Select(Segment));
}

/// <summary>Numeri e sigle che i servizi scrivono ora come testo, ora come numero.</summary>
[JsonConverter(typeof(LooseConverter))]
internal readonly record struct Loose(string String)
{
    public int? Int
    {
        get
        {
            if (Text.Int(String) is long l) return l is >= int.MinValue and <= int.MaxValue ? (int)l : null;
            if (Text.Double(String) is double d && !double.IsNaN(d) && !double.IsInfinity(d) && Math.Abs(d) < int.MaxValue) return (int)Math.Truncate(d);
            return null;
        }
    }

    public double? Double => Text.Double(String);
    public bool Bool => String is "true" or "1";
}

internal sealed class LooseConverter : JsonConverter<Loose>
{
    public override Loose Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        switch (reader.TokenType)
        {
            case JsonTokenType.String: return new Loose(reader.GetString() ?? "");
            case JsonTokenType.Number:
                if (reader.TryGetInt64(out var l)) return new Loose(l.ToString(CultureInfo.InvariantCulture));
                var d = reader.GetDouble();
                return new Loose(d == Text.Round(d) && Math.Abs(d) < 9.2e18 ? ((long)d).ToString(CultureInfo.InvariantCulture) : Text.Number(d));
            case JsonTokenType.True: return new Loose("true");
            case JsonTokenType.False: return new Loose("false");
            default: throw new JsonException("Neither text nor number.");
        }
    }

    public override void Write(Utf8JsonWriter writer, Loose value, JsonSerializerOptions options) => writer.WriteStringValue(value.String);
}

/// <summary>Le date come le scrive Swift con <c>.secondsSince1970</c>: un numero di secondi.</summary>
internal sealed class UnixSecondsConverter : JsonConverter<DateTimeOffset>
{
    public override DateTimeOffset Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        DateTimeOffset.UnixEpoch.AddSeconds(reader.GetDouble());

    public override void Write(Utf8JsonWriter writer, DateTimeOffset value, JsonSerializerOptions options) =>
        writer.WriteNumberValue((value - DateTimeOffset.UnixEpoch).TotalSeconds);
}

/// <summary>Come <see cref="UnixSecondsConverter"/>, per le date facoltative.</summary>
internal sealed class OptionalUnixSecondsConverter : JsonConverter<DateTimeOffset?>
{
    public override DateTimeOffset? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        reader.TokenType == JsonTokenType.Null ? null : DateTimeOffset.UnixEpoch.AddSeconds(reader.GetDouble());

    public override void Write(Utf8JsonWriter writer, DateTimeOffset? value, JsonSerializerOptions options)
    {
        if (value is { } v) writer.WriteNumberValue((v - DateTimeOffset.UnixEpoch).TotalSeconds); else writer.WriteNullValue();
    }
}
