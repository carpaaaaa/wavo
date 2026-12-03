// Traduzione di apps/mac/Sources/App/Stato/JamVera.swift.
using PlayerCloud;
using PlayerCore;
using PlayerModels;

namespace App.Stato;

/// <summary>
/// La jam vera: una stanza sul server, la sua coda e il suo tempo. Il lettore di questo computer la segue.
///
/// Il server tiene il tempo: dice dove era la riproduzione a una certa ora sua, e il client, che conosce lo scarto fra
/// il suo orologio e quello del server, calcola dove dovrebbe essere adesso. Ogni secondo il lettore viene allineato
/// (<see cref="Lettore.Allinea"/>): sotto il secondo e mezzo di scarto non si tocca niente, sopra si salta.
///
/// Finita la coda la musica non si ferma: il computer di chi ospita chiede i consigliati (lo stesso motore della
/// riproduzione automatica da soli) e li mette in fondo alla coda della stanza, così tutti sentono la stessa cosa. Vale
/// sempre, anche con «Autoplay off»: quell'interruttore è per chi ascolta da solo, la stanza è di tutti.
/// </summary>
public sealed class JamVera(ApiClient client, Lettore lettore) : Osservabile, IServizioJam, IStanza
{
    StatoJam? stato;
    string? rifiuto;
    JamClient? jam;
    CancellationTokenSource? giri;
    JamState? ultimo;
    string? mioId;
    string codice = "";
    /// <summary>Il titolo, la riga e se è pubblica: non passano dal WebSocket, si tengono qui e si rimettono in ogni stato.</summary>
    AnnuncioStanza annuncio = new();

    // La riproduzione automatica della stanza
    /// <summary>Le canzoni passate dalla coda della stanza da quando ci sono: anche quelle tolte a mano non tornano.</summary>
    readonly HashSet<string> sentiteQui = [];
    bool riforniscePending;
    /// <summary>L'ultimo elemento della coda da cui parte il rifornimento in corso: se la coda cambia in fondo non vale più.</summary>
    string? rifornimentoDopo;
    /// <summary>Cresce a ogni rifornimento e a ogni annullamento: la risposta di uno vecchio non parte mai.</summary>
    int tokenRifornimento;
    /// <summary>Da quale fine della coda si è già provato a continuare, e quando: con la stessa fine si riprova solo dopo un po'.</summary>
    (string Dopo, DateTimeOffset Quando)? ultimoTentativo;
    /// <summary>«Avanti» premuto sull'ultimo brano mentre tocca a me continuare: quale brano era, e quando.</summary>
    (string Voce, DateTimeOffset Quando)? avantiDa;
    /// <summary>Il server non conosce ancora <c>queue.autoplay</c> (risponde <c>unknown_type</c>): in questa stanza non si riprova.</summary>
    bool senzaAutoplay;
    DateTimeOffset? inviatoAutoplay;
    const int ConsigliatiPerVolta = 5;
    static readonly TimeSpan AttesaFraTentativi = TimeSpan.FromSeconds(20);

    // il diritto alle stanze pubbliche, letto da /v1/me al massimo una volta al minuto
    (bool Puo, DateTimeOffset Quando)? diritto;

    public StatoJam? Stato { get => stato; private set => Imposta(ref stato, value); }
    /// <summary>Un comando rifiutato dalla stanza (per esempio un ospite che non può comandare), da mostrare una volta.</summary>
    public string? Rifiuto { get => rifiuto; private set => Imposta(ref rifiuto, value); }
    public void RifiutoVisto() => Rifiuto = null;
    int tokenRifiuto;

    /// <summary>
    /// Un comando che la stanza non prende (o che non parte perché non lo prenderebbe): lo dicono il pannello della jam e la
    /// barra del lettore, per qualche secondo. Rimesso a null prima, così la stessa frase due volte si vede due volte.
    /// </summary>
    void Dici(string testo)
    {
        Rifiuto = null;
        Rifiuto = testo;
        var mio = ++tokenRifiuto;
        _ = Pulisci();

        async Task Pulisci()
        {
            await Task.Delay(TimeSpan.FromSeconds(4));
            if (tokenRifiuto == mio) Rifiuto = null;
        }
    }

