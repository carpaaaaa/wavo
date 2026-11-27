// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Notifications/NotificationsPoller.swift.
namespace PlayerCloud;

/// <summary>I tempi di <see cref="NotificationsPoller"/>.</summary>
public sealed record NotificationsPollerConfiguration
{
    /// <param name="interval">Ogni quanto si chiede.</param>
    /// <param name="maximumInterval">L'attesa più lunga dopo tanti errori di fila.</param>
    /// <param name="maximumPerPoll">
    /// Raggiunto questo numero in un giro non si chiedono altre pagine: di un arretrato più lungo arrivano solo le più recenti.
    /// </param>
    public NotificationsPollerConfiguration(double interval = 60, double maximumInterval = 900, int maximumPerPoll = 300)
    {
        Interval = interval; MaximumInterval = Math.Max(maximumInterval, interval); MaximumPerPoll = maximumPerPoll;
    }

    public double Interval { get; init; }
    public double MaximumInterval { get; init; }
    public int MaximumPerPoll { get; init; }
}

/// <summary>
/// Chiede ogni tanto al server se ci sono notifiche nuove (<c>GET /v1/notifications?since=</c>) e le dà una alla volta,
/// dalla più vecchia. Il server non spinge niente: finché non c'è un canale vivo, si chiede.
///
/// Di base una richiesta al minuto. Se va male aspetta il doppio ogni volta, fino a un quarto d'ora; se la sessione
/// non vale più si ferma.
/// </summary>
public sealed class NotificationsPoller : IDisposable
{
    readonly ApiClient client;
    readonly ICloudClock clock;
    readonly Lock gate = new();

    ServerTime? since;
    int unread;
    bool isRunning;
    ApiError? lastError;
    CancellationTokenSource? loop;
    int failures;
    /// <summary>Le notifiche già date che il server può rimandare (quelle nate nello stesso millisecondo dell'ultima).</summary>
    Dictionary<string, ServerTime> seen = [];
    readonly Dictionary<Guid, AsyncStream<AppNotification>> itemObservers = [];
    readonly Dictionary<Guid, AsyncStream<int>> unreadObservers = [];

    public NotificationsPoller(ApiClient client, ICloudClock? clock = null, NotificationsPollerConfiguration? configuration = null)
    {
        this.client = client; this.clock = clock ?? SystemCloudClock.Shared; Configuration = configuration ?? new NotificationsPollerConfiguration();
    }

    public NotificationsPollerConfiguration Configuration { get; }

    /// <summary>L'istante dell'ultima notifica vista: da lì si chiede la volta dopo.</summary>
    public ServerTime? Since
    {
        get { lock (gate) return since; }
    }

    /// <summary>Quante notifiche sono ancora da leggere, dall'ultima risposta.</summary>
    public int Unread
    {
        get { lock (gate) return unread; }
    }

    public bool IsRunning
    {
        get { lock (gate) return isRunning; }
    }

    public ApiError? LastError
    {
        get { lock (gate) return lastError; }
    }

    public void Dispose() => Stop();

    /// <summary>Le notifiche nuove, mentre arrivano. Ogni chiamata dà un flusso suo.</summary>
    public AsyncStream<AppNotification> Notifications()
    {
        var id = Guid.NewGuid();
        var stream = new AsyncStream<AppNotification>(256);
        stream.OnTermination = () => { lock (gate) itemObservers.Remove(id); };
        lock (gate) itemObservers[id] = stream;
        return stream;
    }

    /// <summary>Il numero di notifiche da leggere, ogni volta che cambia (e subito quello di adesso).</summary>
    public AsyncStream<int> UnreadCounts()
    {
        var id = Guid.NewGuid();
        var stream = new AsyncStream<int>(1);
        stream.OnTermination = () => { lock (gate) unreadObservers.Remove(id); };
        lock (gate)
        {
            stream.Yield(unread);
            unreadObservers[id] = stream;
        }
        return stream;
    }

    /// <summary>
    /// Comincia a chiedere, subito. <paramref name="since"/>: da quando (per esempio l'ultima notifica vista prima di chiudere
    /// l'app); se manca, il primo giro guarda solo a che punto si è, senza dare come nuove le notifiche che c'erano già.
    /// </summary>
    public void Start(ServerTime? since = null)
    {
        CancellationTokenSource cancel;
        lock (gate)
        {
            if (since is { } value) this.since = value;
            if (loop is not null) return;
            isRunning = true;
            failures = 0;
            cancel = loop = new CancellationTokenSource();
        }
        var token = cancel.Token;
        _ = Task.Run(async () =>
        {
            while (!token.IsCancellationRequested)
            {
                if (await PollAndWaitAsync(token).ConfigureAwait(false) is not double wait) return;
                try { await clock.SleepAsync(wait, token).ConfigureAwait(false); }
                catch (OperationCanceledException) { return; }
            }
        });
    }

