// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/AudioEngine.swift, rifatto attorno a un mixer solo.
using System.ComponentModel;
using System.Threading.Channels;
using PlayerDSP;

namespace PlayerAudio;

/// <summary>
/// Il lettore: suona file locali e file remoti scaricati a pezzi, e fa passare l'audio dalla catena di PlayerDSP.
///
/// Come è fatto. Due deck, ognuno con la sua sorgente decodificata in stereo alla frequenza del motore e la sua catena
/// (guadagno di normalizzazione, dissolvenza, equalizzatore, limitatore). Il mixer (<see cref="EngineRenderer"/>) li
/// somma in una sola chiamata verso una sola uscita: i passaggi cadono sul campione, e fra due brani attaccati la memoria
/// di equalizzatore e limitatore passa sempre di mano.
///
/// Il compromesso, lo stesso del Mac: durante una dissolvenza ogni limitatore vede solo il suo deck. Per non far uscire
/// la somma dal tetto ognuno si tiene sotto la sua parte (a metà dissolvenza 3 dB di margine in più per deck).
///
/// Thread: tutti i comandi si possono chiamare da qualunque thread. Gli eventi e i cambi di proprietà arrivano sul
/// <see cref="SynchronizationContext"/> dato al costruttore (quello dell'interfaccia: è la scelta giusta per l'app).
/// Senza, arrivano sul thread che li ha prodotti (il battito del motore, o chi ha chiamato il comando), uno alla volta e
/// in ordine: mai dal thread audio e mai coi lucchetti dello stato presi, ma dentro quello che tiene l'ordine delle
/// consegne. Dentro un avviso si può chiamare il motore (anche <see cref="PrepareNext"/>); non si deve aspettare un
/// altro thread che a sua volta chiama il motore.
/// </summary>
public sealed class AudioEngine : IDisposable, INotifyPropertyChanged
{
    private static readonly HttpClient SharedHttp = new();

    private readonly Lock gate = new();
    private readonly Lock dispatchGate = new();
    private readonly EngineRenderer renderer;
    private readonly IAudioOutput output;
    private readonly HttpClient http;
    private readonly IOutputDeviceProvider deviceProvider;
    private readonly SynchronizationContext? eventContext;
    private readonly Channel<AudioEngineEvent> events =
        Channel.CreateBounded<AudioEngineEvent>(new BoundedChannelOptions(64) { FullMode = BoundedChannelFullMode.DropOldest });
    private List<AudioEngineEvent> pendingEvents = [];
    private HashSet<string> pendingProperties = [];
    private List<IDisposable> trash = [];

    // Stato da osservare
    private EngineState state = EngineState.Idle;
    private double position;
    private double duration;
    private IReadOnlyList<TimeRange> bufferedRanges = [];
    private Levels levels = Levels.Silent;
    private IReadOnlyList<float> spectrum = [];
    private EngineItem? currentItem;
    private EngineItem? preparedItem;
    private IReadOnlyList<OutputDevice> outputDevices = [];
    private double outputLatency;

    private AudioSettings storedSettings;
    private float storedVolume = 1;
    private bool storedMuted;
    private bool storedMetering;
    private string? storedDeviceUid;

    // Dentro
    private sealed record Overlap(TransitionPlan Plan, int OutgoingIndex, EngineItem OutgoingItem);

    private int activeIndex;
    private int epoch;
    private bool wantsToPlay;
    private Overlap? overlap;
    private bool askedNext;
    private bool pendingAdvance;
    private (bool Has, EngineItem? Item) queuedPrepare;
    private int prepareGeneration;
    private readonly Dictionary<string, TrackAnalysis> analyses = [];
    private readonly Dictionary<string, (double Lufs, double? Peak)> albumLoudness = [];
    /// <summary>Gli album il cui volume è stato dato a mano: la stima dalle misure non lo sostituisce.</summary>
    private readonly HashSet<string> manualAlbums = [];
    private string? deviceKey;
    private double? pendingSeek;
    /// <summary>L'attesa della rete in corso: l'ultimo segno di progresso visto e quanto si è aspettato da allora.</summary>
    private (EngineStateKind State, double Mark, double Waited, DateTime Last)? waiting;
    /// <summary>Il brano è finito e si aspetta il seguito che sta caricando: se il seguito non si apre, è una fine.</summary>
    private bool endedWaitingForNext;
    private MeterState? meters;
    private DateTime lastMeterUpdate = DateTime.UtcNow;
    private bool outputPlaying;
    /// <summary>Il ritardo dell'uscita in campioni, letto fuori dal lucchetto della resa (l'uscita ha il suo).</summary>
    private long latencyFrames;
    private DateTime lastAudible = DateTime.UtcNow;
    private bool disposed;

    private readonly SemaphoreSlim wake = new(0);
    private readonly CancellationTokenSource tickerCancel = new();

    private Deck[] Decks => renderer.Decks;
    private Deck Active => Decks[activeIndex];
    private Deck Other => Decks[1 - activeIndex];
    private int Rate => renderer.SampleRate;

    /// <summary>Quanto dura la salita quando un'entrata si chiude prima del tempo (salto, uscente fermo).</summary>
    internal const double FadeInRelease = 0.15;

    /// <param name="settings">Le impostazioni salvate.</param>
    /// <param name="analyzer">Chi misura il volume e ricorda le misure.</param>
    /// <param name="output">L'uscita: di serie WASAPI su Windows, altrove un'uscita muta che va col tempo vero.</param>
    /// <param name="httpClient">Il client per i file remoti.</param>
    /// <param name="devices">Chi elenca le uscite audio.</param>
    /// <param name="eventContext">Dove consegnare eventi e cambi di proprietà; <c>null</c>: sul thread del motore.</param>
    public AudioEngine(AudioSettings? settings = null, LoudnessAnalyzer? analyzer = null, IAudioOutput? output = null,
                       HttpClient? httpClient = null, IOutputDeviceProvider? devices = null, SynchronizationContext? eventContext = null)
        : this(settings, analyzer, output, httpClient, devices, eventContext, autoTick: true)
    {
    }

    internal AudioEngine(AudioSettings? settings, LoudnessAnalyzer? analyzer, IAudioOutput? output, HttpClient? httpClient,
                         IOutputDeviceProvider? devices, SynchronizationContext? eventContext, bool autoTick)
    {
        storedSettings = settings ?? new AudioSettings();
        http = httpClient ?? SharedHttp;
        Analyzer = analyzer ?? new LoudnessAnalyzer(httpClient: http);
        this.output = output ?? DefaultOutput();
        this.eventContext = eventContext;
        renderer = new EngineRenderer(this.output.SampleRate) { WaitForSources = this.output.WaitsForSources, Signal = Wake };
        foreach (var deck in Decks)
        {
            deck.Chain.SetEQ(storedSettings.Eq);
            deck.Chain.IsLimiterEnabled = storedSettings.LimiterEnabled;
            deck.Chain.IsMono = storedSettings.Mono;
        }
        this.output.Init(renderer);
        this.output.Stopped += OutputStopped;
        deviceProvider = devices ?? OutputDeviceCatalog.CreateProvider();
        deviceProvider.Changed += DevicesChangedBySystem;
        lock (gate) RefreshDevices();
        if (autoTick) _ = Task.Run(() => RunTicker(tickerCancel.Token));
    }

    private static IAudioOutput DefaultOutput()
    {
#if WINDOWS
        if (OperatingSystem.IsWindows()) return new WasapiAudioOutput();
#endif
        return new NullAudioOutput(48_000, realTime: true);
    }

    // Stato da osservare

    public event PropertyChangedEventHandler? PropertyChanged;

    public EngineState State { get { lock (gate) return state; } }
    /// <summary>La posizione nel brano, aggiornata dieci volte al secondo. Per un valore preciso all'istante usa <see cref="LivePosition"/>.</summary>
    public double Position { get { lock (gate) return position; } }
    public double Duration { get { lock (gate) return duration; } }
    /// <summary>I tratti del brano già scaricati.</summary>
    public IReadOnlyList<TimeRange> BufferedRanges { get { lock (gate) return bufferedRanges; } }
    /// <summary>Picco e livello medio dei due canali (solo con <see cref="IsMeteringEnabled"/>).</summary>
    public Levels Levels { get { lock (gate) return levels; } }
    /// <summary>32 bande in dBFS, da basso ad alto (solo con <see cref="IsMeteringEnabled"/>).</summary>
    public IReadOnlyList<float> Spectrum { get { lock (gate) return spectrum; } }
    public EngineItem? CurrentItem { get { lock (gate) return currentItem; } }
    /// <summary>Il brano caricato per venire dopo.</summary>
    public EngineItem? PreparedItem { get { lock (gate) return preparedItem; } }
    /// <summary>Le uscite audio disponibili.</summary>
    public IReadOnlyList<OutputDevice> OutputDevices { get { lock (gate) return outputDevices; } }
    /// <summary>Il ritardo dell'uscita in uso, in secondi: i testi possono tenerne conto.</summary>
    public double OutputLatency { get { lock (gate) return outputLatency; } }
    /// <summary>La frequenza a cui il motore rende (quella dell'uscita).</summary>
    public int SampleRate => Rate;