    // MARK: IServizioJam

    public Task Apri() => Apri(new AnnuncioStanza());

    public async Task Apri(AnnuncioStanza voluto)
    {
        var nuova = await Prepara();
        var listing = Listing(voluto);
        var rientrata = false;
        try
        {
            var creata = await nuova.OpenAsync(listing: listing.IsEmpty ? null : listing);
            annuncio = Annuncio(creata.Listing);
        }
        catch (ApiError errore)
        {
            // Un titolo senza il diritto alle stanze pubbliche dice il suo perché
            if (errore.HostedJamCode is not { } ospitata) throw new Avviso(TestiJam.Frase(errore));
            // Ne ospito già una. Con dentro qualcuno (un mio altro dispositivo, amici rimasti) ci si rientra. Vuota (il
            // server la tiene a mio nome 5 minuti dopo che l'ultimo è uscito) si chiude e se ne apre una nuova: prima ci si
            // rientrava, e la jam «nuova» partiva con la coda di quella di prima.
            JamInfo? info = null;
            try { info = await client.JamAsync(ospitata); } catch (Exception) { }
            if (info is { People.Count: 0 })
            {
                await Chiudi(ospitata);
                var creata = await ApriDopoLaChiusura(nuova, listing.IsEmpty ? null : listing);
                annuncio = Annuncio(creata.Listing);
            }
            else
            {
                try { await nuova.JoinAsync(ospitata); }
                catch (Exception e) { throw new Avviso(TestiJam.Frase(e)); }
                rientrata = true;
            }
        }
        catch (JamError e) { throw new Avviso(TestiJam.Frase(e)); }
        Partito(nuova);
        if (rientrata)
        {
            // nella stanza di prima si mette il titolo appena scritto; senza titolo si tiene il suo. Prima com'è adesso:
            // si manda solo quello che cambia
            await LeggiAnnuncio();
            if (!listing.IsEmpty) await ImpostaAnnuncio(voluto);
        }
        else if (listing.Title is not null && annuncio.Titolo.Length == 0) throw new Avviso(TestiJam.SenzaTitoli);
    }

    /// <summary>Chiude per tutti una stanza mia in cui non sono: ci si entra, la si chiude, si esce.</summary>
    async Task Chiudi(string codiceVecchio)
    {
        var vecchia = new JamClient(client);
        try
        {
            await vecchia.JoinAsync(codiceVecchio);
            await vecchia.EndAsync();
        }
        catch (Exception) { /* già finita da sola: la nuova si apre lo stesso, o ApriDopoLaChiusura lo dice */ }
        await vecchia.LeaveAsync();
    }

    /// <summary>
    /// Apre la stanza nuova subito dopo aver chiuso la vecchia: il server la toglie dal registro appena riceve la chiusura,
    /// ma la risposta può arrivare un attimo prima. Si riprova qualche volta, poco dopo.
    /// </summary>
    static async Task<JamCreated> ApriDopoLaChiusura(JamClient nuova, JamListing? listing)
    {
        for (var tentativo = 1; ; tentativo++)
        {
            try { return await nuova.OpenAsync(listing: listing); }
            catch (ApiError errore) when (errore.HostedJamCode is not null && tentativo <= 5)
            {
                await Task.Delay(300 * tentativo);
            }
            catch (ApiError errore)
            {
                throw new Avviso(errore.HostedJamCode is not null ? "Couldn't start a new jam. Try again." : TestiJam.Frase(errore));
            }
            catch (JamError errore) { throw new Avviso(TestiJam.Frase(errore)); }
        }
    }

