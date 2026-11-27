// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Presence/PresenceReporter.swift. L'actor diventa una classe
// con un lucchetto: lo stato si tocca solo dentro, e mai mentre si aspetta la rete.
using PlayerModels;

namespace PlayerCloud;

/// <summary>I tempi di <see cref="PresenceReporter"/>.</summary>
public sealed record PresenceReporterConfiguration
{
    /// <param name="heartbeat">Ogni quanto si ripete la chiamata mentre suona (mai meno di <paramref name="minimumGap"/>).</param>
    /// <param name="minimumGap">La distanza minima fra due chiamate.</param>
    /// <param name="seekThreshold">Una posizione più lontana di così da dove sarebbe arrivata da sola è un salto, e parte subito.</param>
    public PresenceReporterConfiguration(double heartbeat = 30, double minimumGap = 5, double seekThreshold = 3, Backoff? backoff = null)
    {
        Heartbeat = Math.Max(heartbeat, minimumGap); MinimumGap = minimumGap; SeekThreshold = seekThreshold; Backoff = backoff ?? new Backoff(5, 60);
    }

    public double Heartbeat { get; init; }
    public double MinimumGap { get; init; }
    public double SeekThreshold { get; init; }
    public Backoff Backoff { get; init; }
}

/// <summary>
/// Dice al server cosa sta suonando, quando serve e non di più.
///
/// L'app lo aggiorna ogni volta che vuole (<see cref="Update(Track?, int, bool, PresenceContext?)"/>), anche a ogni secondo;
/// lui chiama <c>PUT /v1/me/presence</c>:
/// subito quando qualcosa cambia davvero (un altro brano, play o pausa, un altro contesto, un salto); poi ogni
/// <see cref="Heartbeat"/> secondi finché suona (il server conta il tempo di ascolto da queste chiamate e può chiedere
/// un altro ritmo con <c>presence_seconds</c>); in pausa una volta sola, per fermare l'orologio, poi tace finché non
/// cambia qualcosa; mai due chiamate a meno di 5 secondi: i cambi vicini si fondono e parte solo l'ultimo stato.
///
/// Se la rete cade riprova con attese che raddoppiano fino a un minuto.
/// </summary>
public sealed class PresenceReporter : IDisposable
{
    /// <summary>Quello che l'app ha detto per ultimo.</summary>
    sealed record Report(Track Track, int PositionMs, bool Playing, PresenceContext? Context, DateTimeOffset At)
    {
        /// <summary>Dove è arrivata adesso: se suona, la posizione detta più il tempo passato da allora.</summary>
        public int Position(DateTimeOffset now)
        {
            if (!Playing) return PositionMs;
            var moved = PositionMs + Math.Max(0, Coding.RoundedLong((now - At).TotalMilliseconds));
            if (Track.DurationMs is int duration && duration > 0) return (int)Math.Min(moved, duration);
            return (int)moved;
        }
    }

    /// <summary>Perché non si chiama più finché non cambia qualcosa.</summary>
    enum Halt
    {
        /// <summary>La sessione non c'è più: si riparte al prossimo aggiornamento, qualunque sia.</summary>
        Session,
        /// <summary>Il server ha rifiutato proprio questo stato (un'istantanea che non va): si riparte quando cambia.</summary>
        Rejected,
    }

    readonly ApiClient client;
    readonly ICloudClock clock;
    readonly Lock gate = new();

    Report? desired;
    /// <summary>L'intervallo deciso dal server (<see cref="Pulse.PresenceSeconds"/>), al posto di quello della configurazione.</summary>
    double? heartbeatOverride;
    bool dirty;
    bool sending;
    DateTimeOffset? lastCall;
    DateTimeOffset? retryAt;
    bool serverPlaying;
    int failures;
    Halt? halt;
    CancellationTokenSource? timer;
    /// <summary>Cambia a ogni azzeramento: una risposta partita prima non tocca lo stato di dopo.</summary>
    int epoch;
    bool? isShared;
    ApiError? lastError;
    int callCount;

