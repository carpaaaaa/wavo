// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LyricsProvider.swift.
using System.Globalization;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>Il brano di cui si cerca il testo, come lo si chiede alle fonti.</summary>
public sealed record LyricsQuery(string Title, string Artist, string? Album = null, double? Duration = null, string? Isrc = null)
{
    public LyricsQuery(Track track) : this(track.Title, track.ArtistLine, track.Album?.Title, track.Duration, track.Isrc) { }

    /// <summary>La chiave del brano nella memoria dei testi già cercati.</summary>
    public string CacheKey => Lrclib.CacheKey(Title, Artist, Duration);
}

/// <summary>Da dove viene un testo.</summary>
/// <param name="Provider">La fonte: <c>lrclib</c>, <c>ttml</c>…</param>
/// <param name="WordTimingIsReal">Vero se i tempi delle parole vengono dalla fonte; falso se sono stimati.</param>
/// <param name="Version">Quale versione, fra quelle che la fonte ha: il numero della voce, o un'impronta del testo.</param>
/// <param name="RecordDuration">Quanto dura il brano secondo la fonte: se l'audio che suona dura diverso, è un'altra edizione (<see cref="DurationOffset"/>).</param>
public sealed record LyricsProvenance(
    [property: JsonPropertyName("provider")] string Provider,
    [property: JsonPropertyName("wordTimingIsReal")] bool WordTimingIsReal,
    [property: JsonPropertyName("version")] string? Version = null,
    [property: JsonPropertyName("recordDuration")] double? RecordDuration = null);

/// <summary>Quello che una fonte ha per un brano.</summary>
/// <param name="Lyrics">Il testo a tempo, se c'è.</param>
/// <param name="Plain">Il testo senza tempi, se c'è.</param>
/// <param name="Instrumental">Vero se la fonte dice che il brano è strumentale.</param>
public sealed record ProvidedLyrics(Lyrics? Lyrics, LyricsProvenance Provenance, string? Plain = null, bool Instrumental = false);

/// <summary>
/// La risposta di una fonte. «Non ce l'ha» e «non ha potuto rispondere» sono cose diverse: la prima si ricorda per
/// giorni, la seconda no, se no una sera senza rete lascerebbe i brani senza testo per una settimana.
/// </summary>
public abstract record LyricsLookup
{
    LyricsLookup() { }

    public sealed record Found(ProvidedLyrics Value) : LyricsLookup;
    public sealed record NotFoundCase : LyricsLookup;
    public sealed record UnavailableCase : LyricsLookup;

    public static readonly LyricsLookup NotFound = new NotFoundCase();
    public static readonly LyricsLookup Unavailable = new UnavailableCase();
}

/// <summary>Una fonte di testi. Non lancia mai errori: risponde sempre con una delle tre cose di <see cref="LyricsLookup"/>.</summary>
public interface ILyricsProvider
{
    string Id { get; }
    Task<LyricsLookup> LookupAsync(LyricsQuery query, CancellationToken cancellationToken = default);
}

/// <summary>
/// lrclib.net: prima la domanda precisa (titolo, artista, album, durata), insieme le ricerche larghe, poi la scelta
/// della versione (<see cref="LrcVersions.Choose"/>): parole a tempo se la voce le ha e non è rotta, se no la migliore
/// riga per riga. Le richieste partono insieme perché servono tutte: le ricerche danno le altre versioni con cui si
/// controlla la prima.
/// </summary>
public sealed class LrclibProvider(IHttpClient http, ClientIdentity identity) : ILyricsProvider
{
    public string Id => "lrclib";

    public async Task<LyricsLookup> LookupAsync(LyricsQuery query, CancellationToken cancellationToken = default)
    {
        var exactAnswer = ExactAsync(query, cancellationToken);
        var wideAnswer = WideAsync(query, cancellationToken);
        var (first, exactFailed) = await exactAnswer.ConfigureAwait(false);
        var (records, wideFailed) = await wideAnswer.ConfigureAwait(false);

        var candidates = Lrclib.Candidates(records, query.Title, query.Artist, query.Duration);
        var primary = first;
        if (primary?.Instrumental != true && primary?.SyncedLyrics is not { Length: > 0 })
        {
            // la risposta precisa manca o non ha i tempi: si parte dalla migliore della ricerca
            primary = Lrclib.Best(records, query.Title, query.Artist, query.Duration) ?? primary;
        }
        var chosen = LrcVersions.Choose(primary, candidates, query.Duration);
        var same = records.Where(r => Lrclib.Matches(r, query.Title, query.Artist, query.Duration)).ToList();
        var plain = new[] { chosen, first }.OfType<LrclibRecord>().Concat(same).Select(r => r.PlainLyrics)
            .FirstOrDefault(p => p is not null && Text.TrimAll(p).Length > 0);

        if (chosen is not null && chosen.Instrumental != true && Lrclib.Result(chosen, query.Duration) is LyricsResult.Synced synced)
        {
            var found = new LyricsProvenance(Id, synced.Lyrics.WordTimingIsReal, chosen.Id?.ToString(CultureInfo.InvariantCulture), chosen.Duration);
            return new LyricsLookup.Found(new ProvidedLyrics(synced.Lyrics, found, Plain: plain));
        }
        var source = chosen ?? first ?? same.FirstOrDefault();
        var provenance = new LyricsProvenance(Id, false, source?.Id?.ToString(CultureInfo.InvariantCulture), source?.Duration);
        if (plain is not null) return new LyricsLookup.Found(new ProvidedLyrics(null, provenance, Plain: plain));
        if (chosen?.Instrumental == true || first?.Instrumental == true || same.Any(r => r.Instrumental == true))
            return new LyricsLookup.Found(new ProvidedLyrics(null, provenance, Instrumental: true));
        // se una delle due domande non ha avuto risposta, «niente» non è una risposta sicura
        return exactFailed || wideFailed ? LyricsLookup.Unavailable : LyricsLookup.NotFound;
    }