    /// <summary>
    /// Cambia titolo, riga e pubblica: parte solo quello che è diverso da com'è adesso. Così chi non ha (più) il diritto può
    /// togliere la stanza dai consigliati tenendo il titolo, o togliere il titolo: il server rifiuterebbe un titolo
    /// rimandato uguale (<c>supporters_only</c>), perché scegliere un titolo viene con un sostegno e toglierlo no.
    /// </summary>
    public async Task ImpostaAnnuncio(AnnuncioStanza nuovo)
    {
        if (codice.Length == 0) return;
        var voluto = Listing(nuovo);
        var adesso = Listing(annuncio);
        var titolo = voluto.Title == adesso.Title ? Field<string>.Unchanged : voluto.Title is { } t ? Field<string>.Set(t) : Field<string>.Clear;
        try
        {
            var aggiornata = await client.UpdateJamAsync(codice, titolo,
                                                         voluto.Description == adesso.Description ? null : voluto.Description,
                                                         voluto.Public == adesso.Public ? null : voluto.Public);
            annuncio = Annuncio(aggiornata.Listing);
            if (Stato is { } s) Stato = s with { Annuncio = annuncio };
        }
        catch (ApiError e) { throw new Avviso(TestiJam.Frase(e)); }
        if (voluto.Title is not null && annuncio.Titolo.Length == 0) throw new Avviso(TestiJam.SenzaTitoli);
    }

    public async Task<IReadOnlyList<StanzaPubblica>> StanzePubbliche()
    {
        var stanze = await client.PublicRoomsAsync();
        return stanze.Select(s => new StanzaPubblica
        {
            Codice = s.Code, Titolo = s.Title, Riga = s.Description,
            Ospite = new Persona
            {
                Id = s.Host.Id, Handle = s.Host.Handle, Nome = s.Host.DisplayName, Foto = Converti.Media(s.Host.Avatar, client),
                Colore = Converti.Colore(s.Host.Accent) ?? Converti.Tinta(s.Host.Id),
            },
            Ascoltano = s.Listeners, Brano = s.NowPlaying?.Title, Artista = s.NowPlaying?.Artist,
            Copertina = s.NowPlaying?.Artwork is { } a && Uri.TryCreate(a, UriKind.Absolute, out var u) ? u : null,
        }).ToList();
    }

    public async Task<bool> PuoAnnunciare()
    {
        if (diritto is { } d && DateTimeOffset.UtcNow - d.Quando < TimeSpan.FromMinutes(1)) return d.Puo;
        try
        {
            var io = await client.MeAsync();
            diritto = (io.Perks.Rooms, DateTimeOffset.UtcNow);
            return io.Perks.Rooms;
        }
        catch (Exception) { return diritto?.Puo ?? false; }
    }

    /// <summary>Il titolo e la riga della stanza in cui sono: il WebSocket non li porta, si leggono una volta entrati.</summary>
    async Task LeggiAnnuncio()
    {
        if (codice.Length == 0) return;
        try
        {
            var info = await client.JamAsync(codice);
            annuncio = Annuncio(info.Listing);
            if (Stato is { } s) Stato = s with { Annuncio = annuncio };
        }
        catch (Exception) { }
    }

    /// <summary>Titolo e riga come li vuole il server: senza spazi ai bordi e al massimo 40 e 80 code point.</summary>
    static JamListing Listing(AnnuncioStanza a)
    {
        var titolo = JamListing.Clipped(a.Titolo.Trim(), JamListing.MaxTitle).Trim();
        var riga = JamListing.Clipped(a.Riga.Replace('\n', ' ').Trim(), JamListing.MaxDescription);
        // una stanza pubblica senza titolo il server non la vuole: senza titolo non è pubblica
        return new JamListing(titolo.Length == 0 ? null : titolo, riga, a.Pubblica && titolo.Length > 0);
    }

    static AnnuncioStanza Annuncio(JamListing l) => new(l.Title ?? "", l.Description, l.Public);

    public async Task Entra(string codice)
    {
        var nuova = await Prepara();
        try
        {
            await nuova.JoinAsync(codice);
        }
        catch (ApiError errore) when (errore.Kind == ApiErrorKind.NotFound)
        {
            // 404: la stanza non c'è più (o c'è un blocco con chi la ospita): chi l'ha in una fila la toglie
            throw new StanzaChiusa();
        }
        catch (JamError errore) when (errore.Closure is JamClosure.NotFound or JamClosure.Ended)
        {
            // il biglietto è arrivato ma il socket ha trovato la stanza chiusa
            throw new StanzaChiusa();
        }
        catch (Exception errore) when (errore is not OperationCanceledException)
        {
            throw new Avviso(TestiJam.Frase(errore));
        }
        Partito(nuova);
        await LeggiAnnuncio();
    }

