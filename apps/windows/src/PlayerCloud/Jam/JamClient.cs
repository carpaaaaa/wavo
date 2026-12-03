// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Jam/JamClient.swift. L'actor diventa una classe con un
// lucchetto: lo stato si tocca solo dentro, mai mentre si aspetta la rete o il socket.
using System.Text.Json;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Perché una stanza si è chiusa per questo client.</summary>
public abstract record JamClosure
{
    /// <summary>Siamo usciti noi.</summary>
    public sealed record Left : JamClosure;
    /// <summary>La stanza è finita (l'ha chiusa chi la ospita, o è rimasta vuota).</summary>
    public sealed record Ended : JamClosure;
    /// <summary>Tolti da chi la ospita: in questa stanza non si rientra.</summary>
    public sealed record Kicked : JamClosure;
    /// <summary>L'account è stato eliminato.</summary>
    public sealed record AccountRemoved : JamClosure;
    /// <summary>La stanza è piena (32 persone).</summary>
    public sealed record RoomFull : JamClosure;
    /// <summary>La stanza non c'è, o non si può vedere.</summary>
    public sealed record NotFound : JamClosure;
    /// <summary>La sessione non vale più.</summary>
    public sealed record SessionExpired : JamClosure;
    /// <summary>Non si è riusciti a entrare; il testo dice cosa è andato storto.</summary>
    public sealed record Failed(string Reason) : JamClosure;
}

/// <summary>Gli errori di <see cref="JamClient"/> che non vengono dal server.</summary>
public sealed class JamError : Exception, IEquatable<JamError>
{
    JamError(JamClosure? closure) : base(closure is null ? "Not connected to the room." : $"The room closed ({closure}).")
    {
        Closure = closure;
    }

    /// <summary>Non c'è un socket aperto: il messaggio non è partito.</summary>
    public static JamError NotConnected { get; } = new(null);

    /// <summary>Non si è entrati nella stanza.</summary>
    public static JamError Closed(JamClosure closure) => new(closure);

    public bool IsNotConnected => Closure is null;
    /// <summary>Per <see cref="Closed"/>: perché.</summary>
    public JamClosure? Closure { get; }

    public bool Equals(JamError? other) => other is not null && Closure == other.Closure;
    public override bool Equals(object? obj) => Equals(obj as JamError);
    public override int GetHashCode() => Closure?.GetHashCode() ?? 0;
}

/// <summary>Come sta la connessione a una stanza.</summary>
public abstract record JamStatus
{
    public sealed record Idle : JamStatus;
    /// <summary>Il primo ingresso è in corso.</summary>
    public sealed record Connecting : JamStatus;
    public sealed record Connected : JamStatus;
    /// <summary>Il socket è caduto: <paramref name="Attempt"/> conta i tentativi di fila andati male.</summary>
    public sealed record Reconnecting(int Attempt) : JamStatus;
    public sealed record Closed(JamClosure Closure) : JamStatus;
}

/// <summary>Quello che succede in una stanza.</summary>
public abstract record JamEvent
{
    public sealed record Status(JamStatus Value) : JamEvent;
    public sealed record State(JamState Value) : JamEvent;
    public sealed record Reaction(string UserId, string Emoji) : JamEvent;
    /// <summary>Il server ha rifiutato un messaggio mandato da qui.</summary>
    public sealed record Error(JamErrorCode Code) : JamEvent;
}

/// <summary>I tempi di <see cref="JamClient"/>.</summary>
public sealed record JamClientConfiguration
{
    /// <param name="initialPings">Quanti ping subito dopo l'apertura, per avere presto uno scarto buono.</param>
    /// <param name="pingInterval">
    /// Poi uno ogni tanto: gli orologi scivolano e la rete cambia. Ogni ping sveglia la stanza sul server (e si paga):
    /// 45 secondi bastano per lo scarto, e lasciano la stanza a riposo fra un messaggio e l'altro.
    /// </param>
    /// <param name="staleAfter">Nessun messaggio da più di così (nemmeno i pong): il socket è morto senza dirlo, se ne apre un altro.</param>
    public JamClientConfiguration(int initialPings = 5, double initialPingSpacing = 0.25, double pingInterval = 45, double staleAfter = 120,
                                  Backoff? backoff = null)
    {
        InitialPings = initialPings; InitialPingSpacing = initialPingSpacing; PingInterval = pingInterval; StaleAfter = staleAfter;
        Backoff = backoff ?? new Backoff(1, 30);
    }

