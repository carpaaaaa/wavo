// Traduzione di PresenzaDiscord in apps/mac/Sources/App/Stato/PresenzaDiscord.swift. La logica è senza piattaforma:
// chi apre il canale lo decide l'IDiscordConnector (named pipe su Windows, NamedPipeDiscordConnector).
using System.Threading.Channels;
using PlayerModels;

namespace PlayerWindows.Discord;

/// <summary>Chi sa aprire il canale locale di Discord.</summary>
public interface IDiscordConnector
{
    /// <summary>I posti dove può stare il canale, nell'ordine in cui provarli.</summary>
    IReadOnlyList<string> Candidates { get; }
    /// <summary>Apre quel posto; <c>null</c> se lì non c'è nessuno.</summary>
    Task<Stream?> OpenAsync(string candidate, CancellationToken cancellationToken);
}

/// <summary>
/// Mostra su Discord quello che suona («sta ascoltando»). L'app la accende dalle impostazioni (<see cref="Active"/>,
/// la scelta la ricorda l'app) e le dice cosa c'è in ascolto con <see cref="Update"/>. Se Discord non è aperto riprova
/// da sola, sempre più di rado (da 2 a 60 secondi). Non manda più di un aggiornamento ogni quattro secondi: Discord ne
/// accetta cinque ogni venti.
/// </summary>
public sealed class DiscordPresence : IAsyncDisposable
{
    public enum PresenceState
    {
        Off,
        /// <summary>Manca l'applicazione Discord dell'app (o Discord non la riconosce): non c'è niente da collegare.</summary>
        NotConfigured,
        DiscordClosed,
        Connected,
    }

    /// <summary>Quello che va mostrato: l'inizio serve a capire quando ci si è spostati nel brano.</summary>
    sealed record Shown(string Key, string Title, string Artist, string? Album, Uri? Artwork, DateTimeOffset Start, double Duration);

    readonly string _clientId;
    readonly IDiscordConnector _connector;
    readonly TimeProvider _time;
    readonly int _pid;
    readonly TimeSpan _pace;
    readonly TimeSpan _firstRetry;
    readonly TimeSpan _greetingTimeout;
    readonly Channel<bool> _wake = Channel.CreateUnbounded<bool>();
    readonly CancellationTokenSource _stop = new();
    readonly object _lock = new();
    readonly Task _worker;
    bool _active;
    /// <summary>Quante volte è stata accesa: un rifiuto di Discord vale fino alla prossima accensione.</summary>
    int _activations;
    Shown? _wanted;
    PresenceState _state;

    /// <summary>Lo stato è cambiato. Arriva da un filo qualunque: l'app lo porta sul suo.</summary>
    public event Action<PresenceState>? StateChanged;

    /// <param name="clientId">L'applicazione Discord dell'app (<c>Marchio.DiscordClientId</c>); vuoto se non c'è.</param>
    /// <param name="connector">Chi apre il canale (<see cref="NamedPipeDiscordConnector"/> su Windows).</param>
    /// <param name="pace">Il respiro fra un aggiornamento e l'altro (quattro secondi; zero nelle prove).</param>
    public DiscordPresence(string clientId, IDiscordConnector connector, TimeProvider? time = null, int? pid = null,
                           TimeSpan? pace = null, TimeSpan? firstRetry = null, TimeSpan? greetingTimeout = null)
    {
        _clientId = clientId;
        _connector = connector;
        _time = time ?? TimeProvider.System;
        _pid = pid ?? Environment.ProcessId;
        _pace = pace ?? TimeSpan.FromSeconds(4);
        _firstRetry = firstRetry ?? TimeSpan.FromSeconds(2);
        _greetingTimeout = greetingTimeout ?? TimeSpan.FromSeconds(2);
        // senza applicazione Discord non c'è niente da collegare: lo si dice subito, accesa o spenta che sia
        _state = string.IsNullOrEmpty(clientId) ? PresenceState.NotConfigured : PresenceState.Off;
        _worker = Task.Run(WorkAsync);
    }

    public PresenceState State { get { lock (_lock) return _state; } }

    public bool Active
    {
        get { lock (_lock) return _active; }
        set
        {
            lock (_lock)
            {
                if (_active == value) return;
                _active = value;
                if (value) _activations++;
            }
            Wake();
        }
    }

    /// <summary>Il lettore dice cosa suona. In pausa, o senza brano, su Discord non resta niente.</summary>
    public void Update(Track? track, double position, double duration, bool playing)
    {
        Shown? fresh = null;
        if (track is not null && playing)
        {
            fresh = new Shown(track.Key, track.Title, track.ArtistLine, track.Album?.Title, track.Artwork,
                _time.GetUtcNow().AddSeconds(-Math.Max(0, position)), duration);
        }
        lock (_lock)
        {
            // lo stesso brano che va avanti da solo non è una novità: lo è solo uno spostamento
            if (fresh is not null && _wanted is { } w && w.Key == fresh.Key && Math.Abs((w.Start - fresh.Start).TotalSeconds) < 2 &&
                w.Duration == duration) return;
            if (fresh == _wanted) return;
            _wanted = fresh;
        }
        Wake();
    }

    void Wake() => _wake.Writer.TryWrite(true);