    public async Task Esci()
    {
        var vecchia = jam;
        // chi ospita ed è rimasto solo chiude la stanza: se no il server la tiene a suo nome per 5 minuti, e la prossima
        // «Start a jam» ci rientrava con la coda di prima
        var chiudere = Stato is { SonoIlPadrone: true } s && s.Persone.Count <= 1;
        Smetti();
        if (vecchia is null) return;
        if (chiudere) { try { await vecchia.EndAsync(); } catch (Exception) { } }
        await vecchia.LeaveAsync();
    }

    public async Task Aggiungi(IReadOnlyList<Track> brani)
    {
        if (jam is { } j) await j.AddAsync(brani);
    }

    public async Task Togli(string voce)
    {
        if (jam is { } j) await j.RemoveAsync(voce);
    }

    public async Task Imposta(bool ospitiAggiungono, bool ospitiControllano)
    {
        if (jam is { } j) await j.SettingsAsync(ospitiAggiungono, ospitiControllano);
    }

    public async Task Invita(IReadOnlyList<string> persone)
    {
        if (Stato?.Codice is not { } c) return;
        await client.InviteToJamAsync(c, persone);
        if (Stato is { } s) Stato = s with { Invitati = s.Invitati.Union(persone).ToHashSet() };
    }

    public async Task ImpostaSoloAmici(bool soloAmici)
    {
        if (jam is { } j) await j.SettingsAsync(onlyFriendsAdd: soloAmici);
    }

    // MARK: Dentro

    async Task<JamClient> Prepara()
    {
        if (jam is not null) await Esci();
        mioId = client.CurrentUser?.Id;
        // i miei amici, per sapere se posso aggiungere brani quando chi ospita lo permette solo agli amici
        try { amici = (await client.FriendsAsync()).Friends.Select(f => f.Id).ToHashSet(); }
        catch (Exception) { amici = new HashSet<string>(); }
        return new JamClient(client);
    }

    IReadOnlySet<string> amici = new HashSet<string>();

    /// <summary>Entrati: si ascolta la stanza, il lettore le passa i comandi, e ogni secondo si allinea il tempo.</summary>
    void Partito(JamClient nuova)
    {
        jam = nuova;
        codice = nuova.Code ?? "";
        lettore.Stanza = this;
        giri?.Cancel();
        var fine = new CancellationTokenSource();
        giri = fine;
        // prima ci si mette in ascolto, poi si applica lo stato che c'è già: uno che arriva in mezzo non va perso
        var eventi = nuova.Events();
        if (nuova.State is { } primo) Applica(primo);
        // tutti e due i giri partono da qui (dal filo dell'interfaccia) e ci tornano dopo ogni attesa
        _ = Ascolta(nuova, eventi, fine.Token);
        _ = Orologio(fine.Token);
    }

    async Task Ascolta(JamClient stanza, PlayerCloud.AsyncStream<JamEvent> eventi, CancellationToken fine)
    {
        try
        {
            await foreach (var evento in eventi.WithCancellation(fine))
            {
                if (fine.IsCancellationRequested || jam != stanza) return;
                switch (evento)
                {
                    case JamEvent.State s: Applica(s.Value); break;
                    case JamEvent.Error e: Rifiutato(e.Code); break;
                    case JamEvent.Status { Value: JamStatus.Closed }: Smetti(); return;
                }
            }
        }
        catch (OperationCanceledException) { }
    }

    async Task Orologio(CancellationToken fine)
    {
        try
        {
            while (!fine.IsCancellationRequested)
            {
                await Task.Delay(TimeSpan.FromSeconds(1), fine);
                Allinea();
            }
        }
        catch (OperationCanceledException) { }
    }

    void Smetti()
    {
        giri?.Cancel();
        giri = null;
        // finita la stanza (o uscito io) non parte più niente: nemmeno un rifornimento già chiesto al catalogo
        AnnullaRifornimento();
        sentiteQui.Clear();
        ultimoTentativo = null;
        avantiDa = null;
        senzaAutoplay = false;
        inviatoAutoplay = null;
        jam = null;
        ultimo = null;
        Stato = null;
        codice = "";
        annuncio = new AnnuncioStanza();
        if (ReferenceEquals(lettore.Stanza, this)) lettore.Stanza = null;
    }

