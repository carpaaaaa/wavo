// Traduzione di apps/mac/Sources/App/Stato/AppModel.swift.
using PlayerAudio;
using PlayerDSP;
using PlayerModels;

namespace App.Stato;

public enum TipoPagina { Home, Cerca, Libreria, Amici, Classifica, Profilo, Suono, Impostazioni, Playlist, Album, Artista, Persona, Genere, Stanze, Radio, Stazioni }

/// <summary>
/// Dove siamo. Le pagine con un argomento: playlist, album, artista e persona per id o handle, il genere, il brano di
/// una radio.
/// </summary>
public sealed record Pagina(TipoPagina Tipo, string? Id = null, Genre? Genere = null, Track? Brano = null)
{
    public static readonly Pagina Home = new(TipoPagina.Home);
    public static readonly Pagina Cerca = new(TipoPagina.Cerca);
    public static readonly Pagina Libreria = new(TipoPagina.Libreria);
    public static readonly Pagina Amici = new(TipoPagina.Amici);
    public static readonly Pagina Classifica = new(TipoPagina.Classifica);
    public static readonly Pagina Profilo = new(TipoPagina.Profilo);
    public static readonly Pagina Suono = new(TipoPagina.Suono);
    public static readonly Pagina Impostazioni = new(TipoPagina.Impostazioni);
    /// <summary>Rooms: le stanze pubbliche aperte adesso, in una griglia.</summary>
    public static readonly Pagina Stanze = new(TipoPagina.Stanze);
    /// <summary>La pagina Radio: «Your station» e le stazioni a tema, prima quelle più vicine ai miei gusti (<c>VistaStazioni</c>).</summary>
    public static readonly Pagina Stazioni = new(TipoPagina.Stazioni);
    public static Pagina Playlist(string id) => new(TipoPagina.Playlist, id);
    public static Pagina Album(string id) => new(TipoPagina.Album, id);
    public static Pagina Artista(string id) => new(TipoPagina.Artista, id);
    public static Pagina Persona(string handle) => new(TipoPagina.Persona, handle);
    public static Pagina DelGenere(Genre genere) => new(TipoPagina.Genere, genere.Id.ToString(), genere);
    /// <summary>La radio di un brano: lui e poi canzoni simili (<c>VistaRadio</c>). Due radio sono la stessa se il brano è lo stesso.</summary>
    public static Pagina Radio(Track brano) => new(TipoPagina.Radio, brano.Key, Brano: brano);

    public bool Equals(Pagina? altra) => altra is not null && Tipo == altra.Tipo && Id == altra.Id && Equals(Genere, altra.Genere);
    public override int GetHashCode() => HashCode.Combine(Tipo, Id, Genere);
}

/// <summary>Quello che si apre sopra la finestra come foglio.</summary>
public sealed record Foglio(string Tipo, string? Id = null)
{
    public static readonly Foglio ModificaProfilo = new("modificaProfilo");
    public static readonly Foglio Importa = new("importa");
    public static readonly Foglio NuovaPlaylist = new("nuovaPlaylist");
    public static Foglio ModificaPlaylist(string id) => new("modificaPlaylist", id);
    /// <summary>Una playlist nuova che nasce con dentro dei brani (dal selettore «Add to playlist», o dal menu di più brani).</summary>
    public static Foglio NuovaPlaylistCon(params IReadOnlyList<PlayerModels.Track> brani) => new("nuovaPlaylist") { Brani = brani };
    /// <summary>I brani che la playlist nuova deve contenere subito.</summary>
    public IReadOnlyList<PlayerModels.Track>? Brani { get; init; }
}

/// <summary>Una domanda prima di un gesto che non si può disfare (<c>.alert</c> sul Mac): titolo, spiegazione, il tasto che fa.</summary>
public sealed record Domanda(string Titolo, string Testo, string Conferma, Action Fai);