    /// <summary>Le impostazioni audio. Cambiarle ha effetto subito, senza clic.</summary>
    public AudioSettings Settings
    {
        get { lock (gate) return storedSettings; }
        set
        {
            lock (gate)
            {
                var old = storedSettings;
                storedSettings = value;
                ApplySettings(old);
            }
            Flush();
        }
    }

    /// <summary>Da 0 a 1.</summary>
    public float Volume
    {
        get { lock (gate) return storedVolume; }
        set
        {
            lock (gate)
            {
                storedVolume = Math.Clamp(float.IsFinite(value) ? value : 0, 0, 1);
                lock (renderer.Sync) renderer.Volume = storedVolume;
                Changed(nameof(Volume));
            }
            Flush();
        }
    }

    public bool IsMuted
    {
        get { lock (gate) return storedMuted; }
        set
        {
            lock (gate)
            {
                storedMuted = value;
                lock (renderer.Sync) renderer.Muted = value;
                Changed(nameof(IsMuted));
            }
            Flush();
        }
    }

    /// <summary>Accende livelli e spettro. Spento, il motore non sveglia l'interfaccia trenta volte al secondo.</summary>
    public bool IsMeteringEnabled
    {
        get { lock (gate) return storedMetering; }
        set
        {
            lock (gate)
            {
                storedMetering = value;
                lock (renderer.Sync) renderer.Metering = value;
                if (!value)
                {
                    SetLevels(Levels.Silent);
                    SetSpectrum([]);
                }
            }
            Wake();
            Flush();
        }
    }

    /// <summary>L'uscita audio scelta (<c>null</c>: quella di sistema, seguita quando cambia).</summary>
    public string? OutputDeviceUid
    {
        get { lock (gate) return storedDeviceUid; }
        set
        {
            lock (gate)
            {
                storedDeviceUid = value;
                output.SelectDevice(value);
                DevicesChanged();
            }
            Flush();
        }
    }

    /// <summary>Quando misurare da soli il volume dei brani che non lo dichiarano.</summary>
    public LoudnessAnalysisPolicy LoudnessAnalysis { get; set; } = LoudnessAnalysisPolicy.LocalFiles;

    /// <summary>
    /// Quanti secondi di attesa della rete senza progressi, mentre si dovrebbe suonare, prima di arrendersi con
    /// <see cref="EngineStateKind.Failed"/>. Zero o meno: si aspetta per sempre.
    /// </summary>
    public double BufferingTimeout { get; set; } = 15;

    /// <summary>Chi misura il volume e ricorda le misure.</summary>
    public LoudnessAnalyzer Analyzer { get; }

    // Eventi

    public Action<EngineItem>? OnItemEnded { get; set; }
    public Action<EngineItem?, EngineItem>? OnTransition { get; set; }
    /// <summary>Chiede il brano successivo: 30 secondi prima della fine, o dissolvenza più 10 secondi se è di più. Arriva di nuovo se il seguito dato non si apre.</summary>
    public Action<EngineItem>? OnNeedsNext { get; set; }
    /// <summary>Un brano non si è potuto suonare (o preparare). Dopo un seguito che non si apre arriva di nuovo <see cref="OnNeedsNext"/>.</summary>
    public Action<EngineItem?, string>? OnFailed { get; set; }
    /// <summary>Gli stessi eventi come flusso (gli ultimi 64, se nessuno legge).</summary>
    public ChannelReader<AudioEngineEvent> Events => events.Reader;

    /// <summary>Ferma tutto e lascia andare le risorse.</summary>
    public void Dispose()
    {
        lock (gate)
        {
            if (disposed) return;
            StopLocked();
            disposed = true;
        }
        tickerCancel.Cancel();
        output.Stopped -= OutputStopped;
        output.Dispose();
        deviceProvider.Changed -= DevicesChangedBySystem;
        deviceProvider.Dispose();
        events.Writer.TryComplete();
        Flush();
        // Chi aspettava che un deck finisse di sfumare non resta appeso: la resa non gira più.
        lock (gate) foreach (var deck in Decks) Unload(deck);
        Flush();
    }

    /// <summary>Lo stesso di <see cref="Dispose"/>, col nome del Mac.</summary>
    public void Shutdown() => Dispose();

    // Comandi

    /// <summary>Carica un brano al posto di quello che c'è. Se qualcosa sta suonando sfuma in fretta. Il compito finisce quando il brano è partito (o è in pausa, o si è rotto).</summary>
    public Task Load(EngineItem item, bool autoplay = true)
    {
        Task task;
        lock (gate)
        {
            Drain();
            epoch++;
            var mine = epoch;
            // Quello che era in coda per dopo non serve più: si riparte da questo brano.
            queuedPrepare = default;
            pendingAdvance = false;
            endedWaitingForNext = false;
            CancelArmed();
            EndOverlapNow();
            prepareGeneration++;
            SetPreparedItem(null);

            // Se il deck corrente sta suonando, il brano nuovo va nell'altro e il vecchio sfuma intanto.
            var previous = Active;
            Deck target;
            if (IsStarted(previous))
            {
                target = Other;
                Retire(previous, TransitionPlanner.ManualSkipFade);
                activeIndex = 1 - activeIndex;
            }
            else
            {
                target = previous;
                if (!Other.IsRetiring) Unload(Other);
            }
            // Un deck che sta ancora sfumando finisce di farlo: lo si aspetta più sotto.
            if (!target.IsRetiring) Unload(target);

            SetCurrentItem(item);
            SetPosition(0);
            SetDuration(item.DurationHint ?? 0);
            SetBufferedRanges([]);
            askedNext = false;
            wantsToPlay = autoplay;
            pendingSeek = null;
            SetState(EngineState.Loading);
            // Il compito parte fuori dal lucchetto: la sua prima parte non deve girare qui dentro.
            task = Task.Run(() => LoadTask(target, item, mine));
        }
        Wake();
        Flush();
        return task;
    }

    private async Task LoadTask(Deck target, EngineItem item, int mine)
    {
        await target.Retirement.ConfigureAwait(false);
        lock (gate) if (mine != epoch) return;
        try
        {
            await LoadInto(target, item, () => mine == epoch).ConfigureAwait(false);
        }
        catch (EngineException e) when (e.Kind == EngineErrorKind.Superseded)
        {
            return;
        }
        catch (Exception e)
        {
            lock (gate)
            {
                if (mine != epoch) return;
                Fail(item, e);
            }
            Flush();
            return;
        }
        lock (gate)
        {
            if (mine != epoch) return;
            if (target.Duration > 0) SetDuration(target.Duration);
            LearnLoudness(item);
        }
        Flush();
        await WaitForBuffer(target, mine).ConfigureAwait(false);
        lock (gate)
        {
            if (mine != epoch) return;
            // Un salto chiesto mentre caricava (per riprendere da dove si era rimasti) vale come punto di partenza.
            var asked = pendingSeek;
            pendingSeek = null;
            var start = asked is { } s ? ClampedPosition(s) : StartPosition(item);
            if (wantsToPlay)
            {
                StartActive(start, clean: asked is null);
            }
            else
            {
                SetPosition(start);
                SetState(EngineState.Paused);
                if (start > 0) lock (renderer.Sync) renderer.SeekNow(target, Frames(start));
            }
        }
        Wake();
        Flush();
    }

    /// <summary>
    /// Carica in anticipo il brano che verrà dopo (<c>null</c> per toglierlo). Va chiamato quando arriva
    /// <see cref="OnNeedsNext"/>, o prima: con un seguito pronto il passaggio è attaccato o dissolto, senza si sente un vuoto.
    /// </summary>
    public Task PrepareNext(EngineItem? item)
    {
        Task task = Task.CompletedTask;
        lock (gate)
        {
            Drain();
            if (overlap is not null)
            {
                // I due deck sono impegnati nella dissolvenza: si fa appena finisce.
                queuedPrepare = (true, item);
                return Task.CompletedTask;
            }
            task = PrepareLocked(item);
        }
        Wake();
        Flush();
        return task;
    }

