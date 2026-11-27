// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Lyrics/LyricsService.swift.
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCore;

/// <summary>Il testo trovato per un brano, e da dove viene.</summary>
public sealed record LyricsAnswer(
    [property: JsonPropertyName("result")] LyricsResult Result,
    [property: JsonPropertyName("provenance")] LyricsProvenance? Provenance = null)
{
    public static readonly LyricsAnswer None = new(LyricsResult.None);

    /// <summary>Il testo a tempo, se c'è.</summary>
    [JsonIgnore] public Lyrics? Lyrics => Result is LyricsResult.Synced s ? s.Lyrics : null;
}

/// <summary>La memoria su disco dei testi già cercati: un file per brano, nella cartella data da chi usa il pacchetto.</summary>
public sealed class LyricsCache(string directory)
{
    /// <summary>Cambia quando cambia la forma di quello che si salva: i file di prima si ignorano.</summary>
    public const int Schema = 1;
    /// <summary>Un «niente» si ricorda per una settimana: i testi arrivano col tempo, e chiedere a ogni ascolto sarebbe troppo.</summary>
    public static readonly TimeSpan NegativeLifetime = TimeSpan.FromDays(7);
    /// <summary>Un testo coi tempi delle parole stimati si richiede dopo un mese: le fonti stanno aggiungendo i tempi veri.</summary>
    public static readonly TimeSpan EstimatedLifetime = TimeSpan.FromDays(30);
    /// <summary>Una risposta data mentre una fonte non rispondeva si richiede il giorno dopo.</summary>
    public static readonly TimeSpan IncompleteLifetime = TimeSpan.FromDays(1);

    internal sealed class Entry
    {
        [JsonPropertyName("schema")] public int Schema { get; set; }
        [JsonPropertyName("key")] public string Key { get; set; } = "";
        [JsonPropertyName("savedAt"), JsonConverter(typeof(UnixSecondsConverter))] public DateTimeOffset SavedAt { get; set; }
        [JsonPropertyName("expires"), JsonConverter(typeof(OptionalUnixSecondsConverter))] public DateTimeOffset? Expires { get; set; }
        [JsonPropertyName("answer")] public LyricsAnswer Answer { get; set; } = LyricsAnswer.None;
    }

    public string Directory { get; } = directory;

    internal string File(string key) => Path.Combine(Directory, StableHash.Fnv1a(key) + ".json");

    /// <summary>La risposta salvata, e se vale ancora. Una scaduta si dà lo stesso: serve quando la rete non c'è.</summary>
    internal (LyricsAnswer Answer, bool Fresh)? Read(string key, DateTimeOffset now)
    {
        if (DiskJson.Read<Entry>(File(key)) is not { } entry || entry.Schema != Schema || entry.Key != key) return null;
        return (entry.Answer, entry.Expires is not { } expires || expires > now);
    }

    internal void Write(string key, LyricsAnswer answer, TimeSpan? lifetime, DateTimeOffset now)
    {
        var entry = new Entry { Schema = Schema, Key = key, SavedAt = now, Expires = lifetime is { } l ? now + l : null, Answer = answer };
        DiskJson.Write(entry, File(key));
    }

    internal void Remove(string key) => DiskJson.Remove(File(key));
}

/// <summary>
/// Trova il testo di un brano chiedendo alle fonti nell'ordine dato, e si ferma al primo coi tempi veri delle parole.
///
/// Con le fonti di serie (<c>lrclib</c>, poi <c>ttml</c>) l'ordine è:
/// <list type="number">
/// <item>la voce di lrclib col file delle parole, se passa il controllo delle versioni rotte;</item>
/// <item>il TTML, se ha i tempi delle parole;</item>
/// <item>la migliore versione riga per riga di lrclib (parole stimate);</item>
/// <item>il TTML con le sole righe;</item>
/// <item>il testo senza tempi (<see cref="LyricsResult.Plain"/>);</item>
/// <item><see cref="LyricsResult.Instrumental"/>, o <see cref="LyricsResult.None"/>.</item>
/// </list>
///
/// Le fonti si chiedono una dopo l'altra, non insieme: la seconda serve solo quando la prima non ha i tempi delle
/// parole, e chiederla sempre consumerebbe per niente richieste che il servizio conta. Dentro lrclib invece le
/// richieste partono insieme, perché servono tutte.
/// </summary>
public sealed class LyricsService
{
    readonly object gate = new();
    readonly IReadOnlyList<ILyricsProvider> providers;
    readonly LyricsCache? cache;
    readonly Func<DateTimeOffset> now;
    readonly Dictionary<string, LyricsAnswer> memory = new();
    readonly Dictionary<string, Task<LyricsAnswer>> running = new();

    public LyricsService(IReadOnlyList<ILyricsProvider> providers, string? cacheDirectory = null, Func<DateTimeOffset>? now = null)
    {
        this.providers = providers;
        cache = cacheDirectory is null ? null : new LyricsCache(cacheDirectory);
        this.now = now ?? (() => DateTimeOffset.UtcNow);
    }

    /// <summary>Le fonti di serie sulla rete data, con le buone maniere (<see cref="PoliteHttpClient"/>).</summary>
    public LyricsService(IHttpClient http, ClientIdentity identity, string? cacheDirectory = null, string? ttmlApiKey = null)
        : this(DefaultProviders(http, identity, ttmlApiKey), cacheDirectory) { }

    static IReadOnlyList<ILyricsProvider> DefaultProviders(IHttpClient http, ClientIdentity identity, string? ttmlApiKey)
    {
        var polite = new PoliteHttpClient(http);
        return [new LrclibProvider(polite, identity), new TtmlLyricsProvider(polite, identity, apiKey: ttmlApiKey)];
    }