    /// <summary>Lo stato della stanza nella forma delle pagine, e subito il lettore allineato.</summary>
    void Applica(JamState nuovo)
    {
        // la stanza passa a me (chi ospitava è uscito): titolo, riga e pubblica possono essere cambiati da quando sono
        // entrato, e la matita e ImpostaAnnuncio (che manda solo quello che cambia) li vogliono come sono adesso
        if (Stato is { SonoIlPadrone: false } && nuovo.HostId == mioId) _ = LeggiAnnuncio();
        ultimo = nuovo;
        foreach (var voce in nuovo.Queue) sentiteQui.Add(SongIdentity.Key(voce.Track));
        var persone = new Dictionary<string, Persona>();
        foreach (var p in nuovo.People) persone.TryAdd(p.UserId, PersonaDa(p));
        var coda = nuovo.Queue.Select(voce => new VoceRaccolta(voce.Id, voce.Track,
            voce.AddedBy is { } da && persone.TryGetValue(da, out var chi) ? chi : null, voce.AddedAt.Date, voce.Autoplay)).ToList();
        var corrente = nuovo.CurrentItem?.Track;
        var padrone = persone.TryGetValue(nuovo.HostId, out var h) ? h : new Persona { Id = nuovo.HostId, Handle = "", Nome = "" };
        Stato = new StatoJam
        {
            Codice = codice, Padrone = padrone, Persone = nuovo.People.Select(p => persone[p.UserId]).ToList(),
            Coda = coda, Corrente = corrente,
            OspitiAggiungono = nuovo.Settings.GuestsCanAdd, OspitiControllano = nuovo.Settings.GuestsCanControl,
            SoloAmiciAggiungono = nuovo.Settings.OnlyFriendsAdd, AmicoDelPadrone = amici.Contains(nuovo.HostId),
            SonoIlPadrone = nuovo.HostId == mioId, Invitati = Stato?.Invitati ?? new HashSet<string>(), Annuncio = annuncio,
        };
        SeguiAutoplay(nuovo);
        Allinea();
    }

    /// <summary>Il lettore suona quello che dice la stanza, dove dovrebbe essere adesso. Ogni secondo si guarda anche se la coda sta finendo.</summary>
    void Allinea()
    {
        if (jam is not { } stanza || ultimo is not { } stato) return;
        var atteso = stanza.ExpectedPosition();
        var brano = atteso is { } punto ? stato.Queue.FirstOrDefault(q => q.Id == punto.ItemId)?.Track : null;
        lettore.Allinea(brano, stato.Queue.Select(q => q.Track).ToList(), (atteso?.PositionMs ?? 0) / 1000.0, atteso?.Playing ?? false);
        RifornisciSeServe();
    }

    // MARK: Riproduzione automatica

    /// <summary>Un rifiuto della stanza: si mostra, salvo quelli della riproduzione automatica, che non ha fatto una persona.</summary>
    void Rifiutato(JamErrorCode codice)
    {
        if (codice.IsAutoplay) return;
        // un server di prima non conosce `queue.autoplay`: la coda finirà com'era, senza un avviso a ogni tentativo
        if (codice == JamErrorCode.UnknownType && inviatoAutoplay is { } inviato && DateTimeOffset.UtcNow - inviato < TimeSpan.FromSeconds(10))
        {
            senzaAutoplay = true;
            return;
        }
        // la coda cambiata subito qui (CambiaSubito) torna com'è nella stanza
        if (jam?.State is { } vero) Applica(vero);
        Dici(TestiJam.Frase(codice));
    }

