// Traduzione di apps/mac/Sources/App/Stato/Server.swift.
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using PlayerCloud;
using PlayerModels;

namespace App.Stato;

/// <summary>Un invito a una jam: il codice della stanza e chi l'ha mandato.</summary>
public sealed record InvitoJam(string Codice, Persona Da, DateTimeOffset Quando);

/// <summary>
/// Il server dell'app: un client solo, la sessione nella Gestione credenziali, il controllo all'avvio, l'ascolto
/// raccontato agli amici e al tempo della classifica, i ritorni dal browser. Le pagine non lo vedono: parlano coi servizi.
///
/// Come sul Mac tutto passa dal filo dell'interfaccia: i metodi si chiamano da lì, e dopo ogni attesa si torna lì.
/// </summary>
public sealed class Server : Osservabile
{
    /// <summary>
    /// Il server dell'app, creato al primo uso. Non può essere un campo statico con un valore iniziale: i campi statici
    /// prendono il loro valore nell'ordine in cui sono scritti, e questo veniva prima di <see cref="Scelto"/>. Il
    /// costruttore leggeva <see cref="Scelto"/> quando valeva ancora falso, <see cref="InUso"/> restava falso per sempre e
    /// <see cref="Apri"/> buttava via il biglietto di Google e di Discord senza dire niente (né controllo all'avvio, né
    /// sessione ritrovata).
    /// </summary>
    public static Server Comune => comune.Value;
    static readonly Lazy<Server> comune = new(() => new Server());

    public enum StatoServer
    {
        /// <summary>All'avvio, mentre si chiede al server se c'è.</summary>
        Controllo,
        /// <summary>Il server non risponde: la pagina d'accesso lo dice e offre di riprovare.</summary>
        Irraggiungibile,
        Pronto,
    }

    /// <summary>
    /// I servizi del server, tranne con <c>DATI_PROVA=1</c> (l'ambiente non cambia mentre l'app gira). Letto ogni volta,
    /// così non dipende dall'ordine in cui la classe prepara i suoi campi statici.
    /// </summary>
    public static bool Scelto => Environment.GetEnvironmentVariable("DATI_PROVA") != "1";

    /// <summary>Sul Mac vero negli scatti fuori schermo; su Windows non c'è: si tiene il nome per stare al passo col Mac.</summary>
    public static bool FuoriSchermo => false;

    /// <summary>L'indirizzo scritto nelle Impostazioni; vuoto per quello di serie. Resta fra un avvio e l'altro.</summary>
    public static string IndirizzoSalvato
    {
        get => Preferenze.Testo("server") ?? "";
        set => Preferenze.Imposta("server", string.IsNullOrWhiteSpace(value) || value.Trim() == Marchio.Server ? null : value.Trim());
    }

    /// <summary>L'indirizzo del server: <c>SERVER</c> nell'ambiente (prove), se no quello delle Impostazioni, se no quello di serie.</summary>
    public static Uri Indirizzo
    {
        get
        {
            var scritto = (Environment.GetEnvironmentVariable("SERVER") ?? (IndirizzoSalvato.Length == 0 ? Marchio.Server : IndirizzoSalvato)).Trim();
            return Uri.TryCreate(scritto, UriKind.Absolute, out var url) && url.Scheme is "http" or "https" ? url : new Uri(Marchio.Server);
        }
    }

    /// <summary>Vero se l'app è davanti (la imposta la finestra). Senza, il controllo periodico non chiede niente.</summary>
    public static Func<bool> AppDavanti { get; set; } = () => true;

    StatoServer stato = StatoServer.Controllo;
    bool inUso = Scelto;
    string? avvisoAccesso;
    InvitoJam? invitoJam;
    readonly HashSet<string> notificheViste = [];

    /// <summary>Lo cambia il controllo dell'avvio (<see cref="Controlla"/>); le prove lo mettono a mano, senza chiedere al server vero.</summary>
    public StatoServer Stato { get => stato; internal set => Imposta(ref stato, value); }
    /// <summary>Vero finché l'app usa i servizi del server; falso dopo «Use demo data».</summary>
    public bool InUso { get => inUso; private set => Imposta(ref inUso, value); }
    /// <summary>Una riga per la pagina d'accesso: un ritorno da Discord andato male, una sessione scaduta.</summary>
    public string? AvvisoAccesso { get => avvisoAccesso; set => Imposta(ref avvisoAccesso, value); }
    /// <summary>L'ultimo invito a una jam arrivato da un amico e non ancora usato: la Home lo mostra.</summary>
    public InvitoJam? InvitoJam { get => invitoJam; set => Imposta(ref invitoJam, value); }

