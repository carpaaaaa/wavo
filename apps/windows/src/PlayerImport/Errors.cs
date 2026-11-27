// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Errors.swift. In Swift è un enum che fa da errore; qui ogni
// caso è un record, portato da un'eccezione sola (ImportException) che ha per messaggio lo stesso testo in inglese.
namespace PlayerImport;

/// <summary>Quello che può andare storto leggendo un link o parlando con un servizio. I file non lanciano: avvisano.</summary>
public abstract record ImportError
{
    ImportError() { }

    /// <summary>Non è un link che si riconosce.</summary>
    public sealed record UnrecognizedLink(string Text) : ImportError;
    /// <summary>Il servizio non ha una strada pulita per leggere un link: resta il file.</summary>
    public sealed record NoHonestReader(MusicService Service, string Suggestion) : ImportError;
    /// <summary>Il servizio si legge, ma non questo genere di link.</summary>
    public sealed record UnsupportedLinkKind(MusicService Service, LinkKind Kind) : ImportError;
    public sealed record InvalidId(string Id) : ImportError;
    public sealed record Http(int Status, string Url) : ImportError;
    public sealed record NotFoundCase : ImportError;
    /// <summary>Esiste ma non è pubblico: senza accesso non si legge, e non si aggira.</summary>
    public sealed record NotPublicCase : ImportError;
    public sealed record UnauthorizedCase : ImportError;
    public sealed record Forbidden(string Why) : ImportError;
    public sealed record RateLimited(double? RetryAfter) : ImportError;
    /// <summary>L'errore che il servizio ha scritto nella sua risposta.</summary>
    public sealed record ServiceError(string Name, int? Code, string Message) : ImportError;
    /// <summary>La pagina o la risposta non hanno più la forma che si conosceva.</summary>
    public sealed record ShapeChanged(string What) : ImportError;
    public sealed record OAuth(string Message) : ImportError;
    public sealed record Transport(string Message) : ImportError;

    public static readonly ImportError NotFound = new NotFoundCase();
    public static readonly ImportError NotPublic = new NotPublicCase();
    public static readonly ImportError Unauthorized = new UnauthorizedCase();

    /// <summary>Il testo per chi usa l'app.</summary>
    public string Description => this switch
    {
        UnrecognizedLink e => $"This does not look like a playlist, album or artist link: {e.Text}",
        NoHonestReader e => e.Suggestion,
        UnsupportedLinkKind e => $"Links to a {e.Kind.RawValue()} on {e.Service.DisplayName()} cannot be read here.",
        InvalidId e => $"The identifier is not valid: {e.Id}",
        Http e => $"The service answered with HTTP {e.Status}.",
        NotFoundCase => "Nothing was found at this address.",
        NotPublicCase => "This is not public, so it cannot be read from a link. Make it public or import a file.",
        UnauthorizedCase => "The access has expired. Connect the account again.",
        Forbidden e => $"The service refused the request. {e.Why}",
        RateLimited => "Too many requests. Try again in a little while.",
        ServiceError e => $"{e.Name}: {e.Message}",
        ShapeChanged e => $"The source changed shape and could not be read ({e.What}). Import a file instead.",
        OAuth e => $"Sign in failed: {e.Message}",
        Transport e => $"The connection failed: {e.Message}",
        _ => "Something went wrong.",
    };
}

/// <summary>L'eccezione che porta un <see cref="ImportError"/>. Il messaggio è il testo da mostrare.</summary>
public sealed class ImportException(ImportError error) : Exception(error.Description)
{
    public ImportError Error { get; } = error;
}
