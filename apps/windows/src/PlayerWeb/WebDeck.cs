// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebDeck.swift su WebView2. Stessa logica, stessi messaggi della
// pagina; cambia il guscio: CoreWebView2Controller su una finestra nostra al posto di WKWebView, ExecuteScriptAsync al
// posto di callAsyncJavaScript, WebResourceRequested al posto della lista di regole di WebKit.
using System.Runtime.CompilerServices;
using System.Runtime.Versioning;
using System.Text.Json;
using System.Threading.Channels;
using Microsoft.Web.WebView2.Core;
using PlayerModels;

namespace PlayerWeb;

/// <summary>Quello che una piastra racconta mentre lavora.</summary>
public abstract record WebDeckEvent
{
    public sealed record StateChanged(WebDeckState State) : WebDeckEvent;
    /// <summary>A che punto è, timbrato: circa quattro al secondo mentre suona, e subito a ogni salto, partenza e pausa.</summary>
    public sealed record PositionChanged(WebPosition Position) : WebDeckEvent;
    /// <summary>Il volume percepito che la pagina dichiara per il brano, in LUFS.</summary>
    public sealed record Loudness(double Lufs) : WebDeckEvent;
    public sealed record LevelsChanged(WebLevels Levels) : WebDeckEvent;
    public sealed record Ad(bool Showing) : WebDeckEvent;
    public sealed record SignedIn(bool Value) : WebDeckEvent;
    /// <summary>Un comando del sistema (tasti multimediali, controlli di Windows, app del notch) che la pagina ha ricevuto
    /// al posto dell'app (guard.js): play, pause, next, previous, seek:secondi, skip:secondi.</summary>
    public sealed record Remote(string What) : WebDeckEvent;
}

/// <summary>Quanto ci ha messo l'ultima partenza.</summary>
public sealed record WebDeckTimings
{
    /// <summary>Da <c>LoadAsync</c> al primo istante in cui l'elemento suona.</summary>
    public double? LoadToFirstAudio { get; set; }
    /// <summary>Da <c>Play</c> su una piastra già preparata al primo istante in cui suona.</summary>
    public double? PlayToAudio { get; set; }
}

