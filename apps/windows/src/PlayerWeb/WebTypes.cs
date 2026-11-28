// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebTypes.swift. Stessi nomi, stesso JSON.
using System.Diagnostics;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerWeb;

/// <summary>Un brano da dare al motore web.</summary>
public sealed record WebItem
{
    /// <summary>L'identificativo che l'app dà al brano nella sua coda (la <c>key</c>, di solito): torna nei richiami.</summary>
    [JsonPropertyName("id")] public string Id { get; init; }
    [JsonPropertyName("videoID")] public string VideoId { get; init; }
    /// <summary>La durata che il catalogo dice, in secondi: serve finché la pagina non dice la sua.</summary>
    [JsonPropertyName("durationHint")] public double? DurationHint { get; init; }
    /// <summary>L'album: due brani di fila dello stesso album non si incrociano, con la dissolvenza «intelligente».</summary>
    [JsonPropertyName("albumID")] public string? AlbumId { get; init; }

    public WebItem(string id, string videoId, double? durationHint = null, string? albumId = null)
    {
        Id = id; VideoId = videoId; DurationHint = durationHint; AlbumId = albumId;
    }

    /// <summary>Da quello che <see cref="YouTubeMusicSource"/> ha trovato; <c>null</c> se l'indirizzo non è una pagina di brano del sito.</summary>
    public static WebItem? From(string id, Playable playable, string? albumId = null)
    {
        if (WebSite.VideoId(playable.Url) is not { } videoId) return null;
        return new WebItem(id, videoId, playable.DurationMs is int ms ? ms / 1000.0 : null, albumId);
    }
}

/// <summary>Gli indirizzi del sito, in un posto solo.</summary>
public static class WebSite
{
    public const string Host = "music.youtube.com";

    /// <summary>
    /// Le pagine dove vivono gli script delle piastre (e da cui si accettano i loro messaggi): il sito, in https, e la
    /// pagina del consenso di YouTube o Google, che <c>deck.js</c> rifiuta da sé. Non l'accesso di Google né la pagina
    /// che chiede di dimostrare di non essere un programma.
    /// </summary>
    public static bool IsDeckPage(string? address) =>
        Uri.TryCreate(address, UriKind.Absolute, out var url) && url.Scheme == Uri.UriSchemeHttps && IsDeckHost(url.Host);

    /// <inheritdoc cref="IsDeckPage"/>
    public static bool IsDeckHost(string host) =>
        host == Host || System.Text.RegularExpressions.Regex.IsMatch(host, ConsentHostPattern);

    /// <summary>consent.youtube.com, consent.google.com e quelle di paese (consent.google.co.uk): uguale nello script.</summary>
    internal const string ConsentHostPattern = @"^consent\.(youtube|google)\.[a-z]{2,3}(\.[a-z]{2})?$";

    /// <summary>L'host di un indirizzo, o null se non è un indirizzo https.</summary>
    public static string? HttpsHost(string? address) =>
        Uri.TryCreate(address, UriKind.Absolute, out var url) && url.Scheme == Uri.UriSchemeHttps ? url.Host : null;
    public static readonly Uri Home = new("https://music.youtube.com/");
    /// <summary>Dove il sito manda chi preme «Accedi».</summary>
    public static readonly Uri SignIn = new("https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F");
    /// <summary>Gli indirizzi di cui si cancellano i dati uscendo dall'account.</summary>
    public static readonly IReadOnlyList<string> AccountDomains =
        ["youtube.com", "google.com", "googleusercontent.com", "ggpht.com", "ytimg.com", "googlevideo.com", "gstatic.com"];

    public static Uri Watch(string videoId) =>
        Uri.TryCreate($"https://music.youtube.com/watch?v={videoId}", UriKind.Absolute, out var url) ? url : Home;

