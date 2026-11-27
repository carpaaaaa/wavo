// Traduzione di Packages/PlayerCore/Sources/PlayerCore/Net/RateLimiter.swift.
using System.Diagnostics;
using System.Globalization;

namespace PlayerCore;

/// <summary>Quante richieste, in quanto tempo (secondi).</summary>
public readonly record struct RateLimit(int Requests, double Per)
{
    public static RateLimit PerSecond(int requests) => new(requests, 1);
    public static RateLimit PerMinute(int requests) => new(requests, 60);
}

/// <summary>Come si aspetta: da fuori, così le prove non dormono davvero. I secondi, e il segnale per smettere.</summary>
public delegate Task Sleeper(double seconds, CancellationToken cancellationToken);

public static class Pause
{
    /// <summary>L'attesa vera. Si interrompe se il lavoro viene annullato.</summary>
    public static readonly Sleeper Sleep = (seconds, ct) => seconds > 0 ? Task.Delay(TimeSpan.FromSeconds(seconds), ct) : Task.CompletedTask;

    /// <summary>Un orologio che non torna mai indietro (quello di sistema può, se l'utente cambia l'ora), in secondi.</summary>
    public static readonly Func<double> Uptime = () => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;
}

/// <summary>
/// Un limite di richieste per ogni servizio, a finestra scorrevole: in qualunque intervallo lungo <c>Per</c> non ne
/// partono più di <c>Requests</c>. Le prime partono subito, le altre aspettano il loro turno.
/// </summary>
public sealed class HostRateLimiter
{
    readonly object gate = new();
    readonly Dictionary<string, RateLimit> limits;
    readonly RateLimit? fallback;
    readonly Dictionary<string, List<double>> slots = new();
    readonly Func<double> now;
    readonly Sleeper sleep;

    public HostRateLimiter(IReadOnlyDictionary<string, RateLimit>? limits = null, RateLimit? fallback = null,
        Func<double>? now = null, Sleeper? sleep = null)
    {
        this.limits = limits is null ? new() : new(limits);
        this.fallback = fallback;
        this.now = now ?? Pause.Uptime;
        this.sleep = sleep ?? Pause.Sleep;
    }

    public void SetLimit(RateLimit? limit, string host)
    {
        lock (gate)
        {
            if (limit is { } l) limits[host] = l; else limits.Remove(host);
        }
    }

    /// <summary>
    /// Aspetta il proprio turno per <paramref name="host"/>. Il posto si prenota subito, prima di dormire: chi arriva
    /// insieme si mette in fila invece di partire insieme alla fine dell'attesa.
    /// </summary>
    public async Task AcquireAsync(string host, RateLimit? limit = null, CancellationToken cancellationToken = default)
    {
        double slot, t;
        lock (gate)
        {
            RateLimit? chosen = limit ?? (limits.TryGetValue(host, out var known) ? known : fallback);
            if (chosen is not { Requests: > 0, Per: > 0 } l) return;
            t = now();
            if (!slots.TryGetValue(host, out var taken)) slots[host] = taken = new List<double>();
            taken.RemoveAll(s => s <= t - l.Per);
            slot = t;
            if (taken.Count >= l.Requests) slot = Math.Max(t, taken[taken.Count - l.Requests] + l.Per);
            taken.Add(slot);
            if (slot <= t) return;
        }
        try
        {
            await sleep(slot - t, cancellationToken).ConfigureAwait(false);
        }
        catch
        {
            // chi rinuncia mentre aspetta (una ricerca annullata perché l'utente ha scritto altro) libera il suo posto:
            // se no i posti di chi non parte più farebbero aspettare chi arriva dopo
            lock (gate)
            {
                if (slots.TryGetValue(host, out var left))
                {
                    var i = left.LastIndexOf(slot);
                    if (i >= 0) left.RemoveAt(i);
                }
            }
            throw;
        }
    }
}

/// <summary>
/// La rete con le buone maniere: rispetta il limite di ogni servizio e, quando un servizio dice «troppe richieste»
/// (429), aspetta quanto chiede lui (<c>Retry-After</c>) più un tempo a caso, così i ritardatari non ripartono tutti insieme.
/// </summary>
public sealed class PoliteHttpClient : IHttpClient
{
    readonly IHttpClient inner;
    readonly HostRateLimiter? limiter;
    readonly RateLimit? limit;
    readonly int maxRetries;
    readonly double maxWait;
    readonly Sleeper sleep;
    readonly Func<double> jitter;