    public PresenceReporter(ApiClient client, ICloudClock? clock = null, PresenceReporterConfiguration? configuration = null)
    {
        this.client = client; this.clock = clock ?? SystemCloudClock.Shared; Configuration = configuration ?? new PresenceReporterConfiguration();
    }

    public PresenceReporterConfiguration Configuration { get; }

    /// <summary>
    /// L'ultima risposta del server: falso se la condivisione è spenta o c'è una sessione privata (il tempo si conta lo
    /// stesso). Nullo finché non ha risposto.
    /// </summary>
    public bool? IsShared
    {
        get { lock (gate) return isShared; }
    }

    /// <summary>L'errore dell'ultima chiamata, se è andata male.</summary>
    public ApiError? LastError
    {
        get { lock (gate) return lastError; }
    }

    /// <summary>Quante chiamate sono partite da quando esiste.</summary>
    public int CallCount
    {
        get { lock (gate) return callCount; }
    }

    public void Dispose() => Reset();

    /// <summary>Cosa sta suonando adesso. <paramref name="track"/> nullo: non c'è più niente (vale come una pausa sull'ultimo brano).</summary>
    public void Update(Track? track, int positionMs, bool playing, PresenceContext? context = null)
    {
        lock (gate)
        {
            var now = clock.Now();
            if (track is null)
            {
                // Niente in riproduzione: se l'orologio del server sta andando va fermato, col brano di prima.
                if (desired is not { Playing: true } last) return;
                desired = last with { PositionMs = last.Position(now), Playing = false, At = now };
                dirty = true;
                Schedule();
                return;
            }
            var next = new Report(track, Math.Max(0, positionMs), playing, context, now);
            var changed = true;
            if (desired is { } old)
            {
                var jump = Math.Abs(next.PositionMs - old.Position(now));
                changed = old.Track.Key != track.Key || old.Playing != playing || old.Context != context || jump > Configuration.SeekThreshold * 1000;
            }
            desired = next;
            if (changed)
            {
                dirty = true;
                halt = null;
            }
            else if (halt == Halt.Session)
            {
                // Dopo un nuovo accesso si riparte anche senza un cambio.
                dirty = true;
                halt = null;
            }
            Schedule();
        }
    }

    /// <summary>Come sopra, con la posizione in secondi.</summary>
    public void Update(Track? track, double position, bool playing, PresenceContext? context = null) =>
        Update(track, (int)Coding.RoundedLong(position * 1000), playing, context);

    /// <summary>
    /// Smette di condividere adesso (<c>DELETE /v1/me/presence</c>): il server toglie quello che mostrava agli amici e
    /// ferma l'orologio. Parte subito: è l'unica chiamata che non aspetta i 5 secondi.
    /// </summary>
    public async Task ClearAsync(CancellationToken cancellationToken = default)
    {
        int mine;
        lock (gate)
        {
            ResetLocked();
            mine = epoch;
        }
        try
        {
            await client.ClearPresenceAsync(cancellationToken).ConfigureAwait(false);
            lock (gate)
            {
                if (mine == epoch) { lastError = null; isShared = null; }
            }
        }
        catch (Exception error)
        {
            lock (gate)
            {
                if (mine == epoch) lastError = error as ApiError;
            }
        }
    }

    /// <summary>Dimentica tutto senza chiamare il server: per quando si esce dall'account.</summary>
    public void Reset()
    {
        lock (gate) ResetLocked();
    }

    void ResetLocked()
    {
        epoch++;
        timer?.Cancel();
        timer = null;
        desired = null;
        dirty = false;
        sending = false;
        serverPlaying = false;
        failures = 0;
        retryAt = null;
        halt = null;
    }

    // Tempi

    /// <summary>L'intervallo fra due chiamate quando suona e non cambia niente.</summary>
    public double Heartbeat
    {
        get { lock (gate) return heartbeatOverride ?? Configuration.Heartbeat; }
    }

    /// <summary>Il server chiede un altro intervallo (<see cref="Pulse.PresenceSeconds"/>): vale dalla prossima chiamata.</summary>
    public void SetHeartbeat(double seconds)
    {
        lock (gate)
        {
            var value = Math.Max(seconds, Configuration.MinimumGap);
            if (value == (heartbeatOverride ?? Configuration.Heartbeat)) return;
            heartbeatOverride = value;
            Schedule();
        }
    }