    /// <summary>Un identificativo di video ha undici caratteri fra lettere, cifre, trattino e sottolineato: niente altro entra in un indirizzo.</summary>
    public static bool IsVideoId(string? text) =>
        text is { Length: 11 } && text.All(c => char.IsAsciiLetterOrDigit(c) || c == '-' || c == '_');

    public static string? VideoId(Uri? url)
    {
        if (url is null || !url.IsAbsoluteUri) return null;
        var host = url.Host;
        if (host != Host && host != "www.youtube.com" && host != "youtube.com" && host != "youtu.be") return null;
        if (host == "youtu.be")
        {
            var path = Uri.UnescapeDataString(url.AbsolutePath);
            var id = path.Length > 0 ? path[1..] : "";
            return IsVideoId(id) ? id : null;
        }
        var v = QueryValue(url.Query, "v");
        return IsVideoId(v) ? v : null;
    }

    /// <summary>Il primo valore di un parametro nella parte dopo il punto di domanda, già decodificato.</summary>
    internal static string? QueryValue(string query, string name)
    {
        var text = query.StartsWith('?') ? query[1..] : query;
        foreach (var part in text.Split('&'))
        {
            var eq = part.IndexOf('=');
            var key = eq < 0 ? part : part[..eq];
            if (Unescape(key) != name) continue;
            return eq < 0 ? "" : Unescape(part[(eq + 1)..]);
        }
        return null;
    }

    static string Unescape(string text)
    {
        try { return Uri.UnescapeDataString(text); }
        catch (UriFormatException) { return text; }
    }
}

/// <summary>Perché il sito non fa suonare. Non si riprova e non si aggira: si dice all'app, che lo dice alla persona.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<WebBlockKind>))]
public enum WebBlockKind
{
    /// <summary>Il video non c'è più, è privato o non si può suonare.</summary>
    [JsonStringEnumMemberName("unavailable")] Unavailable,
    /// <summary>Non disponibile nel paese da cui ci si collega.</summary>
    [JsonStringEnumMemberName("regionBlocked")] RegionBlocked,
    /// <summary>Il sito chiede di confermare l'età: serve l'accesso con il proprio account.</summary>
    [JsonStringEnumMemberName("ageGate")] AgeGate,
    /// <summary>Il sito chiede l'accesso per questo contenuto.</summary>
    [JsonStringEnumMemberName("signInRequired")] SignInRequired,
    /// <summary>Il sito chiede di dimostrare di non essere un programma. Non si risponde: la persona accede col suo account.</summary>
    [JsonStringEnumMemberName("botCheck")] BotCheck,
    /// <summary>La pagina del consenso torna anche dopo il rifiuto.</summary>
    [JsonStringEnumMemberName("consentLoop")] ConsentLoop,
    /// <summary>Il sito ha scritto il suo avviso contro i blocchi di pubblicità: si spegne <c>blockAds</c>.</summary>
    [JsonStringEnumMemberName("adBlockerRefused")] AdBlockerRefused,
    /// <summary>Il sito ha fermato l'ascolto per chiedere se c'è ancora qualcuno.</summary>
    [JsonStringEnumMemberName("idleCheck")] IdleCheck,
}

/// <summary>Il motivo del rifiuto, con le parole del sito quando ci sono.</summary>
public sealed record WebBlockReason(
    [property: JsonPropertyName("kind")] WebBlockKind Kind,
    [property: JsonPropertyName("message")] string? Message = null)
{
    /// <summary>Vero se la risposta giusta è «accedi col tuo account».</summary>
    [JsonIgnore] public bool NeedsSignIn => Kind is WebBlockKind.AgeGate or WebBlockKind.SignInRequired or WebBlockKind.BotCheck;
}

/// <summary>I casi dello stato di una piastra.</summary>
public enum WebDeckStateKind { Idle, Loading, Playing, Paused, Buffering, Ended, AdPlaying, Blocked, Failed }