    /// <summary>
    /// Ogni stato nuovo: un rifornimento partito da una fine della coda che non c'è più (o quando ospitavo io) si lascia; un
    /// «avanti» in attesa passa al brano dopo appena c'è; poi si guarda se serve continuare.
    /// </summary>
    void SeguiAutoplay(JamState nuovo)
    {
        if (riforniscePending && (rifornimentoDopo != (nuovo.Queue.Count > 0 ? nuovo.Queue[^1].Id : null) || mioId is null || !nuovo.IsHost(mioId)))
            AnnullaRifornimento();
        if (avantiDa is { } attesa)
        {
            if (nuovo.Current?.ItemId != attesa.Voce || DateTimeOffset.UtcNow - attesa.Quando > TimeSpan.FromSeconds(15)) avantiDa = null;
            else if ((nuovo.UpcomingCount ?? 0) > 0)
            {
                avantiDa = null;
                Comando(j => j.SkipAsync(new JamSkipTarget.Next()));
            }
        }
        RifornisciSeServe();
    }

    /// <summary>
    /// Se la coda della stanza sta finendo e tocca a me (ospito io), chiedo i consigliati e li mando alla stanza con la fine
    /// della coda che vedevo. La stanza li prende solo da chi ospita, e solo se la sua coda finisce ancora lì.
    /// </summary>
    void RifornisciSeServe(bool subito = false)
    {
        if (senzaAutoplay || riforniscePending || jam is not { } stanza || mioId is not { } io || ultimo is not { } stato || lettore.TrovaAltri is not { } trova
            || stato.AutoplayAnchor(io) is not { } fine) return;
        if (!subito && ultimoTentativo is { } prima && prima.Dopo == fine.Id && DateTimeOffset.UtcNow - prima.Quando < AttesaFraTentativi) return;
        ultimoTentativo = (fine.Id, DateTimeOffset.UtcNow);
        // si continua da quello che la stanza ha suonato: dall'ultimo brano, coi suoi artisti, mai una canzone già passata
        var recenti = stato.Queue.TakeLast(30).Select(q => q.Track).ToList();
        var evitare = new HashSet<string>(sentiteQui);
        foreach (var q in stato.Queue) evitare.Add(SongIdentity.Key(q.Track));
        var artistiRecenti = recenti.TakeLast(6).Select(SongIdentity.ArtistKey).ToHashSet();
        var mio = ++tokenRifornimento;
        riforniscePending = true;
        rifornimentoDopo = fine.Id;
        _ = Rifornisci();
        _ = Scadenza();

        async Task Rifornisci()
        {
            IReadOnlyList<Track> trovati;
            try { trovati = await trova(fine.Track, evitare, artistiRecenti, ConsigliatiPerVolta); }
            catch (Exception) { trovati = []; }
            if (mio != tokenRifornimento) return;
            riforniscePending = false;
            rifornimentoDopo = null;
            // niente brani senza durata (non passerebbero da soli al successivo e la stanza si fermerebbe) né doppioni
            var viste = new HashSet<string>(evitare);
            var buoni = trovati.Where(b => (b.Duration ?? 0) > 0 && viste.Add(SongIdentity.Key(b))).ToList();
            if (buoni.Count == 0 || jam != stanza) return;
            inviatoAutoplay = DateTimeOffset.UtcNow;
            // se nel frattempo la coda è cambiata in fondo, o la stanza è passata a un altro, la stanza non li prende
            try { await stanza.AutoplayAsync(buoni, fine.Id); } catch (Exception) { }
        }

        // un catalogo che non risponde non blocca per sempre: dopo 25 secondi si lascia, e si riprova più tardi
        async Task Scadenza()
        {
            await Task.Delay(TimeSpan.FromSeconds(25));
            if (mio == tokenRifornimento && riforniscePending) AnnullaRifornimento();
        }
    }

    void AnnullaRifornimento()
    {
        tokenRifornimento++;
        riforniscePending = false;
        rifornimentoDopo = null;
    }

    Persona PersonaDa(JamPerson p) => new()
    {
        Id = p.UserId, Handle = p.Handle, Nome = p.DisplayName, Foto = Converti.Media(p.Avatar, client),
        Colore = Converti.Colore(p.Accent) ?? Converti.Tinta(p.UserId), Amicizia = p.UserId == mioId ? StatoAmicizia.Io : StatoAmicizia.Nessuno,
    };

    void Comando(Func<JamClient, Task> lavoro)
    {
        if (jam is not { } stanza) return;
        _ = Fai();

        async Task Fai()
        {
            try { await lavoro(stanza); }
            catch (Exception errore) { Dici(TestiJam.Frase(errore)); }
        }
    }

