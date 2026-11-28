// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Client/APIError.swift.
using System.Globalization;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace PlayerCloud;

/// <summary>
/// Quello che il server ha risposto a una richiesta rifiutata: il codice stabile (<c>error</c>), lo stato HTTP e il testo.
/// Ci si regola sul codice, mai sul testo: è in inglese e può cambiare.
/// </summary>
/// <param name="RetryAfter">Secondi da aspettare, dall'intestazione <c>Retry-After</c> (solo sui 429 che la portano).</param>
/// <param name="Details">I campi in più che alcuni errori portano (l'email da verificare, il codice della stanza già aperta).</param>
public sealed record ApiFailure(string Code, int Status, string Message, double? RetryAfter = null, ValueMap<JsonValue>? Details = null)
{
    public ValueMap<JsonValue> Details { get; init; } = Details ?? ValueMap<JsonValue>.Empty;
}

/// <summary>
/// Perché la rete non ha dato una risposta. I numeri sono quelli di <c>URLError.Code</c> in Swift, così i messaggi
/// restano uguali sulle due app.
/// </summary>
public enum NetworkFailure
{
    Unknown = -1,
    Cancelled = -999,
    TimedOut = -1001,
    CannotFindHost = -1003,
    CannotConnectToHost = -1004,
    NetworkConnectionLost = -1005,
    NotConnectedToInternet = -1009,
    BadServerResponse = -1011,
    SecureConnectionFailed = -1200,
}

/// <summary>I casi di <see cref="ApiError"/>. Quelli con un nome sono quelli a cui l'interfaccia deve reagire in un modo suo.</summary>
public enum ApiErrorKind
{
    /// <summary>Password giusta ma email mai confermata: è già partito un codice, l'interfaccia lo chiede e chiama <c>VerifyAsync</c>.</summary>
    EmailNotVerified,
    /// <summary>Codice sbagliato o scaduto (<c>invalid_code</c>): va chiesto di nuovo.</summary>
    InvalidCode,
    /// <summary>Email, handle o password sbagliati (<c>invalid_credentials</c>).</summary>
    InvalidCredentials,
    HandleInvalid,
    HandleReserved,
    HandleTaken,
    /// <summary>Esiste già un account con questa email (<c>email_taken</c>).</summary>
    EmailTaken,
    /// <summary>Troppe richieste o troppi tentativi (ogni 429). <see cref="ApiError.RetryAfter"/> c'è quando il server lo dice.</summary>
    RateLimited,
    /// <summary>La sessione non vale più (<c>unauthorized</c>): il client l'ha già tolta e ha avvisato chi osserva.</summary>
    Unauthorized,
    /// <summary>Biglietto dell'accesso dal browser o della stanza mancante, usato o scaduto (<c>invalid_ticket</c>): si ricomincia.</summary>
    InvalidTicket,
    Forbidden,
    NotFound,
    /// <summary>La funzione non è accesa su questo server (<c>not_configured</c>): per esempio l'accesso con Discord.</summary>
    NotConfigured,
    /// <summary>Corpo troppo grande (<c>too_large</c>, <c>snapshot_too_large</c>).</summary>
    PayloadTooLarge,
    /// <summary>Qualunque altro rifiuto del server.</summary>
    Server,
    /// <summary>La rete non c'è, o la richiesta non è arrivata in fondo.</summary>
    NetworkDown,
    /// <summary>Una risposta che non si riesce a leggere (non è JSON, o non ha la forma attesa).</summary>
    InvalidResponse,
    /// <summary>Serve una sessione e non c'è: nessuna richiesta è partita.</summary>
    NotSignedIn,
}

/// <summary>
/// Gli errori del client. I casi con un nome sono quelli a cui l'interfaccia deve reagire in un modo suo; tutto il
/// resto arriva come <see cref="ApiErrorKind.Server"/>, sempre col codice del server dentro. Due errori sono uguali se
/// hanno lo stesso caso e gli stessi dati, come in Swift.
/// </summary>
public sealed class ApiError : Exception, IEquatable<ApiError>
{
    ApiError(ApiErrorKind kind, ApiFailure? failure = null, string? email = null, double? retryAfter = null,
             NetworkFailure? network = null, int? responseStatus = null, string? reason = null)
    {
        Kind = kind; Failure = failure; Email = email; RetryAfter = retryAfter; Network = network; ResponseStatus = responseStatus; Reason = reason;
    }

    public ApiErrorKind Kind { get; }
    /// <summary>Il rifiuto del server, per i casi che ne hanno uno.</summary>
    public ApiFailure? Failure { get; }
    /// <summary>Per <see cref="ApiErrorKind.EmailNotVerified"/>: l'indirizzo a cui è partito il codice.</summary>
    public string? Email { get; }
    /// <summary>Per <see cref="ApiErrorKind.RateLimited"/>: i secondi da aspettare, se il server li dice.</summary>
    public double? RetryAfter { get; }
    /// <summary>Per <see cref="ApiErrorKind.NetworkDown"/>: cosa è andato storto.</summary>
    public NetworkFailure? Network { get; }
    /// <summary>Per <see cref="ApiErrorKind.InvalidResponse"/>: lo stato HTTP della risposta illeggibile.</summary>
    public int? ResponseStatus { get; }
    /// <summary>Per <see cref="ApiErrorKind.InvalidResponse"/>: perché non si legge.</summary>
    public string? Reason { get; }