    public int InitialPings { get; init; }
    public double InitialPingSpacing { get; init; }
    public double PingInterval { get; init; }
    public double StaleAfter { get; init; }
    public Backoff Backoff { get; init; }
}

/// <summary>
/// Una stanza dove si ascolta insieme, vista da un client: apre la stanza (o ci entra), tiene il socket aperto,
/// conserva l'ultimo stato mandato dal server, stima lo scarto dell'orologio e dice dove deve essere la riproduzione.
///
/// Il server è l'unica fonte del tempo: qui non si decide niente, si segue. Se il socket cade ci si riconnette da
/// soli con un biglietto nuovo, aspettando ogni volta il doppio (fino a 30 secondi). Quando non serve più va
/// chiamato <see cref="LeaveAsync"/>: finché la stanza è aperta questo oggetto resta vivo.
/// </summary>
public sealed class JamClient
{
    readonly ApiClient client;
    readonly ISocketTransport socket;
    readonly ICloudClock clock;
    readonly Lock gate = new();

    string? code;
    JamState? state;
    JamStatus status = new JamStatus.Idle();
    ClockSync clockSync = new();
    ISocketConnection? connection;
    CancellationTokenSource? runner;
    CancellationTokenSource? pinger;
    /// <summary>Cambia a ogni ingresso e a ogni uscita: quello che arriva da un giro vecchio non conta più.</summary>
    int generation;
    int pingCounter;
    readonly Dictionary<int, DateTimeOffset> pendingPings = [];
    DateTimeOffset? lastMessageAt;
    /// <summary>Finché non è finito un giro di ping: l'ora dello stato meno l'ora in cui è arrivato (ignora il viaggio).</summary>
    double? roughOffset;
    /// <summary>Il primo stato dopo ogni apertura si prende sempre, anche se la revisione non è più alta.</summary>
    bool awaitingFirstState;
    readonly List<TaskCompletionSource> joinWaiters = [];
    readonly Dictionary<Guid, AsyncStream<JamEvent>> eventObservers = [];
    readonly Dictionary<Guid, AsyncStream<JamState>> stateObservers = [];

    public JamClient(ApiClient client, ISocketTransport? socket = null, ICloudClock? clock = null, JamClientConfiguration? configuration = null)
    {
        this.client = client; this.socket = socket ?? new WebSocketTransport(); this.clock = clock ?? SystemCloudClock.Shared;
        Configuration = configuration ?? new JamClientConfiguration();
    }

    public JamClientConfiguration Configuration { get; }

    /// <summary>Il codice della stanza in cui si è (o si sta entrando).</summary>
    public string? Code
    {
        get { lock (gate) return code; }
    }

    /// <summary>L'ultimo stato mandato dal server.</summary>
    public JamState? State
    {
        get { lock (gate) return state; }
    }

    public JamStatus Status
    {
        get { lock (gate) return status; }
    }

    /// <summary>I giri di ping fatti finora (una copia).</summary>
    public ClockSync ClockSync
    {
        get { lock (gate) return clockSync.Copy(); }
    }

    // Entrare e uscire

    /// <summary>
    /// Apre una stanza nuova (<c>POST /v1/jams</c>) e ci entra. Se se ne ospita già una il server risponde
    /// <c>already_hosting</c>: il suo codice è in <see cref="ApiError.HostedJamCode"/>, e ci si rientra con <see cref="JoinAsync"/>.
    /// </summary>
    public async Task<JamCreated> OpenAsync(bool? guestsCanAdd = null, bool? guestsCanControl = null, JamListing? listing = null,
                                            CancellationToken cancellationToken = default)
    {
        var created = await client.CreateJamAsync(guestsCanAdd, guestsCanControl, listing, cancellationToken).ConfigureAwait(false);
        await JoinAsync(created.Code, cancellationToken).ConfigureAwait(false);
        return created;
    }