    /// <param name="limit">Il limite per i servizi chiamati da qui; <c>null</c> lascia quelli già detti a <paramref name="limiter"/>.</param>
    /// <param name="maxRetries">Quante volte riprovare dopo un 429.</param>
    /// <param name="maxWait">Oltre questa attesa non si riprova: la risposta 429 torna a chi ha chiesto.</param>
    /// <param name="jitter">Un numero fra 0 e 1, a caso.</param>
    public PoliteHttpClient(IHttpClient inner, HostRateLimiter? limiter = null, RateLimit? limit = null, int maxRetries = 1,
        double maxWait = 20, Sleeper? sleep = null, Func<double>? jitter = null)
    {
        this.inner = inner; this.limiter = limiter; this.limit = limit; this.maxRetries = maxRetries;
        this.maxWait = maxWait; this.sleep = sleep ?? Pause.Sleep; this.jitter = jitter ?? Random.Shared.NextDouble;
    }

    public async Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellationToken = default)
    {
        var attempt = 0;
        while (true)
        {
            if (limiter is not null && request.Url.Host is { Length: > 0 } host)
                await limiter.AcquireAsync(host, limit, cancellationToken).ConfigureAwait(false);
            var response = await inner.SendAsync(request, cancellationToken).ConfigureAwait(false);
            if (response.StatusCode != 429 || attempt >= maxRetries) return response;
            var asked = RetryAfter(response, DateTimeOffset.UtcNow) ?? Math.Pow(2, attempt);
            if (asked > maxWait) return response;
            // sempre un po' di più di quanto chiesto, mai di meno
            await sleep(asked + Math.Min(1, Math.Max(0, jitter())) * Math.Max(0.25, asked * 0.2), cancellationToken).ConfigureAwait(false);
            attempt++;
        }
    }

    /// <summary>Quanto aspettare secondo il servizio: <c>Retry-After</c> in secondi oppure come data.</summary>
    internal static double? RetryAfter(HttpResponse response, DateTimeOffset now)
    {
        if (response.Header("Retry-After") is not { } header) return null;
        var raw = Text.TrimSpaces(header);
        if (raw.Length == 0) return null;
        if (Text.Double(raw) is double seconds) return Math.Max(0, seconds);
        if (DateTimeOffset.TryParseExact(raw, "ddd, dd MMM yyyy HH:mm:ss 'GMT'", CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var date))
            return Math.Max(0, (date - now).TotalSeconds);
        return null;
    }
}

/// <summary>Il lavoro non è finito in tempo.</summary>
public sealed class TimeoutError : TimeoutException
{
    public TimeoutError() : base("The work did not finish in time.") { }
}

internal static class Deadline
{
    /// <summary>
    /// Fa correre <paramref name="work"/> contro l'orologio: se non finisce in tempo si va avanti con
    /// <see cref="TimeoutError"/>, anche se il lavoro non si lascia annullare (lo si annulla e lo si lascia finire per
    /// conto suo).
    /// </summary>
    internal static async Task<T> RunAsync<T>(double seconds, Func<CancellationToken, Task<T>> work, Sleeper? sleep = null,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        using var jobStop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        using var timerStop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var job = Task.Run(() => work(jobStop.Token), CancellationToken.None);
        // gli errori del lavoro lasciato indietro non devono restare senza nessuno che li guarda
        _ = job.ContinueWith(t => _ = t.Exception, CancellationToken.None, TaskContinuationOptions.OnlyOnFaulted, TaskScheduler.Default);
        var timer = (sleep ?? Pause.Sleep)(seconds, timerStop.Token);
        var cancelled = Task.Delay(System.Threading.Timeout.Infinite, cancellationToken);
        var first = await Task.WhenAny(job, timer, cancelled).ConfigureAwait(false);
        if (first == job)
        {
            timerStop.Cancel();
            return await job.ConfigureAwait(false);
        }
        if (first == timer && timer.IsCompletedSuccessfully)
        {
            jobStop.Cancel();
            throw new TimeoutError();
        }
        if (cancellationToken.IsCancellationRequested)
        {
            jobStop.Cancel();
            throw new OperationCanceledException(cancellationToken);
        }
        // l'orologio si è fermato da sé senza suonare: si aspetta il lavoro (o chi rinuncia)
        var rest = await Task.WhenAny(job, cancelled).ConfigureAwait(false);
        if (rest == job) return await job.ConfigureAwait(false);
        jobStop.Cancel();
        throw new OperationCanceledException(cancellationToken);
    }
}