    public ServerAccount Account { get; }
    public ServerSociale Sociale { get; }
    public ServerLibreria Libreria { get; }
    public AppModel? App { get; private set; }

    /// <summary>
    /// Apre un indirizzo nel browser di sistema: solo https, o il server scelto (che in prova può essere http). Un
    /// indirizzo che arriva dal server non diventa mai un file o un programma da aprire. Le prove lo sostituiscono.
    /// Se non si apre lancia un'eccezione: chi aspetta il ritorno dal browser lo dice subito, invece di aspettare cinque
    /// minuti una pagina che non c'è.
    /// </summary>
    public Action<Uri> ApriNelBrowser { get; set; } = url =>
    {
        if (!SiApreNelBrowser(url)) throw new InvalidOperationException("This address doesn't open in the browser.");
        Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true });
    };

    /// <summary>Vero se l'indirizzo si può dare al browser: https (<see cref="PlayerCore.RemoteAddress"/>) o sul server scelto.</summary>
    public static bool SiApreNelBrowser(Uri url) =>
        PlayerCore.RemoteAddress.IsAllowed(url) ||
        (url.IsAbsoluteUri && url.Scheme is "http" or "https" && Uri.Compare(url, Indirizzo, UriComponents.SchemeAndServer, UriFormat.Unescaped, StringComparison.OrdinalIgnoreCase) == 0);

    /// <summary>Porta davanti la finestra dell'app dopo un ritorno dal browser (la imposta la finestra).</summary>
    public Action? PortaDavanti { get; set; }

    /// <summary>Il giro con Discord o Google partito e non ancora tornato: il segreto per scambiare il biglietto.</summary>
    public DiscordAttempt? DiscordInCorso { get; set; }

    ApiClient? client;
    PresenceReporter? reporter;
    CancellationTokenSource? eventi;
    CancellationTokenSource? giroAmici;
    DateTimeOffset ultimoControllo = DateTimeOffset.MinValue;

    Server()
    {
        Account = new ServerAccount(this);
        Sociale = new ServerSociale(this);
        Libreria = new ServerLibreria(this);
    }

    // MARK: Client

    public ApiClient Client => client ?? Costruisci();

    public PresenceReporter Reporter
    {
        get
        {
            _ = Client;
            return reporter!;
        }
    }

    /// <summary>
    /// Solo per le prove: un client nuovo verso un altro server (uno finto su 127.0.0.1) e con un altro deposito del
    /// token. Senza argomenti torna a quelli di serie.
    /// </summary>
    internal void Ricostruisci(Uri? indirizzo = null, ISessionStore? deposito = null) => Costruisci(indirizzo, deposito);

    ApiClient Costruisci(Uri? indirizzo = null, ISessionStore? deposito = null)
    {
        var identita = new PlayerCloud.ClientIdentity(Marchio.Nome, Marchio.Versione, Environment.MachineName);
        // troppe richieste in poco tempo (un import grande): si aspetta e si riprova da soli, senza errori a metà
        var nuovo = new ApiClient(indirizzo ?? Indirizzo, identita, store: new DepositoControllato(deposito ?? Portachiavi.Deposito()), retry: RetryPolicy.Standard);
        var vecchio = reporter;
        client = nuovo;
        // la presenza si ripete ogni 5 minuti mentre suona (i cambi partono subito); il server può chiedere altro
        reporter = new PresenceReporter(nuovo, configuration: new PresenceReporterConfiguration(heartbeat: 300));
        vecchio?.Reset();
        eventi?.Cancel();
        var fine = new CancellationTokenSource();
        eventi = fine;
        _ = AscoltaSessione(nuovo, fine.Token);
        return nuovo;
    }

    async Task AscoltaSessione(ApiClient nuovo, CancellationToken fine)
    {
        try
        {
            await foreach (var evento in nuovo.SessionEvents().WithCancellation(fine))
            {
                if (fine.IsCancellationRequested || client != nuovo) return;
                switch (evento)
                {
                    case SessionEvent.Expired: Staccato(scaduta: true); break;
                    case SessionEvent.SignedOut: Staccato(scaduta: false); break;
                }
            }
        }
        catch (OperationCanceledException) { }
    }

    // MARK: Avvio

    /// <summary>
    /// Mette i servizi del server al posto di account, amici, libreria e jam. Catalogo, impostazioni e scoperta restano
    /// quelli che l'AppModel ha già scelto.
    /// </summary>
    public void Collega(AppModel app)
    {
        App = app;
        app.Servizi.Account = Account;
        app.Servizi.Sociale = Sociale;
        app.Servizi.Libreria = Libreria;
        app.Servizi.Jam = new JamVera(Client, app.Lettore);
    }

    /// <summary>All'avvio: le classifiche del catalogo per la Home e, intanto, il controllo del server e della sessione.</summary>
    public async Task Avvia(AppModel app)
    {
        App = app;
        _ = Classifiche(app);
        await Controlla();
    }

    static async Task Classifiche(AppModel app)
    {
        if (app.PerTe.Count > 0) return;
        try
        {
            if (await app.Servizi.Scoperta.Charts() is not { } classifiche || app.PerTe.Count > 0) return;
            app.PerTe = classifiche.Tracks;
            app.Riprendi = classifiche.Albums.Take(6).ToList();
        }
        catch (Exception) { }
    }

    /// <summary>Il server c'è? E la sessione salvata vale ancora? «Try again» passa di qui.</summary>
    public async Task Controlla()
    {
        if (!InUso) return;
        Stato = StatoServer.Controllo;
        // l'indirizzo può essere cambiato nelle Impostazioni: senza una sessione aperta si riparte da quello nuovo
        if (client is not null && client.BaseUrl != Indirizzo && Account.Account is null) Costruisci();
        try
        {
            if (!await Client.HealthAsync())
            {
                DiarioAccesso.Scrivi("start", "server not healthy");
                Stato = StatoServer.Irraggiungibile;
                return;
            }
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi("start", $"server unreachable: {DiarioAccesso.Descrivi(errore)}");
            Stato = StatoServer.Irraggiungibile;
            return;
        }
        try
        {
            var user = await Client.RestoreSessionAsync();
            DiarioAccesso.Scrivi("start", user is null ? "server ok, no saved session" : "server ok, saved session restored");
            if (user is not null) await Entrato(user);
            Stato = StatoServer.Pronto;
        }
        catch (Exception errore)
        {
            // la rete è caduta proprio adesso: il token resta dov'è, si riprova
            DiarioAccesso.Scrivi("start", $"session check failed: {DiarioAccesso.Descrivi(errore)}");
            Stato = StatoServer.Irraggiungibile;
        }
    }

    /// <summary>Lascia il server e passa ai dati di prova (nelle build di sviluppo, «Use demo data»).</summary>
    public async Task UsaDatiDiProva()
    {
        if (App is not { } app) return;
        InUso = false;
        giroAmici?.Cancel();
        giroAmici = null;
        var prova = ServiziProva.DiProva(app.Rete);
        app.Servizi = new Servizi
        {
            Catalogo = app.Servizi.Catalogo, Impostazioni = app.Servizi.Impostazioni, Scoperta = app.Servizi.Scoperta,
            Account = prova.Account, Sociale = prova.Sociale, Libreria = prova.Libreria, Jam = prova.Jam, Mondo = prova.Mondo,
        };
        InvitoJam = null;
        await Dimostrazione.Carica(app);
    }

    // MARK: Sessione

    /// <summary>
    /// Una sessione appena aperta (o ritrovata): prima si legge quello che serve, poi si apre la finestra. I cuori
    /// arrivano nel lettore prima che le pagine li possano confrontare.
    /// </summary>
    public async Task Entrato(PrivateUser user)
    {
        Sociale.Ricorda(user);
        // quello che si legge dopo l'accesso non ferma l'accesso: la sessione c'è già, le pagine lo rileggono da sole
        try { await Sincronizza(); }
        catch (Exception errore) { DiarioAccesso.Scrivi("sync", $"after sign-in: {DiarioAccesso.Descrivi(errore)}"); }
        Account.Account = Converti.AccountDa(user);
        Account.CodiceDiProva = null;
        AvvisoAccesso = null;
        Stato = StatoServer.Pronto;
        AvviaGiroAmici();
    }

    static async Task<T?> Forse<T>(Task<T> lavoro) where T : class
    {
        try { return await lavoro; }
        catch (Exception) { return null; }
    }

    /// <summary>Profilo, playlist, cuori e amici in ascolto, nei posti dove l'app li cerca.</summary>
    public async Task Sincronizza()
    {
        if (App is not { } app) return;
        var cuori = Libreria.CaricaCuori();
        var liste = Forse(Libreria.Playlist());
        var amici = Forse(Sociale.AmiciInAscolto());
        var profilo = Forse(Sociale.Profilo(null));
        await cuori;
        if (await liste is { } lette) app.Playlist = lette.Select(l => new PlaylistBreve(l.Id, l.Titolo, l.Figura)).ToList();
        app.Amici = await amici ?? [];
        if (await profilo is { } mio) app.Profilo = mio;
        await app.Scaffale.Cambiata();
    }

    /// <summary>Uscita, per scelta o perché il server non riconosce più la sessione: si torna all'accesso pulito.</summary>
    public void Staccato(bool scaduta)
    {
        var cera = Account.Account is not null;
        Account.Account = null;
        Account.CodiceDiProva = null;
        Sociale.Dimentica();
        Libreria.Dimentica();
        DiscordInCorso = null;
        giroAmici?.Cancel();
        giroAmici = null;
        reporter?.Reset();
        // l'invito e la jam erano dell'account di prima: restavano lì per chi entrava dopo
        InvitoJam = null;
        if (App is { } app)
        {
            if (app.Servizi.Jam.Stato is not null) _ = EsciDallaJam(app);
            // chi stavo ascoltando, e chi ascoltava me, erano dell'account di prima
            if (app.Ascolto.Attivo) app.Ascolto.Ferma();
            app.Ascoltatori = Ascoltatori.Nessuno;
            app.Profilo = null;
            app.Amici = [];
            app.Playlist = [];
            app.Lettore.Preferiti.Clear();
            app.Lettore.PreferitiCambiati();
            app.Foglio = null;
            app.Pannello = null;
        }
        if (scaduta && cera) AvvisoAccesso = "You were signed out. Sign in again.";
    }

    public async Task Esci()
    {
        // prima si ferma l'orologio dell'ascolto e si toglie il brano agli amici, poi si chiude la sessione
        if (reporter is { } r)
        {
            try { await r.ClearAsync(); } catch (Exception) { }
        }
        // dalla jam si esce finché la sessione vale ancora, così la stanza lo sa
        if (App is { } app && app.Servizi.Jam.Stato is not null) await EsciDallaJam(app);
        // e si smette di ascoltare qualcuno, così non resta nella sua lista per altri 45 secondi
        if (App is { } chi && chi.Ascolto.Attivo) await chi.Ascolto.FermaEAspetta();
        try { await Client.LogoutAsync(); } catch (Exception) { }
        Staccato(scaduta: false);
    }

    static async Task EsciDallaJam(AppModel app)
    {
        try { await app.Servizi.Jam.Esci(); } catch (Exception) { }
    }

    /// <summary>
    /// Il controllo periodico: inviti alle jam e amici in ascolto, in una richiesta sola (<c>GET /v1/me/pulse</c>).
    ///
    /// È la voce che costa di più al server quando le persone sono tante, quindi: il primo subito dopo l'accesso, poi
    /// ogni <c>pulse_seconds</c> (li decide il server, di base due minuti), e solo con l'app davanti e qualcuno al
    /// computer. In sottofondo, o dopo 10 minuti senza toccare tastiera e mouse, non si chiede niente. Tornando all'app
    /// si controlla subito (<see cref="AppTornataDavanti"/>), ma non più di una volta al minuto.
    /// </summary>
    void AvviaGiroAmici()
    {
        giroAmici?.Cancel();
        giroAmici = null;
        if (FuoriSchermo) return;
        var fine = new CancellationTokenSource();
        giroAmici = fine;
        _ = GiroAmici(fine.Token);
    }

    async Task GiroAmici(CancellationToken fine)
    {
        double attesa = 0;
        try
        {
            while (!fine.IsCancellationRequested)
            {
                if (attesa > 0) await Task.Delay(TimeSpan.FromSeconds(attesa), fine);
                if (fine.IsCancellationRequested || Account.Account is null) return;
                attesa = 120;
                if (!AppDavanti() || !QualcunoAlComputer) continue;
                attesa = await ControlloPeriodico() ?? attesa;
            }
        }
        catch (OperationCanceledException) { }
    }

    /// <summary>La finestra è tornata davanti: si controlla subito, ma non più di una volta al minuto. La chiama la finestra.</summary>
    public void AppTornataDavanti()
    {
        if (Account.Account is null || giroAmici is null) return;
        if (DateTimeOffset.UtcNow - ultimoControllo >= TimeSpan.FromSeconds(60)) _ = ControlloPeriodico();
    }

    /// <summary>Vero se tastiera, mouse o tocco sono stati usati negli ultimi 10 minuti. Fuori da Windows non si sa: vero.</summary>
    static bool QualcunoAlComputer
    {
        get
        {
#if WINDOWS
            if (OperatingSystem.IsWindows())
            {
                var info = new UltimoInput { Misura = (uint)Marshal.SizeOf<UltimoInput>() };
                if (GetLastInputInfo(ref info))
                {
                    var fermo = unchecked((uint)Environment.TickCount - info.Tempo);
                    return fermo < 600_000;
                }
            }
#endif
            return true;
        }
    }

