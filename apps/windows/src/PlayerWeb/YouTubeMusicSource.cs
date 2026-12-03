// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/YouTubeMusicSource.swift.
using PlayerModels;

namespace PlayerWeb;

/// <summary>Che cosa può andare storto in una ricerca.</summary>
public enum WebSearchErrorKind { SiteNotReady, Http, Blocked, BackingOff, BadAnswer }

/// <summary>L'errore di una ricerca, con il codice HTTP, il motivo del rifiuto o l'attesa quando servono.</summary>
public sealed class WebSearchException : Exception
{
    public WebSearchErrorKind Kind { get; }
    public int Status { get; }
    public WebBlockReason? Reason { get; }
    public double Seconds { get; }

    WebSearchException(WebSearchErrorKind kind, int status = 0, WebBlockReason? reason = null, double seconds = 0)
        : base(kind switch
        {
            WebSearchErrorKind.Http => $"search answered {status}",
            WebSearchErrorKind.Blocked => $"site refused: {reason?.Kind}",
            WebSearchErrorKind.BackingOff => $"backing off for {seconds:0.0} s",
            WebSearchErrorKind.BadAnswer => "unreadable answer",
            _ => "site not ready",
        })
    {
        Kind = kind; Status = status; Reason = reason; Seconds = seconds;
    }

    public static WebSearchException SiteNotReady() => new(WebSearchErrorKind.SiteNotReady);
    public static WebSearchException HttpStatus(int status) => new(WebSearchErrorKind.Http, status: status);
    public static WebSearchException BlockedBy(WebBlockReason reason) => new(WebSearchErrorKind.Blocked, reason: reason);
    public static WebSearchException BackingOffFor(double seconds) => new(WebSearchErrorKind.BackingOff, seconds: seconds);
    public static WebSearchException BadAnswer() => new(WebSearchErrorKind.BadAnswer);

    /// <summary>Uguale nel senso di Swift: stesso caso e stessi valori.</summary>
    public bool Same(WebSearchException other) =>
        Kind == other.Kind && Status == other.Status && Reason == other.Reason && Seconds == other.Seconds;
}

/// <summary>Chi sa fare una ricerca dentro la pagina del sito e ridare il JSON com'è.</summary>
public interface IWebSearchTransport
{
    Task<string> SearchJsonAsync(string query, string? searchParams, CancellationToken cancellationToken = default);
}

/// <summary>Tiene il passo delle ricerche: al massimo due al secondo, e dopo un errore si aspetta sempre di più.</summary>
public sealed class WebSearchThrottle
{
    readonly double _minInterval;
    readonly Func<double> _now;
    readonly Func<double, Task> _sleep;
    readonly object _lock = new();
    double _nextSlot;
    double _blockedUntil;
    int _failures;

    /// <summary>Oltre questa attesa non si resta in coda: si dice subito che è presto.</summary>
    internal const double Patience = 3;

    public WebSearchThrottle(double minInterval = 0.5, Func<double>? now = null, Func<double, Task>? sleep = null)
    {
        _minInterval = minInterval;
        _now = now ?? WebClock.Now;
        _sleep = sleep ?? (s => Task.Delay(TimeSpan.FromSeconds(Math.Max(0, s))));
    }

    /// <summary>Aspetta il proprio turno; lancia <see cref="WebSearchErrorKind.BackingOff"/> se dopo gli errori c'è ancora troppo da aspettare.</summary>
    public async Task TurnAsync()
    {
        double wait;
        lock (_lock)
        {
            var t = _now();
            if (_blockedUntil - t > Patience) throw WebSearchException.BackingOffFor(_blockedUntil - t);
            // il posto si prenota subito, così due richieste insieme non partono insieme
            var slot = Math.Max(t, Math.Max(_nextSlot, _blockedUntil));
            _nextSlot = slot + _minInterval;
            wait = slot - t;
        }
        if (wait > 0) await _sleep(wait).ConfigureAwait(false);
    }

    public void Succeeded() { lock (_lock) { _failures = 0; _blockedUntil = 0; } }

    /// <summary>Un errore: uno, due, quattro secondi… fino a un minuto.</summary>
    public void Failed()
    {
        lock (_lock)
        {
            _failures += 1;
            _blockedUntil = _now() + Math.Min(60, Math.Pow(2, _failures - 1));
        }
    }