/// <summary>Le lastre che si aprono dalla barra del lettore.</summary>
public enum Pannello { Coda, Jam, Versioni }

/// <summary>Lo stato dell'app: dove siamo, cosa c'è da mostrare, cosa suona.</summary>
public sealed class AppModel : Osservabile
{
    // Navigazione, con indietro e avanti come in un browser.
    readonly List<Pagina> storia = [Pagina.Home];
    int indice;
    bool testoAperto;
    bool testoInVista;
    bool amiciAperti = true;
    string ricerca = "";
    IReadOnlyList<Album> riprendi = [];
    IReadOnlyList<Track> perTe = [];
    IReadOnlyList<PlaylistBreve> playlist = [];
    IReadOnlyList<AmicoInAscolto> amici = [];
    Ascoltatori ascoltatori = Ascoltatori.Nessuno;
    Profilo? profilo;
    Foglio? foglio;
    Pannello? pannello;
    Domanda? domanda;

    public Pagina PaginaAperta => storia[indice];
    public bool PuoIndietro => indice > 0;
    public bool PuoAvanti => indice < storia.Count - 1;

    /// <summary>La vista del brano in corso, col testo: si apre dal lettore e copre i contenuti.</summary>
    public bool TestoAperto { get => testoAperto; set => Imposta(ref testoAperto, value); }
    /// <summary>
    /// Vero finché la vista del testo è sullo schermo, anche mentre si chiude: la copertina vola indietro nella barra,
    /// e la barra rimette la sua solo quando è arrivata (come <c>matchedGeometryEffect</c> sul Mac).
    /// </summary>
    public bool TestoInVista { get => testoInVista; set => Imposta(ref testoInVista, value); }
    /// <summary>La lastra degli amici sulla Home.</summary>
    public bool AmiciAperti { get => amiciAperti; set => Imposta(ref amiciAperti, value); }
    public string Ricerca { get => ricerca; set => Imposta(ref ricerca, value); }
    public IReadOnlyList<Album> Riprendi { get => riprendi; set => Imposta(ref riprendi, value); }
    public IReadOnlyList<Track> PerTe { get => perTe; set => Imposta(ref perTe, value); }
    public IReadOnlyList<PlaylistBreve> Playlist { get => playlist; set => Imposta(ref playlist, value); }
    public IReadOnlyList<AmicoInAscolto> Amici { get => amici; set => Imposta(ref amici, value); }
    /// <summary>Chi sta ascoltando la mia sessione adesso (dal controllo periodico).</summary>
    public Ascoltatori Ascoltatori { get => ascoltatori; set => Imposta(ref ascoltatori, value); }
    public Profilo? Profilo { get => profilo; set => Imposta(ref profilo, value); }
    public Foglio? Foglio { get => foglio; set => Imposta(ref foglio, value); }
    public Pannello? Pannello { get => pannello; set => Imposta(ref pannello, value); }
    public Domanda? Domanda { get => domanda; set => Imposta(ref domanda, value); }