    // MARK: I comandi del lettore vanno alla stanza

    public void Suona(double da) => Comando(j => j.PlayAsync(da));
    public void Pausa() => Comando(j => j.PauseAsync());
    public void Vai(double a) => Comando(j => j.SeekAsync(a));

    public void Avanti()
    {
        // sull'ultimo brano «avanti» non ha dove andare: se tocca a me continuare la musica, i consigliati si chiedono
        // subito e si passa al primo appena entra in coda (SeguiAutoplay)
        if (ultimo is { Current: { } corrente } stato && mioId is { } io && stato.UpcomingCount == 0 && stato.IsHost(io)
            && !senzaAutoplay && lettore.TrovaAltri is not null)
        {
            avantiDa = (corrente.ItemId, DateTimeOffset.UtcNow);
            RifornisciSeServe(subito: true);
            return;
        }
        Comando(j => j.SkipAsync(new JamSkipTarget.Next()));
    }

    public void Indietro() => Comando(j => j.SkipAsync(new JamSkipTarget.Previous()));

    /// <summary>Se posso comandare la musica: chi ospita sempre, gli altri se chi ospita lo permette.</summary>
    bool ComandoIo => ultimo is { } stato && mioId is { } io && stato.CanControl(io);

    /// <summary>
    /// La coda cambiata subito anche qui, prima che la stanza risponda: se no il lettore, allineato ogni secondo, la
    /// rimetterebbe com'era per un attimo. Il prossimo stato della stanza la sostituisce comunque.
    /// </summary>
    void CambiaSubito(List<PlaylistItem> coda)
    {
        if (ultimo is not { } stato) return;
        ultimo = stato with { Queue = new ValueList<PlaylistItem>(coda) };
        Allinea();
    }

    public void SuonaSubito(Track brano)
    {
        // chi non comanda la musica non la cambia: prima il brano toccato finiva in coda in silenzio e il salto veniva
        // rifiutato. Per proporlo c'è «Add to queue»
        if (!ComandoIo) { Dici("The host picks. Use Add to queue."); return; }
        var qualcosaSuona = ultimo?.Current is not null;
        Comando(async j =>
        {
            await j.AddAsync([brano], next: true);
            if (qualcosaSuona) await j.SkipAsync(new JamSkipTarget.Next());
            else await j.PlayAsync();
        });
    }

    public void Aggiungi(Track brano, bool subitoDopo)
    {
        if (Stato is { PossoAggiungere: false } s)
        {
            Dici(s.OspitiAggiungono ? "Only the host's friends add songs." : "Only the host adds songs.");
            return;
        }
        Comando(j => j.AddAsync([brano], subitoDopo));
    }

    /// <summary>Un brano della coda scelto con un clic: nella stanza si salta a quell'elemento, per tutti.</summary>
    public void SaltaA(int indice)
    {
        if (!ComandoIo) { Dici("Only the host picks what plays."); return; }
        if (ultimo is { } stato && indice >= 0 && indice < stato.Queue.Count)
        {
            var id = stato.Queue[indice].Id;
            Comando(j => j.SkipAsync(new JamSkipTarget.Item(id)));
        }
    }

    /// <summary>Toglie un brano che deve ancora suonare (<paramref name="posto"/> conta dai prossimi), dalla coda della stanza.</summary>
    public void TogliDaiProssimi(int posto)
    {
        if (ProssimiNellaStanza() is { } prossimi && posto >= 0 && posto < prossimi.Count)
        {
            var voce = prossimi[posto];
            // chi non comanda toglie solo i brani messi da lui (le stesse regole della stanza)
            if (!ComandoIo && (voce.AddedBy is null || voce.AddedBy != mioId)) { Dici("Only the host changes the queue."); return; }
            CambiaSubito(ultimo!.Queue.Where(q => q.Id != voce.Id).ToList());
            Comando(j => j.RemoveAsync(voce.Id));
        }
    }