    public void Stop()
    {
        lock (gate)
        {
            loop?.Cancel();
            loop = null;
            isRunning = false;
        }
    }

    /// <summary>Dimentica a che punto si era: per quando si esce dall'account.</summary>
    public void Reset()
    {
        Stop();
        lock (gate)
        {
            since = null;
            seen = [];
            failures = 0;
            lastError = null;
            SetUnread(0);
        }
    }

    /// <summary>Un giro subito, fuori dal ritmo (l'app è tornata in primo piano, per esempio).</summary>
    public Task PollNowAsync(CancellationToken cancellationToken = default) => PollAsync(cancellationToken);

    /// <summary>Un giro e quanto aspettare prima del prossimo; nullo se bisogna smettere.</summary>
    async Task<double?> PollAndWaitAsync(CancellationToken token)
    {
        try
        {
            await PollAsync(token).ConfigureAwait(false);
            lock (gate)
            {
                failures = 0;
                lastError = null;
            }
            return Configuration.Interval;
        }
        catch (ApiError error)
        {
            lock (gate)
            {
                lastError = error;
                switch (error.Kind)
                {
                    case ApiErrorKind.Unauthorized or ApiErrorKind.NotSignedIn:
                        // Senza sessione non c'è niente da chiedere: si riparte con `Start` dopo un nuovo accesso.
                        loop = null;
                        isRunning = false;
                        return null;
                    case ApiErrorKind.RateLimited:
                        failures++;
                        return Math.Max(error.RetryAfter ?? 0, DelayAfterFailures());
                    default:
                        failures++;
                        return DelayAfterFailures();
                }
            }
        }
        catch (Exception)
        {
            return token.IsCancellationRequested ? null : Configuration.Interval;
        }
    }

    double DelayAfterFailures() => new Backoff(Configuration.Interval, Configuration.MaximumInterval).Delay(failures + 1);

    async Task PollAsync(CancellationToken token)
    {
        ServerTime? cursor;
        lock (gate) cursor = since;
        if (cursor is not { } start)
        {
            // Primo giro senza un punto di partenza: si segna dove si è, e da lì in poi tutto è nuovo.
            var first = await client.NotificationsAsync(limit: 50, cancellationToken: token).ConfigureAwait(false);
            lock (gate)
            {
                SetUnread(first.Unread);
                since = first.Items.Count > 0 ? first.Items.Max(item => item.CreatedAt) : new ServerTime(0);
                foreach (var item in first.Items) seen[item.Id] = item.CreatedAt;
                TrimSeen();
            }
            return;
        }
        // Il server dà quelle nate dopo `since`: si chiede da un millisecondo prima, così due notifiche nate nello
        // stesso millisecondo non si perdono, e quelle già date si scartano dall'id.
        var from = new ServerTime(Math.Max(0, start.Milliseconds - 1));
        var collected = new List<AppNotification>();
        string? pageCursor = null;
        do
        {
            var page = await client.NotificationsAsync(from, pageCursor, 100, token).ConfigureAwait(false);
            lock (gate) SetUnread(page.Unread);
            collected.AddRange(page.Items);
            pageCursor = page.NextCursor == pageCursor ? null : page.NextCursor;
        } while (pageCursor is not null && collected.Count < Configuration.MaximumPerPoll);

        lock (gate)
        {
            // Di un arretrato più lungo di `MaximumPerPoll` si danno solo le più recenti: le altre restano nell'elenco
            // che l'app legge con `ApiClient.NotificationsAsync()`, ma non arrivano più come «nuove».
            var fresh = collected.Where(item => !seen.ContainsKey(item.Id))
                .OrderBy(item => item.CreatedAt).ThenBy(item => item.Id, StringComparer.Ordinal).ToList();
            foreach (var item in fresh)
            {
                seen[item.Id] = item.CreatedAt;
                foreach (var observer in itemObservers.Values) observer.Yield(item);
            }
            if (collected.Count > 0 && collected.Max(item => item.CreatedAt) is var newest && newest > start) since = newest;
            TrimSeen();
        }
    }

    /// <summary>Restano solo gli id che il server può ancora rimandare: quelli nati all'istante di <c>since</c> o dopo.</summary>
    void TrimSeen()
    {
        if (since is not { } point) return;
        seen = seen.Where(pair => pair.Value >= point).ToDictionary();
    }

    void SetUnread(int value)
    {
        if (value == unread) return;
        unread = value;
        foreach (var observer in unreadObservers.Values) observer.Yield(value);
    }
}