    Servizi servizi;
    /// <summary>
    /// I servizi in uso. Cambiano tutti insieme (i dati di prova al posto del server, per esempio) e lo si dice: chi li
    /// ascolta riprende quelli nuovi. L'app vera li mette prima di aprire la finestra (<see cref="Accendi"/>).
    /// </summary>
    public Servizi Servizi { get => servizi; set { if (Imposta(ref servizi, value)) Avvisa(nameof(ServerInUso)); } }
    public Rete Rete { get; }
    public Lettore Lettore { get; } = new();
    /// <summary>«Listen along»: la sessione di qualcuno che sto seguendo (Stato/AscoltoInsieme.cs).</summary>
    public AscoltoInsieme Ascolto { get; }
    public Aspetto Aspetto { get; } = new();
    public Suono Suono { get; } = new();
    /// <summary>
    /// Cosa si è ascoltato su questo computer, per i consigli e per non rimettere le stesse canzoni. Nelle prove sta
    /// solo in memoria; <see cref="Accendi"/> gli dà la cartella dei dati.
    /// </summary>
    public Cronologia Cronologia { get; } = new();
    /// <summary>Le sezioni della Home.</summary>
    public Scoperta Scoperta { get; } = new();
    /// <summary>Le stazioni della pagina Radio.</summary>
    public Stazioni Stazioni { get; } = new();
    public Scaffale Scaffale { get; }
    /// <summary>Catalogo, testi e sorgenti veri: ci sono solo dopo <see cref="Accendi"/>.</summary>
    public Nucleo? Nucleo { get; private set; }
    /// <summary>Quello che il sistema sa di cosa suona (controlli multimediali, barra delle applicazioni).</summary>
    public RiproduzioneDiSistema? Sistema { get; private set; }
    /// <summary>Chi altro vuole sapere cosa suona, oltre a Discord: il server (amici e tempo d'ascolto per la classifica).</summary>
    public Action<Track?, double, double, bool>? RaccontaAlServer { get; set; }
    /// <summary>Vero dopo <see cref="Accendi"/>: motori, catalogo e testi veri.</summary>
    public bool Acceso { get; private set; }
    /// <summary>La finestra principale (HWND su Windows), quando c'è: serve all'accesso al sito, sopra di lei.</summary>
    IntPtr maniglia;

    /// <summary>
    /// Il server, quando l'app lo usa (nullo col mondo di prova, anche dopo «Use demo data»). Per la pagina d'accesso:
    /// <c>Stato</c> (la riga «Can't reach the server»), <c>Controlla()</c> («Try again»), <c>UsaDatiDiProva()</c>,
    /// <c>AvvisoAccesso</c>, e il codice del server locale in <c>Account.CodiceDiProva</c> («Use the local code»).
    /// Si ascoltano <see cref="Server"/> e il suo <c>Account</c>; quando cambia, cambia anche questo valore.
    /// </summary>
    public Server? ServerInUso => Acceso && Server.Scelto && Server.Comune.InUso ? Server.Comune : null;

    /// <summary>
    /// Il mondo di prova, col tempo per finta e senza motori: è quello che vedono le prove e gli scatti. L'app vera
    /// chiama poi <see cref="Accendi"/>.
    /// </summary>
    public AppModel(Rete? rete = null, Servizi? servizi = null)
    {
        Rete = rete ?? new Rete();
        this.servizi = servizi ?? ServiziProva.DiProva(Rete);
        Scaffale = new Scaffale(this);
        Ascolto = new AscoltoInsieme(Lettore, () => Servizi.Sociale);
        // versi inventati con i tempi delle parole, per vedere il movimento; le versioni sono quelle di prova del Mac
        Lettore.CaricaTesto = (_, _) => Task.FromResult(new TestoCaricato(Dimostrazione.Versi(), null, true));
        Lettore.TrovaVersioni = _ => Task.FromResult<IReadOnlyList<VersioneWeb>?>(Dimostrazione.Versioni);
        Lettore.HaSuonato = brano =>
        {
            // di chi è la cronologia lo decide l'account di adesso, non l'ultima volta che si è aperta la Home
            Cronologia.Usa(Servizi.Account.Account?.Id);
            Cronologia.Registra(brano);
        };
        Lettore.GiaAscoltate = () => Cronologia.Recenti();
    }