    public double CurrentBackoff { get { lock (_lock) return Math.Max(0, _blockedUntil - _now()); } }
}

/// <summary>Una versione di un brano che il sito ha, anche caricata da altri: si fa scegliere a chi ascolta.</summary>
public sealed record WebVersion(
    string VideoId,
    string Title,
    /// <summary>L'artista, o chi ha caricato il video.</summary>
    string ArtistLine,
    int? DurationMs = null,
    Uri? Artwork = null,
    /// <summary>Vero per la traccia audio, il video ufficiale e la fonte ufficiale; falso per i caricamenti di chiunque.</summary>
    bool IsOfficial = false)
{
    public string Id => VideoId;
}

/// <summary>
/// La sorgente che trova un brano su YouTube Music e lo fa suonare al motore web.
///
/// Non dà un file audio: dà l'indirizzo della pagina del brano sul sito, che il motore web apre nel lettore del
/// sito stesso. Ha la forma delle sorgenti dell'app (<c>Id</c>, <c>DisplayName</c>, <c>ResolveAsync</c>, <c>SearchAsync</c>,
/// <c>Reference</c>, <c>PlayableAsync</c>): l'app la adatta alla sua interfaccia con un involucro sottile.
///
/// La ricerca la fa la pagina del sito, in una piastra ferma, come la farebbe il sito: qui arriva il JSON,
/// si leggono le righe dei brani e si tiene solo quello che <see cref="TrackMatcher"/> dice essere la stessa registrazione.
/// </summary>
public sealed class YouTubeMusicSource
{
    public const string SourceId = "youtube";

    public string Id => SourceId;
    public string DisplayName { get; }

    readonly IWebSearchTransport _transport;
    readonly WebResolutionCache _cache;
    readonly WebSearchThrottle _throttle;
    // il filtro «brani» in uso: cambia se il sito ne propone un altro
    string _filter = WebSearchParser.KnownSongsParams;
    readonly object _filterLock = new();

    public YouTubeMusicSource(IWebSearchTransport transport, string cacheDirectory, string displayName = "YouTube Music",
                              WebSearchThrottle? throttle = null)
    {
        _transport = transport;
        _cache = new WebResolutionCache(cacheDirectory);
        _throttle = throttle ?? new WebSearchThrottle();
        DisplayName = displayName;
    }

    string Filter
    {
        get { lock (_filterLock) return _filter; }
        set { lock (_filterLock) _filter = value; }
    }