    /// <summary>Sposta un brano fra i prossimi, nella coda della stanza.</summary>
    public void SpostaNeiProssimi(int da, int a)
    {
        if (!ComandoIo) { Dici("Only the host changes the queue."); return; }
        if (ultimo is not { } stato || ProssimiNellaStanza() is not { } voci || da < 0 || da >= voci.Count || da == a) return;
        var inizio = stato.Queue.Count - voci.Count;
        var voce = voci[da];
        voci.RemoveAt(da);
        var posto = Math.Clamp(a, 0, voci.Count);
        voci.Insert(posto, voce);
        // la stanza vuole l'elemento dopo cui metterlo: quello prima nei prossimi, o il brano in corso, o niente (in cima)
        var dopo = posto > 0 ? voci[posto - 1].Id : inizio > 0 ? stato.Queue[inizio - 1].Id : null;
        CambiaSubito(stato.Queue.Take(inizio).Concat(voci).ToList());
        Comando(j => j.MoveAsync(voce.Id, dopo));
    }

    /// <summary>Svuota quello che viene dopo il brano in corso, nella coda della stanza.</summary>
    public void SvuotaProssimi()
    {
        if (ProssimiNellaStanza() is not { Count: > 0 } prossimi) return;
        var ids = prossimi.Where(p => ComandoIo || (p.AddedBy is not null && p.AddedBy == mioId)).Select(p => p.Id).ToList();
        if (ids.Count == 0) { Dici("Only the host changes the queue."); return; }
        CambiaSubito(ultimo!.Queue.Where(q => !ids.Contains(q.Id)).ToList());
        Comando(async j => { foreach (var id in ids) await j.RemoveAsync(id); });
    }

    List<PlaylistItem>? ProssimiNellaStanza()
    {
        if (ultimo is not { } stato) return null;
        var qui = stato.Current is { } c ? stato.Queue.ToList().FindIndex(q => q.Id == c.ItemId) : -1;
        return stato.Queue.Skip(qui + 1).ToList();
    }
}

/// <summary>Le frasi della jam, in parole semplici.</summary>
public static class TestiJam
{
    /// <summary>Una stanza aperta col titolo su un server che non conosce ancora i titoli: si apre, il titolo no.</summary>
    public const string SenzaTitoli = "This server doesn't support room titles yet";

    public static string Frase(JamErrorCode codice)
    {
        if (codice == JamErrorCode.Forbidden) return "Only the host can do that in this jam.";
        if (codice == JamErrorCode.QueueFull) return "The queue is full.";
        if (codice == JamErrorCode.EmptyQueue || codice == JamErrorCode.NothingPlaying) return "Add a song to the jam first.";
        if (codice == JamErrorCode.EndOfQueue) return "That's the last song in the queue.";
        if (codice == JamErrorCode.NotFound) return "That song isn't in the queue anymore.";
        return "The jam didn't accept that. Try again.";
    }

    public static string Frase(Exception errore)
    {
        if (errore is Avviso avviso) return avviso.Testo;
        if (errore is ApiError api)
        {
            if (api.Code is "supporters_only") return "Naming a room and showing it in Rooms for you comes with any support, even a single coffee.";
            if (api.Code is "members_only") return "That's for members.";
            switch (api.Kind)
            {
                case ApiErrorKind.NotFound: return "There's no jam with that code.";
                case ApiErrorKind.Forbidden: return "You can't join this jam.";
                case ApiErrorKind.NetworkDown: return "Can't reach the server.";
                case ApiErrorKind.Unauthorized: return "Sign in again to join a jam.";
            }
            if (api.HostedJamCode is not null) return "You're already hosting a jam.";
        }
        if (errore is JamError jam)
        {
            switch (jam.Closure)
            {
                case JamClosure.NotFound or JamClosure.Ended: return "There's no jam with that code.";
                case JamClosure.Kicked: return "You can't join this jam.";
                case JamClosure.RoomFull: return "This jam is full.";
                case JamClosure.SessionExpired: return "Sign in again to join a jam.";
            }
            if (jam.Closure is null) return "Not connected to the jam right now. Try again in a moment.";
        }
        if (errore is TimeoutException or TaskCanceledException or HttpRequestException) return "Can't reach the server.";
        return "Something went wrong with the jam. Try again.";
    }
}