    public static ApiError EmailNotVerified(string email, ApiFailure failure) => new(ApiErrorKind.EmailNotVerified, failure, email: email);
    public static ApiError InvalidCode(ApiFailure failure) => new(ApiErrorKind.InvalidCode, failure);
    public static ApiError InvalidCredentials(ApiFailure failure) => new(ApiErrorKind.InvalidCredentials, failure);
    public static ApiError HandleInvalid(ApiFailure failure) => new(ApiErrorKind.HandleInvalid, failure);
    public static ApiError HandleReserved(ApiFailure failure) => new(ApiErrorKind.HandleReserved, failure);
    public static ApiError HandleTaken(ApiFailure failure) => new(ApiErrorKind.HandleTaken, failure);
    public static ApiError EmailTaken(ApiFailure failure) => new(ApiErrorKind.EmailTaken, failure);
    public static ApiError RateLimited(double? retryAfter, ApiFailure failure) => new(ApiErrorKind.RateLimited, failure, retryAfter: retryAfter);
    public static ApiError Unauthorized(ApiFailure failure) => new(ApiErrorKind.Unauthorized, failure);
    public static ApiError InvalidTicket(ApiFailure failure) => new(ApiErrorKind.InvalidTicket, failure);
    public static ApiError Forbidden(ApiFailure failure) => new(ApiErrorKind.Forbidden, failure);
    public static ApiError NotFound(ApiFailure failure) => new(ApiErrorKind.NotFound, failure);
    public static ApiError NotConfigured(ApiFailure failure) => new(ApiErrorKind.NotConfigured, failure);
    public static ApiError PayloadTooLarge(ApiFailure failure) => new(ApiErrorKind.PayloadTooLarge, failure);
    public static ApiError Server(ApiFailure failure) => new(ApiErrorKind.Server, failure);
    public static ApiError NetworkDown(NetworkFailure code) => new(ApiErrorKind.NetworkDown, network: code);
    public static ApiError InvalidResponse(int status, string reason) => new(ApiErrorKind.InvalidResponse, responseStatus: status, reason: reason);
    public static ApiError NotSignedIn { get; } = new(ApiErrorKind.NotSignedIn);

    /// <summary>Il codice stabile del server (<c>handle_taken</c>, <c>playlist_full</c>…), se l'errore viene dal server.</summary>
    public string? Code => Failure?.Code;

    /// <summary>Lo stato HTTP, se c'è stata una risposta.</summary>
    public int? Status => Kind == ApiErrorKind.InvalidResponse ? ResponseStatus : Failure?.Status;

    /// <summary>Il testo del server (inglese, può cambiare) o una riga che dice cosa è successo qui.</summary>
    public override string Message => Kind switch
    {
        ApiErrorKind.NetworkDown => $"Network unavailable ({(int)(Network ?? NetworkFailure.Unknown)}).",
        ApiErrorKind.InvalidResponse => $"Unreadable response ({ResponseStatus}): {Reason}",
        ApiErrorKind.NotSignedIn => "Not signed in.",
        _ => Failure?.Message ?? "",
    };

    /// <summary>Vero per gli errori che passano da soli: rete giù, server in difficoltà, troppe richieste.</summary>
    public bool IsTransient => Kind switch
    {
        // il limite ai cambi di nome dura giorni: riprovare non serve
        ApiErrorKind.RateLimited when Failure?.Code == "handle_change_limit" => false,
        ApiErrorKind.NetworkDown or ApiErrorKind.RateLimited => true,
        ApiErrorKind.InvalidResponse => (ResponseStatus ?? 0) >= 500,
        _ => (Failure?.Status ?? 0) >= 500,
    };

    /// <summary>Il codice della stanza che si sta già ospitando, quando <c>CreateJamAsync</c> risponde <c>already_hosting</c>.</summary>
    public string? HostedJamCode =>
        Code == "already_hosting" && Failure!.Details.TryGetValue("code", out var code) ? code.StringValue : null;

    public bool Equals(ApiError? other) =>
        other is not null && Kind == other.Kind && Failure == other.Failure && Email == other.Email && RetryAfter == other.RetryAfter &&
        Network == other.Network && ResponseStatus == other.ResponseStatus && Reason == other.Reason;

    public override bool Equals(object? obj) => Equals(obj as ApiError);
    public override int GetHashCode() => HashCode.Combine(Kind, Failure, Email, RetryAfter, Network, ResponseStatus, Reason);

    public override string ToString() => $"ApiError.{Kind}({Code ?? (Network?.ToString()) ?? Reason}): {Message}";