    private Task PrepareLocked(EngineItem? item)
    {
        CancelArmed();
        if (overlap is not null)
        {
            // Togliendo il passaggio armato si è scoperto che era già partito: si aspetta la fine della dissolvenza.
            queuedPrepare = (true, item);
            return Task.CompletedTask;
        }
        prepareGeneration++;
        var generation = prepareGeneration;
        if (item is null)
        {
            SetPreparedItem(null);
            pendingAdvance = false;
            endedWaitingForNext = false;
            if (!Other.IsRetiring) Unload(Other);
            return Task.CompletedTask;
        }
        if (preparedItem == item && Other.Item == item) return Task.CompletedTask;
        SetPreparedItem(item);
        var deck = Other;
        if (!deck.IsRetiring) Unload(deck);
        return Task.Run(() => PrepareTask(deck, item, generation));
    }

    private async Task PrepareTask(Deck deck, EngineItem item, int generation)
    {
        await deck.Retirement.ConfigureAwait(false);
        lock (gate) if (generation != prepareGeneration) return;
        try
        {
            await LoadInto(deck, item, () => generation == prepareGeneration).ConfigureAwait(false);
        }
        catch (EngineException e) when (e.Kind == EngineErrorKind.Superseded)
        {
            return;
        }
        catch (Exception e)
        {
            lock (gate)
            {
                if (generation != prepareGeneration) return;
                SetPreparedItem(null);
                // Il seguito manca di nuovo: lo si richiede.
                askedNext = false;
                if (pendingAdvance)
                {
                    pendingAdvance = false;
                    // Solo una fine naturale in attesa del seguito diventa una fine; un salto chiesto mentre il brano
                    // suonava (o caricava) lo lascia stare.
                    if (endedWaitingForNext)
                    {
                        endedWaitingForNext = false;
                        wantsToPlay = false;
                        SetState(EngineState.Ended);
                    }
                }
                // Per ultimo: chi riceve l'errore può già chiedere un altro brano.
                Emit(new AudioEngineEvent.Failed(item, Describe(e)));
            }
            Wake();
            Flush();
            return;
        }
        lock (gate)
        {
            if (generation != prepareGeneration) return;
            LearnLoudness(item);
            if (pendingAdvance) Advance(manual: false);
        }
        Wake();
        Flush();
    }

    public void Play()
    {
        lock (gate)
        {
            Drain();
            switch (state.Kind)
            {
                case EngineStateKind.Paused:
                    wantsToPlay = true;
                    epoch++;
                    SetState(EngineState.Playing);
                    Resume();
                    break;
                case EngineStateKind.Ended:
                    if (currentItem is not { } item) break;
                    wantsToPlay = true;
                    epoch++;
                    StartActive(StartPosition(item), clean: true);
                    break;
                case EngineStateKind.Loading:
                    wantsToPlay = true;
                    break;
            }
        }
        Wake();
        Flush();
    }

    public void Pause()
    {
        lock (gate)
        {
            Drain();
            switch (state.Kind)
            {
                case EngineStateKind.Loading:
                    wantsToPlay = false;
                    break;
                case EngineStateKind.Playing:
                case EngineStateKind.Buffering:
                    wantsToPlay = false;
                    epoch++;
                    // Un passaggio armato si rifà alla ripresa: la discesa della pausa non deve far partire l'entrante.
                    CancelArmed();
                    SetState(EngineState.Paused);
                    lock (renderer.Sync)
                    {
                        var stopping = overlap is { } o ? new[] { Active, Decks[o.OutgoingIndex] } : [Active];
                        foreach (var deck in stopping)
                        {
                            if (!deck.Running) continue;
                            if (deck.RampAction == RampAction.Seek)
                            {
                                // Un salto ancora in volo: si fa adesso, e il deck si ferma lì.
                                renderer.SeekNow(deck, deck.PendingSeekFrame);
                                StopNow(deck);
                                continue;
                            }
                            // Dodici millisecondi di discesa, poi il deck si ferma dov'è: niente clic.
                            if (deck.StartClock > renderer.Clock || deck.Starved) deck.Running = false;
                            else renderer.SetRamp(deck, 0, 0.012, RampAction.Pause);
                        }
                        SetPosition(ClampedPosition(AudiblePosition(Active)));
                    }
                    break;
            }
        }
        Wake();
        Flush();
    }

    /// <summary>Va a un punto del brano corrente, in secondi.</summary>
    public void Seek(double seconds)
    {
        lock (gate)
        {
            Drain();
            if (currentItem is null || state == EngineState.Idle || state.IsFailed) return;
            if (state == EngineState.Loading)
            {
                // Il brano non c'è ancora: il salto si fa appena è carico.
                pendingSeek = Math.Max(seconds, 0);
                SetPosition(Math.Max(seconds, 0));
                return;
            }
            var target = ClampedPosition(seconds);
            CancelArmed();
            EndOverlapNow();
            // Dopo il salto il brano suona da solo: un'entrata rimasta (chiusa da poco) lo zittirebbe tornando indietro.
            ClearFadeIn(Active);
            SetPosition(target);
            askedNext = false;
            if (state == EngineState.Ended) SetState(EngineState.Paused);
            lock (renderer.Sync)
            {
                var deck = Active;
                var frame = Frames(target);
                // Una pausa chiesta prima e non ancora finita vale subito: il salto la trova ferma.
                if (deck.RampAction == RampAction.Pause) StopNow(deck);
                if (deck.Running && deck.StartClock <= renderer.Clock && !deck.Starved)
                {
                    // Dieci millisecondi di discesa, il salto, e la risalita contro i clic.
                    deck.PendingSeekFrame = frame;
                    renderer.SetRamp(deck, 0, 0.010, RampAction.Seek);
                }
                else
                {
                    renderer.SeekNow(deck, frame);
                }
            }
        }
        Wake();
        Flush();
    }

    /// <summary>Passa subito al brano preparato, con una dissolvenza corta. Falso se non ce n'è uno.</summary>
    public bool SkipToPrepared()
    {
        bool result;
        lock (gate)
        {
            Drain();
            if (overlap is not null)
            {
                // È già in corso il passaggio al brano preparato (che è diventato quello corrente): lo si chiude qui,
                // portando su il brano entrante in fretta ma senza gradino.
                EndOverlapNow(rampIn: true);
                result = true;
            }
            else if (preparedItem is null)
            {
                result = false;
            }
            else if (!Other.IsReady)
            {
                // Sta ancora caricando: parte appena è pronto.
                pendingAdvance = true;
                result = true;
            }
            else
            {
                Advance(manual: true);
                result = true;
            }
        }
        Wake();
        Flush();
        return result;
    }

    /// <summary>Ferma e scarica tutto.</summary>
    public void Stop()
    {
        lock (gate) StopLocked();
        Wake();
        Flush();
    }

    private void StopLocked()
    {
        Drain();
        epoch++;
        prepareGeneration++;
        CancelArmed();
        overlap = null;
        pendingAdvance = false;
        endedWaitingForNext = false;
        queuedPrepare = default;
        wantsToPlay = false;
        foreach (var deck in Decks)
        {
            if (IsStarted(deck)) Retire(deck, 0.012);
            else Unload(deck);
        }
        SetCurrentItem(null);
        SetPreparedItem(null);
        SetPosition(0);
        SetDuration(0);
        SetBufferedRanges([]);
        SetLevels(Levels.Silent);
        SetState(EngineState.Idle);
    }

    /// <summary>La posizione nel brano in questo istante, tolto quello che è già reso ma non ancora suonato (per i testi sincronizzati).</summary>
    public double LivePosition
    {
        get
        {
            lock (gate)
            {
                if (currentItem is null) return position;
                lock (renderer.Sync) return Active.Source is null ? position : ClampedPosition(AudiblePosition(Active));
            }
        }
    }

    // Volume percepito

    /// <summary>Dice al motore il volume di un brano appena lo si conosce. Se il brano sta suonando ci arriva in 5 secondi.</summary>
    public void SetLoudness(double lufs, double? truePeakDB, string forItemId)
    {
        lock (gate)
        {
            var analysis = analyses.GetValueOrDefault(forItemId) ?? new TrackAnalysis(null, 0, 0, 0, 0, 0);
            // Senza picco si resta prudenti: come se il brano toccasse lo zero.
            analyses[forItemId] = analysis with { IntegratedLUFS = lufs, TruePeakDB = truePeakDB ?? 0 };
            ReapplyGain(5);
        }
        Flush();
    }

    /// <summary>Dice al motore il volume di un album intero (per il guadagno d'album). Vale più della stima fatta dalle misure.</summary>
    public void SetAlbumLoudness(double lufs, double? truePeakDB, string forAlbumId)
    {
        lock (gate)
        {
            albumLoudness[forAlbumId] = (lufs, truePeakDB);
            manualAlbums.Add(forAlbumId);
            ReapplyGain(5);
        }
        Flush();
    }