    /// <summary>
    /// Mette i pezzi veri al posto di quelli di prova: catalogo, scoperta, testi, sorgenti e motori, la cronologia e le
    /// preferenze su disco, Discord e, salvo <c>DATI_PROVA=1</c>, il server. Lo chiama solo l'app che parte davvero (mai
    /// le prove), dal filo dell'interfaccia, prima di aprire la finestra: le pagine trovano già i servizi veri. Dopo,
    /// con la finestra aperta, <see cref="CollegaFinestra"/>.
    /// </summary>
    public void Accendi()
    {
        if (Acceso) return;
        Acceso = true;
        var cartella = global::App.Stato.Nucleo.Cartella();
        Preferenze.Usa(Path.Combine(cartella, "impostazioni.json"));
        // il diario dell'accesso (accesso.log): qualche riga per tentativo, da mandare quando un accesso non va
        DiarioAccesso.Percorso = Path.Combine(cartella, DiarioAccesso.NomeFile);
        // le scelte che restano: tema, accento, effetti dei profili (l'indirizzo del server lo legge il Server)
        Aspetto.Ricorda();
        Suono.Ricorda();
        Design.Movimenti.Riduci = Preferenze.Vero("riduciEffettiProfili") ?? false;
        Cronologia.UsaCartella(cartella);
        var nucleo = Nucleo = new Nucleo(cartella: cartella);

        Lettore.CaricaTesto = (brano, durata) => nucleo.Righe(brano, durata);
        // il tempo del testo: la correzione fatta a mano per ogni brano e il ritardo in più scelto per l'uscita audio. Il
        // ritardo del buffer del motore dei file non va qui: lo toglie già il motore dalla sua posizione (LivePosition).
        Lettore.LeggiScarto = brano => nucleo.Scarti.UserOffsetMs(brano.Key);
        Lettore.SalvaScarto = (brano, ms) => nucleo.Scarti.SetUserOffsetMs(ms, brano.Key);
        var latenze = new LatenzeUscita(cartella);
        Lettore.RitardoUscita = latenze.Secondi;
        // il catalogo è quello vero; le persone si cercano dove stanno gli account
        Servizi.Catalogo = new CatalogoVero(nucleo.Catalogo) { CercaPersone = testo => Servizi.Sociale.CercaPersone(testo) };
        Servizi.Scoperta = new ScopertaVera(nucleo.Catalogo, nucleo.Consigli);
        // la riproduzione automatica: quando la coda sta finendo il lettore chiede altri brani, scelti sui gusti e su
        // quello che suona, mai una canzone già sentita. La cronologia resta qui.
        Cronologia.TrovaGeneri = id => nucleo.Consigli.GenresOfAlbumAsync(id);
        // una radio della pagina Radio non si ferma su un brano che non si trova: passa al prossimo
        Lettore.SaltaSeIntrovabile = Stazioni.DaSaltare;
        Lettore.TrovaAltri = async (dopo, evitando, recenti, quanti) =>
        {
            // una stazione della pagina Radio continua coi suoi brani, poi con gli artisti suoi: resta nel suo genere
            if (await Stazioni.Altri(dopo, evitando, quanti) is { Count: > 0 } altri) return altri;
            var gusti = Taste.TopArtists(Cronologia.Ascolti, limit: 6).Select(w => w.Artist).ToList();
            return await nucleo.Consigli.MoreAsync(dopo, evitando, quanti, gusti, recenti);
        };
        // la radio di un brano: canzoni simili scelte solo su di lui, non sui gusti
        TrovaRadio = (seme, quanti) => nucleo.Consigli.MoreAsync(seme, new HashSet<string> { SongIdentity.Key(seme) }, quanti, [], new HashSet<string>());
        // le sorgenti vere stanno nel lettore; l'importazione scrive nella libreria di questa app
        Servizi.Impostazioni = new ImpostazioniVere(Lettore, Servizi.Impostazioni, this);
        Lettore.Cartella = Path.Combine(cartella, "Sorgenti");
        Directory.CreateDirectory(Lettore.Cartella);
        Lettore.SorgentiAperte = nucleo.SorgentiAperte;
        // dissolvenza, album senza pause, volume uniforme ed equalizzatore passano dal pannello Suono ai motori
        Lettore.Regolazioni = () => new RegolazioniWeb(Suono.Dissolvenza, Suono.AlbumSenzaPause, Bersaglio(Suono.Volume),
            ImpostazioniVere.BloccaPubblicita, Suono.Equalizzatore, Suono.Guadagni);
        var curveSalvate = CurveSalvate();
        Lettore.RegolazioniFile = () => new AudioSettings(
            eq: new EQSettings(Suono.Equalizzatore, Suono.Guadagni.Select(g => (float)g)),
            normalization: Suono.Volume switch
            {
                VolumeUniforme.No => NormalizationTarget.Off, VolumeUniforme.Basso => NormalizationTarget.Quiet,
                VolumeUniforme.Alto => NormalizationTarget.Loud, _ => NormalizationTarget.Normal,
            },
            crossfadeSeconds: Suono.Dissolvenza, smartCrossfade: Suono.AlbumSenzaPause, rememberEQPerDevice: Suono.RicordaPerUscita,
            // le curve ricordate per ogni uscita restano anche quando il pannello cambia (sul Mac si perdevano)
            deviceEQ: Lettore.CurvePerUscita ?? curveSalvate);
#if WINDOWS
        if (OperatingSystem.IsWindows())
            Lettore.CreaMotoreWeb = regolazioni => new MotoreWebVero(Lettore.Cartella!, Path.Combine(cartella, "WebView2"), regolazioni, Lettore.InSilenzio, () => maniglia);
#endif
        Lettore.TrovaVersioni = null;
        Lettore.PerFinta = false;
        Lettore.Continua = Preferenze.Vero("continuaConSimili") ?? true;
        Lettore.RicordaVolume();
        Suono.PropertyChanged += (_, _) => AggiornaSuono();

        PresenzaDiscord.Comune.Avvia();
        Lettore.Racconta = (brano, posizione, durata, suona) =>
        {
            Sistema?.Racconta(brano, posizione, durata, suona);
            PresenzaDiscord.Comune.Aggiorna(brano, posizione, durata, suona);
            RaccontaAlServer?.Invoke(brano, posizione, durata, suona);
        };
        // account, amici, libreria e jam dal server, salvo con DATI_PROVA=1: lì restano i dati di prova
        if (Server.Scelto)
        {
            Server.Comune.Collega(this);
            Server.Comune.PropertyChanged += (_, e) => { if (e.PropertyName == nameof(Server.InUso)) Avvisa(nameof(ServerInUso)); };
        }
        RaccontaAlServer = Server.Comune.Racconta;
        Avvisa(nameof(Servizi));
        Avvisa(nameof(ServerInUso));
    }