/// <summary>
/// Lo stato di una piastra. In Swift è un enum con valori attaccati: qui un record con il caso e, per
/// <c>Blocked</c> e <c>Failed</c>, il motivo. Due stati sono uguali se lo sono caso e motivo.
/// </summary>
public sealed record WebDeckState
{
    public WebDeckStateKind Kind { get; }
    /// <summary>Solo per <see cref="WebDeckStateKind.Blocked"/>.</summary>
    public WebBlockReason? Reason { get; }
    /// <summary>Solo per <see cref="WebDeckStateKind.Failed"/>.</summary>
    public string? Message { get; }

    WebDeckState(WebDeckStateKind kind, WebBlockReason? reason = null, string? message = null)
    {
        Kind = kind; Reason = reason; Message = message;
    }

    /// <summary>Niente caricato.</summary>
    public static readonly WebDeckState Idle = new(WebDeckStateKind.Idle);
    public static readonly WebDeckState Loading = new(WebDeckStateKind.Loading);
    public static readonly WebDeckState Playing = new(WebDeckStateKind.Playing);
    public static readonly WebDeckState Paused = new(WebDeckStateKind.Paused);
    public static readonly WebDeckState Buffering = new(WebDeckStateKind.Buffering);
    public static readonly WebDeckState Ended = new(WebDeckStateKind.Ended);
    /// <summary>Sta passando una pubblicità (muta e veloce con <c>blockAds</c>, com'è senza).</summary>
    public static readonly WebDeckState AdPlaying = new(WebDeckStateKind.AdPlaying);
    public static WebDeckState Blocked(WebBlockReason reason) => new(WebDeckStateKind.Blocked, reason: reason);
    public static WebDeckState Failed(string message) => new(WebDeckStateKind.Failed, message: message);

    public bool IsBlocked => Kind == WebDeckStateKind.Blocked;

    public bool IsSettled => Kind is not (WebDeckStateKind.Idle or WebDeckStateKind.Loading or WebDeckStateKind.Buffering);

    public override string ToString() => Kind switch
    {
        WebDeckStateKind.Blocked => $"blocked({Reason?.Kind})",
        WebDeckStateKind.Failed => $"failed({Message})",
        _ => Kind.ToString().ToLowerInvariant(),
    };
}

/// <summary>L'orologio con cui si timbrano le posizioni: secondi da un istante fisso, monotono (come <c>systemUptime</c>).</summary>
public static class WebClock
{
    public static double Now() => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;
}

/// <summary>A che punto è il brano, con l'istante in cui lo era: fra un aggiornamento e l'altro il nativo fa i conti da sé.</summary>
public readonly record struct WebPosition
{
    public double Position { get; init; }
    public double Duration { get; init; }
    /// <summary>Quanto corre: zero quando è fermo o sta caricando.</summary>
    public double Rate { get; init; }
    /// <summary>L'istante di <see cref="Position"/>, sull'orologio di <see cref="WebClock"/>.</summary>
    public double HostTime { get; init; }
    /// <summary>Secondi già scaricati oltre la posizione.</summary>
    public double BufferedAhead { get; init; }

    public WebPosition(double position = 0, double duration = 0, double rate = 0, double? hostTime = null, double bufferedAhead = 0)
    {
        Position = position; Duration = duration; Rate = rate; HostTime = hostTime ?? WebClock.Now(); BufferedAhead = bufferedAhead;
    }

    public static readonly WebPosition Zero = new(0, 0, 0, 0);

    /// <summary>La posizione a un istante dato, andando avanti alla velocità nota e senza superare la fine.</summary>
    public double PositionAt(double? hostTime = null)
    {
        if (!(Rate > 0)) return Position;
        var at = hostTime ?? WebClock.Now();
        // oltre due secondi senza notizie non ci si fida più: meglio fermi che inventare
        var ahead = Math.Min(2, Math.Max(0, at - HostTime)) * Rate;
        var moved = Position + ahead;
        return Duration > 0 ? Math.Min(Duration, moved) : moved;
    }

    /// <summary>
    /// Dal messaggio della pagina: <paramref name="sentAtEpochMs"/> è l'ora della pagina (millisecondi dal 1970), che si
    /// porta sull'orologio di qui togliendo il tempo che il messaggio ha messo ad arrivare.
    /// </summary>
    public static double Stamp(double? sentAtEpochMs, DateTimeOffset? now = null, double? hostNow = null)
    {
        var host = hostNow ?? WebClock.Now();
        if (sentAtEpochMs is not double sent || !(sent > 0)) return host;
        var nowSeconds = ((now ?? DateTimeOffset.UtcNow) - DateTimeOffset.UnixEpoch).TotalSeconds;
        var travel = nowSeconds - sent / 1000;
        // un viaggio negativo o lungo vuol dire orologi che non tornano: vale l'arrivo
        if (!(travel >= 0) || !(travel < 0.5)) return host;
        return host - travel;
    }
}