    /// <summary>Il guadagno di normalizzazione che il motore sta applicando al brano corrente, in dB.</summary>
    public double CurrentNormalizationGainDB
    {
        get { lock (gate) return currentItem is { } item ? GainDB(item) : 0; }
    }

    // Il battito

    private async Task RunTicker(CancellationToken cancellation)
    {
        while (!cancellation.IsCancellationRequested)
        {
            double? next;
            try { next = Tick(); }
            catch (Exception) { next = 0.25; }   // un errore in un giro non deve fermare il battito
            try
            {
                await wake.WaitAsync(next is { } seconds ? TimeSpan.FromSeconds(seconds) : Timeout.InfiniteTimeSpan, cancellation).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
        }
    }

    private void Wake()
    {
        if (wake.CurrentCount == 0) wake.Release();
    }

    /// <summary>Un giro: legge gli avvisi della resa, aggiorna quello che si osserva, manda avanti i passaggi. Rende fra quanto rifarlo, o <c>null</c> per aspettare un comando.</summary>
    internal double? Tick()
    {
        double? next;
        lock (gate) next = TickLocked();
        Flush();
        return next;
    }

    private double? TickLocked()
    {
        if (disposed) return null;
        Drain();
        UpdateOutputActivity();
        if (outputPlaying) SetOutputLatency(output.Latency);
        if (currentItem is null) return AnyDeckBusy() ? 0.1 : null;
        var deck = Active;
        string? failure;
        bool running;
        lock (renderer.Sync)
        {
            failure = deck.FailureMessage;
            running = deck.Running;
        }

        if (state.Kind is EngineStateKind.Playing or EngineStateKind.Buffering or EngineStateKind.Paused && failure is not null)
        {
            // La sorgente si è arresa a metà (rete caduta, file rovinato).
            FailActive(failure);
            return null;
        }
        if (WaitedTooLong(deck) is { } why)
        {
            FailActive(why);
            return null;
        }

        switch (state.Kind)
        {
            case EngineStateKind.Playing:
                lock (renderer.Sync) if (running) SetPosition(ClampedPosition(AudiblePosition(deck)));
                if (deck.Duration > 0) SetDuration(deck.Duration);
                SetBufferedRanges(Ranges(deck));
                ConsiderNext(deck);
                break;
            case EngineStateKind.Buffering:
                SetBufferedRanges(Ranges(deck));
                break;
            case EngineStateKind.Paused:
            case EngineStateKind.Loading:
                if (deck.IsReady) SetBufferedRanges(Ranges(deck));
                break;
            default:
                if (storedMetering)
                {
                    SetLevels(Levels.Silent);
                    SetSpectrum([]);
                }
                return AnyDeckBusy() ? 0.1 : null;
        }
        UpdateMeters(state == EngineState.Playing);
        if (state == EngineState.Playing) return storedMetering ? 1.0 / 30 : 0.1;
        return 0.25;
    }

    private IReadOnlyList<TimeRange> Ranges(Deck deck)
    {
        lock (renderer.Sync) return deck.Source?.BufferedRanges ?? [];
    }

    private bool AnyDeckBusy()
    {
        lock (renderer.Sync) return Decks.Any(d => d.Running || d.IsRetiring) || !renderer.Events.IsEmpty;
    }

    /// <summary>Legge gli avvisi della resa, nell'ordine in cui sono nati.</summary>
    private void Drain()
    {
        while (renderer.Events.TryDequeue(out var e))
        {
            if (e.Generation != e.Deck.Generation) continue;   // un avviso di un brano che non c'è più
            switch (e.Kind)
            {
                case RenderEventKind.TransitionBegan:
                    if (e.Transition is { } t) BeginOverlap(t);
                    break;
                case RenderEventKind.Ended:
                    DeckEnded(e.Deck);
                    break;
                case RenderEventKind.Retired:
                    Unload(e.Deck);
                    break;
                case RenderEventKind.Starved:
                    DeckStalled(e.Deck);
                    break;
                case RenderEventKind.Resumed:
                    if (ReferenceEquals(e.Deck, Active) && state == EngineState.Buffering) SetState(EngineState.Playing);
                    break;
                case RenderEventKind.Failed:
                    DeckFailed(e.Deck);
                    break;
            }
        }
    }

    // Partenze e passaggi

    private double StartPosition(EngineItem item)
    {
        if (!storedSettings.TrimSilence || !analyses.TryGetValue(item.Id, out var analysis)) return 0;
        return Math.Min(analysis.LeadingSilence, Math.Max(analysis.Duration - 0.05, 0));
    }

    /// <summary>Fa partire il deck corrente da <paramref name="time"/>, al prossimo campione reso.</summary>
    private void StartActive(double time, bool clean, long delayFrames = 0)
    {
        var deck = Active;
        if (!deck.IsReady) return;
        lock (renderer.Sync)
        {
            var frame = Frames(time);
            if (renderer.Armed?.Out != deck)
            {
                deck.EndFrame = -1;
                // Fuori da una dissolvenza il brano suona da solo: niente entrata rimasta da prima.
                if (overlap is null) deck.Chain.Fade = FadeEnvelope.Unity;
            }
            deck.Chain.SetGain(deck.Item is { } item ? GainDB(item) : 0, 0);
            if (deck.Position != frame || deck.HasEnded) renderer.SeekNow(deck, frame);
            deck.Chain.Reset();
            // La partenza voluta all'inizio di un brano è pulita; le altre (ripresa, salto) entrano con la rampa.
            if (!clean) deck.Chain.BeginAntiClickFadeIn();
            Begin(deck, renderer.Clock + delayFrames);
        }
        SetPosition(time);
        SetState(EngineState.Playing);
        EnsureOutputPlaying();
    }

    /// <summary>Ferma un deck dov'è, senza rampa. Sotto il lucchetto della resa.</summary>
    private static void StopNow(Deck deck)
    {
        deck.Running = false;
        deck.Ramp = deck.RampTarget = 1;
        deck.RampAction = RampAction.None;
    }

    private void Begin(Deck deck, long clock)
    {
        deck.Running = true;
        deck.StartClock = clock;
        deck.SegmentStart = deck.Position;
        deck.HasEnded = false;
        deck.Starved = false;
        deck.Ramp = deck.RampTarget = 1;
        deck.RampAction = RampAction.None;
    }

    /// <summary>Riprende dopo una pausa. Se la pausa era caduta in mezzo a una dissolvenza ripartono tutti e due i deck insieme.</summary>
    private void Resume()
    {
        if (overlap is not { } o)
        {
            long frame;
            lock (renderer.Sync) frame = Active.Position;
            var time = frame / (double)Rate;
            if (Active.Duration > 0 && time >= Active.Duration - 0.02)
            {
                // In pausa proprio in fondo: non c'è più niente da suonare, il brano è finito.
                NaturalEnd();
                return;
            }
            StartActive(time, clean: frame == 0);
            return;
        }
        lock (renderer.Sync)
        {
            foreach (var deck in new[] { Active, Decks[o.OutgoingIndex] })
            {
                if (deck.Source is null || deck.HasEnded) continue;
                deck.Chain.Reset();
                deck.Chain.BeginAntiClickFadeIn();
                Begin(deck, renderer.Clock);
            }
        }
        SetState(EngineState.Playing);
        EnsureOutputPlaying();
    }

    /// <summary>Passa al brano preparato adesso: a mano (dissolvenza corta) o perché il brano è finito senza un passaggio armato.</summary>
    private void Advance(bool manual)
    {
        if (preparedItem is not { } next) return;
        epoch++;
        CancelArmed();
        EndOverlapNow();
        var old = Active;
        var from = currentItem;
        activeIndex = 1 - activeIndex;
        var fresh = Active;
        SetCurrentItem(next);
        SetPreparedItem(null);
        askedNext = false;
        pendingAdvance = false;
        endedWaitingForNext = false;
        SetDuration(fresh.Duration > 0 ? fresh.Duration : next.DurationHint ?? 0);
        var start = StartPosition(next);
        SetPosition(start);
        SetBufferedRanges(Ranges(fresh));
        lock (renderer.Sync)
        {
            fresh.Chain.Fade = FadeEnvelope.Unity;
            fresh.EndFrame = -1;
        }
        long delay = 0;
        if (IsStarted(old))
        {
            // A mano il vecchio scende in 150 ms e il nuovo parte quando è sceso: niente sovrapposizione.
            var fade = manual ? TransitionPlanner.ManualSkipFade : 0.012;
            Retire(old, fade);
            if (manual) delay = Frames(fade);
        }
        else
        {
            Unload(old);
        }
        Emit(new AudioEngineEvent.Transition(from, next));
        if (wantsToPlay)
        {
            StartActive(start, clean: true, delay);
        }
        else
        {
            SetState(EngineState.Paused);
            lock (renderer.Sync) renderer.SeekNow(fresh, Frames(start));
        }
    }

    /// <summary>Sfuma un deck sull'uscita, lo ferma e lo svuota. Chi vuole riusarlo aspetta <see cref="Deck.Retirement"/>.</summary>
    private void Retire(Deck deck, double fade)
    {
        lock (renderer.Sync)
        {
            // Un deck a secco tace già: si scarica subito, senza rampa.
            if (deck.Running && deck.StartClock <= renderer.Clock && deck.Source is not null && !deck.Starved)
            {
                if (!deck.IsRetiring)
                {
                    deck.IsRetiring = true;
                    deck.RetirementSource = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                }
                renderer.SetRamp(deck, 0, fade, RampAction.Retire);
                return;
            }
        }
        Unload(deck);
    }

    private async Task WaitForBuffer(Deck deck, int mine)
    {
        // Un file remoto parte quando c'è abbastanza da suonare senza fermarsi subito (al più 15 secondi di attesa).
        if (deck.Item?.IsLocal != false) return;
        var waited = 0.0;
        while (waited < 15)
        {
            lock (gate)
            {
                if (mine != epoch) return;
                lock (renderer.Sync) if (deck.Source is null || deck.Source.IsLikelyToKeepUp) return;
            }
            await Task.Delay(50).ConfigureAwait(false);
            waited += 0.05;
        }
    }

    /// <summary>Verso la fine del brano: chiede il successivo se manca, e arma il passaggio se c'è.</summary>
    private void ConsiderNext(Deck deck)
    {
        if (currentItem is not { } item || !IsStarted(deck) || !(deck.Duration > 0) || overlap is not null) return;
        var remaining = deck.Duration - position;
        if (!askedNext && preparedItem is null && remaining <= TransitionPlanner.NeedsNextLead(storedSettings.CrossfadeSeconds))
        {
            askedNext = true;
            Emit(new AudioEngineEvent.NeedsNext(item));
        }
        if (preparedItem is not { } next || !Other.IsReady || Other.Item != next) return;
        lock (renderer.Sync)
        {
            // Durante un salto la posizione è ancora quella vecchia: si arma quando è arrivato.
            if (renderer.Armed is not null || deck.HasEnded || deck.RampAction != RampAction.None || Other.Source is null) return;
            // Il passaggio si arma appena il seguito è pronto: la resa lo fa partire sul campione giusto. Se la
            // dissolvenza chiesta dovesse cominciare prima di adesso viene accorciata.
            var now = deck.Position / (double)Rate;
            var plan = TransitionPlanner.Plan(storedSettings, item, Timing(item, deck), next, Timing(next, Other), earliestOutgoingStart: now);
            Arm(plan, deck, Other, item, next);
        }
    }

    private TrackTiming Timing(EngineItem item, Deck deck)
    {
        var analysis = analyses.GetValueOrDefault(item.Id);
        var length = deck.Duration > 0 ? deck.Duration : item.DurationHint ?? analysis?.Duration ?? 0;
        return new TrackTiming(length, analysis?.LeadingSilence ?? 0, analysis?.TrailingSilence ?? 0);
    }

    /// <summary>Dà ai due deck le dissolvenze del piano e il punto di partenza dell'entrante. Sotto il lucchetto della resa.</summary>
    private void Arm(TransitionPlan plan, Deck outgoing, Deck incoming, EngineItem outItem, EngineItem inItem)
    {
        var gapless = plan.Kind == TransitionKind.Gapless;
        // Attaccati senza tagli: il punto vero è la fine della sorgente, non la durata dichiarata (che per alcuni
        // formati compressi è una stima). La resa fa partire l'entrante sul campione dopo l'ultimo.
        var atSourceEnd = gapless && !storedSettings.TrimSilence;
        var armed = new ArmedTransition
        {
            Out = outgoing,
            In = incoming,
            OutItem = outItem,
            InItem = inItem,
            Plan = plan,
            OutStartFrame = atSourceEnd ? long.MaxValue : Frames(plan.OutgoingStart),
            InStartFrame = Frames(plan.IncomingStart),
            Gapless = gapless,
        };
        outgoing.EndFrame = atSourceEnd ? -1 : Frames(plan.OutgoingEnd);
        outgoing.Chain.Fade = new FadeEnvelope(outgoing.Chain.Fade.FadeIn, plan.OutgoingEnvelope(Rate).FadeOut);
        if (incoming.Position != armed.InStartFrame || incoming.HasEnded) renderer.SeekNow(incoming, armed.InStartFrame);
        incoming.Chain.Fade = plan.IncomingEnvelope(Rate);
        incoming.Chain.SetGain(GainDB(inItem), 0);
        incoming.Chain.Reset();
        incoming.Running = false;
        incoming.EndFrame = -1;
        renderer.Armed = armed;
    }

    /// <summary>Toglie un passaggio armato e non ancora partito. Uno già partito diventa qui una sovrapposizione.</summary>
    private void CancelArmed()
    {
        lock (renderer.Sync)
        {
            Drain();
            if (renderer.Armed is not { Started: false } armed) return;
            renderer.Armed = null;
            armed.Out.EndFrame = -1;
            armed.Out.Chain.Fade = new FadeEnvelope(armed.Out.Chain.Fade.FadeIn, FadeSegment.None);
            armed.In.Chain.Fade = FadeEnvelope.Unity;
        }
    }

    /// <summary>La resa ha fatto partire il brano successivo: diventa quello corrente.</summary>
    private void BeginOverlap(ArmedTransition armed)
    {
        lock (renderer.Sync) if (renderer.Armed == armed) renderer.Armed = null;
        if (preparedItem is not { } next || !ReferenceEquals(armed.In, Other))
        {
            // Il seguito non c'è più: il deck entrante non resta acceso.
            Unload(armed.In);
            return;
        }
        var outgoing = armed.Out;
        var from = currentItem;
        activeIndex = Array.IndexOf(Decks, armed.In);
        var incoming = Active;
        SetCurrentItem(next);
        SetPreparedItem(null);
        askedNext = false;
        SetDuration(incoming.Duration > 0 ? incoming.Duration : next.DurationHint ?? 0);
        lock (renderer.Sync) SetPosition(ClampedPosition(AudiblePosition(incoming)));
        SetBufferedRanges(Ranges(incoming));
        var length = armed.Plan.Overlap;
        if (from is not null) overlap = new Overlap(armed.Plan, Array.IndexOf(Decks, outgoing), from);
        else Unload(outgoing);
        // Si avvisa a sovrapposizione già registrata: un PrepareNext chiesto dall'avviso va in coda invece di scaricare
        // il deck uscente mentre suona.
        Emit(new AudioEngineEvent.Transition(from, next));
        if (from is not null && length <= 0) FinishOverlap();
    }

    /// <summary>
    /// Il brano uscente ha finito di sentirsi: arrivato in fondo, oppure (<paramref name="early"/>) fermo o rotto prima della
    /// fine. Prima si sistema tutto e solo alla fine si avvisa: chi riceve l'evento trova i deck già liberi.
    /// </summary>
    private void FinishOverlap(bool early = false, string? failure = null)
    {
        if (overlap is not { } o) return;
        overlap = null;
        var outgoing = Decks[o.OutgoingIndex];
        if (early)
        {
            if (IsStarted(outgoing)) Retire(outgoing, 0.012); else Unload(outgoing);
            // L'entrante era a metà salita: ci arriva in fretta, senza gradino.
            ReleaseFadeIn(Active);
        }
        else
        {
            Unload(outgoing);
            ClearFadeIn(Active);
        }
        if (queuedPrepare.Has)
        {
            var queued = queuedPrepare.Item;
            queuedPrepare = default;
            PrepareLocked(queued);
        }
        if (failure is not null) Emit(new AudioEngineEvent.Failed(o.OutgoingItem, failure));
        Emit(new AudioEngineEvent.ItemEnded(o.OutgoingItem));
    }

    /// <summary>
    /// Chiude subito una dissolvenza in corso (salto, nuovo brano): resta solo il brano entrante. Con
    /// <paramref name="rampIn"/> l'entrante sale in 150 ms seguendo la sua curva e l'uscente scende negli stessi 150 ms;
    /// senza, l'uscente scende in 12 ms e l'entrante resta al livello di adesso, pronto a sfumare da lì.
    /// </summary>
    private void EndOverlapNow(bool rampIn = false)
    {
        if (overlap is not { } o) return;
        overlap = null;
        var outgoing = Decks[o.OutgoingIndex];
        if (rampIn)
        {
            Retire(outgoing, FadeInRelease);
            ReleaseFadeIn(Active);
        }
        else
        {
            Retire(outgoing, 0.012);
            ClearFadeIn(Active);
        }
        if (queuedPrepare.Has)
        {
            var queued = queuedPrepare.Item;
            queuedPrepare = default;
            PrepareLocked(queued);
        }
    }

    /// <summary>
    /// Toglie l'entrata a un deck senza gradino: il livello a cui era arrivata passa nella rampa (vedi
    /// <see cref="ReplaceFade"/>). Chi subito dopo lo fa scendere (un brano nuovo, un salto) parte da quello che si sente.
    /// </summary>
    private void ClearFadeIn(Deck deck)
    {
        lock (renderer.Sync) ReplaceFade(deck, new FadeEnvelope(FadeSegment.None, deck.Chain.Fade.FadeOut));
    }

    /// <summary>
    /// Cambia le dissolvenze di un deck tenendo il livello che si sente in questo campione: se il nuovo inviluppo qui
    /// suona più forte, la differenza va nella rampa, che da lì risale al pieno in <see cref="FadeInRelease"/>. Una rampa
    /// d'uscita già in corso (pausa, salto, uscita di scena) continua da quel livello più basso. Sotto il lucchetto della resa.
    /// </summary>
    private void ReplaceFade(Deck deck, FadeEnvelope next)
    {
        var heard = deck.Chain.Fade.Gain(deck.Position);
        var coming = next.Gain(deck.Position);
        deck.Chain.Fade = next;
        if (!deck.Running || coming <= 0 || heard >= coming) return;
        deck.Ramp *= heard / coming;
        if (deck.RampAction == RampAction.None) renderer.SetRamp(deck, 1, FadeInRelease, RampAction.None);
    }

    /// <summary>Chiude l'entrata in corso in <see cref="FadeInRelease"/>, partendo dal livello a cui si trova.</summary>
    private void ReleaseFadeIn(Deck deck)
    {
        lock (renderer.Sync)
        {
            var fade = deck.Chain.Fade;
            if (fade.FadeIn.Length <= 0) return;
            deck.Chain.Fade = new FadeEnvelope(Release(fade.FadeIn, deck.Position, Frames(FadeInRelease)), fade.FadeOut);
        }
    }

    /// <summary>
    /// Un'entrata che da <paramref name="at"/> arriva al pieno in <paramref name="frames"/> campioni, partendo dal livello che
    /// l'entrata originale ha lì: stessa curva, solo più stretta. Niente gradino perché le due coincidono in quel punto.
    /// </summary>
    internal static FadeSegment Release(FadeSegment segment, long at, long frames)
    {
        if (segment.Length <= 0) return segment;
        var progress = (double)(at - segment.Start) / segment.Length;
        if (progress >= 1) return segment;
        frames = Math.Max(frames, 1);
        // Non ancora cominciata: comincia dov'era previsto, ma corta.
        if (progress <= 0) return new FadeSegment(segment.Start, frames, segment.Curve);
        var length = frames / (1 - progress);
        var start = at - progress * length;
        return new FadeSegment((long)Rounding.Nearest(start), Math.Max((long)Rounding.Nearest(length), 1), segment.Curve);
    }

    /// <summary>Se si sta aspettando la rete senza progressi da più di <see cref="BufferingTimeout"/>, il perché dell'errore.</summary>
    private string? WaitedTooLong(Deck deck)
    {
        // Solo la rete: un file locale non aspetta niente.
        var remote = deck.Item is { IsLocal: false };
        bool running;
        double mark;
        lock (renderer.Sync)
        {
            running = deck.Running;
            // Progresso vuol dire: suonando, la posizione che avanza; in attesa, lo scaricato che cresce.
            mark = state == EngineState.Buffering ? deck.Source?.Progress ?? 0 : deck.Position / (double)Rate;
        }
        if (!(BufferingTimeout > 0) || !remote || !(state == EngineState.Buffering || (state == EngineState.Playing && running)))
        {
            waiting = null;
            return null;
        }
        var now = DateTime.UtcNow;
        if (waiting is not { } current || current.State != state.Kind || Math.Abs(mark - current.Mark) > 0.001)
        {
            waiting = (state.Kind, mark, 0, now);
            return null;
        }
        // Si sommano i giri, al più mezzo secondo l'uno: col computer addormentato il primo giro al risveglio non deve
        // contare tutta la notte.
        current.Waited += Math.Min(Math.Max((now - current.Last).TotalSeconds, 0), 0.5);
        current.Last = now;
        waiting = current;
        if (current.Waited <= BufferingTimeout) return null;
        return $"stopped waiting for the network after {(int)Math.Round(current.Waited, MidpointRounding.AwayFromZero)} s";
    }

    /// <summary>Il brano corrente non si può più suonare: tutto fermo, stato e avviso.</summary>
    private void FailActive(string why)
    {
        if (currentItem is not { } item) return;
        CancelArmed();
        EndOverlapNow();
        lock (renderer.Sync) Active.Running = false;
        waiting = null;
        SetState(EngineState.Failed(why));
        wantsToPlay = false;
        Emit(new AudioEngineEvent.Failed(item, why));
    }

    private void DeckEnded(Deck deck)
    {
        if (overlap is { } o && ReferenceEquals(deck, Decks[o.OutgoingIndex]))
        {
            FinishOverlap();
            return;
        }
        if (!ReferenceEquals(deck, Active) || currentItem is null) return;
        if (state.Kind is not (EngineStateKind.Playing or EngineStateKind.Buffering)) return;
        NaturalEnd();
    }

    /// <summary>Il brano corrente è arrivato in fondo senza un passaggio armato.</summary>
    private void NaturalEnd()
    {
        if (currentItem is not { } item) return;
        SetPosition(duration);
        Emit(new AudioEngineEvent.ItemEnded(item));
        if (preparedItem is not null)
        {
            if (Other.IsReady)
            {
                Advance(manual: false);
            }
            else
            {
                pendingAdvance = true;
                endedWaitingForNext = true;
                SetState(EngineState.Loading);
            }
        }
        else
        {
            wantsToPlay = false;
            SetState(EngineState.Ended);
        }
    }

    private void DeckStalled(Deck deck)
    {
        if (overlap is { } o && ReferenceEquals(deck, Decks[o.OutgoingIndex]))
        {
            // L'uscente si è fermato (rete): la dissolvenza finisce qui e l'entrante sale in fretta.
            FinishOverlap(early: true);
            return;
        }
        if (!ReferenceEquals(deck, Active) || state != EngineState.Playing) return;
        // La rete non tiene il passo: la resa aspetta in silenzio e riparte da sola appena c'è abbastanza audio.
        SetState(EngineState.Buffering);
    }

    private void DeckFailed(Deck deck)
    {
        string? message;
        lock (renderer.Sync) message = deck.FailureMessage;
        if (overlap is { } o && ReferenceEquals(deck, Decks[o.OutgoingIndex]))
        {
            FinishOverlap(early: true, failure: message ?? "playback failed");
            return;
        }
        // Il deck corrente: se ne occupa il battito, con lo stesso percorso di ogni altro errore.
        if (ReferenceEquals(deck, Active) && currentItem is not null && message is not null &&
            state.Kind is EngineStateKind.Playing or EngineStateKind.Buffering or EngineStateKind.Paused)
            FailActive(message);
    }

    private void Fail(EngineItem item, Exception error)
    {
        var message = Describe(error);
        SetState(EngineState.Failed(message));
        wantsToPlay = false;
        Emit(new AudioEngineEvent.Failed(item, message));
    }

    private static string Describe(Exception error) => error.Message;

    // Deck: carico e scarico

    private async Task<ITrackSource> OpenSource(EngineItem item, CancellationToken cancellation)
    {
        var extension = Path.GetExtension(item.Url.AbsolutePath).ToLowerInvariant();
        // Le liste HLS non passano dalla catena: meglio dirlo subito che suonare senza.
        if (extension is ".m3u8" or ".m3u") throw EngineException.Unsupported("HLS playlists cannot be processed");
        // Un file su un'altra macchina (file://host/...) è una cartella condivisa di rete: aprirla manda fuori l'impronta
        // della password. Quali file aprire lo decide chi chiama (solo quelli scelti qui); questo non si apre mai.
        if (item.Url.IsUnc) throw EngineException.Unsupported("network paths cannot be played");
        if (item.Url.IsFile)
        {
            var path = item.Url.LocalPath;
            var rate = Rate;
            return await Task.Run<ITrackSource>(() =>
            {
                try { return DirectSource.Open(path, item.Mime, rate); }
                catch (AudioFileDecoder.DecodeException e) when (e.Kind == AudioFileDecoder.DecodeErrorKind.NoAudioTrack)
                {
                    throw EngineException.Unsupported("no audio track that can be processed (HLS or not audio)");
                }
                catch (AudioFileDecoder.DecodeException e)
                {
                    throw EngineException.LoadFailed(e.Message);
                }
            }, cancellation).ConfigureAwait(false);
        }
        if (item.Url.Scheme is "http" or "https")
            return await PrefetchSource.OpenAsync(http, item, Rate, cancellation).ConfigureAwait(false);
        throw EngineException.Unsupported($"{item.Url.Scheme} addresses cannot be played");
    }

    /// <summary>Carica un brano in un deck e aspetta che sia pronto. Lancia <see cref="EngineException"/>.</summary>
    private async Task LoadInto(Deck deck, EngineItem item, Func<bool> stillWanted)
    {
        int mine;
        CancellationTokenSource cancel;
        lock (gate)
        {
            if (!stillWanted()) throw EngineException.Superseded();
            Unload(deck);
            lock (renderer.Sync) mine = ++deck.Generation;
            deck.Item = item;
            cancel = new CancellationTokenSource();
            deck.LoadCancel = cancel;
        }
        Flush();
        ITrackSource source;
        try
        {
            source = await OpenSource(item, cancel.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            throw EngineException.Superseded();
        }
        catch (Exception)
        {
            lock (gate) if (deck.Generation != mine) throw EngineException.Superseded();
            throw;
        }
        lock (gate)
        {
            if (deck.Generation != mine || !stillWanted())
            {
                // Si chiude fuori dal lucchetto, al prossimo giro.
                trash.Add(source);
                throw EngineException.Superseded();
            }
            lock (renderer.Sync)
            {
                deck.Source = source;
                deck.Position = 0;
                deck.SegmentStart = 0;
                deck.Running = false;
                deck.HasEnded = false;
                deck.Starved = false;
                deck.FailureMessage = null;
                deck.EndFrame = -1;
                deck.Ramp = deck.RampTarget = 1;
                deck.RampAction = RampAction.None;
                deck.Chain.Fade = FadeEnvelope.Unity;
                deck.Chain.SetGain(GainDB(item), 0);
                deck.Chain.Reset();
            }
            deck.Duration = source.Duration > 0 ? source.Duration : item.DurationHint ?? 0;
            deck.IsReady = true;
        }
    }

    /// <summary>Lascia andare il brano di un deck. La sorgente si chiude fuori dai lucchetti.</summary>
    private void Unload(Deck deck)
    {
        deck.LoadCancel?.Cancel();
        deck.LoadCancel = null;
        ReleaseSource(deck);
        deck.Item = null;
        deck.IsReady = false;
        deck.Duration = 0;
        if (deck.IsRetiring)
        {
            deck.IsRetiring = false;
            deck.RetirementSource?.TrySetResult();
            deck.RetirementSource = null;
        }
    }

    private void ReleaseSource(Deck deck)
    {
        lock (renderer.Sync)
        {
            deck.Generation++;
            if (deck.Source is { } source) trash.Add(source);
            deck.Source = null;
            deck.Running = false;
            deck.HasEnded = false;
            deck.Starved = false;
            deck.FailureMessage = null;
            deck.EndFrame = -1;
            deck.Position = 0;
            deck.Ramp = deck.RampTarget = 1;
            deck.RampAction = RampAction.None;
            deck.Chain.Fade = FadeEnvelope.Unity;
            if (renderer.Armed is { } armed && (armed.Out == deck || armed.In == deck)) renderer.Armed = null;
        }
    }

    private bool IsStarted(Deck deck)
    {
        lock (renderer.Sync) return deck.Running;
    }

    // Impostazioni

    private void ApplySettings(AudioSettings old)
    {
        var fresh = storedSettings;
        if (fresh.Eq != old.Eq)
        {
            foreach (var deck in Decks) deck.Chain.SetEQ(fresh.Eq);
            if (fresh.RememberEQPerDevice && deviceKey is { } key) storedSettings = storedSettings.RememberingEQ(key, fresh.Eq);
        }
        if (fresh.RememberEQPerDevice && !old.RememberEQPerDevice && deviceKey is { } current)
        {
            // Appena acceso: la curva di adesso è quella di questa uscita.
            storedSettings = storedSettings.RememberingEQ(current, fresh.Eq);
        }
        lock (renderer.Sync)
        {
            foreach (var deck in Decks)
            {
                deck.Chain.IsLimiterEnabled = fresh.LimiterEnabled;
                deck.Chain.IsMono = fresh.Mono;
            }
        }
        if (fresh.Normalization != old.Normalization || fresh.AlbumMode != old.AlbumMode || fresh.LimiterEnabled != old.LimiterEnabled)
            ReapplyGain(0.5);
        if (!fresh.CrossfadeSeconds.Equals(old.CrossfadeSeconds) || fresh.SmartCrossfade != old.SmartCrossfade || fresh.TrimSilence != old.TrimSilence)
        {
            // Il passaggio già armato era fatto con le regole vecchie: si rifà al prossimo giro.
            CancelArmed();
            Wake();
        }
        if (fresh.Normalization != NormalizationTarget.Off || fresh.TrimSilence)
        {
            // Anche per i brani già misurati: lì si rilegge la stima d'album (serve appena si accende il modo album).
            if (currentItem is { } item) LearnLoudness(item);
            if (preparedItem is { } next) LearnLoudness(next);
        }
        Changed(nameof(Settings));
    }

    private double GainDB(EngineItem item)
    {
        var target = storedSettings.Normalization;
        if (target == NormalizationTarget.Off) return 0;
        var analysis = analyses.GetValueOrDefault(item.Id);
        var lufs = analysis?.IntegratedLUFS ?? item.LoudnessLUFS;
        double? peak = analysis?.IntegratedLUFS is not null ? analysis.TruePeakDB : null;
        if (storedSettings.AlbumMode && item.AlbumId is { } album && albumLoudness.TryGetValue(album, out var known))
        {
            lufs = known.Lufs;
            peak = known.Peak;
        }
        if (lufs is not { } measured) return 0;
        return NormalizationGain.GainDB(measured, peak, target, storedSettings.LimiterEnabled);
    }

    private void ReapplyGain(double glide)
    {
        lock (renderer.Sync)
        {
            foreach (var deck in Decks)
            {
                if (deck.Item is not { } item) continue;
                // Un brano che suona ci arriva piano; uno fermo salta subito al valore nuovo.
                deck.Chain.SetGain(GainDB(item), deck.Running ? glide : 0);
            }
        }
        Changed(nameof(CurrentNormalizationGainDB));
    }

    /// <summary>Cerca la misura di un brano: prima in memoria, poi (se la regola lo permette) misurandolo.</summary>
    private void LearnLoudness(EngineItem item)
    {
        if (analyses.GetValueOrDefault(item.Id) is { Duration: > 0 })
        {
            // Misura già nota: può mancare (o essere vecchia) solo la stima del suo album.
            RefreshAlbumLoudness(item);
            return;
        }
        var wanted = storedSettings.Normalization != NormalizationTarget.Off || storedSettings.TrimSilence;
        var policy = LoudnessAnalysis;
        _ = Task.Run(async () =>
        {
            TrackAnalysis? found;
            try
            {
                found = await Analyzer.Cached(item.Id).ConfigureAwait(false);
                if (found is null && wanted && (policy == LoudnessAnalysisPolicy.All || (policy == LoudnessAnalysisPolicy.LocalFiles && item.IsLocal)))
                    found = await Analyzer.Analyze(item).ConfigureAwait(false);
            }
            catch (Exception)
            {
                return;
            }
            if (found is null) return;
            lock (gate)
            {
                if (disposed) return;
                // Una misura data a mano vale più di "silenzio".
                if (found.IntegratedLUFS is null && analyses.GetValueOrDefault(item.Id)?.IntegratedLUFS is { } hint)
                    found = found with { IntegratedLUFS = hint };
                analyses[item.Id] = found;
                // Scoperto a brano già partito: ci si arriva piano, in cinque secondi.
                ReapplyGain(5);
                // Un brano misurato in più cambia la stima del suo album.
                RefreshAlbumLoudness(item);
            }
            Flush();
        });
    }

    /// <summary>Rilegge la stima del volume dell'album di un brano dalle misure ricordate. Solo col modo album acceso; un volume dato a mano resta quello.</summary>
    private void RefreshAlbumLoudness(EngineItem item)
    {
        if (!storedSettings.AlbumMode || storedSettings.Normalization == NormalizationTarget.Off || item.AlbumId is not { } album ||
            manualAlbums.Contains(album)) return;
        _ = Task.Run(async () =>
        {
            var estimate = await Analyzer.AlbumLoudness(album).ConfigureAwait(false);
            if (estimate is not { } value) return;
            lock (gate)
            {
                if (disposed || manualAlbums.Contains(album)) return;
                if (albumLoudness.TryGetValue(album, out var known) && known.Lufs == value.Lufs && known.Peak == value.TruePeakDB) return;
                albumLoudness[album] = (value.Lufs, value.TruePeakDB);
                ReapplyGain(5);
            }
            Flush();
        });
    }

    // Uscite audio

    private void RefreshDevices()
    {
        SetOutputDevices(deviceProvider.Devices());
        SetOutputLatency(output.Latency);
        deviceKey = storedDeviceUid ?? deviceProvider.DefaultDeviceUid();
    }

    private void DevicesChangedBySystem()
    {
        lock (gate)
        {
            if (disposed) return;
            DevicesChanged();
        }
        Flush();
    }

    private void DevicesChanged()
    {
        var previousKey = deviceKey;
        RefreshDevices();
        // Se l'uscita scelta è sparita (cuffie staccate) si torna a quella di sistema.
        if (storedDeviceUid is { } chosen && !outputDevices.Any(d => d.Uid == chosen))
        {
            storedDeviceUid = null;
            output.SelectDevice(null);
            RefreshDevices();
        }
        Changed(nameof(OutputDeviceUid));
        if (deviceKey == previousKey || !storedSettings.RememberEQPerDevice || deviceKey is not { } key) return;
        if (storedSettings.DeviceEQ.TryGetValue(key, out var remembered))
        {
            if (remembered == storedSettings.Eq) return;
            storedSettings = storedSettings with { Eq = remembered };
            foreach (var deck in Decks) deck.Chain.SetEQ(remembered);
        }
        else
        {
            storedSettings = storedSettings.RememberingEQ(key, storedSettings.Eq);
        }
        Changed(nameof(Settings));
    }

    private void OutputStopped(object? sender, Exception? error)
    {
        lock (gate)
        {
            outputPlaying = false;
            if (disposed) return;
            // Il dispositivo scelto è sparito o si è rotto: si riprova una volta con quello di sistema. Se si rompe anche
            // quello si resta fermi: il prossimo Play riprova.
            if (storedDeviceUid is not null)
            {
                storedDeviceUid = null;
                output.SelectDevice(null);
                Changed(nameof(OutputDeviceUid));
                if (Decks.Any(IsStarted)) EnsureOutputPlaying();
            }
        }
        Flush();
    }

    private void EnsureOutputPlaying()
    {
        lastAudible = DateTime.UtcNow;
        if (outputPlaying) return;
        outputPlaying = true;
        output.Play();
        SetOutputLatency(output.Latency);
    }

    /// <summary>Senza niente da suonare da un secondo, l'uscita si ferma: il dispositivo non resta occupato per niente.</summary>
    private void UpdateOutputActivity()
    {
        var busy = AnyDeckBusy();
        if (busy)
        {
            lastAudible = DateTime.UtcNow;
            return;
        }
        if (outputPlaying && (DateTime.UtcNow - lastAudible).TotalSeconds > 1)
        {
            outputPlaying = false;
            output.Pause();
        }
    }

    // Livelli e spettro

    private void UpdateMeters(bool playing)
    {
        if (!storedMetering) return;
        var stamp = DateTime.UtcNow;
        var elapsed = Math.Min(Math.Max((stamp - lastMeterUpdate).TotalSeconds, 0), 1);
        lastMeterUpdate = stamp;
        if (!playing)
        {
            // Niente audio (pausa, caricamento): le lancette scendono col tempo che passa davvero.
            if (meters is not null)
            {
                meters.Decay(elapsed);
                SetLevels(meters.Levels);
                SetSpectrum(meters.Bands.ToArray());
            }
            return;
        }
        meters ??= new MeterState(Rate);
        long now;
        // La resa lavora in anticipo: dal nastro si prende il tratto che sta suonando adesso.
        lock (renderer.Sync) now = renderer.Clock - renderer.PendingFrames - latencyFrames;
        meters.Update(renderer.MeterRing, now);
        SetLevels(meters.Levels);
        SetSpectrum(meters.Bands.ToArray());
    }

    // Aiuti

    private long Frames(double seconds) => (long)Rounding.Nearest(Math.Max(seconds, 0) * Rate);

    private double ClampedPosition(double time) => duration > 0 ? Math.Min(Math.Max(time, 0), duration) : Math.Max(time, 0);

    /// <summary>La posizione che si sente adesso: quella resa meno quello che aspetta di suonare. Sotto il lucchetto della resa.</summary>
    private double AudiblePosition(Deck deck)
    {
        var frames = deck.Position;
        if (deck.Running && deck.StartClock <= renderer.Clock)
        {
            var behind = renderer.PendingFrames + latencyFrames;
            frames = Math.Max(deck.SegmentStart, deck.Position - behind);
        }
        return frames / (double)Rate;
    }

    private void SetState(EngineState value) { if (state != value) { state = value; Changed(nameof(State)); } }
    private void SetPosition(double value) { if (!position.Equals(value)) { position = value; Changed(nameof(Position)); } }
    private void SetDuration(double value) { if (!duration.Equals(value)) { duration = value; Changed(nameof(Duration)); } }
    private void SetCurrentItem(EngineItem? value) { if (currentItem != value) { currentItem = value; Changed(nameof(CurrentItem)); } }
    private void SetPreparedItem(EngineItem? value) { if (preparedItem != value) { preparedItem = value; Changed(nameof(PreparedItem)); } }
    private void SetLevels(Levels value) { if (levels != value) { levels = value; Changed(nameof(Levels)); } }
    private void SetSpectrum(IReadOnlyList<float> value) { spectrum = value; Changed(nameof(Spectrum)); }
    private void SetOutputLatency(double value)
    {
        latencyFrames = (long)Math.Round(Math.Max(value, 0) * Rate);
        if (!outputLatency.Equals(value)) { outputLatency = value; Changed(nameof(OutputLatency)); }
    }

    private void SetBufferedRanges(IReadOnlyList<TimeRange> value)
    {
        if (bufferedRanges.SequenceEqual(value)) return;
        bufferedRanges = value;
        Changed(nameof(BufferedRanges));
    }

    private void SetOutputDevices(IReadOnlyList<OutputDevice> value)
    {
        if (outputDevices.SequenceEqual(value)) return;
        outputDevices = value;
        Changed(nameof(OutputDevices));
    }

    private void Changed(string name) => pendingProperties.Add(name);

    private void Emit(AudioEngineEvent e)
    {
        events.Writer.TryWrite(e);
        pendingEvents.Add(e);
    }

    /// <summary>Consegna eventi e cambi raccolti, fuori dai lucchetti del motore e nell'ordine in cui sono nati.</summary>
    private void Flush()
    {
        lock (dispatchGate)
        {
            List<AudioEngineEvent> eventsToSend;
            HashSet<string> properties;
            List<IDisposable> toDispose;
            lock (gate)
            {
                if (pendingEvents.Count == 0 && pendingProperties.Count == 0 && trash.Count == 0) return;
                eventsToSend = pendingEvents;
                properties = pendingProperties;
                toDispose = trash;
                pendingEvents = [];
                pendingProperties = [];
                trash = [];
            }
            foreach (var item in toDispose)
            {
                try { item.Dispose(); } catch (Exception) { }
            }
            if (eventsToSend.Count == 0 && properties.Count == 0) return;
            if (eventContext is { } context) context.Post(_ => Deliver(eventsToSend, properties), null);
            else Deliver(eventsToSend, properties);
        }
    }

    private void Deliver(List<AudioEngineEvent> list, HashSet<string> properties)
    {
        foreach (var e in list)
        {
            switch (e)
            {
                case AudioEngineEvent.ItemEnded ended: OnItemEnded?.Invoke(ended.Item); break;
                case AudioEngineEvent.Transition transition: OnTransition?.Invoke(transition.From, transition.To); break;
                case AudioEngineEvent.NeedsNext needs: OnNeedsNext?.Invoke(needs.After); break;
                case AudioEngineEvent.Failed failed: OnFailed?.Invoke(failed.Item, failed.Message); break;
            }
        }
        var handler = PropertyChanged;
        if (handler is null) return;
        foreach (var name in properties) handler(this, new PropertyChangedEventArgs(name));
    }

    // Per le prove

    /// <summary>Come stanno i due deck adesso.</summary>
    internal (EngineItem? Item, bool Started, bool Ready, bool Retiring)[] DeckStates()
    {
        lock (gate)
        {
            lock (renderer.Sync) return Decks.Select(d => (d.Item, d.Running, d.IsReady, d.IsRetiring)).ToArray();
        }
    }

    internal Deck[] DecksForTests => Decks;
    internal EngineRenderer RendererForTests => renderer;
}