    /// <summary>Il testo di un brano. Non lancia mai: senza rete e senza memoria risponde <see cref="LyricsAnswer.None"/>.</summary>
    /// <param name="refresh">Vero per chiedere di nuovo alle fonti anche se c'è una risposta salvata.</param>
    public Task<LyricsAnswer> LyricsAsync(Track track, bool refresh = false, CancellationToken cancellationToken = default) =>
        LyricsAsync(new LyricsQuery(track), refresh, cancellationToken);

    public async Task<LyricsAnswer> LyricsAsync(LyricsQuery query, bool refresh = false, CancellationToken cancellationToken = default)
    {
        var key = query.CacheKey;
        Task<LyricsAnswer> task;
        var owner = false;
        lock (gate)
        {
            LyricsAnswer? stale = null;
            if (!refresh)
            {
                if (memory.TryGetValue(key, out var known)) return known;
                if (cache?.Read(key, now()) is { } saved)
                {
                    if (saved.Fresh) { memory[key] = saved.Answer; return saved.Answer; }
                    stale = saved.Answer;
                }
            }
            // due richieste per lo stesso brano (lo schermo e la finestra piccola, per esempio) aspettano la stessa ricerca
            if (!running.TryGetValue(key, out task!))
            {
                task = Task.Run(() => FetchAsync(query, key, stale));
                running[key] = task;
                owner = true;
            }
        }
        try
        {
            return await task.WaitAsync(cancellationToken).ConfigureAwait(false);
        }
        finally
        {
            if (owner)
            {
                // chi l'ha fatta partire la toglie quando è finita; se rinuncia prima, la toglie lei finendo
                var mine = task;
                void Release() { lock (gate) if (running.TryGetValue(key, out var t) && t == mine) running.Remove(key); }
                if (task.IsCompleted) Release();
                else _ = task.ContinueWith(_ => Release(), TaskScheduler.Default);
            }
        }
    }

    /// <summary>Dimentica quello che si sa di un brano: la prossima volta si chiede di nuovo alle fonti.</summary>
    public void Forget(Track track)
    {
        var key = new LyricsQuery(track).CacheKey;
        lock (gate)
        {
            memory.Remove(key);
            cache?.Remove(key);
        }
    }

    async Task<LyricsAnswer> FetchAsync(LyricsQuery query, string key, LyricsAnswer? stale)
    {
        var found = new List<ProvidedLyrics>();
        var unavailable = false;
        foreach (var provider in providers)
        {
            LyricsLookup lookup;
            try { lookup = await provider.LookupAsync(query).ConfigureAwait(false); }
            catch (Exception) { lookup = LyricsLookup.Unavailable; }
            switch (lookup)
            {
                case LyricsLookup.Found f: found.Add(f.Value); break;
                case LyricsLookup.UnavailableCase: unavailable = true; break;
            }
            // i tempi veri delle parole: non serve chiedere ad altri
            if (found.Count > 0 && found[^1].Lyrics?.WordTimingIsReal == true) break;
        }
        var answer = Pick(found);
        var real = answer.Lyrics?.WordTimingIsReal == true;

        if (answer.Result is LyricsResult.NoneCase && unavailable)
        {
            // nessuno ha potuto rispondere: meglio la risposta di prima, anche scaduta, e non si ricorda niente
            return stale ?? answer;
        }
        if (!real && unavailable && stale is not null && Rank(stale) < Rank(answer)) answer = stale;

        TimeSpan? lifetime;
        if (real) lifetime = null;
        else if (unavailable) lifetime = LyricsCache.IncompleteLifetime;
        else if (answer.Result is LyricsResult.NoneCase) lifetime = LyricsCache.NegativeLifetime;
        else lifetime = LyricsCache.EstimatedLifetime;
        lock (gate)
        {
            memory[key] = answer;
            if (memory.Count > 200) { memory.Clear(); memory[key] = answer; }
            cache?.Write(key, answer, lifetime, now());
        }
        return answer;
    }

    /// <summary>
    /// Il meglio fra quello che le fonti hanno dato, nell'ordine in cui sono state chieste: prima chi ha i tempi veri
    /// delle parole, poi chi ha le righe a tempo, poi il testo da leggere, poi «strumentale».
    /// </summary>
    internal static LyricsAnswer Pick(IReadOnlyList<ProvidedLyrics> found)
    {
        if (found.FirstOrDefault(f => f.Lyrics?.WordTimingIsReal == true) is { Lyrics: { } real } bestReal)
            return new LyricsAnswer(new LyricsResult.Synced(real), bestReal.Provenance);
        if (found.FirstOrDefault(f => f.Lyrics is { IsEmpty: false }) is { Lyrics: { } lyrics } bestSynced)
            return new LyricsAnswer(new LyricsResult.Synced(lyrics), bestSynced.Provenance);
        if (found.FirstOrDefault(f => f.Plain is { Length: > 0 }) is { Plain: { } plain } bestPlain)
            return new LyricsAnswer(new LyricsResult.Plain(plain), bestPlain.Provenance);
        if (found.FirstOrDefault(f => f.Instrumental) is { } instrumental)
            return new LyricsAnswer(LyricsResult.Instrumental, instrumental.Provenance);
        return LyricsAnswer.None;
    }

    /// <summary>Quanto vale una risposta: più basso è meglio.</summary>
    static int Rank(LyricsAnswer answer) => answer.Result switch
    {
        LyricsResult.Synced s => s.Lyrics.WordTimingIsReal ? 0 : 1,
        LyricsResult.Plain => 2,
        LyricsResult.InstrumentalCase => 3,
        _ => 4,
    };
}