    /// <summary>
    /// Entra in una stanza: chiede il biglietto, apre il socket e torna quando è arrivato il primo stato. Se il
    /// primo ingresso non riesce lancia l'errore e non riprova; dopo, le cadute si riparano da sole. Annullare
    /// <paramref name="cancellationToken"/> mentre si entra fa uscire dalla stanza.
    /// </summary>
    public async Task JoinAsync(string code, CancellationToken cancellationToken = default)
    {
        if (Code is not null) await LeaveAsync().ConfigureAwait(false);
        var room = ApiClient.JamCode(code);
        var waiter = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        int mine;
        CancellationTokenSource run;
        lock (gate)
        {
            generation++;
            mine = generation;
            this.code = room;
            state = null;
            clockSync = new ClockSync();
            roughOffset = null;
            pendingPings.Clear();
            SetStatus(new JamStatus.Connecting());
            run = runner = new CancellationTokenSource();
            // Chi aspetta è in fila prima che il giro parta: il primo stato non può arrivare prima di lui.
            joinWaiters.Add(waiter);
        }
        _ = Task.Run(() => RunAsync(room, mine, run.Token));
        if (!cancellationToken.CanBeCanceled)
        {
            await waiter.Task.ConfigureAwait(false);
            return;
        }
        try
        {
            await waiter.Task.WaitAsync(cancellationToken).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            if (IsCurrent(mine)) await LeaveAsync().ConfigureAwait(false);
            throw;
        }
    }

    /// <summary>Esce dalla stanza: chiude il socket. Se chi esce la ospitava, la stanza passa a chi c'è da più tempo.</summary>
    public async Task LeaveAsync()
    {
        ISocketConnection? open;
        lock (gate)
        {
            if (code is null) return;
            open = connection;
            Close(new JamClosure.Left(), JamError.Closed(new JamClosure.Left()));
        }
        if (open is not null) await open.CloseAsync(1000, "leave").ConfigureAwait(false);
    }

    /// <summary>Chiude la stanza per tutti (solo chi la ospita). Il server risponde <c>ended</c> e chiude i socket.</summary>
    public Task EndAsync() => SendAsync(new JamCommand.End());

    // Osservare

    /// <summary>
    /// Gli stati della stanza: subito l'ultimo conosciuto, poi ogni nuovo. Finisce quando la stanza si chiude.
    /// Se chi legge resta indietro riceve solo il più recente.
    /// </summary>
    public AsyncStream<JamState> States()
    {
        var id = Guid.NewGuid();
        var stream = new AsyncStream<JamState>(1);
        stream.OnTermination = () => { lock (gate) stateObservers.Remove(id); };
        lock (gate)
        {
            if (state is not null) stream.Yield(state);
            stateObservers[id] = stream;
        }
        return stream;
    }

    /// <summary>Tutto quello che succede: stati, reazioni, rifiuti del server, cambi di connessione.</summary>
    public AsyncStream<JamEvent> Events()
    {
        var id = Guid.NewGuid();
        var stream = new AsyncStream<JamEvent>(128);
        stream.OnTermination = () => { lock (gate) eventObservers.Remove(id); };
        lock (gate) eventObservers[id] = stream;
        return stream;
    }

    void Emit(JamEvent jamEvent)
    {
        foreach (var observer in eventObservers.Values) observer.Yield(jamEvent);
    }

    void SetStatus(JamStatus value)
    {
        if (value == status) return;
        status = value;
        Emit(new JamEvent.Status(value));
    }

    // Il tempo

    /// <summary>Ora del server meno ora di qui, in secondi: dai giri di ping, o a occhio dal primo stato finché non ce ne sono.</summary>
    public double? ClockOffset
    {
        get { lock (gate) return clockSync.Offset ?? roughOffset; }
    }

    /// <summary>
    /// Dove deve essere la riproduzione all'istante <paramref name="now"/> di qui (di base adesso): la posizione che il server ha
    /// detto, più il tempo passato da allora se sta suonando, senza uscire dal brano. Nullo se non c'è niente in corso.
    /// </summary>
    public JamPlayhead? ExpectedPosition(DateTimeOffset? now = null)
    {
        lock (gate)
        {
            if (state is not { Current: { } current } room) return null;
            var local = now ?? clock.Now();
            var serverNow = new ServerTime(local.AddSeconds(clockSync.Offset ?? roughOffset ?? 0));
            var position = JamTimeline.PositionMs(current, JamTimeline.Duration(room.CurrentItem), serverNow.Milliseconds);
            return new JamPlayhead(current.ItemId, position, current.Playing);
        }
    }

    /// <summary>Cosa deve fare il lettore di qui, che è a <paramref name="localPosition"/> secondi, per stare con la stanza.</summary>
    public SyncAdvice? Advice(double localPosition, DateTimeOffset? now = null) =>
        ExpectedPosition(now) is { } expected ? SyncAdvice.Advise(localPosition, expected.Position, expected.Playing) : null;

    // Comandi