/// <summary>I livelli che il grafo misura, quando c'è.</summary>
public sealed record WebLevels
{
    /// <summary>Falso con la strada «solo volume»: la pagina non può misurare niente.</summary>
    public bool Available { get; init; }
    public double Rms { get; init; }
    public double Peak { get; init; }
    /// <summary>Sedici bande da 40 Hz a 16 kHz, in dB.</summary>
    public IReadOnlyList<double> Spectrum { get; init; } = [];
    /// <summary>Quanto sta togliendo il limitatore, in dB (zero o negativo).</summary>
    public double ReductionDb { get; init; }

    public static readonly WebLevels None = new();

    public bool Equals(WebLevels? other) =>
        other is not null && Available == other.Available && Rms == other.Rms && Peak == other.Peak &&
        ReductionDb == other.ReductionDb && Spectrum.SequenceEqual(other.Spectrum);

    public override int GetHashCode() => HashCode.Combine(Available, Rms, Peak, ReductionDb);
}

/// <summary>Per dove passa il suono di una piastra.</summary>
public enum WebSoundPath
{
    /// <summary>
    /// Dissolvenze e volume percepito col volume dell'elemento. Niente equalizzatore. Sul Mac è la strada di serie:
    /// in WebKit l'elemento del lettore (alimentato da MediaSource) non dà i suoi campioni a Web Audio.
    /// </summary>
    ElementVolume,
    /// <summary>
    /// Il grafo Web Audio di <c>sound.js</c>. Su Windows è la strada di serie: Chromium dà a Web Audio i campioni
    /// dell'elemento alimentato da MediaSource (lo misura la prova della Fase 0, <c>tools/Probe</c>).
    /// </summary>
    Graph,
}

/// <summary>
/// Dove la vista tiene cookie e dati. Su Windows è un profilo dentro la cartella dei dati dell'ambiente WebView2:
/// le due piastre e la finestra dell'accesso usano lo stesso.
/// </summary>
public sealed record WebStore
{
    /// <summary>Il nome del profilo su disco; <c>null</c> per il profilo solo in memoria.</summary>
    public string? ProfileName { get; }
    public bool IsPersistent => ProfileName is not null;

    WebStore(string? profileName) { ProfileName = profileName; }

    /// <summary>Su disco, con un nome: l'accesso resta fra un avvio e l'altro. Lettere, cifre, trattino e sottolineato.</summary>
    public static WebStore Persistent(string profileName) => new(profileName);
    /// <summary>Solo in memoria (profilo InPrivate di WebView2): finisce col processo.</summary>
    public static readonly WebStore NonPersistent = new((string?)null);

    /// <summary>Il nome di serie del deposito su disco, lo stesso identificativo del Mac.</summary>
    public const string DefaultIdentifier = "5B0B5D3A-6C1E-4F0B-9E57-2D0A6C4E7F11";
    public static readonly WebStore Standard = Persistent(DefaultIdentifier);
}