    /// <summary>Dal corpo e dallo stato di una risposta rifiutata all'errore col suo caso.</summary>
    internal static ApiError From(byte[] data, int status, string? retryAfterHeader)
    {
        double? retryAfter = double.TryParse(retryAfterHeader?.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out var seconds) ? seconds : null;
        ValueMap<JsonValue>? body = null;
        try { body = JsonSerializer.Deserialize<JsonValue>(data, PlayerModels.Json.Options)?.ObjectValue; }
        catch (JsonException) { }
        if (body is null || !body.TryGetValue("error", out var error) || error.StringValue is not { } code)
        {
            // Il limite davanti al Worker (la regola della zona) risponde 429 con una pagina sua, non col JSON del
            // server: è sempre «troppe richieste», e va trattato così (si aspetta e si riprova).
            if (status == 429) return RateLimited(retryAfter, new ApiFailure("rate_limited", 429, "", retryAfter));
            var text = Encoding.UTF8.GetString(data, 0, Math.Min(200, data.Length));
            return InvalidResponse(status, text.Length == 0 ? "empty body" : text);
        }
        var details = body.Removing("error").Removing("message");
        var message = body.TryGetValue("message", out var text2) ? text2.StringValue ?? "" : "";
        var failure = new ApiFailure(code, status, message, retryAfter, details);

        switch (code)
        {
            case "email_not_verified":
                return EmailNotVerified(details.TryGetValue("email", out var email) ? email.StringValue ?? "" : "", failure);
            case "invalid_code": return InvalidCode(failure);
            case "invalid_credentials": return InvalidCredentials(failure);
            case "invalid_handle": return HandleInvalid(failure);
            case "handle_reserved": return HandleReserved(failure);
            case "handle_taken": return HandleTaken(failure);
            case "email_taken": return EmailTaken(failure);
            case "unauthorized": return Unauthorized(failure);
            case "invalid_ticket": return InvalidTicket(failure);
            case "not_configured": return NotConfigured(failure);
            case "too_large" or "snapshot_too_large": return PayloadTooLarge(failure);
        }
        return status switch
        {
            429 => RateLimited(retryAfter, failure),
            413 => PayloadTooLarge(failure),
            404 => NotFound(failure),
            403 => Forbidden(failure),
            _ => Server(failure),
        };
    }

    /// <summary>
    /// Un errore della rete (o del lavoro annullato) nella forma che il resto del pacchetto si aspetta: un annullamento
    /// voluto resta un <see cref="OperationCanceledException"/>, tutto il resto diventa <see cref="ApiErrorKind.NetworkDown"/>.
    /// </summary>
    internal static Exception FromTransport(Exception error, CancellationToken cancellationToken = default)
    {
        switch (error)
        {
            case ApiError api:
                return api;
            case OperationCanceledException when cancellationToken.IsCancellationRequested:
                return error;
            case OperationCanceledException canceled when canceled.InnerException is TimeoutException:
                return NetworkDown(NetworkFailure.TimedOut);
            case OperationCanceledException:
                return error;
            case HttpRequestException http:
                return NetworkDown(http.HttpRequestError switch
                {
                    HttpRequestError.NameResolutionError => NetworkFailure.CannotFindHost,
                    HttpRequestError.ConnectionError => FromSocket(http.InnerException as SocketException ?? http.InnerException?.InnerException as SocketException,
                                                                   NetworkFailure.CannotConnectToHost),
                    HttpRequestError.SecureConnectionError => NetworkFailure.SecureConnectionFailed,
                    HttpRequestError.ResponseEnded => NetworkFailure.NetworkConnectionLost,
                    HttpRequestError.InvalidResponse or HttpRequestError.HttpProtocolError => NetworkFailure.BadServerResponse,
                    _ => FromSocket(http.InnerException as SocketException, NetworkFailure.Unknown),
                });
            case SocketException socket:
                return NetworkDown(FromSocket(socket, NetworkFailure.Unknown));
            case IOException:
                return NetworkDown(NetworkFailure.NetworkConnectionLost);
            case TimeoutException:
                return NetworkDown(NetworkFailure.TimedOut);
            default:
                return NetworkDown(NetworkFailure.Unknown);
        }
    }

    static NetworkFailure FromSocket(SocketException? socket, NetworkFailure fallback) => socket?.SocketErrorCode switch
    {
        SocketError.NetworkUnreachable or SocketError.NetworkDown or SocketError.HostUnreachable or SocketError.HostDown => NetworkFailure.NotConnectedToInternet,
        SocketError.HostNotFound or SocketError.NoData or SocketError.TryAgain => NetworkFailure.CannotFindHost,
        SocketError.ConnectionRefused => NetworkFailure.CannotConnectToHost,
        SocketError.TimedOut => NetworkFailure.TimedOut,
        SocketError.ConnectionReset or SocketError.ConnectionAborted or SocketError.Shutdown => NetworkFailure.NetworkConnectionLost,
        _ => fallback,
    };
}