    /// <summary>I brani del sito per quelle parole: chiave <c>yt:&lt;video&gt;</c> e <c>Refs["youtube"]</c>.</summary>
    public async Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default)
    {
        var words = query.Trim();
        if (words.Length == 0 || limit <= 0) return [];
        var rows = await RowsAsync(words, cancellationToken).ConfigureAwait(false);
        return rows.Take(limit).Select(r => r.Track).ToList();
    }

    /// <summary>Il video di quel brano, o <c>null</c> se il sito non ha la stessa registrazione.</summary>
    public async Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        // un brano che viene da qui porta già il suo video: non serve cercarlo
        if (OwnVideoId(track) is { } own) return MakePlayable(own, track.DurationMs);
        var known = _cache.Find(track.Key);
        switch (known.Kind)
        {
            case WebResolutionCache.LookupKind.Found: return MakePlayable(known.VideoId!, known.DurationMs ?? track.DurationMs);
            case WebResolutionCache.LookupKind.Missing: return null;
        }
        var found = await RowsAsync(Query(track), cancellationToken).ConfigureAwait(false);
        if (Pick(track, found) is { } match)
        {
            _cache.Store(track.Key, match.VideoId, match.DurationMs);
            return MakePlayable(match.VideoId, match.DurationMs ?? track.DurationMs);
        }
        // niente della stessa registrazione: prima di dire «non c'è» (e lasciare il posto all'anteprima) si guarda come fa
        // «Other versions», e se una versione intera è quasi certamente quella si suona quella
        var (alternate, failed) = await AlternateAsync(track, found, cancellationToken).ConfigureAwait(false);
        if (alternate is not null)
        {
            _cache.Store(track.Key, alternate.VideoId, alternate.DurationMs, alternate: true);
            return MakePlayable(alternate.VideoId, alternate.DurationMs ?? track.DurationMs);
        }
        // se una delle ricerche in più non ha risposto non si sa: la prossima volta si riprova
        if (!failed) _cache.StoreMissing(track.Key);
        return null;
    }

    /// <summary>Vero se per quel brano suona una versione scelta (da chi ascolta o da sola), non la stessa registrazione trovata.</summary>
    public bool IsAlternate(Track track) => OwnVideoId(track) is null && _cache.IsAlternate(track.Key);

    /// <summary>
    /// La versione intera da suonare quando la ricerca stretta non ha trovato la stessa registrazione: prima fra le righe
    /// già arrivate, poi con la stessa ricerca senza filtro (dove stanno i video) e col solo titolo. Ridà anche se una
    /// delle ricerche è fallita.
    /// </summary>
    async Task<(WebVersion? Version, bool Failed)> AlternateAsync(Track track, IReadOnlyList<WebSongRow> songs, CancellationToken cancellationToken)
    {
        if (PickAlternate(songs, track) is { } ready) return (ready, false);
        var kinds = new HashSet<string>(WebSearchParser.PlayableKinds) { UploadKind };
        var rows = new List<WebSongRow>(songs);
        var title = Normalize.CleanTitle(track.Title);
        var asks = new List<(string Query, string Params)> { (Query(track), "") };
        if (title.Length > 0 && title != Query(track)) asks.Add((title, Filter));
        var failed = false;
        foreach (var (query, searchParams) in asks)
        {
            try { rows.AddRange(WebSearchParser.Songs(await AskAsync(query, searchParams, cancellationToken).ConfigureAwait(false), kinds)); }
            catch (OperationCanceledException) { throw; }
            catch (Exception) { failed = true; continue; }
            if (PickAlternate(rows, track) is { } found) return (found, false);
        }
        return (null, failed);
    }

    /// <summary>Quello che basta per ritrovare l'audio senza cercare di nuovo: l'identificativo del video.</summary>
    public string? Reference(Playable playable) => playable.SourceId == Id ? WebSite.VideoId(playable.Url) : null;

    public Task<Playable?> PlayableAsync(string reference, Track track) =>
        Task.FromResult(WebSite.IsVideoId(reference) ? MakePlayable(reference, track.DurationMs) : null);

    /// <summary>Dimentica quello che si era trovato per un brano (il video non va più, per esempio): la prossima volta si ricerca.</summary>
    public void Forget(Track track) => _cache.Forget(track.Key);

    // Altre versioni

    /// <summary>I tipi di video che la ricerca normale scarta e che qui si mostrano: i caricamenti di chiunque.</summary>
    internal const string UploadKind = "MUSIC_VIDEO_TYPE_UGC";

    /// <summary>
    /// Le versioni che il sito ha di un brano, le più somiglianti per prime. Comprende i video caricati da chiunque,
    /// che la ricerca normale scarta perché spesso sono un'altra versione (rallentata, strumentale): qui li sceglie
    /// chi ascolta. Si cerca anche senza filtro, perché il filtro dei brani non li mostra.
    /// </summary>
    public async Task<IReadOnlyList<WebVersion>> VersionsAsync(Track track, int limit = 8, CancellationToken cancellationToken = default)
    {
        var title = Normalize.CleanTitle(track.Title);
        var queries = new List<string> { Query(track) };
        if (title.Length > 0 && !queries.Contains(title)) queries.Add(title);
        var songsFilter = Filter;
        var kinds = new HashSet<string>(WebSearchParser.PlayableKinds) { UploadKind };
        var rows = new List<WebSongRow>();
        Exception? failure = null;
        var answered = false;
        foreach (var query in queries)
        {
            foreach (var searchParams in new[] { songsFilter, "" })
            {
                try
                {
                    var data = await AskAsync(query, searchParams, cancellationToken).ConfigureAwait(false);
                    answered = true;
                    rows.AddRange(WebSearchParser.Songs(data, kinds));
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception e) { failure ??= e; }
            }
        }
        // se il sito non ha risposto mai si dice com'è andata; se ha risposto poco, è poco
        if (!answered && failure is not null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Throw(failure);
        return RankVersions(rows, track, limit);
    }

    /// <summary>Ricorda che per questo brano si suona quel video: da adesso <see cref="ResolveAsync"/> lo dà senza cercare.</summary>
    public void Choose(WebVersion version, Track track) => _cache.Store(track.Key, version.VideoId, version.DurationMs, alternate: true);

    /// <summary>
    /// Dalle righe di una ricerca le versioni di quel brano: stesso titolo e stesso artista (nel titolo o in chi ha
    /// caricato), le ufficiali prima, e fra queste quelle senza parole di un'altra versione («slowed», «instrumental»…).
    /// </summary>
    internal static List<WebVersion> RankVersions(IReadOnlyList<WebSongRow> rows, Track track, int limit) =>
        ScoreVersions(rows, track).Take(limit).Select(s => s.Version).ToList();

    /// <summary>
    /// Fra le versioni, quella che si può suonare senza chiedere: ufficiale e senza parole di un'altra versione, con la
    /// durata vicina (entro il 12% o 15 secondi) quando si sa; un caricamento di chiunque solo con la durata nota e quasi
    /// identica (entro il 4% o 4 secondi). Null se nessuna è abbastanza sicura: allora sceglie chi ascolta.
    /// </summary>
    internal static WebVersion? PickAlternate(IReadOnlyList<WebSongRow> rows, Track track)
    {
        foreach (var s in ScoreVersions(rows, track))
        {
            if (s.Penalty > 0) continue;
            var want = track.DurationMs;
            var have = s.Version.DurationMs;
            if (s.Official)
            {
                if (want is int w && have is int h && Math.Abs(h - w) > Math.Max(15_000, w * 0.12)) continue;
                return s.Version;
            }
            if (want is int w2 && have is int h2 && Math.Abs(h2 - w2) <= Math.Max(4_000, w2 * 0.04)) return s.Version;
        }
        return null;
    }

    /// <summary>Le versioni di quel brano fra le righe, con il loro peso, nell'ordine in cui si mostrano.</summary>
    static List<(WebVersion Version, bool Official, int Penalty, int Order)> ScoreVersions(IReadOnlyList<WebSongRow> rows, Track track)
    {
        var wantedTitle = Normalize.Tokens(Normalize.CleanTitle(track.Title)).ToHashSet();
        var wantedArtist = Normalize.Tokens(Normalize.FirstArtist(track.PrimaryArtist));
        if (wantedTitle.Count == 0) return [];
        // le parole che dicono «un'altra versione», oltre a quelle che già conosce il confronto
        var altered = new HashSet<string> { "slowed", "reverb", "nightcore", "sped", "8d", "bass", "boosted", "mashup", "lyrics", "loop", "hour", "hours" };
        // senza la voce o con un'altra: non è più quella canzone; un'altra esecuzione: lo è a metà; il resto, ritoccata
        var notTheSong = new HashSet<string> { "instrumental", "karaoke", "cover", "mashup", "loop", "hour", "hours" };
        var differentTake = new HashSet<string> { "remix", "live", "acoustic", "demo", "unplugged", "reprise", "edit", "extended", "lyrics" };
        var wantedFlags = Normalize.VersionFlags(track.Title);
        var wantedWords = Normalize.Tokens(track.Title).ToHashSet();

        var seen = new HashSet<string>();
        var scored = new List<(WebVersion Version, bool Official, int Penalty, int Order)>();
        for (var order = 0; order < rows.Count; order++)
        {
            var row = rows[order];
            if (row.Kind is null || !seen.Add(row.VideoId)) continue;
            var words = Normalize.Tokens(row.Title).ToHashSet();
            var overlap = (double)wantedTitle.Count(words.Contains) / wantedTitle.Count;
            if (overlap < 0.8) continue;
            var artistWords = new HashSet<string>(words);
            artistWords.UnionWith(Normalize.Tokens(row.ArtistLine));
            if (!wantedArtist.All(artistWords.Contains)) continue;
            // un mix o un giro di ore non è questo brano: la durata, quando si sa, deve somigliare
            if (track.DurationMs is int want && row.DurationMs is int have && ((double)have > want * 1.6 || (double)have < want * 0.6)) continue;
            var official = WebSearchParser.PlayableKinds.Contains(row.Kind);
            // le parole di un'altra versione che ha il titolo, una volta sola anche se le due liste la conoscono; pesano
            // diverso: «instrumental» non è più la canzone, «slowed» è la stessa canzone cambiata
            var marks = Normalize.VersionFlags(row.Title);
            marks.UnionWith(altered.Where(words.Contains));
            marks.ExceptWith(wantedFlags);
            marks.ExceptWith(wantedWords);
            var penalty = marks.Sum(m => notTheSong.Contains(m) ? 3 : differentTake.Contains(m) ? 2 : 1);
            var version = new WebVersion(row.VideoId, row.Title, row.ArtistLine, row.DurationMs, row.Artwork, official);
            scored.Add((version, official, penalty, order));
        }
        return scored
            .OrderBy(s => s.Official ? 0 : 1)
            .ThenBy(s => s.Penalty)
            .ThenBy(s => s.Order)
            .ToList();
    }

    // I pezzi, usabili da soli

    public static Playable MakePlayable(string videoId, int? durationMs) =>
        new() { Url = WebSite.Watch(videoId), SourceId = SourceId, DurationMs = durationMs };

    internal static string? OwnVideoId(Track track)
    {
        if (track.Refs.TryGetValue(SourceId, out var reference) && WebSite.IsVideoId(reference)) return reference;
        if (track.Key.StartsWith("yt:", StringComparison.Ordinal))
        {
            var id = track.Key[3..];
            if (WebSite.IsVideoId(id)) return id;
        }
        return null;
    }

    /// <summary>Il filtro «brani» noto, per le prove che vogliono confrontare con la ricerca senza filtro.</summary>
    public static string SongsParamsForProofs => WebSearchParser.KnownSongsParams;

    /// <summary>Le parole con cui cercare: titolo senza code e primo artista, come li scriverebbe una persona.</summary>
    public static string Query(Track track)
    {
        var title = Normalize.CleanTitle(track.Title);
        var artist = Normalize.FirstArtist(track.PrimaryArtist);
        return artist.Length == 0 ? title : $"{title} {artist}";
    }

    /// <summary>Fra le righe, quella che è la stessa registrazione; fra più d'una la più somigliante, e a parità la traccia audio.</summary>
    public static WebSongRow? Pick(Track track, IEnumerable<WebSongRow> rows)
    {
        var wanted = TrackMatcher.Candidate.From(track);
        WebSongRow? best = null;
        var bestScore = 0.0;
        foreach (var row in rows)
        {
            var candidate = new TrackMatcher.Candidate(row.Title, row.ArtistLine, row.Album?.Title, row.DurationMs);
            if (TrackMatcher.VerdictOf(wanted, candidate) != TrackMatcher.Verdict.Same) continue;
            var score = TrackMatcher.Score(wanted, candidate) + (row.IsAudioTrack ? 0.001 : 0);
            if (score > bestScore) { best = row; bestScore = score; }
        }
        return best;
    }

    // La ricerca

    async Task<List<WebSongRow>> RowsAsync(string query, CancellationToken cancellationToken)
    {
        var searchParams = Filter;
        var data = await AskAsync(query, searchParams, cancellationToken).ConfigureAwait(false);
        var rows = WebSearchParser.Songs(data);
        if (rows.Count > 0) return rows;
        // niente righe: forse il sito ha cambiato il suo filtro. Se la risposta ne propone un altro, si riprova una volta con quello.
        if (WebSearchParser.SongsFilterParams(data) is { } fresh && fresh != searchParams)
        {
            Filter = fresh;
            return WebSearchParser.Songs(await AskAsync(query, fresh, cancellationToken).ConfigureAwait(false));
        }
        return rows;
    }

    async Task<string> AskAsync(string query, string searchParams, CancellationToken cancellationToken)
    {
        await _throttle.TurnAsync().ConfigureAwait(false);
        try
        {
            var data = await _transport.SearchJsonAsync(query, searchParams, cancellationToken).ConfigureAwait(false);
            _throttle.Succeeded();
            return data;
        }
        catch
        {
            _throttle.Failed();
            throw;
        }
    }
}