    /// <summary>Quando deve partire la prossima chiamata, o nullo se non c'è niente da dire.</summary>
    DateTimeOffset? NextDeadline(DateTimeOffset now)
    {
        if (desired is not { } report || halt is not null) return null;
        var gapEnd = lastCall?.AddSeconds(Configuration.MinimumGap) ?? now;
        if (dirty) return Max(Max(now, gapEnd), retryAt ?? now);
        if (serverPlaying && report.Playing) return Max(now, (lastCall ?? now).AddSeconds(heartbeatOverride ?? Configuration.Heartbeat));
        return null;
    }

    static DateTimeOffset Max(DateTimeOffset a, DateTimeOffset b) => a > b ? a : b;

    /// <summary>Rimette la sveglia. Si chiama col lucchetto preso.</summary>
    void Schedule()
    {
        if (sending) return;
        timer?.Cancel();
        timer = null;
        var now = clock.Now();
        if (NextDeadline(now) is not { } deadline) return;
        var wait = (deadline - now).TotalSeconds;
        var mine = epoch;
        var cancel = new CancellationTokenSource();
        timer = cancel;
        _ = Task.Run(async () =>
        {
            if (wait > 0)
            {
                try { await clock.SleepAsync(wait, cancel.Token).ConfigureAwait(false); }
                catch (OperationCanceledException) { return; }
            }
            await FireAsync(mine, cancel.Token).ConfigureAwait(false);
        });
    }

    async Task FireAsync(int mine, CancellationToken token)
    {
        Report report;
        DateTimeOffset now;
        lock (gate)
        {
            if (mine != epoch || token.IsCancellationRequested || sending || desired is null || halt is not null) return;
            report = desired;
            now = clock.Now();
            // Un orologio che sveglia un attimo prima non deve far passare due chiamate in meno di 5 secondi.
            if (lastCall is { } last && (now - last).TotalSeconds < Configuration.MinimumGap - 0.001)
            {
                Schedule();
                return;
            }
            sending = true;
            dirty = false;
            lastCall = now;
            callCount++;
        }

        PresenceResult? result = null;
        Exception? failure = null;
        try
        {
            result = await client.PutPresenceAsync(report.Track, report.Position(now), report.Playing, report.Context).ConfigureAwait(false);
        }
        catch (Exception error)
        {
            failure = error;
        }

        lock (gate)
        {
            if (mine != epoch) return;
            sending = false;
            if (result is not null)
            {
                failures = 0;
                retryAt = null;
                serverPlaying = report.Playing;
                isShared = result.Shared;
                // il server può allungare o accorciare l'intervallo anche per chi non fa mai il controllo periodico
                if (result.PresenceSeconds is int seconds) heartbeatOverride = Math.Max(seconds, Configuration.MinimumGap);
                lastError = null;
            }
            else
            {
                Failed(failure!);
            }
            Schedule();
        }
    }

    /// <summary>Com'è andata male, e cosa fare. Si chiama col lucchetto preso.</summary>
    void Failed(Exception error)
    {
        if (error is not ApiError api)
        {
            // Lavoro annullato o altro di passaggio: si riprova.
            dirty = true;
            return;
        }
        lastError = api;
        switch (api.Kind)
        {
            case ApiErrorKind.Unauthorized or ApiErrorKind.NotSignedIn:
                halt = Halt.Session;
                serverPlaying = false;
                break;
            case ApiErrorKind.RateLimited:
                failures++;
                dirty = true;
                retryAt = clock.Now().AddSeconds(Math.Max(api.RetryAfter ?? 0, Configuration.Backoff.Delay(failures)));
                break;
            default:
                if (api.IsTransient)
                {
                    failures++;
                    dirty = true;
                    retryAt = clock.Now().AddSeconds(Configuration.Backoff.Delay(failures));
                }
                else
                {
                    // Rifiutato per quello che dice (un'istantanea che non va): ripeterlo uguale non serve.
                    halt = Halt.Rejected;
                }
                break;
        }
    }
}