    /// <summary>
    /// La finestra principale è aperta: i controlli di sistema (controlli multimediali, tasti nella barra delle
    /// applicazioni) si legano a lei, e poco dopo si scalda il lettore web.
    /// </summary>
    /// <param name="finestra">La finestra principale (HWND su Windows).</param>
    public void CollegaFinestra(IntPtr finestra)
    {
        if (!Acceso || Sistema is not null) return;
        maniglia = finestra;
        Sistema = new RiproduzioneDiSistema(Lettore, finestra);
        // il lettore web si scalda poco dopo l'avvio, quando la finestra c'è già
        _ = Scalda();
    }

    async Task Scalda()
    {
        await Task.Delay(TimeSpan.FromSeconds(2));
        Lettore.PreparaMotore();
    }

    static double? Bersaglio(VolumeUniforme volume) => volume switch
    {
        VolumeUniforme.No => null, VolumeUniforme.Basso => -19, VolumeUniforme.Alto => -11, _ => -14,
    };

    /// <summary>Porta le regolazioni del pannello Suono ai due motori, e ricorda le curve per ogni uscita.</summary>
    public void AggiornaSuono()
    {
        Lettore.AggiornaRegolazioni();
        if (Lettore.CurvePerUscita is { Count: > 0 } curve)
        {
            try { Preferenze.Imposta("eqPerUscita", System.Text.Json.JsonSerializer.Serialize(curve, PlayerModels.Json.Options)); }
            catch (Exception) { }
        }
    }