    /// <summary>
    /// Manda un messaggio alla stanza. Il server risponde con uno stato nuovo per tutti, o con un <c>error</c> che
    /// arriva fra gli eventi. Lancia <see cref="JamError.NotConnected"/> se il socket non è aperto.
    /// </summary>
    public async Task SendAsync(JamCommand command)
    {
        ISocketConnection open;
        lock (gate)
        {
            if (connection is null || status is not JamStatus.Connected) throw JamError.NotConnected;
            open = connection;
        }
        await open.SendAsync(command.Text()).ConfigureAwait(false);
    }

    /// <summary>Mette dei brani in coda: in fondo, o subito dopo quello in corso con <paramref name="next"/>. Non fa partire niente.</summary>
    public async Task AddAsync(IReadOnlyList<Track> tracks, bool next = false)
    {
        var snapshots = tracks.Select(Snapshot.Fitting).ToList();
        var chunks = new List<ValueList<Track>>();
        for (var start = 0; start < snapshots.Count; start += JamCommand.MaxTracksPerAdd)
            chunks.Add(snapshots.Skip(start).Take(JamCommand.MaxTracksPerAdd).ToValueList());
        // Con `next` ogni pezzo entra subito dopo il brano in corso: mandati al contrario restano nell'ordine dato.
        if (next) chunks.Reverse();
        foreach (var chunk in chunks) await SendAsync(new JamCommand.QueueAdd(chunk, next)).ConfigureAwait(false);
    }

    /// <summary>
    /// Aggiunge i consigliati della riproduzione automatica dopo <paramref name="after"/>, l'ultimo elemento della coda che si
    /// è visto (<see cref="JamState.AutoplayAnchor"/>). Al massimo <see cref="JamCommand.MaxAutoplayTracks"/>: gli altri si lasciano.
    /// </summary>
    public async Task AutoplayAsync(IReadOnlyList<Track> tracks, string after)
    {
        var snapshots = tracks.Take(JamCommand.MaxAutoplayTracks).Select(Snapshot.Fitting).ToValueList();
        if (snapshots.Count == 0) return;
        await SendAsync(new JamCommand.QueueAutoplay(snapshots, after)).ConfigureAwait(false);
    }

    public Task RemoveAsync(string id) => SendAsync(new JamCommand.QueueRemove(id));

    /// <summary>Sposta un elemento dopo un altro, o in cima se <paramref name="after"/> manca.</summary>
    public Task MoveAsync(string id, string? after = null) => SendAsync(new JamCommand.QueueMove(id, after));

    /// <summary>Fa partire o riprendere. <paramref name="position"/> in secondi; senza, riprende da dov'era.</summary>
    public Task PlayAsync(double? position = null) =>
        SendAsync(new JamCommand.Play(position is double seconds ? (int)Math.Max(0, Coding.RoundedLong(seconds * 1000)) : null));

    public Task PauseAsync() => SendAsync(new JamCommand.Pause());

    /// <summary>Salta a <paramref name="position"/> secondi nel brano in corso.</summary>
    public Task SeekAsync(double position) => SendAsync(new JamCommand.Seek((int)Math.Max(0, Coding.RoundedLong(position * 1000))));

    public Task SkipAsync(JamSkipTarget target) => SendAsync(new JamCommand.Skip(target));

    /// <summary>Cambia cosa possono fare gli ospiti (solo chi ospita). Quello che manca resta com'è.</summary>
    public Task SettingsAsync(bool? guestsCanAdd = null, bool? guestsCanControl = null, bool? onlyFriendsAdd = null) =>
        SendAsync(new JamCommand.Settings(guestsCanAdd, guestsCanControl, onlyFriendsAdd));

    public Task KickAsync(string userId) => SendAsync(new JamCommand.Kick(userId));

    public Task TransferHostAsync(string userId) => SendAsync(new JamCommand.Host(userId));

    public Task ReactAsync(string emoji) => SendAsync(new JamCommand.React(emoji));

    // Il giro della connessione

    bool IsCurrent(int mine)
    {
        lock (gate) return mine == generation;
    }