    /// <summary>La domanda precisa. <c>Failed</c> vero se non si è potuto sapere (rete, errore del servizio): «non c'è» è un 404.</summary>
    async Task<(LrclibRecord? Record, bool Failed)> ExactAsync(LyricsQuery query, CancellationToken ct)
    {
        if (Lrclib.GetUrl(query.Title, query.Artist, query.Album, query.Duration) is not { } url) return (null, false);
        try
        {
            var response = await http.GetAsync(url, identity, cancellationToken: ct).ConfigureAwait(false);
            if (response.StatusCode == 404) return (null, false);
            if (response.StatusCode != 200) return (null, true);
            return HttpClientExtensions.TryDecode<LrclibRecord>(response.Data) is { } record ? (record, false) : (null, true);
        }
        catch (Exception) when (!ct.IsCancellationRequested)
        {
            return (null, true);
        }
    }

    /// <summary>Le ricerche larghe, insieme, senza doppioni. <c>Failed</c> vero se nessuna ha risposto.</summary>
    async Task<(List<LrclibRecord> Records, bool Failed)> WideAsync(LyricsQuery query, CancellationToken ct)
    {
        var urls = Lrclib.SearchUrls(query.Title, query.Artist);
        if (urls.Count == 0) return ([], false);
        var answers = await Task.WhenAll(urls.Select(u => SearchAsync(u, ct))).ConfigureAwait(false);
        var seen = new HashSet<int>();
        var merged = new List<LrclibRecord>();
        foreach (var record in answers.Where(a => a is not null).SelectMany(a => a!))
        {
            if (record.Id is int id && !seen.Add(id)) continue;
            merged.Add(record);
        }
        return (merged, answers.All(a => a is null));
    }

    async Task<List<LrclibRecord>?> SearchAsync(Uri url, CancellationToken ct)
    {
        try
        {
            var response = await http.GetAsync(url, identity, cancellationToken: ct).ConfigureAwait(false);
            if (response.StatusCode != 200) return null;
            return HttpClientExtensions.TryDecode<List<LrclibRecord>>(response.Data);
        }
        catch (Exception) when (!ct.IsCancellationRequested)
        {
            return null;
        }
    }
}

/// <summary>
/// Una fonte che risponde in TTML: <c>{ "ttml": "…" }</c> a una domanda con brano (<c>s</c>), artista (<c>a</c>), album
/// (<c>al</c>) e durata in secondi interi (<c>d</c>). Quasi sempre porta i tempi delle sillabe, e nei duetti chi canta.
///
/// Il servizio può rispondere 401 (vuole una chiave per i brani che non ha già in memoria), 404 o 429: per chi chiede
/// è «niente da qui», mai un errore. Visto il 27 novembre 2026: senza chiave risponde 401 con «Uncached queries
/// require a valid API key via X-API-Key header», e lascia 15 richieste per finestra.
/// </summary>
public sealed class TtmlLyricsProvider : ILyricsProvider
{
    public const string DefaultEndpoint = "https://api.betterlyrics.org/getLyrics";

    public string Id => "ttml";
    readonly IHttpClient http;
    readonly ClientIdentity identity;
    readonly string endpoint;
    readonly string? apiKey;

    /// <param name="apiKey">La chiave del servizio, se chi usa il pacchetto ne ha una; va in <c>X-API-Key</c>.</param>
    public TtmlLyricsProvider(IHttpClient http, ClientIdentity identity, string endpoint = DefaultEndpoint, string? apiKey = null)
    {
        this.http = http; this.identity = identity; this.endpoint = endpoint; this.apiKey = apiKey;
    }

    sealed record Answer([property: JsonPropertyName("ttml")] string? Ttml);

    public Uri? Url(LyricsQuery query) =>
        Web.Url(endpoint, ("s", query.Title), ("a", query.Artist),
            ("al", query.Album is { Length: > 0 } album ? album : null),
            ("d", query.Duration is double d && d > 0 ? Text.RoundInt(d).ToString(CultureInfo.InvariantCulture) : null));

    public async Task<LyricsLookup> LookupAsync(LyricsQuery query, CancellationToken cancellationToken = default)
    {
        if (Url(query) is not { } url) return LyricsLookup.NotFound;
        try
        {
            var headers = apiKey is null ? null : new Dictionary<string, string> { ["X-API-Key"] = apiKey };
            var response = await http.GetAsync(url, identity, headers, cancellationToken: cancellationToken).ConfigureAwait(false);
            switch (response.StatusCode)
            {
                case 200:
                    if (HttpClientExtensions.TryDecode<Answer>(response.Data)?.Ttml is not { } text ||
                        Ttml.ReadDocument(text, query.Duration) is not { } document) return LyricsLookup.NotFound;
                    var provenance = new LyricsProvenance(Id, document.Lyrics.WordTimingIsReal, StableHash.Fnv1a(text), document.Duration);
                    return new LyricsLookup.Found(new ProvidedLyrics(document.Lyrics, provenance));
                case 429:
                case >= 500:
                    return LyricsLookup.Unavailable;
                default:
                    return LyricsLookup.NotFound;
            }
        }
        catch (Exception) when (!cancellationToken.IsCancellationRequested)
        {
            return LyricsLookup.Unavailable;
        }
    }
}
