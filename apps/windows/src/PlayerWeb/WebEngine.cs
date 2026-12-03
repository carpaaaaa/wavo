// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebEngine.swift. La stessa regia delle due piastre.
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Runtime.Versioning;

namespace PlayerWeb;

/// <summary>Come è andato l'ultimo passaggio da un brano all'altro, misurato sui timbri delle due piastre.</summary>
public sealed record WebTransitionReport
{
    public enum TransitionKind { Crossfade, Gapless, Skip }
    public TransitionKind Kind { get; init; }
    /// <summary>La dissolvenza chiesta, in secondi (zero senza dissolvenza).</summary>
    public double FadeSeconds { get; init; }
    /// <summary>Dal comando di partenza al primo istante in cui il brano nuovo suona.</summary>
    public double? StartLatency { get; init; }
    /// <summary>Per quanto i due brani hanno suonato insieme (dissolvenza incrociata).</summary>
    public double? Overlap { get; init; }
    /// <summary>Il vuoto fra la fine dell'uno e l'inizio dell'altro (senza dissolvenza).</summary>
    public double? Gap { get; init; }
}

/// <summary>Chi sa chiedere dentro la pagina del sito una pagina della libreria di chi ha fatto l'accesso.</summary>
public interface IWebBrowseTransport
{
    Task<string> BrowseJsonAsync(string? browseId, string? continuation, CancellationToken cancellationToken = default);
}