    async Task RunAsync(string room, int mine, CancellationToken token)
    {
        var failures = 0;
        var everConnected = false;
        while (IsCurrent(mine) && !token.IsCancellationRequested)
        {
            ISocketConnection? opened = null;
            try
            {
                var ticket = await client.JamTicketAsync(room, token).ConfigureAwait(false);
                var url = client.JamSocketUrl(room, ticket.Ticket);
                opened = await socket.ConnectAsync(url, client.Identity.UserAgent, token).ConfigureAwait(false);
                bool late;
                lock (gate)
                {
                    late = mine != generation;
                    if (!late)
                    {
                        connection = opened;
                        awaitingFirstState = true;
                        lastMessageAt = clock.Now();
                        StartPinger(mine);
                    }
                }
                if (late)
                {
                    await opened.CloseAsync(1000, null).ConfigureAwait(false);
                    return;
                }
                while (true)
                {
                    // Senza annullamento, come in Swift: a svegliare chi aspetta è la chiusura del socket.
                    var text = await opened.ReceiveAsync().ConfigureAwait(false);
                    lock (gate)
                    {
                        if (mine != generation) return;
                        lastMessageAt = clock.Now();
                        if (Receive(text) && awaitingFirstState)
                        {
                            // Il primo stato: da qui si è dentro davvero.
                            awaitingFirstState = false;
                            everConnected = true;
                            failures = 0;
                            SetStatus(new JamStatus.Connected());
                            ResumeJoin(null);
                        }
                        if (mine != generation) return;
                    }
                }
            }
            catch (Exception error)
            {
                // Il socket di questo giro non resta aperto: se l'errore non è la sua chiusura (un messaggio, il codice di
                // qui), il server lo vedrebbe ancora vivo mentre se ne apre un altro.
                if (opened is not null && error is not SocketClose) CloseQuietly(opened);
                lock (gate)
                {
                    if (mine != generation) return;
                    pinger?.Cancel();
                    connection = null;
                    if (error is OperationCanceledException) return;
                    if (Closure(error, everConnected) is { } closure)
                    {
                        Close(closure, JoinError(error, closure));
                        return;
                    }
                    if (!everConnected)
                    {
                        // Il primo ingresso non è riuscito: lo decide chi ha chiamato se riprovare.
                        Close(new JamClosure.Failed(Describe(error)), error);
                        return;
                    }
                }
            }
            lock (gate)
            {
                if (mine != generation) return;
                failures++;
                SetStatus(new JamStatus.Reconnecting(failures));
            }
            try { await clock.SleepAsync(Configuration.Backoff.Delay(failures), token).ConfigureAwait(false); }
            catch (OperationCanceledException) { return; }
        }
    }

    static void CloseQuietly(ISocketConnection connection) => _ = Task.Run(async () =>
    {
        try { await connection.CloseAsync(1000, null).ConfigureAwait(false); }
        catch (Exception) { }
    });

    /// <summary>
    /// Legge un messaggio. Vero se era uno stato accettato. Si chiama col lucchetto preso. Un messaggio che non si legge
    /// (qualunque errore: anche un numero troppo grande) si butta, come il <c>try?</c> del Swift.
    /// </summary>
    bool Receive(string text)
    {
        JamMessage message;
        try { message = JamMessage.Parse(text); }
        catch (Exception) { return false; }
        switch (message)
        {
            case JamMessage.Pong pong:
                if (pong.C is int counter && pendingPings.Remove(counter, out var sentAt))
                    clockSync.Record(sentAt, clock.Now(), pong.ServerTime);
                return false;
            case JamMessage.State { Value: var next }:
                // Una revisione più bassa di quella che si ha è un messaggio arrivato tardi; dopo una riapertura vale tutto.
                if (!awaitingFirstState && state is not null && next.Rev < state.Rev) return false;
                state = next;
                if (clockSync.Samples.Count == 0) roughOffset = (next.ServerTime.Date - clock.Now()).TotalSeconds;
                foreach (var observer in stateObservers.Values) observer.Yield(next);
                Emit(new JamEvent.State(next));
                return true;
            case JamMessage.Reaction reaction:
                Emit(new JamEvent.Reaction(reaction.UserId, reaction.Emoji));
                return false;
            case JamMessage.Error error:
                Emit(new JamEvent.Error(error.Code));
                // Questi due sono un congedo: subito dopo il server chiude il socket.
                if (error.Code == JamErrorCode.Kicked) Close(new JamClosure.Kicked(), JamError.Closed(new JamClosure.Kicked()));
                if (error.Code == JamErrorCode.AccountDeleted) Close(new JamClosure.AccountRemoved(), JamError.Closed(new JamClosure.AccountRemoved()));
                return false;
            case JamMessage.Ended:
                Close(new JamClosure.Ended(), JamError.Closed(new JamClosure.Ended()));
                return false;
            default:
                return false;
        }
    }