#if WINDOWS
    [StructLayout(LayoutKind.Sequential)]
    struct UltimoInput
    {
        public uint Misura;
        public uint Tempo;
    }

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetLastInputInfo(ref UltimoInput info);
#endif

    /// <summary>
    /// Una richiesta: inviti, amici in ascolto e i tempi del server. Restituisce fra quanti secondi rifarla. L'ora del
    /// tentativo si segna prima: se il server non risponde, tornare all'app non lo richiama a raffica.
    /// </summary>
    public async Task<double?> ControlloPeriodico()
    {
        ultimoControllo = DateTimeOffset.UtcNow;
        Pulse pulse;
        try { pulse = await Client.PulseAsync(); }
        catch (Exception) { return null; }
        LeggiInviti(pulse.Notifications);
        if (App is { } app)
        {
            app.Amici = Sociale.AmiciInAscolto(pulse.Activity);
            app.Ascoltatori = AscoltatoriDa(pulse.Listeners);
        }
        Reporter.SetHeartbeat(pulse.PresenceSeconds);
        return pulse.PulseSeconds;
    }

    /// <summary>Chi mi sta ascoltando, nella forma delle pagine.</summary>
    public Ascoltatori AscoltatoriDa(ListenersSummary chi) =>
        chi.Count <= 0 ? Ascoltatori.Nessuno
            : new Ascoltatori(chi.Count, chi.People.Select(p => Converti.Persona(p.User, StatoAmicizia.Nessuno, Client)).ToList());

    /// <summary>Cerca fra le notifiche l'ultimo invito a una jam non ancora visto.</summary>
    public void LeggiInviti(NotificationsPage pagina)
    {
        foreach (var notifica in pagina.Items)
        {
            if (notifica.Read || !notificheViste.Add(notifica.Id)) continue;
            if (notifica.Payload is not NotificationPayload.JamInvite { Code: var codice } || notifica.From is not { } da) continue;
            if (InvitoJam is null || InvitoJam.Quando < notifica.CreatedAt.Date)
                InvitoJam = new InvitoJam(codice, Converti.Persona(da, StatoAmicizia.Amico, Client), notifica.CreatedAt.Date);
        }
    }

    // MARK: Ascolto

    /// <summary>
    /// Dal lettore: cosa suona. Il reporter decide quando chiamare il server (ai cambi, e ogni <c>presence_seconds</c>).
    /// La riservatezza la fa rispettare il server: con la condivisione spenta tiene solo il tempo, mai il brano.
    /// </summary>
    public void Racconta(Track? brano, double posizione, double durata, bool suona)
    {
        if (!InUso || Account.Account is null) return;
        Reporter.Update(brano, posizione, suona);
    }

    // MARK: Ritorni dal browser

    /// <summary>
    /// <c>&lt;schema&gt;://accesso?ticket=…</c> dopo l'accesso con Discord o con Google, <c>&lt;schema&gt;://discord?ticket=…</c>
    /// dopo il collegamento di Discord. Sono i ritorni che riaprono l'app da fuori: l'accesso dalla pagina d'accesso non
    /// passa di qui, aspetta lo scambio lui stesso (<see cref="EntraColBiglietto"/>). Quello che va male finisce in
    /// <see cref="AvvisoAccesso"/>, che la pagina d'accesso mostra, e nel diario.
    /// </summary>
    public void Apri(Uri url)
    {
        DiscordCallback ritorno;
        try
        {
            ritorno = DiscordCallback.Parse(url, Marchio.Schema);
        }
        catch (DiscordCallback.ParseError errore) when (errore.Kind == DiscordCallback.ParseErrorKind.NotACallback)
        {
            return;
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi("return", $"callback not readable: {DiarioAccesso.Descrivi(errore)}");
            AvvisoAccesso = "The sign-in didn't come back right. Try again.";
            return;
        }
        if (!InUso)
        {
            DiarioAccesso.Scrivi("return", "ignored: demo data in use");
            return;
        }
        switch (ritorno.Kind)
        {
            case DiscordAttemptKind.SignIn:
                if (DiscordInCorso is not { Kind: DiscordAttemptKind.SignIn } tentativo)
                {
                    DiarioAccesso.Scrivi("return", "sign-in callback without an attempt in progress");
                    AvvisoAccesso = "This sign-in has expired. Try again.";
                    return;
                }
                DiscordInCorso = null;
                _ = ScambiaDaFuori(ritorno.Ticket, tentativo);
                break;
            case DiscordAttemptKind.Link:
                if (DiscordInCorso is not { Kind: DiscordAttemptKind.Link } collegamento)
                {
                    DiarioAccesso.Scrivi("return", "link callback without an attempt in progress");
                    return;
                }
                DiscordInCorso = null;
                _ = FinisciCollegamento(ritorno.Ticket, collegamento.Verifier);
                break;
        }
        PortaDavanti?.Invoke();
    }

    /// <summary>Google o Discord, dall'indirizzo con cui il giro è partito: serve solo alle parole degli avvisi.</summary>
    static string Fornitore(DiscordAttempt tentativo) =>
        tentativo.Url.AbsoluteUri.Contains("google", StringComparison.OrdinalIgnoreCase) ? "Google" : "Discord";

    async Task ScambiaDaFuori(string biglietto, DiscordAttempt tentativo)
    {
        try { await EntraColBiglietto(biglietto, tentativo.Verifier, Fornitore(tentativo)); }
        catch (Exception errore) { AvvisoAccesso = Testi.Errore(errore); }
    }

    /// <summary>
    /// Il biglietto tornato dal browser diventa la sessione (<c>POST /v1/auth/exchange</c>, col segreto del giro), poi si
    /// entra. Se non va lancia un <see cref="Avviso"/> già in parole semplici, e lo scrive nel diario: chi aspetta (la
    /// pagina d'accesso) lo mostra, niente resta in silenzio.
    /// </summary>
    internal async Task EntraColBiglietto(string biglietto, string segreto, string nome)
    {
        var dove = nome.ToLowerInvariant();
        DiscordSignIn esito;
        try
        {
            esito = await Client.ExchangeDiscordTicketAsync(biglietto, segreto);
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi(dove, $"exchange failed: {DiarioAccesso.Descrivi(errore)}");
            if (errore is ApiError { Kind: ApiErrorKind.InvalidTicket }) throw new Avviso($"The {nome} sign-in expired. Try again.");
            throw Testi.Avviso(errore);
        }
        DiarioAccesso.Scrivi(dove, "exchange ok, session saved");
        await Entrato(esito.User);
        DiarioAccesso.Scrivi(dove, esito.NeedsHandleReview ? "signed in, @name still to choose" : "signed in");
    }

    async Task FinisciCollegamento(string biglietto, string segreto)
    {
        try
        {
            await Client.FinishDiscordLinkAsync(biglietto, segreto);
            if (App is { } app)
            {
                try { app.Profilo = await Sociale.Profilo(null); } catch (Exception) { }
            }
        }
        catch (Exception errore)
        {
            DiarioAccesso.Scrivi("discord", $"link finish failed: {DiarioAccesso.Descrivi(errore)}");
            AvvisoAccesso = Testi.Errore(errore);
        }
    }

    /// <summary>
    /// Lo stato di un indirizzo senza seguire i rinvii: l'inizio dell'accesso con Discord risponde 302 se è configurato,
    /// 404 <c>not_configured</c> se no. Così il browser si apre solo quando serve.
    /// </summary>
    public static async Task<(int Stato, string? Codice)> Sonda(Uri url)
    {
        using var gestore = new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false };
        using var http = new HttpClient(gestore) { Timeout = TimeSpan.FromSeconds(15) };
        using var risposta = await http.GetAsync(url);
        var dati = await risposta.Content.ReadAsByteArrayAsync();
        string? codice = null;
        try
        {
            using var documento = JsonDocument.Parse(dati);
            if (documento.RootElement.ValueKind == JsonValueKind.Object && documento.RootElement.TryGetProperty("error", out var errore) &&
                errore.ValueKind == JsonValueKind.String)
                codice = errore.GetString();
        }
        catch (JsonException) { }
        return ((int)risposta.StatusCode, codice);
    }
}