/// <summary>
/// Una piastra: una vista WebView2 nascosta con dentro la pagina vera del sito, e il suo lettore guidato da qui.
///
/// Non si estrae e non si scarica niente: suona l'elemento video della pagina, come in una scheda del browser.
/// Qui gli si dice che brano caricare (con il <c>loadVideoById</c> del lettore stesso), quando partire, fermarsi,
/// saltare, e a che volume stare. La piastra resta viva e si riusa: caricare un altro brano non ricarica la pagina.
///
/// Se il sito rifiuta (video non disponibile, paese, età, richiesta di accesso, controllo contro i programmi)
/// lo stato diventa <c>Blocked</c> e ci si ferma lì: non si riprova e non si aggira.
///
/// Vive sul filo del <see cref="WebDispatcher"/>: ogni metodo pubblico va chiamato da lì.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WebDeck
{
    public sealed record Configuration
    {
        /// <summary>Toglie la pubblicità come fa il browser del proprietario (vedi <see cref="WebAds"/>). Spenta, la pubblicità suona e basta.</summary>
        public bool BlockAds { get; init; } = true;
        /// <summary>Su Windows il grafo è la strada di serie: Chromium dà a Web Audio i campioni dell'elemento.</summary>
        public WebSoundPath SoundPath { get; init; } = WebSoundPath.Graph;
        /// <summary>
        /// Per le prove: l'uscita è moltiplicata per dieci alla meno cinque (-100 dB). Per il motore l'elemento non è
        /// muto, quindi valgono le stesse regole di avvio di quando si sente; per le orecchie non esce niente.
        /// </summary>
        public bool Silent { get; init; }
        public int ViewWidth { get; init; } = 1280;
        public int ViewHeight { get; init; } = 800;
        /// <summary>Oltre questo tempo (secondi) senza arrivare a suonare, il caricamento è fallito.</summary>
        public double LoadTimeout { get; init; } = 25;
        public WebHostKind Host { get; init; } = WebHostKind.Offscreen;
    }

    /// <summary>La scala delle prove silenziose.</summary>
    public const double SilentScale = 1e-5;

    /// <summary>
    /// Da quali richieste passano i filtri della pubblicità. Solo quelle dei documenti: WebView2 ha un difetto aperto per
    /// cui un filtro qualsiasi sulle richieste dei service worker può lasciarli bloccati. Domanda della Fase 0: se
    /// music.youtube.com regge anche con <c>All</c>, le regole coprono pure il service worker come sul Mac.
    /// </summary>
    internal const CoreWebView2WebResourceRequestSourceKinds AdFilterSources = CoreWebView2WebResourceRequestSourceKinds.Document;

    /// <summary>Quanto si aspetta una risposta della pagina che arriva con un messaggio (ricerca e libreria).</summary>
    static readonly TimeSpan ReplyTimeout = TimeSpan.FromSeconds(20);

    public string Name { get; }
    public WebEnvironment Environment { get; }
    public WebStore Store { get; }
    /// <summary>Il controller WebView2 della piastra (per le prove e per la Fase 0).</summary>
    public CoreWebView2Controller Controller { get; }
    public CoreWebView2 View { get; }
    public Configuration Settings { get; private set; }

    WebDeckState _state = WebDeckState.Idle;
    public WebDeckState State
    {
        get => _state;
        private set
        {
            if (value == _state) return;
            _state = value;
            Emit(new WebDeckEvent.StateChanged(value));
        }
    }

    public WebPosition Position { get; private set; } = WebPosition.Zero;
    public WebLevels Levels { get; private set; } = WebLevels.None;
    /// <summary>Il video chiesto per ultimo.</summary>
    public string? VideoId { get; private set; }
    /// <summary>Il volume percepito del brano come lo dichiara la pagina, in dB rispetto al suo riferimento.</summary>
    public double? LoudnessDb { get; private set; }
    /// <summary>Lo stesso in LUFS, prendendo -14 come riferimento del sito.</summary>
    public double? LoudnessLufs => LoudnessDb is double db ? -14 + db : null;
    /// <summary>Se la pagina dice che c'è un account dentro; <c>null</c> finché il sito non è stato caricato.</summary>
    public bool? IsSignedIn { get; private set; }
    public bool IsAdShowing { get; private set; }
    /// <summary>Vero se i dati dell'ultimo brano annunciavano pubblicità (dopo il passaggio di <see cref="WebAds"/>, se è acceso).</summary>
    public bool? AdsAnnounced { get; private set; }
    public WebDeckTimings Timings { get; private set; } = new();
    /// <summary>Il guadagno della dissolvenza in questo istante, da 0 a 1.</summary>
    public double Gain { get; private set; } = 1;
    public double Volume { get; private set; } = 1;
    public bool IsMuted { get; private set; }
    public WebSoundSettings Sound { get; private set; } = new();
    /// <summary>L'istante (orologio di <see cref="WebClock"/>) dell'ultima volta che l'elemento ha cominciato a suonare, e dell'ultima fine.</summary>
    public double? LastPlayingStamp { get; private set; }
    public double? LastEndedStamp { get; private set; }
    /// <summary>Quante volte il processo della pagina è morto ed è stato rifatto.</summary>
    public int Recoveries { get; private set; }

    /// <summary>Gli stessi eventi di <see cref="Events"/>, subito e sul filo della piastra, per chi preferisce un evento C#.</summary>
    public event Action<WebDeckEvent>? EventRaised;

    sealed class Wanted
    {
        public required string VideoId;
        public double StartAt;
        public bool Playing;
        public bool Cued;
    }

    Wanted? _wanted;
    int _generation;
    /// <summary>Quando è arrivato l'ultimo tempo della pagina per il caricamento in corso (per capire un brano che non parte).</summary>
    double? _lastTimeAt;
    /// <summary>Quando la pagina ha ricevuto per l'ultima volta la presenza della persona (<see cref="WebPresence"/>).</summary>
    double _presenceAt;
    readonly List<Channel<WebDeckEvent>> _subscribers = [];
    readonly WebHostWindow _host;
    string? _scriptId;
    bool _filtersOn;
    Task<bool>? _siteTask;
    CancellationTokenSource? _siteCancel;
    bool _siteReady;
    bool _loading;
    int _consentRounds;
    GainRamp? _ramp;
    bool _tickerRunning;
    double _lastTick;
    double? _loadAskedAt;
    double? _playAskedAt;
    bool _seekBackDone;
    List<double> _crashTimes = [];
    CancellationTokenSource? _watchCancel;
    bool _invalidated;
    readonly WebReplies _replies = new();

    WebDeck(string name, WebEnvironment environment, WebStore store, Configuration configuration, WebHostWindow host,
            CoreWebView2Controller controller)
    {
        Name = name; Environment = environment; Store = store; Settings = configuration; _host = host;
        Controller = controller; View = controller.CoreWebView2;
    }

    WebDispatcher Dispatcher => Environment.Dispatcher;

    /// <summary>Crea una piastra sul filo dell'ambiente: la finestra che la ospita, il controller, gli script.</summary>
    public static Task<WebDeck> CreateAsync(WebEnvironment environment, string name = "deck", WebStore? store = null,
                                            Configuration? configuration = null) =>
        environment.Dispatcher.InvokeAsync(async () =>
        {
            var config = configuration ?? new Configuration();
            var deposit = store ?? WebStore.Standard;
            var host = WebHostWindow.CreateHidden(config.Host, config.ViewWidth, config.ViewHeight);
            CoreWebView2Controller controller;
            try
            {
                controller = await environment.Core.CreateCoreWebView2ControllerAsync(host.Handle, environment.ControllerOptions(deposit));
            }
            catch
            {
                host.Dispose();
                throw;
            }
            var deck = new WebDeck(name, environment, deposit, config, host, controller);
            await deck.SetUpAsync();
            return deck;
        });

    async Task SetUpAsync()
    {
        Controller.Bounds = new System.Drawing.Rectangle(0, 0, Settings.ViewWidth, Settings.ViewHeight);
        Controller.IsVisible = true;
        _host.Resized = () =>
        {
            var (w, h) = _host.ClientSize;
            if (w > 0 && h > 0) Controller.Bounds = new System.Drawing.Rectangle(0, 0, w, h);
        };
        WebEnvironment.Harden(View, forPeople: false);
        // niente finestre di dialogo dalla pagina: un avviso si chiude, una conferma dice no, una domanda non ha risposta
        View.ScriptDialogOpening += (_, _) => { };
        View.NewWindowRequested += (_, e) => e.Handled = true;
        View.PermissionRequested += (_, e) =>
            e.State = e.PermissionKind == CoreWebView2PermissionKind.Autoplay ? CoreWebView2PermissionState.Allow : CoreWebView2PermissionState.Deny;
        View.NavigationStarting += OnNavigationStarting;
        View.ContentLoading += (_, _) => { _siteReady = false; Landed(); };
        View.NavigationCompleted += OnNavigationCompleted;
        View.ProcessFailed += OnProcessFailed;
        View.WebMessageReceived += OnWebMessage;
        View.WebResourceRequested += OnResourceRequested;
        Environment.Options.ConfigureView?.Invoke(View);
        await InstallScriptsAsync();
        SetAdFilters(Settings.BlockAds);
    }

    /// <summary>Chiude tutto: la vista smette di suonare, lascia la sua finestra e non manda più niente.</summary>
    public void Invalidate()
    {
        Dispatcher.VerifyAccess();
        if (_invalidated) return;
        Stop();
        _invalidated = true;
        _watchCancel?.Cancel();
        _siteCancel?.Cancel();
        FailReplies();
        try { View.Stop(); } catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        try { Controller.Close(); } catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        _host.Dispose();
        lock (_subscribers)
        {
            foreach (var channel in _subscribers) channel.Writer.TryComplete();
            _subscribers.Clear();
        }
    }

    // Gli script

    async Task InstallScriptsAsync()
    {
        if (_scriptId is { } old) View.RemoveScriptToExecuteOnDocumentCreated(old);
        _scriptId = await View.AddScriptToExecuteOnDocumentCreatedAsync(
            WebScripts.DocumentStart(Settings.BlockAds, Settings.SoundPath, Settings.Silent));
    }

    void SetAdFilters(bool on)
    {
        if (on == _filtersOn) return;
        foreach (var filter in WebAds.ResourceFilters)
        {
            if (on) View.AddWebResourceRequestedFilter(filter, CoreWebView2WebResourceContext.All, AdFilterSources);
            else View.RemoveWebResourceRequestedFilter(filter, CoreWebView2WebResourceContext.All, AdFilterSources);
        }
        _filtersOn = on;
    }

    void OnResourceRequested(object? sender, CoreWebView2WebResourceRequestedEventArgs e)
    {
        if (!_filtersOn || e.Response is not null) return;
        if (!WebAds.ShouldBlock(e.Request.Uri, CurrentHost)) return;
        // fermata qui: la richiesta non esce. Il Mac la fa fallire; qui un rifiuto vuoto è il modo più vicino
        e.Response = Environment.Core.CreateWebResourceResponse(null, 403, "Blocked", "");
    }

    /// <summary>Accende o spegne il trattamento della pubblicità. Vale dalla prossima pagina: se la piastra è ferma la si ricarica.</summary>
    public async Task SetBlockAdsAsync(bool on)
    {
        Dispatcher.VerifyAccess();
        if (on == Settings.BlockAds) return;
        Settings = Settings with { BlockAds = on };
        await InstallScriptsAsync();
        SetAdFilters(on);
        _siteReady = false;
        if (_wanted is null || !_wanted.Playing) Navigate(WebSite.Home);
    }

    // Eventi

    /// <summary>Gli eventi della piastra. Ogni chiamata dà un flusso suo, che parte dallo stato di adesso.</summary>
    public IAsyncEnumerable<WebDeckEvent> Events(CancellationToken cancellationToken = default)
    {
        var channel = Channel.CreateUnbounded<WebDeckEvent>(new UnboundedChannelOptions { SingleReader = true });
        channel.Writer.TryWrite(new WebDeckEvent.StateChanged(State));
        lock (_subscribers)
        {
            if (_invalidated) channel.Writer.TryComplete();
            else _subscribers.Add(channel);
        }
        return Read(channel, cancellationToken);
    }

    async IAsyncEnumerable<WebDeckEvent> Read(Channel<WebDeckEvent> channel, [EnumeratorCancellation] CancellationToken cancellationToken)
    {
        try
        {
            await foreach (var e in channel.Reader.ReadAllAsync(cancellationToken)) yield return e;
        }
        finally
        {
            lock (_subscribers) _subscribers.Remove(channel);
        }
    }

    void Emit(WebDeckEvent e)
    {
        lock (_subscribers) foreach (var channel in _subscribers) channel.Writer.TryWrite(e);
        EventRaised?.Invoke(e);
    }

    // Comandi

    /// <summary>
    /// Prepara il sito senza suonare niente: la pagina si carica, il consenso si sistema, il lettore nasce.
    /// Dopo, caricare un brano è questione di decimi di secondo.
    /// </summary>
    public Task<bool> WarmUpAsync()
    {
        Dispatcher.VerifyAccess();
        return EnsureSiteAsync();
    }

    /// <summary>
    /// Carica un brano. Con <paramref name="autoplay"/> torna quando suona; senza, quando è fermo e pronto a partire subito
    /// (o, in ogni caso, quando il sito ha rifiutato o è scaduto il tempo).
    /// </summary>
    public async Task<WebDeckState> LoadAsync(string videoId, double startAt = 0, bool autoplay = true)
    {
        Dispatcher.VerifyAccess();
        _generation += 1;
        var token = _generation;
        _watchCancel?.Cancel();
        if (!WebSite.IsVideoId(videoId))
        {
            _wanted = null;
            State = WebDeckState.Failed("identificativo del video non valido");
            return State;
        }
        var start = Math.Max(0, startAt);
        // senza trattamento della pubblicità non si prepara suonando in silenzio: una pubblicità passerebbe non vista
        var cued = !autoplay && !Settings.BlockAds;
        _wanted = new Wanted { VideoId = videoId, StartAt = start, Playing = autoplay, Cued = cued };
        VideoId = videoId;
        LoudnessDb = null; AdsAnnounced = null; IsAdShowing = false;
        _seekBackDone = false;
        Timings = new WebDeckTimings();
        _loadAskedAt = WebClock.Now(); _playAskedAt = null; _lastTimeAt = null;
        Update(new WebPosition(start, 0, 0, WebClock.Now()));
        State = WebDeckState.Loading;

        // due tentativi: se la pagina si stava ricaricando il lettore non c'è (o la risposta si perde), e allora si aspetta
        // che il sito torni pronto e si ridà il comando una volta
        for (var tentativo = 1; ; tentativo++)
        {
            if (!await EnsureSiteAsync())
            {
                if (token == _generation && State == WebDeckState.Loading) State = WebDeckState.Failed("il sito non si è aperto");
                return State;
            }
            if (token != _generation) return State;
            // prima si dice ai nostri script che cosa si vuole (aperto o chiuso), poi si dà il comando al lettore
            await EvaluateAsync("return window.__deck ? window.__deck.want(token, playing, loading) : false",
                [new("token", token), new("playing", autoplay), new("loading", !cued)]);
            PushSound();
            if (token != _generation) return State;
            var answer = await PageAsync(WebPageScripts.Load, [new("id", videoId), new("start", start), new("cue", cued), new("idle", WebPresence.IdleMilliseconds)]);
            if (token != _generation) return State;
            if (answer is { } a && Bool(a, "ok") == true) break;
            _siteReady = false;
            if (tentativo >= 2)
            {
                State = WebDeckState.Failed($"il lettore della pagina non risponde ({(answer is { } r ? Str(r, "why") ?? "no" : "nessuna risposta")})");
                return State;
            }
        }
        Watch(token);
        _ = GuardAsync(token);
        return await SettledAsync(token);
    }

    /// <summary>Fermo a caricare a meno di tanti secondi dalla fine, per più di <see cref="EndStall"/> secondi: il brano è finito.</summary>
    internal const double EndSlack = 5;
    internal const double EndStall = 2.5;
    /// <summary>Fermo a caricare altrove per più di tanti secondi: il brano si richiede alla pagina dal punto dov'era, una volta.</summary>
    internal const double MidStall = 8;
    /// <summary>Quante volte un brano fermo a caricare è stato fatto finire o richiesto da capo (per le prove).</summary>
    public int StallRecoveries { get; private set; }

    /// <summary>
    /// Il brano che resta fermo a caricare mentre deve suonare. Alla fine del file la pagina a volte non dice mai «finito»
    /// e resta in attesa per sempre (il brano dopo non partiva più); a metà, o all'inizio, una richiesta dell'audio può
    /// non tornare. Dopo qualche secondo col tempo fermo: vicino alla fine il brano si fa finire, altrove lo si richiede
    /// alla pagina dal punto dov'era, una volta per caricamento.
    /// </summary>
    async Task GuardAsync(int token)
    {
        double? lastT = null;
        var since = 0.0;
        var retried = false;
        while (token == _generation && !_invalidated)
        {
            await Task.Delay(500);
            if (token != _generation || _invalidated || _wanted is not { } w) return;
            if (!w.Playing || IsAdShowing || State.Kind is not (WebDeckStateKind.Loading or WebDeckStateKind.Buffering))
            {
                lastT = null;
                continue;
            }
            var t = Position.Position;
            if (lastT is not double before || Math.Abs(t - before) > 0.05)
            {
                lastT = t;
                since = WebClock.Now();
                continue;
            }
            var stuck = WebClock.Now() - since;
            var d = Position.Duration;
            if (d > 0 && d - t < EndSlack && stuck >= EndStall)
            {
                StallRecoveries += 1;
                EndHere(token);
                return;
            }
            if (!retried && stuck >= MidStall)
            {
                retried = true;
                StallRecoveries += 1;
                lastT = null;
                await ReloadHereAsync(token, w, t);
            }
        }
    }

    /// <summary>Il brano è finito anche se la pagina non lo dice: come all'evento «ended».</summary>
    void EndHere(int token)
    {
        if (token != _generation || _wanted is not { } w) return;
        w.Playing = false;
        Run($"window.__deck && window.__deck.want({token}, false);");
        LastEndedStamp = WebClock.Now();
        Update(new WebPosition(Position.Duration, Position.Duration, 0, WebClock.Now()));
        State = WebDeckState.Ended;
    }

    /// <summary>
    /// Richiede il brano alla pagina dal punto dov'era, nello stesso caricamento: chi aspetta che parta continua ad
    /// aspettare, e gli eventi della pagina valgono come prima.
    /// </summary>
    async Task ReloadHereAsync(int token, Wanted w, double at)
    {
        await EvaluateAsync("return window.__deck ? window.__deck.want(token, playing, loading) : false",
            [new("token", token), new("playing", true), new("loading", true)]);
        if (token != _generation || !w.Playing) return;
        w.StartAt = at;
        _seekBackDone = false;
        await PageAsync(WebPageScripts.Load, [new("id", w.VideoId), new("start", at), new("cue", false), new("idle", WebPresence.IdleMilliseconds)]);
    }

    public void Play()
    {
        Dispatcher.VerifyAccess();
        if (_wanted is not { } w) return;
        if (State == WebDeckState.Ended)
        {
            // finito: si riparte dall'inizio
            _ = LoadAsync(w.VideoId, 0, autoplay: true);
            return;
        }
        if (State.IsBlocked) return;
        w.Playing = true;
        _playAskedAt = WebClock.Now();
        _lastTick = WebClock.Now();
        var token = _generation;
        Run($"window.__deck && window.__deck.want({token}, true); window.__sound && window.__sound.wake();");
        _ = PlayPageAsync(token);
    }

    async Task PlayPageAsync(int token)
    {
        await Task.Yield();
        // nel frattempo può essere arrivato un altro comando: vale l'ultimo
        if (token != _generation || _wanted?.Playing != true) return;
        await PageAsync(WebPageScripts.Play, [new("idle", WebPresence.IdleMilliseconds)]);
    }

    public void Pause()
    {
        Dispatcher.VerifyAccess();
        if (_wanted is not { } w) return;
        w.Playing = false;
        var token = _generation;
        Run($"window.__deck && window.__deck.want({token}, false);");
        _ = PausePageAsync(token);
        var k = State.Kind;
        if (k is WebDeckStateKind.Playing or WebDeckStateKind.Buffering or WebDeckStateKind.AdPlaying or WebDeckStateKind.Loading)
            Update(new WebPosition(Position.PositionAt(), Position.Duration, 0, WebClock.Now(), Position.BufferedAhead));
        if (k is WebDeckStateKind.Playing or WebDeckStateKind.Buffering) State = WebDeckState.Paused;
    }

    async Task PausePageAsync(int token)
    {
        await Task.Yield();
        if (token != _generation || _wanted?.Playing != false) return;
        await PageAsync(WebPageScripts.Pause);
    }

    public void Seek(double seconds)
    {
        Dispatcher.VerifyAccess();
        if (_wanted is null) return;
        var target = Math.Max(0, Position.Duration > 0 ? Math.Min(seconds, Math.Max(0, Position.Duration - 0.25)) : seconds);
        Update(new WebPosition(target, Position.Duration, 0, WebClock.Now(), 0));
        if (State == WebDeckState.Ended)
        {
            // dopo la fine il lettore non ha più il brano pronto: lo si ricarica fermo a quel punto
            _ = LoadAsync(_wanted.VideoId, target, autoplay: false);
            return;
        }
        _ = SeekPageAsync(_generation, target);
    }

    async Task SeekPageAsync(int token, double target)
    {
        await Task.Yield();
        if (token != _generation) return;
        var answer = await PageAsync(WebPageScripts.Seek, [new("seconds", target)]);
        if (!(answer is { } a && Bool(a, "ok") == true)) Run($"window.__deck && window.__deck.seek({WebScripts.Number(target)});");
    }

    /// <summary>
    /// Il guadagno della dissolvenza. Con <paramref name="rampSeconds"/> ci arriva seguendo la curva; il tempo della
    /// dissolvenza corre solo mentre la piastra deve suonare, così una pausa la ferma dov'è.
    /// </summary>
    public void SetGain(double gain, double rampSeconds = 0, FadeCurve curve = FadeCurve.Linear)
    {
        Dispatcher.VerifyAccess();
        var target = Math.Min(1, Math.Max(0, gain));
        if (rampSeconds <= 0)
        {
            _ramp = null;
            Gain = target;
            PushFade();
            return;
        }
        _ramp = new GainRamp(Gain, target, rampSeconds, curve);
        StartTicker();
    }

    public void SetVolume(double volume)
    {
        Dispatcher.VerifyAccess();
        Volume = Math.Min(1, Math.Max(0, volume));
        PushOutput();
    }

    public void SetMuted(bool muted)
    {
        Dispatcher.VerifyAccess();
        IsMuted = muted;
        PushOutput();
    }

    /// <summary>I parametri del suono, in un messaggio solo.</summary>
    public void SetSound(WebSoundSettings settings)
    {
        Dispatcher.VerifyAccess();
        Sound = settings;
        Run($"window.__sound && window.__sound.apply({WebScripts.Literal(settings.Message.Json())});");
    }

    /// <summary>Ferma tutto. Dopo, niente suona finché non si carica di nuovo.</summary>
    public void Stop()
    {
        Dispatcher.VerifyAccess();
        if (_invalidated) return;
        _generation += 1;
        _watchCancel?.Cancel();
        _wanted = null;
        _ramp = null;
        var token = _generation;
        Run($"window.__deck && window.__deck.want({token}, false, false);");
        _ = StopPageAsync(token);
        // come pauseAllMediaPlayback di WebKit: ogni elemento della pagina si ferma
        Run("document.querySelectorAll('video, audio').forEach(function (m) { try { m.pause(); } catch (e) {} });");
        IsAdShowing = false;
        Update(WebPosition.Zero);
        State = WebDeckState.Idle;
    }

    async Task StopPageAsync(int token)
    {
        await Task.Yield();
        // se intanto è partito un altro caricamento, fermare il lettore fermerebbe quello
        if (token != _generation) return;
        await PageAsync(WebPageScripts.Stop);
    }

    /// <summary>La ricerca del sito, fatta dalla pagina di questa piastra: torna il JSON com'è.</summary>
    public async Task<string> SearchJsonAsync(string query, string? searchParams, CancellationToken cancellationToken = default)
    {
        Dispatcher.VerifyAccess();
        return await AskSiteAsync(WebPageScripts.Search, [new("query", query), new("params", searchParams ?? "")], cancellationToken);
    }

    /// <summary>Una pagina della libreria di chi ha fatto l'accesso, chiesta dalla pagina di questa piastra: torna il JSON com'è.</summary>
    public async Task<string> BrowseJsonAsync(string? browseId, string? continuation, CancellationToken cancellationToken = default)
    {
        Dispatcher.VerifyAccess();
        return await AskSiteAsync(WebPageScripts.Browse, [new("browseId", browseId ?? ""), new("continuation", continuation ?? "")], cancellationToken);
    }

    async Task<string> AskSiteAsync(string body, KeyValuePair<string, object?>[] arguments, CancellationToken cancellationToken)
    {
        if (!await EnsureSiteAsync())
        {
            if (State.Reason is { } reason) throw WebSearchException.BlockedBy(reason);
            throw WebSearchException.SiteNotReady();
        }
        cancellationToken.ThrowIfCancellationRequested();
        if (await PageAsync(body, arguments, awaits: true) is not { } answer) throw WebSearchException.SiteNotReady();
        var status = Int(answer, "status") ?? 0;
        if (status != 200 || Str(answer, "body") is not { } text)
        {
            if (status == 0) _siteReady = false;
            throw WebSearchException.HttpStatus(status);
        }
        return text;
    }

    /// <summary>Lo stato visto dalla pagina, per le prove e per capire: elemento, volume vero, quello che si vuole.</summary>
    public async Task<JsonElement?> DiagnosticsAsync()
    {
        Dispatcher.VerifyAccess();
        return ParseObject(await EvaluateStringAsync("return window.__deck ? JSON.stringify(window.__deck.status()) : '{}'"));
    }

    /// <summary>Chiede i livelli al grafo (solo con la strada <see cref="WebSoundPath.Graph"/>).</summary>
    public async Task<WebLevels> RefreshLevelsAsync()
    {
        Dispatcher.VerifyAccess();
        if (Settings.SoundPath != WebSoundPath.Graph ||
            ParseObject(await EvaluateStringAsync("return window.__sound ? JSON.stringify(window.__sound.levels()) : '{}'")) is not { } o ||
            Bool(o, "available") != true)
        {
            Levels = WebLevels.None;
            return Levels;
        }
        var spectrum = o.TryGetProperty("spectrum", out var s) && s.ValueKind == JsonValueKind.Array
            ? s.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.Number).Select(x => x.GetDouble()).ToList()
            : [];
        Levels = new WebLevels
        {
            Available = true, Rms = Double(o, "rms") ?? 0, Peak = Double(o, "peak") ?? 0, Spectrum = spectrum,
            ReductionDb = Double(o, "reduction") ?? 0,
        };
        Emit(new WebDeckEvent.LevelsChanged(Levels));
        return Levels;
    }

    /// <summary>Ricarica la pagina del sito (il motore lo fa quando cambia l'account).</summary>
    internal void ReloadSite() => Navigate(WebSite.Home);

    // Il sito

    string? CurrentHost => CurrentUri?.Host;

    Uri? CurrentUri
    {
        get
        {
            try { return Uri.TryCreate(View.Source, UriKind.Absolute, out var url) ? url : null; }
            catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { return null; }
        }
    }

    void Navigate(Uri url)
    {
        if (_invalidated) return;
        try { View.Navigate(url.AbsoluteUri); }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException or ArgumentException) { }
    }

    /// <summary>Porta la vista sulla pagina del sito col lettore pronto. Chi arriva mentre è già in corso aspetta lo stesso giro.</summary>
    async Task<bool> EnsureSiteAsync()
    {
        if (_siteReady && CurrentHost == WebSite.Host) return true;
        if (_siteTask is { } running) return await running;
        _siteCancel?.Cancel();
        var cancel = new CancellationTokenSource();
        _siteCancel = cancel;
        var task = SiteRoundAsync(cancel.Token);
        _siteTask = task;
        var ok = await task;
        if (_siteTask == task) _siteTask = null;
        return ok;
    }

    async Task<bool> SiteRoundAsync(CancellationToken cancel)
    {
        await Task.Yield();
        _consentRounds = 0;
        var mustLoad = true;
        if (CurrentHost == WebSite.Host)
        {
            // già sul sito: se sta ancora caricando si aspetta, se è pronto non si ricarica
            if (_loading) mustLoad = false;
            else if (await PageInfoAsync() is { Ready: true, Api: true } info)
            {
                _siteReady = true;
                NoteSignedIn(info.LoggedIn);
                return true;
            }
        }
        if (mustLoad) Navigate(WebSite.Home);
        var deadline = WebClock.Now() + Settings.LoadTimeout;
        while (WebClock.Now() < deadline)
        {
            if (cancel.IsCancellationRequested || _invalidated) return false;
            if (State.IsBlocked) return false;
            if (CurrentHost == WebSite.Host && await PageInfoAsync() is { Ready: true, Api: true } info)
            {
                _siteReady = true;
                NoteSignedIn(info.LoggedIn);
                return true;
            }
            await Task.Delay(80);
        }
        State = WebDeckState.Failed("il sito non ha risposto in tempo");
        return false;
    }

    void NoteSignedIn(bool? value)
    {
        if (value is not bool v || v == IsSignedIn) return;
        IsSignedIn = v;
        Emit(new WebDeckEvent.SignedIn(v));
    }

    internal async Task<WebPageInfo?> PageInfoAsync()
    {
        if (await PageAsync(WebPageScripts.Info) is not { } o) return null;
        try { return o.Deserialize<WebPageInfo>(Json.Options); }
        catch (JsonException) { return null; }
    }

    /// <summary>Dopo un caricamento: si chiede alla pagina, a intervalli, se il sito lascia suonare quel video e quanto è forte.</summary>
    void Watch(int token)
    {
        _watchCancel?.Cancel();
        var cancel = new CancellationTokenSource();
        _watchCancel = cancel;
        _ = WatchAsync(token, cancel.Token);
    }

    async Task WatchAsync(int token, CancellationToken cancel)
    {
        for (var attempt = 0; attempt < 48; attempt++)
        {
            if (cancel.IsCancellationRequested || token != _generation || _wanted is not { } w) return;
            if (await PageInfoAsync() is { } info && token == _generation)
            {
                NoteSignedIn(info.LoggedIn);
                if (info.SpeaksOf(w.VideoId))
                {
                    if (info.Block is { } block)
                    {
                        Refuse(block);
                        return;
                    }
                    if (info.Status == "OK")
                    {
                        AdsAnnounced = info.AdsAnnounced;
                        if (info.LoudnessDb is double db && LoudnessDb != db)
                        {
                            LoudnessDb = db;
                            Emit(new WebDeckEvent.Loudness(-14 + db));
                        }
                        // messo in attesa senza caricare l'audio: è pronto appena il sito dice di sì
                        if (w.Cued && !w.Playing && State == WebDeckState.Loading) State = WebDeckState.Paused;
                        return;
                    }
                }
            }
            try { await Task.Delay(attempt < 12 ? 150 : 400, cancel); }
            catch (OperationCanceledException) { return; }
        }
    }

    /// <summary>Il sito ha detto di no: ci si ferma, si chiude l'audio e non si riprova.</summary>
    void Refuse(WebBlockReason reason)
    {
        if (_wanted is { } w) w.Playing = false;
        Run($"window.__deck && window.__deck.want({_generation}, false);");
        State = WebDeckState.Blocked(reason);
    }

    /// <summary>Aspetta che il caricamento arrivi dove deve: a suonare, o fermo e pronto, o rifiutato.</summary>
    async Task<WebDeckState> SettledAsync(int token)
    {
        var deadline = WebClock.Now() + Settings.LoadTimeout;
        while (token == _generation && WebClock.Now() < deadline)
        {
            if (HasArrived) return State;
            await Task.Delay(10);
        }
        if (token == _generation && !HasArrived)
        {
            // nel diario deve restare perché: senza, «non partito» non si può capire dopo
            var come = await PercheNonParteAsync();
            if (token == _generation && !HasArrived) State = WebDeckState.Failed($"il brano non è partito in tempo ({come})");
        }
        return State;
    }

    /// <summary>Quello che si sa di un caricamento che non arriva: lo stato qui, l'ultimo tempo e cosa dice la pagina.</summary>
    async Task<string> PercheNonParteAsync()
    {
        var qui = $"stato {State.Kind}, t {Position.Position:0.0}, ultimo tempo {(_lastTimeAt is double a ? $"{WebClock.Now() - a:0.0} s fa" : "mai")}";
        try
        {
            if (await DiagnosticsAsync().WaitAsync(TimeSpan.FromSeconds(2)) is not { } s) return qui + ", pagina muta";
            string Campo(string nome) => s.TryGetProperty(nome, out var v) ? v.ToString() : "?";
            return $"{qui}, pagina: element {Campo("element")} token {Campo("token")}/{_generation} playing {Campo("playing")} paused {Campo("paused")} " +
                   $"t {Campo("t")} ready {Campo("ready")} ahead {Campo("ahead")} ad {Campo("ad")} visibility {Campo("visibility")}";
        }
        catch (Exception e) { return $"{qui}, pagina: {e.GetType().Name}"; }
    }

    bool HasArrived
    {
        get
        {
            if (_wanted is not { } w) return true;
            return State.Kind switch
            {
                WebDeckStateKind.Playing or WebDeckStateKind.AdPlaying => w.Playing,
                WebDeckStateKind.Paused => !w.Playing,
                WebDeckStateKind.Loading or WebDeckStateKind.Buffering => false,
                _ => true,
            };
        }
    }

    // Il suono

    void PushSound()
    {
        PushOutput();
        PushFade();
        SetSound(Sound);
    }

    void PushFade() => Run($"window.__sound && window.__sound.fade({WebScripts.Number(Gain)});");

    void PushOutput()
    {
        var quiet = Settings.Silent ? SilentScale : 1;
        Run($"window.__sound && window.__sound.output({WebScripts.Number(Volume)}, {(IsMuted ? "true" : "false")}, {WebScripts.Number(quiet)});");
    }

    void StartTicker()
    {
        _lastTick = WebClock.Now();
        if (_tickerRunning) return;
        _tickerRunning = true;
        _ = TickLoopAsync();
    }

    /// <summary>Sessanta volte al secondo, dal nativo: i timer di una pagina nascosta vanno a un paio di colpi al secondo.</summary>
    async Task TickLoopAsync()
    {
        using var timer = new PeriodicTimer(TimeSpan.FromMilliseconds(1000.0 / 60));
        try
        {
            while (!_invalidated && await timer.WaitForNextTickAsync())
                if (!Tick()) break;
        }
        finally { _tickerRunning = false; }
    }

    bool Tick()
    {
        var now = WebClock.Now();
        var dt = now - _lastTick;
        _lastTick = now;
        if (_ramp is not { } r) return false;
        // la dissolvenza cammina solo mentre la piastra deve suonare
        if (_wanted?.Playing != true) return true;
        Gain = r.Advance(dt);
        _ramp = r.IsDone ? null : r;
        PushFade();
        return true;
    }

    // JavaScript (tutto nel mondo della pagina: vedi WebScripts)

    /// <summary>Senza aspettare risposta.</summary>
    void Run(string script)
    {
        if (_invalidated) return;
        try { Observe(View.ExecuteScriptAsync(script + " void 0;")); }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
    }

    static async void Observe(Task task)
    {
        try { await task; }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException or OperationCanceledException) { }
    }

    /// <summary>
    /// Un corpo di funzione con i suoi argomenti, nel mondo della pagina: torna il risultato in JSON, o <c>null</c> se non c'è.
    /// Interno: lo usano anche le prove e lo strumento della Fase 0 per leggere la pagina.
    /// </summary>
    internal async Task<string?> EvaluateAsync(string body, KeyValuePair<string, object?>[]? arguments = null)
    {
        if (_invalidated) return null;
        // con un limite: un comando dato mentre la pagina si ricarica può non rispondere mai, e chi aspettava (il
        // caricamento di un brano) restava appeso per sempre, col tasto play che girava
        try { return await View.ExecuteScriptAsync(WebScripts.Call(body, arguments)).WaitAsync(ScriptTimeout); }
        catch (TimeoutException) { return null; }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException or ArgumentException) { return null; }
    }

    /// <summary>Quanto si aspetta la risposta di un comando JavaScript che non aspetta promesse (quelli tornano subito).</summary>
    static readonly TimeSpan ScriptTimeout = TimeSpan.FromSeconds(10);

    /// <summary>Come <see cref="EvaluateAsync"/>, per i corpi che tornano una stringa: la stringa, già tolta dal JSON.</summary>
    async Task<string?> EvaluateStringAsync(string body, KeyValuePair<string, object?>[]? arguments = null) =>
        DecodeString(await EvaluateAsync(body, arguments));

    /// <summary>
    /// Nel mondo della pagina: la risposta è sempre un oggetto JSON (i corpi tornano <c>JSON.stringify(...)</c>).
    /// I corpi con <c>await</c> rispondono con un messaggio, perché <c>ExecuteScriptAsync</c> non aspetta le promesse.
    /// </summary>
    async Task<JsonElement?> PageAsync(string body, KeyValuePair<string, object?>[]? arguments = null, bool awaits = false)
    {
        if (!awaits) return ParseObject(await EvaluateStringAsync(body, arguments));
        if (_invalidated) return null;
        // i corpi tornano JSON.stringify(...): la risposta è una stringa JSON che contiene l'oggetto
        return ParseObject(DecodeString(await _replies.RunAsync(View, body, arguments, ReplyTimeout)));
    }

    void FailReplies() => _replies.FailAll();

    internal static string? DecodeString(string? json)
    {
        if (json is null) return null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            return doc.RootElement.ValueKind == JsonValueKind.String ? doc.RootElement.GetString() : null;
        }
        catch (JsonException) { return null; }
    }

    internal static JsonElement? ParseObject(string? text)
    {
        if (text is null) return null;
        try
        {
            using var doc = JsonDocument.Parse(text);
            return doc.RootElement.ValueKind == JsonValueKind.Object ? doc.RootElement.Clone() : null;
        }
        catch (JsonException) { return null; }
    }

    static bool? Bool(JsonElement o, string key) =>
        o.TryGetProperty(key, out var v) ? v.ValueKind switch { JsonValueKind.True => true, JsonValueKind.False => false, _ => null } : null;

    static double? Double(JsonElement o, string key) =>
        o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;

    static int? Int(JsonElement o, string key) =>
        o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetInt32(out var n) ? n : null;

    static string? Str(JsonElement o, string key) =>
        o.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    // Messaggi dalla pagina

    void Update(WebPosition position)
    {
        Position = position;
        Emit(new WebDeckEvent.PositionChanged(position));
    }

    void OnWebMessage(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        // il ponte c'è in ogni pagina della vista: valgono solo i messaggi del sito e della pagina del consenso
        if (!WebSite.IsDeckPage(e.Source)) return;
        string? text;
        try { text = e.TryGetWebMessageAsString(); }
        catch (ArgumentException) { return; }
        if (text is null || ParseObject(text) is not { } m || Str(m, "type") is not { } type) return;
        if (_replies.Handle(m, WebSite.HttpsHost(e.Source))) return;
        Receive(type, m);
    }

    internal void Receive(string type, JsonElement m)
    {
        var token = Int(m, "token");
        switch (type)
        {
            case "consent":
                _consentRounds += 1;
                // rifiutato, eppure la pagina del consenso torna: non c'è modo onesto di andare avanti
                if (Str(m, "how") is null || _consentRounds > 2) State = WebDeckState.Blocked(new WebBlockReason(WebBlockKind.ConsentLoop));
                break;
            case "element":
                PushSound();
                if (_wanted is { } w && token is null) Run($"window.__deck && window.__deck.want({_generation}, {(w.Playing ? "true" : "false")});");
                break;
            case "ad":
                if (token != _generation) return;
                var showing = Bool(m, "showing") ?? false;
                if (showing != IsAdShowing) { IsAdShowing = showing; Emit(new WebDeckEvent.Ad(showing)); }
                break;
            case "time":
                if (token != _generation || _wanted is null) return;
                Time(m);
                break;
            case "state":
                if (token != _generation || _wanted is not { } wanted || Str(m, "state") is not { } name) return;
                Changed(name, wanted, Double(m, "at"));
                break;
            case "remote":
                // niente controllo del brano: il comando è per l'app, qualunque cosa abbia dentro la piastra
                if (Str(m, "what") is { Length: > 0 and <= 40 } what) Emit(new WebDeckEvent.Remote(what));
                break;
            case "error":
                if (token != _generation || _wanted is not { } current) return;
                if (State.IsBlocked) return;
                _ = ExplainErrorAsync(current, Int(m, "code") ?? 0, _generation);
                break;
        }
    }

    async Task ExplainErrorAsync(Wanted w, int code, int generation)
    {
        // un errore dell'elemento può essere solo l'effetto di un rifiuto del sito: prima si chiede il perché
        var info = await PageInfoAsync();
        if (generation != _generation || State.IsBlocked) return;
        if (info is not null && info.SpeaksOf(w.VideoId) && info.Block is { } block) Refuse(block);
        else State = WebDeckState.Failed($"errore dell'elemento (codice {code})");
    }

    void Time(JsonElement m)
    {
        if (_wanted is not { } w) return;
        // durante una pubblicità tempo e durata sono i suoi, non quelli del brano
        if (Bool(m, "ad") == true) return;
        var t = Double(m, "t") ?? 0;
        var d = Double(m, "d") ?? 0;
        var paused = Bool(m, "paused") ?? true;
        var ready = Int(m, "ready") ?? 0;
        var why = Str(m, "why") ?? "";
        var moving = !paused && ready >= 3 && why != "seeking" && w.Playing;
        // la domanda del sito può essere fissata a metà brano e controllata allora: mentre suona, ogni dieci secondi la
        // pagina riceve la presenza (come sul Mac; senza, su Windows dopo 40 minuti ogni brano si fermava da solo)
        if (moving && WebClock.Now() - _presenceAt > 10)
        {
            _presenceAt = WebClock.Now();
            _ = PageAsync(WebPageScripts.NotePresence, [new("idle", WebPresence.IdleMilliseconds)]);
        }
        var prima = Position.Position;
        _lastTimeAt = WebClock.Now();
        Update(new WebPosition(t, d, moving ? Double(m, "rate") ?? 1 : 0, WebPosition.Stamp(Double(m, "at")), Double(m, "ahead") ?? 0));
        // il tempo che corre è la prova che suona. Se l'evento «playing» della pagina va perso, o uno «stalled» lascia
        // lo stato in attesa mentre l'elemento va avanti, la piastra restava «in caricamento» con la musica che si
        // sentiva: nella barra la rotellina al posto del play, il tempo fermo a 0:00, e dopo 25 secondi «non partito»
        if (moving && !IsAdShowing && State.Kind is WebDeckStateKind.Loading or WebDeckStateKind.Buffering && t > prima + 0.2 && t - prima < 3)
            Changed("playing", w, Double(m, "at"));
        // col grafo, a ogni aggiornamento si chiedono anche i livelli: qualche volta al secondo, come la posizione
        if (moving && Settings.SoundPath == WebSoundPath.Graph) _ = RefreshLevelsAsync();
        // una piastra che si prepara: quando è ferma coi dati pronti la si riporta al punto giusto ed è pronta
        if (!w.Playing && !w.Cued && State == WebDeckState.Loading && paused && ready >= 3)
        {
            if (Math.Abs(t - w.StartAt) > 0.03 && !_seekBackDone)
            {
                _seekBackDone = true;
                _ = PageAsync(WebPageScripts.Seek, [new("seconds", w.StartAt)]);
            }
            else if (why != "seeking")
            {
                State = WebDeckState.Paused;
            }
        }
    }

    void Changed(string name, Wanted w, double? at)
    {
        if (State.IsBlocked) return;
        switch (name)
        {
            case "playing":
                var stamp = WebPosition.Stamp(at);
                if (Timings.LoadToFirstAudio is null && _loadAskedAt is double asked) Timings.LoadToFirstAudio = Math.Max(0, stamp - asked);
                if (_playAskedAt is double play) { Timings.PlayToAudio = Math.Max(0, stamp - play); _playAskedAt = null; }
                if (State != WebDeckState.Playing) LastPlayingStamp = stamp;
                State = WebDeckState.Playing;
                break;
            case "ad":
                State = WebDeckState.AdPlaying;
                break;
            case "paused":
                // mentre si prepara, la pausa è la nostra: «pronta» lo dice il tempo, quando ci sono i dati
                if (State == WebDeckState.Loading && !w.Playing) return;
                State = WebDeckState.Paused;
                // il sito ha fermato da sé: forse sta chiedendo se c'è ancora qualcuno
                if (w.Playing)
                {
                    System.Diagnostics.Trace.WriteLine($"la pagina della piastra {Name} si è fermata da sola mentre doveva suonare");
                    _ = CheckIdlePromptAsync();
                }
                break;
            case "buffering":
                if (w.Playing && State != WebDeckState.AdPlaying) State = WebDeckState.Buffering;
                break;
            case "ended":
                if (_wanted is { } now) now.Playing = false;
                LastEndedStamp = WebPosition.Stamp(at);
                Update(new WebPosition(Position.Duration, Position.Duration, 0, WebClock.Now()));
                State = WebDeckState.Ended;
                break;
        }
    }

    async Task CheckIdlePromptAsync()
    {
        if (await PageInfoAsync() is not { YouThere: true } || State != WebDeckState.Paused) return;
        // Su Windows si prova a rispondere alla domanda, come farebbe una persona: la musica continua. Se il sito non
        // riprende, si resta come prima (bloccata, e chi preme play riparte dal punto dov'era).
        if (await ConfirmIdlePromptAsync()) return;
        State = WebDeckState.Blocked(new WebBlockReason(WebBlockKind.IdleCheck));
    }

    /// <summary>Preme il pulsante della domanda e fa ripartire il brano; vero se dopo qualche istante suona di nuovo.</summary>
    async Task<bool> ConfirmIdlePromptAsync()
    {
        var token = _generation;
        try
        {
            if (await PageAsync(WebPageScripts.ConfirmYouThere) is not { } answer || Bool(answer, "ok") != true) return false;
            await PageAsync(WebPageScripts.Play, [new("idle", WebPresence.IdleMilliseconds)]);
            for (var i = 0; i < 20; i++)
            {
                await Task.Delay(250);
                // un altro brano o la chiusura: non è più affar nostro
                if (_invalidated || token != _generation || _wanted is not { Playing: true }) return true;
                if (State == WebDeckState.Playing) return true;
            }
        }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        return false;
    }

    // Dove va la pagina

    static bool Allowed(string host) =>
        host == WebSite.Host || host.EndsWith(".youtube.com", StringComparison.Ordinal) || host == "youtube.com" ||
        host.EndsWith(".google.com", StringComparison.Ordinal) || host == "google.com";

    void OnNavigationStarting(object? sender, CoreWebView2NavigationStartingEventArgs e)
    {
        // la pagina principale resta sul sito e sui suoi indirizzi di servizio; le cornici interne sono affare suo
        if (Uri.TryCreate(e.Uri, UriKind.Absolute, out var url) && url.Scheme is "http" or "https" && !Allowed(url.Host))
        {
            e.Cancel = true;
            return;
        }
        _loading = true;
        // una pagina nuova: le risposte che la pagina di prima doveva dare non arriveranno
        FailReplies();
    }

    void OnNavigationCompleted(object? sender, CoreWebView2NavigationCompletedEventArgs e)
    {
        _loading = false;
        if (e.IsSuccess || e.HttpStatusCode != 0)
        {
            Landed();
            return;
        }
        // una navigazione annullata da noi o superata da un'altra non è un errore
        if (e.WebErrorStatus is CoreWebView2WebErrorStatus.OperationCanceled) return;
        _siteReady = false;
        if (_wanted is not null || _siteTask is not null) State = WebDeckState.Failed($"la pagina non si è caricata: {e.WebErrorStatus}");
    }

    /// <summary>Dove si trova la vista dopo una navigazione: sul sito va bene, il resto è un muro.</summary>
    void Landed()
    {
        if (CurrentUri is not { } url || url.Scheme is not ("http" or "https")) return;
        var host = url.Host;
        if (host == WebSite.Host || host.StartsWith("consent.", StringComparison.Ordinal)) return;
        _siteReady = false;
        if (host.EndsWith("google.com", StringComparison.Ordinal) && url.AbsolutePath.StartsWith("/sorry", StringComparison.Ordinal))
        {
            // la pagina che chiede di dimostrare di non essere un programma: non la si tocca
            State = WebDeckState.Blocked(new WebBlockReason(WebBlockKind.BotCheck));
        }
        else if (host is "accounts.google.com" or "accounts.youtube.com")
        {
            State = WebDeckState.Blocked(new WebBlockReason(WebBlockKind.SignInRequired));
        }
    }

    void OnProcessFailed(object? sender, CoreWebView2ProcessFailedEventArgs e)
    {
        switch (e.ProcessFailedKind)
        {
            case CoreWebView2ProcessFailedKind.BrowserProcessExited:
                // senza il processo del browser le viste non tornano: il motore va rifatto da capo
                _siteReady = false;
                _wanted = null;
                State = WebDeckState.Failed("il processo del browser si è chiuso");
                break;
            case CoreWebView2ProcessFailedKind.RenderProcessExited:
            case CoreWebView2ProcessFailedKind.RenderProcessUnresponsive:
                Recover();
                break;
        }
    }

    void Recover()
    {
        _siteReady = false;
        _siteCancel?.Cancel();
        _siteTask = null;
        FailReplies();
        var now = WebClock.Now();
        _crashTimes = _crashTimes.Where(t => now - t < 60).Append(now).ToList();
        if (_wanted is not { } w)
        {
            State = WebDeckState.Idle;
            return;
        }
        // due volte in un minuto: non è un caso, ci si ferma
        if (_crashTimes.Count > 2)
        {
            _wanted = null;
            State = WebDeckState.Failed("il processo della pagina continua a chiudersi");
            return;
        }
        Recoveries += 1;
        var at = Position.PositionAt();
        _ = LoadAsync(w.VideoId, at, w.Playing);
    }
}