    static IReadOnlyDictionary<string, EQSettings>? CurveSalvate()
    {
        if (Preferenze.Testo("eqPerUscita") is not { } testo) return null;
        try { return System.Text.Json.JsonSerializer.Deserialize<Dictionary<string, EQSettings>>(testo, PlayerModels.Json.Options); }
        catch (Exception) { return null; }
    }

    // MARK: Radio

    /// <summary>
    /// Quanti brani simili ha una radio, oltre al brano da cui parte. Sul catalogo vero (8 dic) cinquanta arrivano in 1-3
    /// secondi e restano vicini al brano.
    /// </summary>
    public const int BraniRadio = 50;
    /// <summary>Chi trova le canzoni simili per la radio: il catalogo vero dopo <see cref="Accendi"/>, nelle prove uno finto.</summary>
    public Func<Track, int, Task<IReadOnlyList<Track>>>? TrovaRadio { get; set; }
    /// <summary>Le radio già trovate: la pagina riaperta (indietro, avanti) non le richiede.</summary>
    readonly Dictionary<string, IReadOnlyList<Track>> radioPronte = [];
    readonly Dictionary<string, Task<IReadOnlyList<Track>>> radioInArrivo = [];

    /// <summary>
    /// La radio di un brano: il brano e poi canzoni simili. Vuota se il catalogo non risponde (o non c'è chi le trova).
    /// Una domanda già partita per lo stesso brano non ne fa partire un'altra.
    /// </summary>
    public async Task<IReadOnlyList<Track>> Radio(Track seme)
    {
        if (radioPronte.TryGetValue(seme.Key, out var pronta)) return pronta;
        if (!radioInArrivo.TryGetValue(seme.Key, out var compito))
        {
            if (TrovaRadio is not { } trova) return [];
            compito = ChiediRadio(trova, seme);
            radioInArrivo[seme.Key] = compito;
        }
        return await compito;
    }

    async Task<IReadOnlyList<Track>> ChiediRadio(Func<Track, int, Task<IReadOnlyList<Track>>> trova, Track seme)
    {
        IReadOnlyList<Track> simili;
        try { simili = await trova(seme, BraniRadio); }
        catch (Exception) { simili = []; }
        radioInArrivo.Remove(seme.Key);
        if (simili.Count == 0) return [];
        IReadOnlyList<Track> lista = [seme, .. simili.Where(b => b.Key != seme.Key)];
        radioPronte[seme.Key] = lista;
        return lista;
    }

    /// <summary>
    /// «Play radio»: apre la radio del brano e la fa partire subito dal brano stesso; i simili entrano in coda appena
    /// arrivano (se nel frattempo non è partito altro).
    /// </summary>
    public void SuonaRadio(Track seme)
    {
        Vai(Pagina.Radio(seme));
        if (radioPronte.TryGetValue(seme.Key, out var pronta)) { Lettore.Suona(seme, pronta); return; }
        Lettore.Suona(seme);
        Lavori.Avvia(async () =>
        {
            var lista = await Radio(seme);
            await Avalonia.Threading.Dispatcher.UIThread.InvokeAsync(() => Lettore.ContinuaCon(lista.Skip(1).ToList(), seme));
        });
    }

    public void Vai(Pagina nuova)
    {
        TestoAperto = false;
        Pannello = null;
        if (nuova == PaginaAperta) return;
        storia.RemoveRange(indice + 1, storia.Count - indice - 1);
        storia.Add(nuova);
        indice++;
        Cambiata();
    }

    public void Indietro()
    {
        if (TestoAperto) { TestoAperto = false; return; }
        if (PuoIndietro) { indice--; Cambiata(); }
    }

    public void Avanti()
    {
        if (PuoAvanti) { indice++; Cambiata(); }
    }

    void Cambiata()
    {
        Avvisa(nameof(PaginaAperta));
        Avvisa(nameof(PuoIndietro));
        Avvisa(nameof(PuoAvanti));
    }
}