/// <summary>
/// Il motore web: due piastre, una che suona e una che prepara il brano dopo, per passare dall'uno all'altro con una
/// dissolvenza incrociata o senza.
///
/// Ha la stessa forma dell'altro motore dell'app (quello che suona i file), così l'app li tiene uno accanto all'altro.
/// Vive sul filo del <see cref="WebDispatcher"/>: metodi e proprietà si toccano da lì, e da lì arrivano richiami e
/// <see cref="PropertyChanged"/> (al posto di <c>@Observable</c>).
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WebEngine : INotifyPropertyChanged, IWebSearchTransport, IWebBrowseTransport
{
    public sealed record EngineSettings
    {
        /// <summary>Da 0 a 12 secondi. Zero vuol dire davvero spenta: il brano dopo parte quando questo finisce.</summary>
        public double CrossfadeSeconds { get; init; }
        /// <summary>Niente dissolvenza fra due brani dello stesso album.</summary>
        public bool SmartCrossfade { get; init; } = true;
        public WebSoundSettings Sound { get; init; } = new();
        /// <summary>
        /// Se c'è, il motore porta ogni brano a questo volume percepito usando quello che la pagina dichiara (al posto di
        /// <c>Sound.NormalizationGainDb</c>, che resta per i brani di cui la pagina non dice niente).
        /// </summary>
        public double? LoudnessTargetLufs { get; init; }
        public bool BlockAds { get; init; } = true;

        internal double Crossfade => Math.Min(12, Math.Max(0, double.IsFinite(CrossfadeSeconds) ? CrossfadeSeconds : 0));
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    // Stato che l'interfaccia guarda

    WebDeckState _state = WebDeckState.Idle;
    public WebDeckState State { get => _state; private set => Set(ref _state, value); }
    WebItem? _current;
    public WebItem? Current { get => _current; private set => Set(ref _current, value); }
    WebItem? _prepared;
    public WebItem? Prepared { get => _prepared; private set => Set(ref _prepared, value); }
    double _duration;
    public double Duration { get => _duration; private set => Set(ref _duration, value); }
    WebPosition _anchor = WebPosition.Zero;
    /// <summary>L'ultima posizione nota col suo istante; <see cref="Position"/> ci fa i conti sopra.</summary>
    public WebPosition Anchor { get => _anchor; private set => Set(ref _anchor, value); }
    WebLevels _levels = WebLevels.None;
    public WebLevels Levels { get => _levels; private set => Set(ref _levels, value); }
    bool? _isSignedIn;
    public bool? IsSignedIn { get => _isSignedIn; private set => Set(ref _isSignedIn, value); }
    WebTransitionReport? _lastTransition;
    public WebTransitionReport? LastTransition { get => _lastTransition; private set => Set(ref _lastTransition, value); }

    /// <summary>La posizione adesso, calcolata dall'ultimo aggiornamento.</summary>
    public double Position => Anchor.PositionAt(WebClock.Now());

    double _volume = 1;
    public double Volume
    {
        get => _volume;
        set { if (Set(ref _volume, value)) foreach (var deck in Decks) deck.SetVolume(value); }
    }

    bool _isMuted;
    public bool IsMuted
    {
        get => _isMuted;
        set { if (Set(ref _isMuted, value)) foreach (var deck in Decks) deck.SetMuted(value); }
    }

    EngineSettings _settings;
    public EngineSettings Settings
    {
        get => _settings;
        set
        {
            var old = _settings;
            if (!Set(ref _settings, value)) return;
            foreach (var deck in Decks) ApplySound(deck);
            if (value.BlockAds != old.BlockAds)
            {
                var on = value.BlockAds;
                _ = SetBlockAdsAsync(on);
            }
            Check();
        }
    }

    async Task SetBlockAdsAsync(bool on)
    {
        foreach (var deck in Decks) await deck.SetBlockAdsAsync(on);
    }

    /// <summary>Vero solo con la strada <c>Graph</c>: altrimenti equalizzatore, limitatore e mono non hanno effetto.</summary>
    public bool SupportsEqualizer => _deckConfiguration.SoundPath == WebSoundPath.Graph;

    // Richiami

    /// <summary>Un brano è finito (da solo, o sfumato dentro al successivo).</summary>
    public Action<WebItem>? OnItemEnded { get; set; }
    /// <summary>Il brano che si sente è cambiato: da quale a quale.</summary>
    public Action<WebItem?, WebItem>? OnTransition { get; set; }
    /// <summary>Il motore non ha un brano pronto per dopo: è il momento di chiamare <see cref="PrepareNext"/>.</summary>
    public Action? OnNeedsNext { get; set; }
    /// <summary>Il brano preparato non si può suonare (rifiutato dal sito, o errore): l'app ne sceglie un altro.</summary>
    public Action<WebItem, WebDeckState>? OnPrepareFailed { get; set; }
    /// <summary>Un comando del sistema arrivato a una delle pagine (vedi <see cref="WebDeckEvent.Remote"/>): lo esegue l'app.</summary>
    public Action<string>? OnRemoteCommand { get; set; }

    // Dentro

    public WebAccount Account { get; }
    public IReadOnlyList<WebDeck> Decks { get; }
    public WebEnvironment Environment { get; }
    readonly WebDeck.Configuration _deckConfiguration;
    int _activeIndex;
    readonly CancellationTokenSource _listening = new();

    enum Preparation { None, Waiting, Loading, Ready, Failed }
    Preparation _preparation = Preparation.None;
    bool _startWhenReady;
    bool _askedForNext;
    /// <summary>Vero quando <see cref="OnItemEnded"/> è già stato chiamato per il brano corrente: non lo si chiama due volte.</summary>
    bool _endNotified;
    /// <summary>Appena scambiate le piastre: finché la nuova non parte, il suo «ferma» non è una pausa da mostrare.</summary>
    bool _awaitingStart;

    sealed class PendingReport
    {
        public required WebTransitionReport Report;
        public double AskedAt;
        public double? OldEnded;
    }
    PendingReport? _pendingReport;

    sealed class Outgoing
    {
        public required WebDeck Deck;
        public WebItem? Item;
        public double StartedAt;
        public CancellationTokenSource? Timeout;
    }
    Outgoing? _outgoing;

    /// <summary>Quanto prima della fine si carica il brano dopo, oltre alla dissolvenza.</summary>
    internal const double PrepareLead = 12;
    /// <summary>
    /// Dopo quanti secondi di ascolto il brano dopo si carica comunque, fermo nella piastra di riserva: così «avanti»
    /// lo fa sentire all'istante (<see cref="TrySkipToPrepared"/>). Non subito, per non togliere banda all'inizio del brano in corso.
    /// </summary>
    internal const double EarlyPrepareAfter = 4;

    WebDeck Active => Decks[_activeIndex];
    WebDeck Standby => Decks[1 - _activeIndex];

    WebEngine(WebEnvironment environment, EngineSettings settings, WebDeck.Configuration configuration, WebStore store, WebDeck a, WebDeck b)
    {
        Environment = environment;
        _settings = settings;
        _deckConfiguration = configuration;
        Decks = [a, b];
        Account = new WebAccount(environment, store);
        Account.EngineHook = AccountChanged;
        Account.AnyView = () => Decks[0].View;
        foreach (var deck in Decks) _ = ListenAsync(deck);
    }

    /// <summary>Le due piastre sullo stesso ambiente e sullo stesso profilo, pronte a ricevere comandi.</summary>
    public static Task<WebEngine> CreateAsync(WebEnvironment environment, WebStore? store = null, EngineSettings? settings = null,
                                              WebDeck.Configuration? deck = null) =>
        environment.Dispatcher.InvokeAsync(async () =>
        {
            var s = settings ?? new EngineSettings();
            var configuration = (deck ?? new WebDeck.Configuration()) with { BlockAds = s.BlockAds };
            var deposit = store ?? WebStore.Standard;
            // le due piastre nascono insieme: una dopo l'altra, il primo brano a freddo aspettava il doppio
            var nascitaA = WebDeck.CreateAsync(environment, "a", deposit, configuration);
            var nascitaB = WebDeck.CreateAsync(environment, "b", deposit, configuration);
            try { await Task.WhenAll(nascitaA, nascitaB); }
            catch
            {
                // se una non nasce, l'altra non resta in giro con la sua finestra
                foreach (var nascita in new[] { nascitaA, nascitaB })
                    if (nascita.IsCompletedSuccessfully) nascita.Result.Invalidate();
                throw;
            }
            return new WebEngine(environment, s, configuration, deposit, nascitaA.Result, nascitaB.Result);
        });

    async Task ListenAsync(WebDeck deck)
    {
        try
        {
            await foreach (var e in deck.Events(_listening.Token)) Handle(e, deck);
        }
        catch (OperationCanceledException) { }
    }

    /// <summary>Spegne le due piastre e lascia le loro finestre. Dopo, il motore non si usa più.</summary>
    public void Invalidate()
    {
        Environment.Dispatcher.VerifyAccess();
        _listening.Cancel();
        _outgoing?.Timeout?.Cancel();
        foreach (var deck in Decks) deck.Invalidate();
        Current = null; Prepared = null;
        State = WebDeckState.Idle;
    }

    // Comandi

    /// <summary>Carica il sito nelle due piastre senza suonare niente, così il primo brano parte in decimi di secondo.</summary>
    public async Task<bool> WarmUpAsync()
    {
        Environment.Dispatcher.VerifyAccess();
        var aperte = await Task.WhenAll(Decks[0].WarmUpAsync(), Decks[1].WarmUpAsync());
        return aperte.Any(aperta => aperta);
    }

    public async Task LoadAsync(WebItem item, bool autoplay = true)
    {
        Environment.Dispatcher.VerifyAccess();
        EndOutgoing(notify: false);
        Standby.Stop();
        Prepared = null; _preparation = Preparation.None; _startWhenReady = false;
        _askedForNext = false; _awaitingStart = false; _pendingReport = null;
        Current = item;
        _endNotified = false;
        Duration = item.DurationHint ?? 0;
        Anchor = new WebPosition(0, Duration, 0, WebClock.Now());
        State = WebDeckState.Loading;
        var deck = Active;
        deck.SetGain(1);
        ApplySound(deck);
        var result = await deck.LoadAsync(item.VideoId, 0, autoplay);
        if (Current != item || deck != Active) return;
        State = result;
        AskForNext();
    }

    /// <summary>Il brano che verrà dopo; <c>null</c> per toglierlo. Si carica fermo qualche secondo prima che serva.</summary>
    public void PrepareNext(WebItem? item)
    {
        Environment.Dispatcher.VerifyAccess();
        if (item == Prepared) return;
        // la piastra di riserva può essere ancora quella che sta sfumando via: quella non si tocca
        if (_outgoing is null && _preparation != Preparation.None) Standby.Stop();
        Prepared = item;
        _preparation = item is null ? Preparation.None : Preparation.Waiting;
        _startWhenReady = false;
        if (item is not null) _askedForNext = true;
        if (State == WebDeckState.Ended && item is not null)
        {
            // il brano di prima è già finito: questo parte appena è pronto
            _startWhenReady = true;
            LoadStandby();
            return;
        }
        Check();
    }

    public void Play()
    {
        Environment.Dispatcher.VerifyAccess();
        if (Current is null) return;
        Active.Play();
        _outgoing?.Deck.Play();
    }

    public void Pause()
    {
        Environment.Dispatcher.VerifyAccess();
        if (Current is null) return;
        Active.Pause();
        _outgoing?.Deck.Pause();
        _awaitingStart = false;
        if (State == WebDeckState.Playing || State == WebDeckState.Buffering) State = WebDeckState.Paused;
    }

    public void Seek(double seconds)
    {
        Environment.Dispatcher.VerifyAccess();
        if (Current is null) return;
        // un salto durante una dissolvenza la chiude: resta solo il brano nuovo
        EndOutgoing(notify: true);
        Active.SetGain(1);
        Active.Seek(seconds);
        Anchor = Active.Position;
        Check();
    }

    /// <summary>
    /// Passa al brano preparato solo se è quello chiesto ed è già caricato e fermo nella piastra di riserva: allora si
    /// sente all'istante. Falso, e non cambia niente, se non è così.
    /// </summary>
    public bool TrySkipToPrepared(string id)
    {
        Environment.Dispatcher.VerifyAccess();
        if (Current is null || Prepared?.Id != id || _preparation != Preparation.Ready) return false;
        SkipToPrepared();
        return true;
    }

    /// <summary>Passa subito al brano preparato, se c'è.</summary>
    public void SkipToPrepared()
    {
        Environment.Dispatcher.VerifyAccess();
        if (Prepared is not { } next) return;
        EndOutgoing(notify: false);
        var old = Active;
        var oldItem = Current;
        var wasReady = _preparation == Preparation.Ready;
        var asked = WebClock.Now();
        _activeIndex = 1 - _activeIndex;
        var fresh = Active;
        Prepared = null; _preparation = Preparation.None; _startWhenReady = false;
        Current = next;
        _endNotified = false;
        Duration = next.DurationHint ?? 0;
        _askedForNext = false;
        // quello di prima sfuma via in un attimo invece di troncarsi
        old.SetGain(0, 0.12, FadeCurve.Linear);
        Retire(old, null, 0.2);
        fresh.SetGain(1);
        ApplySound(fresh);
        _pendingReport = new PendingReport { Report = new WebTransitionReport { Kind = WebTransitionReport.TransitionKind.Skip }, AskedAt = asked };
        if (wasReady)
        {
            _awaitingStart = true;
            Anchor = fresh.Position;
            fresh.Play();
            if (State != WebDeckState.Playing) State = WebDeckState.Loading;
        }
        else
        {
            State = WebDeckState.Loading;
            Anchor = new WebPosition(0, Duration, 0, WebClock.Now());
            _ = LoadFreshAsync(fresh, next);
        }
        OnTransition?.Invoke(oldItem, next);
        AskForNext();
    }

    async Task LoadFreshAsync(WebDeck deck, WebItem item)
    {
        var result = await deck.LoadAsync(item.VideoId, 0, autoplay: true);
        if (Current == item && deck == Active) State = result;
    }

    public void Stop()
    {
        Environment.Dispatcher.VerifyAccess();
        EndOutgoing(notify: false);
        foreach (var deck in Decks) { deck.Stop(); deck.SetGain(1); }
        Current = null; Prepared = null; _preparation = Preparation.None;
        _startWhenReady = false; _awaitingStart = false; _askedForNext = false; _pendingReport = null;
        _endNotified = false;
        Duration = 0;
        Anchor = WebPosition.Zero;
        State = WebDeckState.Idle;
    }

    // Il suono

    /// <summary>I parametri per una piastra: quelli dell'app, col guadagno di volume percepito del suo brano se c'è un obiettivo.</summary>
    void ApplySound(WebDeck deck)
    {
        var sound = Settings.Sound;
        if (Settings.LoudnessTargetLufs is double target && deck.LoudnessLufs is double measured)
            sound = sound with { NormalizationGainDb = Math.Min(12, Math.Max(-24, target - measured)) };
        deck.SetSound(sound);
    }

    // Eventi delle piastre

    void Handle(WebDeckEvent e, WebDeck deck)
    {
        // da qualunque piastra, anche quella ferma o che sta sfumando: il sistema parla con la pagina che vede. Tranne
        // «suona» e «pausa» da una piastra che abbiamo appena spento noi (vedi AcceptsRemote)
        if (e is WebDeckEvent.Remote remote)
        {
            if (!AcceptsRemote(remote.What, deck == Active, deck.State))
            {
                System.Diagnostics.Trace.WriteLine($"comando {remote.What} scartato: la piastra {deck.Name} non ha un brano che suona ({deck.State.Kind})");
                return;
            }
            OnRemoteCommand?.Invoke(remote.What);
            return;
        }
        if (e is WebDeckEvent.SignedIn signed)
        {
            IsSignedIn = signed.Value;
            Account.Note(signed.Value);
            return;
        }
        if (e is WebDeckEvent.Loudness) ApplySound(deck);

        if (_outgoing is { } outgoing && deck == outgoing.Deck)
        {
            if (e is WebDeckEvent.StateChanged { State: var s } && (s == WebDeckState.Ended || s == WebDeckState.Idle)) EndOutgoing(notify: true);
            return;
        }
        if (deck == Active)
        {
            switch (e)
            {
                case WebDeckEvent.StateChanged changed:
                    ActiveChanged(changed.State);
                    break;
                case WebDeckEvent.PositionChanged moved:
                    if (Current is null) return;
                    Anchor = moved.Position;
                    if (moved.Position.Duration > 0) Duration = moved.Position.Duration;
                    Check();
                    break;
                case WebDeckEvent.LevelsChanged levels:
                    Levels = levels.Levels;
                    break;
            }
        }
        else if (e is WebDeckEvent.StateChanged changed)
        {
            StandbyChanged(changed.State);
        }
    }

    void ActiveChanged(WebDeckState s)
    {
        if (Current is null) return;
        switch (s.Kind)
        {
            case WebDeckStateKind.Ended:
                _awaitingStart = false;
                TrackEnded();
                break;
            case WebDeckStateKind.Idle:
                break;
            case WebDeckStateKind.Paused or WebDeckStateKind.Loading:
                if (_awaitingStart) return;
                State = s;
                break;
            case WebDeckStateKind.Playing or WebDeckStateKind.AdPlaying:
                _awaitingStart = false;
                State = s;
                if (s.Kind == WebDeckStateKind.Playing) FinishReport();
                break;
            default:
                _awaitingStart = false;
                State = s;
                break;
        }
    }

    void StandbyChanged(WebDeckState s)
    {
        if (Prepared is not { } next || _preparation != Preparation.Loading) return;
        switch (s.Kind)
        {
            case WebDeckStateKind.Paused:
                _preparation = Preparation.Ready;
                if (_startWhenReady) StartPrepared(); else Check();
                break;
            case WebDeckStateKind.Blocked or WebDeckStateKind.Failed:
                var waitedToStart = _startWhenReady;
                _preparation = Preparation.Failed;
                Prepared = null;
                _startWhenReady = false;
                OnPrepareFailed?.Invoke(next, s);
                if (waitedToStart && State == WebDeckState.Loading)
                {
                    // il brano di prima era già finito e aspettava questo per partire: si dice «finito» come quando non
                    // c'è niente di pronto, e chi usa il motore passa al brano dopo. Prima si restava «in caricamento»
                    // per sempre e la musica si fermava senza un avviso
                    State = WebDeckState.Ended;
                    NotifyEnded(Current);
                }
                else if (State == WebDeckState.Ended) { _askedForNext = false; AskForNext(); }
                break;
        }
    }

    // Da un brano all'altro

    bool SameAlbumAsNext => Current?.AlbumId is { } a && Prepared?.AlbumId is { } b && a == b;

    /// <summary>La dissolvenza che vale per il prossimo passaggio: zero se è spenta, o se i due brani sono dello stesso album.</summary>
    double CrossfadeForNext
    {
        get
        {
            var fade = Settings.Crossfade;
            if (!(fade > 0) || (Settings.SmartCrossfade && SameAlbumAsNext)) return 0;
            // un brano più corto di due dissolvenze non si incrocia
            return Duration >= fade * 2 + 1 ? fade : 0;
        }
    }

    /// <summary>A ogni aggiornamento di posizione: è ora di caricare il brano dopo? di cominciare la dissolvenza?</summary>
    void Check()
    {
        if (Current is null || !(Duration > 0) || _outgoing is not null) return;
        var remaining = Duration - Position;
        if (Prepared is null)
        {
            if (remaining <= PrepareLead + Settings.Crossfade + 10) AskForNext();
            return;
        }
        var fade = CrossfadeForNext;
        var early = State == WebDeckState.Playing && Position >= EarlyPrepareAfter;
        if (_preparation == Preparation.Waiting && (remaining <= PrepareLead + fade || early)) LoadStandby();
        if (fade > 0 && _preparation == Preparation.Ready && State == WebDeckState.Playing && remaining <= fade && remaining > 0.3)
            BeginCrossfade(remaining);
    }

    void AskForNext()
    {
        if (Prepared is not null || _askedForNext) return;
        _askedForNext = true;
        OnNeedsNext?.Invoke();
    }

    void LoadStandby()
    {
        if (Prepared is not { } next || _outgoing is not null || _preparation != Preparation.Waiting) return;
        _preparation = Preparation.Loading;
        var deck = Standby;
        // con la dissolvenza parte da zero e sale; senza, parte già piena
        deck.SetGain(CrossfadeForNext > 0 && !_startWhenReady ? 0 : 1);
        ApplySound(deck);
        _ = LoadStandbyAsync(deck, next);
    }

    async Task LoadStandbyAsync(WebDeck deck, WebItem next)
    {
        var result = await deck.LoadAsync(next.VideoId, 0, autoplay: false);
        // di solito lo stato è già arrivato dagli eventi; questo copre il caso in cui il caricamento torna prima
        if (Prepared == next && _preparation == Preparation.Loading && deck == Standby) StandbyChanged(result);
    }

    void BeginCrossfade(double fade)
    {
        if (Prepared is not { } next) return;
        var old = Active;
        var oldItem = Current;
        var fresh = Standby;
        var asked = WebClock.Now();
        fresh.SetGain(0);
        fresh.Play();
        fresh.SetGain(1, fade, FadeCurve.EqualPower);
        old.SetGain(0, fade, FadeCurve.EqualPower);
        _activeIndex = 1 - _activeIndex;
        Prepared = null; _preparation = Preparation.None; _startWhenReady = false;
        Current = next;
        _endNotified = false;
        Duration = next.DurationHint ?? 0;
        Anchor = fresh.Position;
        _awaitingStart = true;
        _askedForNext = false;
        _pendingReport = new PendingReport
        {
            Report = new WebTransitionReport { Kind = WebTransitionReport.TransitionKind.Crossfade, FadeSeconds = fade }, AskedAt = asked,
        };
        // quello di prima si spegne quando finisce o, al più tardi, poco dopo la dissolvenza
        Retire(old, oldItem, fade + 0.6);
        OnTransition?.Invoke(oldItem, next);
        AskForNext();
    }

    /// <summary>Senza dissolvenza: il brano dopo parte quando questo è finito.</summary>
    void TrackEnded()
    {
        var old = Current;
        if (Prepared is null)
        {
            State = WebDeckState.Ended;
            NotifyEnded(old);
            _askedForNext = false;
            AskForNext();
            return;
        }
        switch (_preparation)
        {
            case Preparation.Ready:
                StartPrepared();
                break;
            case Preparation.Waiting:
                _startWhenReady = true;
                LoadStandby();
                State = WebDeckState.Loading;
                break;
            case Preparation.Loading:
                _startWhenReady = true;
                State = WebDeckState.Loading;
                break;
            default:
                State = WebDeckState.Ended;
                NotifyEnded(old);
                break;
        }
    }

    void NotifyEnded(WebItem? item)
    {
        if (item is null || _endNotified) return;
        _endNotified = true;
        OnItemEnded?.Invoke(item);
    }

    void StartPrepared()
    {
        if (Prepared is not { } next) return;
        var old = Active;
        var oldItem = Current;
        var fresh = Standby;
        var asked = WebClock.Now();
        fresh.SetGain(1);
        fresh.Play();
        _activeIndex = 1 - _activeIndex;
        Prepared = null; _preparation = Preparation.None; _startWhenReady = false;
        Current = next;
        Duration = next.DurationHint ?? 0;
        Anchor = fresh.Position;
        _awaitingStart = true;
        _askedForNext = false;
        if (State != WebDeckState.Playing) State = WebDeckState.Loading;
        _pendingReport = new PendingReport
        {
            Report = new WebTransitionReport { Kind = WebTransitionReport.TransitionKind.Gapless }, AskedAt = asked, OldEnded = old.LastEndedStamp,
        };
        old.Stop();
        old.SetGain(1);
        // prima il passaggio, poi la fine del brano di prima: chi ascolta sa già che si è andati avanti. Al contrario, chi
        // sentiva «finito» col brano vecchio ancora corrente faceva partire il brano dopo da capo, sopra quello appena partito
        OnTransition?.Invoke(oldItem, next);
        NotifyEnded(oldItem);
        _endNotified = false;
        AskForNext();
    }

    /// <summary>Mette una piastra fra quelle che stanno uscendo: si spegne alla sua fine o allo scadere del tempo.</summary>
    void Retire(WebDeck deck, WebItem? item, double seconds)
    {
        var timeout = new CancellationTokenSource();
        _outgoing?.Timeout?.Cancel();
        _outgoing = new Outgoing { Deck = deck, Item = item, StartedAt = _outgoing?.StartedAt ?? WebClock.Now(), Timeout = timeout };
        _ = RetireLaterAsync(deck, item, seconds, timeout.Token);
    }

    async Task RetireLaterAsync(WebDeck deck, WebItem? item, double seconds, CancellationToken cancel)
    {
        try { await Task.Delay(TimeSpan.FromSeconds(seconds), cancel); }
        catch (OperationCanceledException) { return; }
        if (_outgoing is not { } outgoing || outgoing.Deck != deck) return;
        // in pausa la dissolvenza è ferma: si aspetta ancora
        if (State == WebDeckState.Paused) { Retire(deck, item, 1); return; }
        EndOutgoing(notify: true);
    }

    /// <summary>
    /// Se un comando arrivato a una pagina va all'app. Traduzione di WebEngine.acceptsRemote del Mac: là, quando si spegne
    /// la piastra del brano di prima, WebKit manda alla pagina due «pausa» che nessuno ha premuto, e la musica si fermava
    /// da sola a ogni cambio brano. «suona» e «pausa» valgono solo da una pagina che ha davvero un brano dentro; da una
    /// piastra spenta mai, da una che carica solo la pausa sulla piastra che suona, da una finita solo se è quella che
    /// suona. Avanti, indietro e i salti valgono da qualunque piastra.
    /// </summary>
    internal static bool AcceptsRemote(string what, bool isActive, WebDeckState state)
    {
        var command = what.Split(':', 2)[0];
        if (command is not ("play" or "pause")) return true;
        return state.Kind switch
        {
            WebDeckStateKind.Idle => false,
            WebDeckStateKind.Loading => command == "pause" && isActive,
            WebDeckStateKind.Ended => isActive,
            _ => true,
        };
    }

    void EndOutgoing(bool notify)
    {
        if (_outgoing is not { } outgoing) return;
        outgoing.Timeout?.Cancel();
        _outgoing = null;
        // quanto hanno suonato insieme: dalla partenza del nuovo alla fine (o allo spegnimento) del vecchio
        if (_pendingReport is { } pending && pending.Report.Kind == WebTransitionReport.TransitionKind.Crossfade)
        {
            pending.OldEnded = outgoing.Deck.LastEndedStamp is double ended && ended >= outgoing.StartedAt ? ended : WebClock.Now();
            FinishReport();
        }
        outgoing.Deck.Stop();
        outgoing.Deck.SetGain(1);
        if (notify && outgoing.Item is { } item) OnItemEnded?.Invoke(item);
        Check();
    }

    /// <summary>Chiude il conto dell'ultimo passaggio quando ci sono i timbri che servono.</summary>
    void FinishReport()
    {
        if (_pendingReport is not { } pending || Active.LastPlayingStamp is not double started || started < pending.AskedAt - 0.05) return;
        var report = pending.Report with { StartLatency = Math.Max(0, started - pending.AskedAt) };
        switch (report.Kind)
        {
            case WebTransitionReport.TransitionKind.Crossfade:
                if (pending.OldEnded is not double ended) return;
                report = report with { Overlap = Math.Max(0, ended - started) };
                break;
            case WebTransitionReport.TransitionKind.Gapless:
                if (pending.OldEnded is double end) report = report with { Gap = started - end };
                break;
        }
        LastTransition = report;
        _pendingReport = null;
    }

    // Account

    void AccountChanged(bool signedIn)
    {
        IsSignedIn = signedIn;
        // le piastre ferme ricaricano il sito per vedere l'account nuovo; quella che suona lo vedrà al prossimo caricamento.
        // Solo quelle che hanno detto il contrario: una che non l'ha ancora detto sta aprendo il sito e lo vedrà da sé.
        // All'avvio le due piastre lo dicono una dopo l'altra, e la seconda veniva ricaricata da capo proprio mentre le
        // arrivava il primo brano: il comando di caricarlo andava perso e il tasto play restava a girare
        foreach (var deck in Decks)
            if ((deck.State == WebDeckState.Idle || deck.State == WebDeckState.Ended) && deck.IsSignedIn is bool detto && detto != signedIn) deck.ReloadSite();
    }

    // La ricerca e la libreria passano da una piastra

    /// <summary>
    /// La ricerca gira nella pagina della piastra che non sta suonando; se suonano tutte e due va bene lo stesso,
    /// una richiesta della pagina non tocca l'audio.
    /// </summary>
    public Task<string> SearchJsonAsync(string query, string? searchParams, CancellationToken cancellationToken = default) =>
        Environment.Dispatcher.InvokeAsync(() => IdleDeck.SearchJsonAsync(query, searchParams, cancellationToken));

    /// <summary>Come la ricerca: nella pagina della piastra che non sta suonando.</summary>
    public Task<string> BrowseJsonAsync(string? browseId, string? continuation, CancellationToken cancellationToken = default) =>
        Environment.Dispatcher.InvokeAsync(() => IdleDeck.BrowseJsonAsync(browseId, continuation, cancellationToken));

    WebDeck IdleDeck => Decks.FirstOrDefault(d => d.State == WebDeckState.Idle) ?? Standby;

    bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
        return true;
    }
}