    /// <summary>La stanza è chiusa per questo client: ferma tutto e lo dice a chi osserva. Si chiama col lucchetto preso.</summary>
    void Close(JamClosure closure, Exception joinError)
    {
        generation++;
        runner?.Cancel();
        runner = null;
        pinger?.Cancel();
        pinger = null;
        connection = null;
        code = null;
        state = null;
        pendingPings.Clear();
        SetStatus(new JamStatus.Closed(closure));
        ResumeJoin(joinError);
        foreach (var observer in stateObservers.Values) observer.Finish();
        stateObservers.Clear();
    }

    void ResumeJoin(Exception? error)
    {
        var waiting = joinWaiters.ToList();
        joinWaiters.Clear();
        foreach (var waiter in waiting)
        {
            if (error is null) waiter.TrySetResult();
            else waiter.TrySetException(error);
        }
    }

    /// <summary>Se l'errore chiude la stanza per sempre, con che esito; nullo se vale la pena riprovare.</summary>
    internal static JamClosure? Closure(Exception error, bool everConnected)
    {
        switch (error)
        {
            case SocketClose closed:
                return closed.Code switch
                {
                    JamCloseCode.Ended => new JamClosure.Ended(),
                    JamCloseCode.Kicked => new JamClosure.Kicked(),
                    JamCloseCode.Removed => new JamClosure.AccountRemoved(),
                    _ => null,
                };
            case SocketRefused refused:
                return refused.Status switch
                {
                    403 => new JamClosure.Kicked(),
                    404 => everConnected ? new JamClosure.Ended() : new JamClosure.NotFound(),
                    409 => new JamClosure.RoomFull(),
                    426 => new JamClosure.Failed("upgrade_required"),
                    _ => null,
                };
            case ApiError api:
                return api.Kind switch
                {
                    ApiErrorKind.NotFound => everConnected ? new JamClosure.Ended() : new JamClosure.NotFound(),
                    ApiErrorKind.Unauthorized or ApiErrorKind.NotSignedIn => new JamClosure.SessionExpired(),
                    ApiErrorKind.NetworkDown or ApiErrorKind.RateLimited or ApiErrorKind.InvalidTicket => null,
                    _ => api.IsTransient ? null : new JamClosure.Failed(api.Code ?? api.Message),
                };
            default:
                return null;
        }
    }

    static Exception JoinError(Exception error, JamClosure closure) => error is ApiError ? error : JamError.Closed(closure);

    static string Describe(Exception error) => error switch
    {
        ApiError api => api.Code ?? api.Message,
        SocketRefused refused => $"http_{refused.Status}",
        SocketClose closed => $"closed_{closed.Code}",
        _ => error.Message,
    };

    // Ping

    /// <summary>Fa partire i ping di questo socket. Si chiama col lucchetto preso.</summary>
    void StartPinger(int mine)
    {
        pinger?.Cancel();
        var cancel = pinger = new CancellationTokenSource();
        var token = cancel.Token;
        var configuration = Configuration;
        _ = Task.Run(async () =>
        {
            var sent = 0;
            while (!token.IsCancellationRequested)
            {
                if (!await PingAsync(mine).ConfigureAwait(false)) return;
                sent++;
                var wait = sent < configuration.InitialPings ? configuration.InitialPingSpacing : configuration.PingInterval;
                try { await clock.SleepAsync(wait, token).ConfigureAwait(false); }
                catch (OperationCanceledException) { return; }
            }
        });
    }

    /// <summary>Manda un ping. Falso quando non ha più senso continuare con questo socket.</summary>
    async Task<bool> PingAsync(int mine)
    {
        ISocketConnection open;
        string? text = null;
        lock (gate)
        {
            if (mine != generation || connection is null) return false;
            open = connection;
            var now = clock.Now();
            if (!(lastMessageAt is { } last && (now - last).TotalSeconds > Configuration.StaleAfter))
            {
                pingCounter++;
                pendingPings[pingCounter] = now;
                // I ping rimasti senza risposta non si accumulano.
                if (pendingPings.Count > 16) pendingPings.Remove(pendingPings.Keys.Min());
                text = new JamCommand.Ping(pingCounter).Text();
            }
        }
        if (text is null)
        {
            // Muto da troppo: si chiude da qui, e il giro della connessione ne apre un altro.
            await open.CloseAsync(1001, "stale").ConfigureAwait(false);
            return false;
        }
        try
        {
            await open.SendAsync(text).ConfigureAwait(false);
            return true;
        }
        catch (Exception)
        {
            // Se il socket è caduto se ne accorge chi sta leggendo.
            return false;
        }
    }
}