    void SetState(PresenceState state)
    {
        lock (_lock)
        {
            if (_state == state) return;
            _state = state;
        }
        StateChanged?.Invoke(state);
    }

    /// <summary>Aspetta un tempo, o meno se arriva una novità.</summary>
    async Task NapAsync(TimeSpan duration, CancellationToken stop)
    {
        using var nap = CancellationTokenSource.CreateLinkedTokenSource(stop);
        try
        {
            var wake = _wake.Reader.WaitToReadAsync(nap.Token).AsTask();
            var sleep = duration == Timeout.InfiniteTimeSpan ? Task.Delay(Timeout.Infinite, nap.Token) : Task.Delay(duration, _time, nap.Token);
            await Task.WhenAny(wake, sleep);
        }
        finally
        {
            nap.Cancel();
            while (_wake.Reader.TryRead(out _)) { }
        }
    }

    /// <summary>Il giro: collegarsi, mandare quello che c'è da mostrare, sentire ogni tanto se Discord c'è ancora.</summary>
    async Task WorkAsync()
    {
        var stop = _stop.Token;
        DiscordConnection? connection = null;
        Shown? sent = null;
        var hasSent = false;
        var lastSend = DateTimeOffset.MinValue;
        var retry = _firstRetry;
        var refused = false;
        var refusedAt = 0;
        try
        {
            while (!stop.IsCancellationRequested)
            {
                bool active;
                Shown? wanted;
                int activations;
                lock (_lock) { active = _active; wanted = _wanted; activations = _activations; }

                if (!active || string.IsNullOrEmpty(_clientId))
                {
                    if (connection is not null)
                    {
                        // si toglie quello che c'era e si chiude
                        await connection.SendAsync(DiscordFrames.CommandBody(_pid, null, Guid.NewGuid().ToString()), stop);
                        await connection.DisposeAsync();
                        connection = null;
                    }
                    hasSent = false; sent = null; refused = false; retry = _firstRetry;
                    SetState(string.IsNullOrEmpty(_clientId) ? PresenceState.NotConfigured : PresenceState.Off);
                    await NapAsync(Timeout.InfiniteTimeSpan, stop);
                    continue;
                }

                if (refused && refusedAt == activations)
                {
                    // Discord non riconosce l'applicazione: si aspetta che la si spenga e riaccenda
                    SetState(PresenceState.NotConfigured);
                    await NapAsync(Timeout.InfiniteTimeSpan, stop);
                    continue;
                }
                refused = false;

                if (connection is not { IsConnected: true })
                {
                    if (connection is not null) { await connection.DisposeAsync(); connection = null; }
                    var (greeting, opened) = await ConnectAsync(stop);
                    switch (greeting)
                    {
                        case DiscordConnection.Greeting.Ready:
                            connection = opened;
                            connection!.Disconnected += Wake;
                            // su un filo nuovo Discord non sa niente: quello che c'è da mostrare va mandato di nuovo
                            hasSent = false; sent = null; retry = _firstRetry;
                            SetState(PresenceState.Connected);
                            break;
                        case DiscordConnection.Greeting.Refused:
                            refused = true;
                            refusedAt = activations;
                            continue;
                        default:
                            SetState(PresenceState.DiscordClosed);
                            await NapAsync(retry, stop);
                            retry = TimeSpan.FromSeconds(Math.Min(60, retry.TotalSeconds * 2));
                            continue;
                    }
                }

                if (!hasSent || wanted != sent)
                {
                    var wait = _pace - (_time.GetUtcNow() - lastSend);
                    if (wait > TimeSpan.Zero) { await NapAsync(wait, stop); continue; }
                    var activity = wanted is { } w ? DiscordFrames.Activity(w.Title, w.Artist, w.Album, w.Artwork, w.Start, w.Duration) : null;
                    lastSend = _time.GetUtcNow();
                    if (await connection!.SendAsync(DiscordFrames.CommandBody(_pid, activity, Guid.NewGuid().ToString()), stop))
                    {
                        sent = wanted;
                        hasSent = true;
                    }
                    else
                    {
                        // il filo è caduto: il giro riprova a collegarsi
                        SetState(PresenceState.DiscordClosed);
                    }
                    continue;
                }

                // ogni tanto si torna a sentire se Discord c'è ancora (o prima, se cambia qualcosa)
                await NapAsync(TimeSpan.FromSeconds(10), stop);
            }
        }
        catch (OperationCanceledException) { }
        finally
        {
            if (connection is not null) await connection.DisposeAsync();
        }
    }

    async Task<(DiscordConnection.Greeting, DiscordConnection?)> ConnectAsync(CancellationToken stop)
    {
        var result = DiscordConnection.Greeting.Silent;
        foreach (var candidate in _connector.Candidates)
        {
            var stream = await _connector.OpenAsync(candidate, stop);
            if (stream is null) continue;
            var (greeting, connection) = await DiscordConnection.ConnectAsync(stream, _clientId, _greetingTimeout, stop);
            if (greeting == DiscordConnection.Greeting.Ready) return (greeting, connection);
            if (greeting == DiscordConnection.Greeting.Refused) result = greeting;
        }
        return (result, null);
    }

    public async ValueTask DisposeAsync()
    {
        _stop.Cancel();
        try { await _worker; } catch (Exception) { }
        _stop.Dispose();
    }
}
