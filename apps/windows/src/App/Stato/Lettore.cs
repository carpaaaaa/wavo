// Traduzione di apps/mac/Sources/App/Stato/Lettore.swift. Le regole (coda, riproduzione automatica, ascolti, testo,
// anteprime, motori) sono scritte anche in docs/PLAYER.md, con le costanti.
using System.Text.Json;
using PlayerAudio;
using PlayerCore;
using PlayerDSP;
using PlayerModels;

namespace App.Stato;

/// <summary>Una parola del testo con il suo tempo.</summary>
public sealed record ParolaATempo(string Testo, double Inizio, double Fine);

/// <summary>Una riga del testo con le sue parole.</summary>
public sealed record RigaATempo(int Id, double Inizio, double Fine, IReadOnlyList<ParolaATempo> Parole);

/// <summary>Una versione del brano che ha il sito (sul Mac <c>PlayerWeb.WebVersion</c>).</summary>
public sealed record VersioneWeb(string VideoId, string Title, string ArtistLine, int? DurationMs = null, bool IsOfficial = false, Uri? Artwork = null)
{
    public string Id => VideoId;
}

public enum Ripeti { No, Tutto, Uno }

/// <summary>
/// Quello che l'interfaccia sa del lettore: il brano, la coda, il tempo, il testo. Le viste parlano solo con lui.
/// Dietro ci sono due motori: il lettore web (il sito vero in viste nascoste, solo su Windows) e il motore dei file
/// (sorgenti aperte, con equalizzatore). Per ogni brano le sorgenti si chiedono in ordine e suona il motore di chi ha
/// risposto. Si usa dal filo dell'interfaccia, come il <c>@MainActor</c> del Mac.
/// </summary>
public sealed class Lettore : Osservabile
{
    Track? corrente;
    List<Track> coda = [];
    bool inCaricamento;
    string? avviso;
    double volume = 1;
    string? sorgenteCorrente;
    bool soloAnteprima;
    bool versioneAlternativa;
    string? videoCorrente;
    /// <summary>Per il brano preparato: se suonerà una versione scelta e quale video, da mettere quando il motore ci passa.</summary>
    (string Chiave, bool Alternativa, string? Video, bool Anteprima)? preparatoVersione;
    bool casuale;
    Ripeti ripeti = Ripeti.No;
    bool continua = Preferenze.Vero("continuaConSimili") ?? true;
    IReadOnlyList<RigaATempo> righe = [];
    string? testoSemplice;
    bool senzaTesto;
    bool paroleVere;
    int scartoUtenteMs;
    IStanza? stanza;

    public Lettore() { }

    // MARK: Quello che l'interfaccia guarda

    public Track? Corrente { get => corrente; private set => Imposta(ref corrente, value); }
    public IReadOnlyList<Track> Coda => coda;
    /// <summary>Vero mentre si cerca e si carica il brano.</summary>
    public bool InCaricamento
    {
        get => inCaricamento;
        private set { if (Imposta(ref inCaricamento, value)) Avvisa(nameof(Suonando)); }
    }
    /// <summary>Una frase da mostrare quando un brano non si riesce a suonare (sul Mac <c>avviso</c>).</summary>
    public string? AvvisoBrano
    {
        get => avviso;
        // un brano che non si trova si può cercare fra le versioni del sito
        private set { if (Imposta(ref avviso, value)) Avvisa(nameof(PuoCercareVersioni)); }
    }
    /// <summary>Resta quello lasciato all'ultima uscita (<see cref="RicordaVolume"/>): prima ogni avvio ripartiva dal massimo.</summary>
    public double Volume
    {
        get => volume;
        set
        {
            if (!Imposta(ref volume, Math.Clamp(value, 0, 1))) return;
            ApplicaVolume();
            Preferenze.Imposta("volume", volume);
        }
    }

    /// <summary>Rimette il volume lasciato all'ultima uscita. All'avvio, dopo <see cref="Preferenze.Usa"/>.</summary>
    public void RicordaVolume()
    {
        if (Preferenze.Numero("volume") is { } salvato) Volume = salvato;
    }
    /// <summary>Da dove arriva il brano in corso (il nome della sorgente).</summary>
    public string? SorgenteCorrente { get => sorgenteCorrente; private set => Imposta(ref sorgenteCorrente, value); }
    /// <summary>Vero se del brano in corso suona solo l'anteprima di trenta secondi.</summary>
    public bool SoloAnteprima
    {
        get => soloAnteprima;
        private set { if (Imposta(ref soloAnteprima, value)) Avvisa(nameof(PuoCercareVersioni)); }
    }
    /// <summary>
    /// Vero se del brano in corso suona una versione scelta (da chi ascolta, o da sola perché la ricerca stretta non
    /// trovava la stessa registrazione): la barra offre di cambiarla con «Other versions».
    /// </summary>
    public bool VersioneAlternativa
    {
        get => versioneAlternativa;
        private set { if (Imposta(ref versioneAlternativa, value)) Avvisa(nameof(PuoCercareVersioni)); }
    }
    /// <summary>Il video del sito che suona adesso, se il brano suona sul lettore web: il pannello delle versioni lo segna.</summary>
    public string? VideoCorrente { get => videoCorrente; private set => Imposta(ref videoCorrente, value); }
    public bool Casuale
    {
        get => casuale;
        set { if (Imposta(ref casuale, value)) Mescola(value); }
    }
    public Ripeti Ripeti
    {
        get => ripeti;
        // con la ripetizione accesa si è scelto di ripetere: niente brani nuovi; spenta, la coda riprende a rifornirsi
        set { if (Imposta(ref ripeti, value)) { if (value == Ripeti.No) RifornisciSeServe(); else AnnullaRifornimento(); } }
    }
    /// <summary>I brani col cuore: il lettore li conosce per disegnarlo pieno.</summary>
    public HashSet<string> Preferiti { get; } = [];

    /// <summary>
    /// La riproduzione automatica: finiti i brani della coda ne arrivano sempre di nuovi, simili a quelli che suonano,
    /// mai una canzone già sentita. Si spegne dalle impostazioni; con la ripetizione accesa non parte.
    /// </summary>
    public bool Continua
    {
        get => continua;
        set
        {
            if (!Imposta(ref continua, value)) return;
            Preferenze.Imposta("continuaConSimili", value);
            if (value) RifornisciSeServe(); else AnnullaRifornimento();
        }
    }
    /// <summary>I brani della coda arrivati da soli: il pannello li mette sotto un titolo a parte.</summary>
    public HashSet<string> Automatici { get; } = [];

    // Il testo del brano in corso.
    public IReadOnlyList<RigaATempo> Righe { get => righe; private set => Imposta(ref righe, value); }
    /// <summary>Il testo senza tempi, quando è l'unico che c'è.</summary>
    public string? TestoSemplice { get => testoSemplice; private set => Imposta(ref testoSemplice, value); }
    /// <summary>
    /// Vero quando la ricerca è finita e di questo brano non c'è nessun testo. Cambia solo a ricerca finita, così la
    /// pagina non salta a ogni brano.
    /// </summary>
    public bool SenzaTesto { get => senzaTesto; private set => Imposta(ref senzaTesto, value); }
    /// <summary>Vero se i tempi delle parole vengono dalla fonte, falso se sono stimati dalla riga.</summary>
    public bool ParoleVere { get => paroleVere; private set => Imposta(ref paroleVere, value); }
    /// <summary>La correzione del brano in corso: positiva fa arrivare il testo prima.</summary>
    public int ScartoUtenteMs { get => scartoUtenteMs; private set => Imposta(ref scartoUtenteMs, value); }

    public bool HaBrano => Corrente is not null;
    public bool CorrentePreferito => Corrente is { } c && Preferiti.Contains(c.Key);

    // MARK: Chi sta dietro (lo imposta l'app)

    /// <summary>L'orologio del tempo per finta: le prove lo fermano, così lo scatto è sempre uguale.</summary>
    public Func<DateTimeOffset> Adesso { get; set; } = () => DateTimeOffset.Now;
    /// <summary>
    /// Chi va a prendere il testo di un brano. Il secondo valore è la durata dell'audio che suona, quando si sa: serve a
    /// scegliere la versione giusta del testo.
    /// </summary>
    public Func<Track, double?, Task<TestoCaricato>>? CaricaTesto { get; set; }
    /// <summary>Le altre versioni del brano in corso, al posto del lettore web (il mondo di prova).</summary>
    public Func<Track, Task<IReadOnlyList<VersioneWeb>?>>? TrovaVersioni { get; set; }
    /// <summary>La correzione del testo fatta a mano per un brano, in millisecondi: leggerla e salvarla.</summary>
    public Func<Track, int>? LeggiScarto { get; set; }
    public Action<Track, int>? SalvaScarto { get; set; }
    /// <summary>
    /// Il ritardo in più con cui l'audio arriva alle orecchie (cuffie senza filo), in secondi, uguale per i due motori.
    /// Quello del buffer del motore dei file no: la sua posizione dal vivo lo toglie già, una volta sola.
    /// </summary>
    public Func<double>? RitardoUscita { get; set; }
    /// <summary>L'uscita del motore dei file; senza, quella di sistema. Le prove ne danno una muta con un ritardo finto.</summary>
    public Func<PlayerAudio.IAudioOutput>? UscitaFile { get; set; }
    /// <summary>
    /// Chi trova altri brani quando la coda sta finendo: da dove si continua, le canzoni da non rimettere
    /// (<c>SongIdentity</c>), gli artisti appena sentiti, quanti ne servono. Senza, la coda finisce com'era.
    /// </summary>
    public Func<Track, IReadOnlySet<string>, IReadOnlySet<string>, int, Task<IReadOnlyList<Track>>>? TrovaAltri { get; set; }
    /// <summary>
    /// Chi dice se un brano che non si trova va saltato da solo (lo imposta l'app: i brani di una radio della pagina
    /// Radio). Quelli arrivati col rifornimento si saltano sempre.
    /// </summary>
    public Func<Track, bool>? SaltaSeIntrovabile { get; set; }
    /// <summary>Chi vuole sapere di ogni brano ascoltato davvero (almeno una trentina di secondi): la cronologia.</summary>
    public Action<Track>? HaSuonato { get; set; }
    /// <summary>Le canzoni sentite negli ultimi avvii, da non rimettere neanche adesso (le dà la cronologia).</summary>
    public Func<IReadOnlySet<string>>? GiaAscoltate { get; set; }
    /// <summary>Le regolazioni del suono da dare ai due motori.</summary>
    public Func<RegolazioniWeb>? Regolazioni { get; set; }
    public Func<AudioSettings>? RegolazioniFile { get; set; }
    /// <summary>Chi vuole sapere cosa sta suonando (amici, classifica, Discord, sistema): brano, posizione, durata, se suona.</summary>
    public Action<Track?, double, double, bool>? Racconta { get; set; }
    /// <summary>Le altre sorgenti, dopo il lettore web.</summary>
    public IReadOnlyList<IPlaybackSource> SorgentiAperte { get; set; } = [];
    /// <summary>
    /// Le sorgenti che danno file del disco scelti da chi usa l'app (per ora nessuna; le prove dichiarano le loro). Un
    /// file da qualunque altra sorgente, e ogni indirizzo che non è https, non si suona: un brano arrivato da un amico
    /// non deve far aprire al motore un file o una cartella condivisa (<see cref="RemoteAddress"/>).
    /// </summary>
    public IReadOnlySet<string> SorgentiDiFile { get; set; } = new HashSet<string>();
    /// <summary>Chi fa nascere il lettore web (solo su Windows); senza, suonano solo le sorgenti aperte.</summary>
    public Func<RegolazioniWeb?, IMotoreWeb>? CreaMotoreWeb { get; set; }
    /// <summary>Dove tenere la memoria dei brani già trovati; nulla: solo in memoria.</summary>
    public string? Cartella { get; set; }
    /// <summary>
    /// Senza motore: il tempo scorre per finta. Serve a disegnare l'app nelle prove senza suonare niente, ed è il modo
    /// di serie: l'app lo spegne quando parte davvero.
    /// </summary>
    public bool PerFinta { get; set; } = true;
    /// <summary>Per le prove col motore vero: suona davvero ma a un livello che non si sente.</summary>
    public bool InSilenzio { get; set; }

    // MARK: Dentro

    enum Quale { Web, File }
    Quale attivo = Quale.Web;
    IMotoreWeb? motore;
    AudioEngine? motoreFile;
    SourceResolver? risolutore;
    SynchronizationContext? contesto;
    int richiesta;
    List<Track>? ordineOriginale;

    // Brani che non finiscono mai
    readonly HashSet<string> suonati = [];
    readonly List<string> artistiRecenti = [];
    bool riforniscePending;
    int tokenRifornimento;
    readonly HashSet<string> scartati = [];
    bool aspettaAltri;
    int tokenAscolto;

    // Il testo
    double ritardo;
    double? durataTesto;
    int tokenTesto;

    /// <summary>Dove portare il brano appena caricato (in una jam si entra a brano già iniziato).</summary>
    double? posizioneIniziale;

    /// <summary>Una pausa chiesta mentre il brano si cerca e si carica: allora arriva fermo.</summary>
    bool pausaInCaricamento;
    /// <summary>Quando è partito l'ultimo brano (<see cref="Environment.TickCount64"/>): un play/pausa subito dopo è il secondo clic di un doppio clic.</summary>
    long avviatoIl;
    /// <summary>Sotto questo tempo dalla partenza, un play/pausa durante il caricamento non vale.</summary>
    const long DoppioClicMs = 600;
    /// <summary>I brani già cercati in anticipo (la riga sotto il puntatore).</summary>
    readonly HashSet<string> anticipati = [];

    // Il tempo per finta
    bool fintoSuona;
    double fintoBase;
    DateTimeOffset fintoPartenza;
    double fintoDurata;
    int tokenOrologio;

    /// <summary>Vero se il suono esce adesso dal lettore web.</summary>
    public bool SuonaSulWeb => !PerFinta && !InSilenzio && attivo == Quale.Web && Suonando && !InCaricamento && Volume > 0;

    /// <summary>Vero mentre suona (sul Mac <c>suona</c>).</summary>
    public bool Suonando
    {
        get
        {
            if (PerFinta) return fintoSuona;
            // mentre si carica vale quello che si è chiesto: parte da solo, salvo una pausa chiesta intanto
            if (InCaricamento) return !pausaInCaricamento;
            return attivo switch
            {
                // la piastra che carica il brano dopo (avanti, fine del brano) sta per suonare: niente icona di pausa a metà
                Quale.Web => motore?.Stato is StatoWeb.Suona or StatoWeb.Attesa or StatoWeb.Pubblicita or StatoWeb.Carica,
                _ => motoreFile?.State.Kind is EngineStateKind.Playing or EngineStateKind.Buffering,
            };
        }
    }

    public double Durata
    {
        get
        {
            if (PerFinta) return fintoDurata;
            var vera = DurataDelMotore;
            return vera > 0 ? vera : Corrente?.Duration ?? 0;
        }
    }

    double DurataDelMotore => attivo == Quale.Web ? motore?.Durata ?? 0 : motoreFile?.Duration ?? 0;

    public double Posizione
    {
        get
        {
            if (PerFinta) return PosizioneOra();
            if (InCaricamento) return 0;
            // letta da quello che il motore aggiorna qualche volta al secondo
            return attivo == Quale.Web ? motore?.PosizioneAncora ?? 0 : motoreFile?.Position ?? 0;
        }
    }

    /// <summary>
    /// La posizione in questo istante, calcolata fra un aggiornamento e l'altro: serve al testo, che deve muoversi a
    /// ogni fotogramma e non quattro volte al secondo.
    /// </summary>
    public double PosizioneOra()
    {
        if (PerFinta)
        {
            if (!fintoSuona) return fintoBase;
            return Math.Min(fintoDurata, fintoBase + (Adesso() - fintoPartenza).TotalSeconds);
        }
        if (InCaricamento) return 0;
        return attivo == Quale.Web ? motore?.Posizione ?? 0 : motoreFile?.LivePosition ?? 0;
    }

    /// <summary>
    /// Il tempo del testo in questo istante: la posizione, più la correzione del brano, meno il ritardo dell'uscita
    /// (quello che si sente è indietro rispetto alla posizione, e il testo deve stare con quello che si sente).
    /// </summary>
    public double PosizioneTesto() => PosizioneOra() + ScartoUtenteMs / 1000.0 - ritardo;

    /// <summary>Dove portare la riproduzione perché si senta l'inizio di una riga del testo.</summary>
    public void CercaRigaChe(double inizia) => Cerca(inizia - ScartoUtenteMs / 1000.0 + ritardo);

    /// <summary>Sposta il testo del brano in corso di <paramref name="ms"/> millisecondi (positivo: arriva prima) e lo ricorda.</summary>
    public void SpostaTesto(int ms)
    {
        if (Corrente is not { } brano) return;
        ScartoUtenteMs = ms == 0 ? 0 : Math.Clamp(ScartoUtenteMs + ms, -10_000, 10_000);
        SalvaScarto?.Invoke(brano, ScartoUtenteMs);
    }

    // MARK: Comandi

    /// <summary>La jam in cui si è, se si è in una.</summary>
    public IStanza? Stanza
    {
        get => stanza;
        set
        {
            if (ReferenceEquals(stanza, value)) return;
            stanza = value;
            Avvisa(nameof(PuoCercareVersioni));
            // in una jam la coda la decide la stanza: i brani in arrivo per questa non servono più
            if (value is not null) AnnullaRifornimento(); else RifornisciSeServe();
        }
    }

    public void Suona(Track brano, IReadOnlyList<Track>? nuova = null)
    {
        if (Stanza is { } s) { s.SuonaSubito(brano); return; }
        // lo stesso brano che si sta ancora caricando (il doppio clic sulla riga, dopo il clic sul suo tasto): non si
        // ricomincia da capo, che vorrebbe dire aspettare di nuovo; cambia solo la coda
        var giaInArrivo = !PerFinta && InCaricamento && Corrente?.Key == brano.Key;
        Corrente = brano;
        posizioneIniziale = null;
        coda = nuova is { Count: > 0 } ? nuova.ToList() : [brano];
        posto = null;
        ordineOriginale = null;
        accodati.Clear();
        // una coda nuova: quelli in arrivo per la vecchia non servono più
        AnnullaRifornimento();
        Automatici.Clear();
        if (Casuale) Mescola(true);
        CodaCambiata();
        if (giaInArrivo)
        {
            // chi preme play lo vuole sentire, anche se nel frattempo era stata chiesta una pausa
            if (pausaInCaricamento) Vuole(suona: true);
            return;
        }
        Avvia(brano);
    }

    public void Alterna()
    {
        // in una jam si può far partire la coda della stanza anche senza un brano qui
        if (Stanza is { } s)
        {
            if (Suonando) s.Pausa(); else s.Suona(HaBrano ? PosizioneOra() : 0);
            return;
        }
        if (!HaBrano) return;
        AlternaQui();
    }

    /// <summary>Suona o ferma il motore di questo computer, senza passare dalla stanza.</summary>
    void AlternaQui()
    {
        if (PerFinta)
        {
            if (fintoSuona) { fintoBase = PosizioneOra(); fintoSuona = false; tokenOrologio++; }
            else RipartiPerFinta();
            Avvisa(nameof(Suonando));
            return;
        }
        // mentre il brano nuovo si cerca e si carica, play e pausa valgono per lui e non per quello di prima, che può
        // suonare ancora: prima il secondo clic di un doppio clic fermava quello vecchio, e il nuovo arrivava in pausa
        if (InCaricamento)
        {
            if (Environment.TickCount64 - avviatoIl < DoppioClicMs) return;
            Vuole(suona: pausaInCaricamento);
            return;
        }
        if (attivo == Quale.Web)
        {
            if (motore is null) { if (Corrente is { } c) Avvia(c); return; }
            switch (motore.Stato)
            {
                // anche mentre la piastra carica il brano dopo: l'icona mostra la pausa, e la pausa si fa
                case StatoWeb.Suona or StatoWeb.Attesa or StatoWeb.Pubblicita or StatoWeb.Carica: motore.Pausa(); break;
                case StatoWeb.Finito or StatoWeb.Fermo or StatoWeb.Errore or StatoWeb.Bloccato:
                    if (Corrente is { } c)
                    {
                        // un blocco o un errore a metà brano (il sito che chiede se c'è ancora qualcuno): si riparte da
                        // dov'era, non da capo. Un brano finito o fermo riparte dall'inizio.
                        if (motore.Stato is StatoWeb.Bloccato or StatoWeb.Errore && PosizioneOra() > 1) posizioneIniziale = PosizioneOra();
                        Avvia(c);
                    }
                    break;
                default: motore.Suona(); break;
            }
        }
        else
        {
            if (motoreFile is null) { if (Corrente is { } c) Avvia(c); return; }
            switch (motoreFile.State.Kind)
            {
                case EngineStateKind.Playing or EngineStateKind.Buffering: motoreFile.Pause(); break;
                case EngineStateKind.Ended or EngineStateKind.Idle or EngineStateKind.Failed: if (Corrente is { } c) Avvia(c); break;
                default: motoreFile.Play(); break;
            }
        }
        Avvisa(nameof(Suonando));
        RaccontaOra();
    }

    public void Cerca(double secondi)
    {
        if (Stanza is { } s) { s.Vai(Math.Max(0, Math.Min(Durata, secondi))); return; }
        CercaQui(secondi);
    }

    void CercaQui(double secondi)
    {
        var dove = Math.Max(0, Math.Min(Durata, secondi));
        if (PerFinta)
        {
            fintoBase = dove;
            fintoPartenza = Adesso();
            Avvisa(nameof(Posizione));
            if (fintoSuona) ControllaFinePerFinta();
            return;
        }
        if (attivo == Quale.Web) motore?.Vai(dove); else motoreFile?.Seek(dove);
        Avvisa(nameof(Posizione));
        RaccontaOra();
    }

    public void Avanti()
    {
        if (Stanza is { } s) { s.Avanti(); return; }
        if (VaiAlSuccessivo(daSolo: false) is not { } prossimo)
        {
            // in fondo alla coda con la riproduzione automatica: non si ricomincia da capo, se ne cercano di nuovi
            if (RiproduzioneAutomatica) { aspettaAltri = true; RifornisciSubito(); }
            return;
        }
        posizioneIniziale = null;
        // il brano dopo è già pronto nell'altra piastra: parte da lì all'istante (chi lo segue è Segui)
        if (SaltaAlPreparato(prossimo)) return;
        Corrente = prossimo;
        Avvia(prossimo);
    }

    /// <summary>
    /// Passa al brano dopo già caricato e fermo nella piastra di riserva del lettore web: niente ricerca e niente
    /// caricamento, si sente subito. Falso se non è lì pronto (allora si carica come sempre).
    /// </summary>
    bool SaltaAlPreparato(Track prossimo)
    {
        if (PerFinta || InCaricamento || attivo != Quale.Web || motore is null || Corrente is null) return false;
        if (!motore.SaltaAlPreparato(prossimo.Key)) return false;
        // di solito Segui ha già seguito il passaggio, perché il motore lo dice subito; se no si allinea qui
        if (Corrente != prossimo) { Corrente = prossimo; MotoreCambiato(); RaccontaOra(); }
        pausaInCaricamento = false;
        avviatoIl = Environment.TickCount64;
        return true;
    }

    /// <summary>
    /// Play o pausa chiesti mentre il brano si carica: si ricordano (il brano arriva fermo o parte da solo) e si danno
    /// subito al motore che lo sta già caricando. Una pausa ferma anche il brano di prima, se suonava ancora.
    /// </summary>
    void Vuole(bool suona)
    {
        pausaInCaricamento = !suona;
        if (Corrente is { } c) motore?.Vuole(c.Key, suona);
        if (!suona && motoreFile?.State.Kind is EngineStateKind.Playing or EngineStateKind.Buffering) motoreFile.Pause();
        Avvisa(nameof(Suonando));
        RaccontaOra();
    }

    /// <summary>
    /// Cerca in anticipo dove suona un brano (la riga sotto il puntatore): al clic la ricerca è già fatta e il brano
    /// parte prima. Una volta per brano; la ricerca che è già in corso per lo stesso brano non si ripete.
    /// </summary>
    public void Anticipa(Track brano)
    {
        if (PerFinta || Stanza is not null || risolutore is not { } r || brano.Key == Corrente?.Key) return;
        if (anticipati.Count > 500) anticipati.Clear();
        if (!anticipati.Add(brano.Key)) return;
        _ = AnticipaOra(r, brano);
    }

    static async Task AnticipaOra(SourceResolver r, Track brano)
    {
        try { await r.ResolveAsync(brano); } catch (Exception) { }
    }

    public void Indietro()
    {
        if (Stanza is { } s)
        {
            if (PosizioneOra() > 3) s.Vai(0); else s.Indietro();
            return;
        }
        if (PosizioneOra() > 3) { Cerca(0); return; }
        if (Qui() is not int qui || coda.Count == 0) return;
        // al primo brano con la riproduzione automatica non si salta in fondo: si ricomincia questo
        if (qui == 0 && RiproduzioneAutomatica) { Cerca(0); return; }
        posto = (qui - 1 + coda.Count) % coda.Count;
        var prima = coda[posto.Value];
        Corrente = prima;
        posizioneIniziale = null;
        Avvia(prima);
    }

    /// <summary>
    /// Un comando del sistema (tasti multimediali, controlli di Windows, app del notch) che la pagina del lettore web ha
    /// ricevuto al posto dell'app: si esegue come i tasti della barra. Traduzione di Lettore.comandoDiSistema del Mac.
    /// </summary>
    public void ComandoDiSistema(string comando)
    {
        var parti = comando.Split(':', 2);
        double numero = 0;
        var conNumero = parti.Length == 2 && double.TryParse(parti[1], System.Globalization.NumberStyles.Float,
                                                              System.Globalization.CultureInfo.InvariantCulture, out numero)
                        && double.IsFinite(numero);
        switch (parti[0])
        {
            case "play": if (!Suonando) Alterna(); break;
            case "pause": if (Suonando) Alterna(); break;
            case "next": Avanti(); break;
            case "previous": Indietro(); break;
            case "seek" when conNumero && numero >= 0: Cerca(numero); break;
            case "skip" when conNumero && numero != 0: Cerca(PosizioneOra() + numero); break;
        }
    }

    public void AlternaPreferito()
    {
        if (Corrente?.Key is not { } chiave) return;
        if (!Preferiti.Remove(chiave)) Preferiti.Add(chiave);
        PreferitiCambiati();
    }

    /// <summary>Un cuore cambiato da fuori (le righe, la libreria): chi disegna il lettore lo deve sapere.</summary>
    public void PreferitiCambiati()
    {
        Avvisa(nameof(Preferiti));
        Avvisa(nameof(CorrentePreferito));
    }

    /// <summary>Porta ai motori le regolazioni del suono cambiate adesso.</summary>
    public void AggiornaRegolazioni()
    {
        if (Regolazioni is { } web && motore is not null) motore.Regolazioni = web();
        if (RegolazioniFile is { } file && motoreFile is not null) motoreFile.Settings = file();
    }

    /// <summary>Le curve ricordate per ogni uscita dal motore dei file (l'app le tiene fra un avvio e l'altro).</summary>
    public IReadOnlyDictionary<string, EQSettings>? CurvePerUscita => motoreFile?.Settings.DeviceEQ;

    void ApplicaVolume()
    {
        if (motore is not null) motore.Volume = Volume;
        // nelle prove col motore vero non deve uscire niente
        if (motoreFile is not null) motoreFile.Volume = InSilenzio ? 0 : (float)Volume;
    }

    // MARK: Jam

    /// <summary>
    /// Suona quello che dice la stanza: il brano, la sua coda, dove dovrebbe essere adesso e se suona. Sotto il secondo
    /// e mezzo di scarto non si tocca niente (un salto si sente più dello scarto); sopra si salta.
    /// </summary>
    public void Allinea(Track? brano, IReadOnlyList<Track> nuova, double posizione, bool suona)
    {
        // ogni secondo arriva la coda della stanza: si avvisa solo se è cambiata davvero. Prima il pannello della coda si
        // rifaceva a ogni giro (sfarfallio, torna in cima, copertine che si ricaricano)
        var cambiata = nuova.Count != coda.Count || !nuova.Select(b => b.Key).SequenceEqual(coda.Select(b => b.Key));
        coda = nuova.ToList();
        posto = null;
        if (cambiata) CodaCambiata();
        if (brano is null)
        {
            if (Suonando) AlternaQui();
            return;
        }
        if (brano.Key != Corrente?.Key)
        {
            Corrente = brano;
            posizioneIniziale = posizione > 1 ? posizione : null;
            Avvia(brano);
            if (!suona) _ = FermaFra(brano.Key);
            return;
        }
        if (InCaricamento) return;
        // l'audio di qui è più corto di quello che dice il catalogo (capita coi video): finito qui, si aspetta che la
        // stanza passi al brano dopo. Prima ogni giro saltava o ripartiva, e il brano ricominciava da capo in loop
        var durataQui = DurataDelMotore;
        if (durataQui > 0 && posizione >= durataQui - 0.5) return;
        if (suona && Math.Abs(PosizioneOra() - posizione) > 1.5) CercaQui(posizione);
        if (suona != Suonando) AlternaQui();
    }

    async Task FermaFra(string chiave)
    {
        await Task.Delay(TimeSpan.FromSeconds(2));
        if (Corrente?.Key == chiave && Suonando && !InCaricamento) AlternaQui();
    }

    /// <summary>Appena un motore ha caricato il brano: se c'era un punto da cui partire (una jam), ci si va.</summary>
    void ApplicaPosizioneIniziale()
    {
        if (posizioneIniziale is not { } dove) return;
        posizioneIniziale = null;
        CercaQui(dove);
    }

    // MARK: Coda

    /// <summary>
    /// Dove sta nella coda il brano in corso. La stessa canzone può esserci due volte (capita nelle playlist importate):
    /// cercandola, si trovava sempre la prima, e arrivati alla seconda il lettore ripeteva il pezzo di mezzo all'infinito.
    /// </summary>
    int? posto;

    int? Qui()
    {
        if (Corrente is not { } c) return null;
        if (posto is int p && p < coda.Count && coda[p] == c) return p;
        return coda.IndexOf(c) is var i and >= 0 ? i : null;
    }

    void CodaCambiata() => Avvisa(nameof(Coda));

    /// <summary>I brani che vengono dopo quello in corso.</summary>
    public IReadOnlyList<Track> Prossimi => Qui() is int qui ? coda.Skip(qui + 1).ToList() : coda;

    /// <summary>Mette un brano subito dopo quello in corso.</summary>
    public void RiproduciDopo(Track brano)
    {
        if (Stanza is { } s) { s.Aggiungi(brano, subitoDopo: true); return; }
        if (Qui() is not int qui) { Suona(brano); return; }
        coda.Insert(qui + 1, brano);
        CodaCambiata();
        PreparaSuccessivo();
    }

    /// <summary>
    /// Mette un brano in coda: subito dopo quello in corso, ma dietro a quelli già messi in coda così, che quindi escono
    /// nell'ordine in cui li si è aggiunti (prima andava in fondo, dopo tutta la lista e i brani arrivati da soli).
    /// </summary>
    public void Accoda(Track brano)
    {
        if (Stanza is { } s) { s.Aggiungi(brano, subitoDopo: false); return; }
        if (Corrente is null) { Suona(brano); return; }
        if (Qui() is not int qui) { coda.Add(brano); CodaCambiata(); return; }
        var posto = qui + 1;
        while (posto < coda.Count && accodati.Contains(coda[posto].Key)) posto++;
        coda.Insert(posto, brano);
        accodati.Add(brano.Key);
        CodaCambiata();
        // è il prossimo: il motore non deve tenersi pronto quello di prima
        if (posto == qui + 1) PreparaSuccessivo();
    }

    /// <summary>I brani messi in coda a mano e non ancora partiti: i prossimi aggiunti così vanno dietro a loro.</summary>
    readonly HashSet<string> accodati = [];

    /// <summary>
    /// La radio di un brano è arrivata mentre il brano suona già: quello che viene dopo diventa la radio, al posto dei
    /// brani arrivati da soli. Restano davanti quelli messi in coda a mano. Se nel frattempo è partito altro, o si è in
    /// una jam, non si tocca niente.
    /// </summary>
    public void ContinuaCon(IReadOnlyList<Track> brani, Track seme)
    {
        if (brani.Count == 0 || Stanza is not null || Corrente is not { } c || c.Key != seme.Key || Qui() is not int qui) return;
        // il rifornimento partito col brano arriverebbe dopo e si metterebbe in mezzo alla radio
        AnnullaRifornimento();
        var fatti = coda.Take(qui + 1).Concat(coda.Skip(qui + 1).Where(b => accodati.Contains(b.Key))).ToList();
        Automatici.Clear();
        if (Casuale)
        {
            ordineOriginale = [.. fatti, .. brani];
            var mescolati = brani.ToArray();
            Random.Shared.Shuffle(mescolati);
            coda = [.. fatti, .. mescolati];
        }
        else coda = [.. fatti, .. brani];
        CodaCambiata();
        PreparaSuccessivo();
    }

    /// <summary>Toglie dalla coda un brano che deve ancora suonare (<paramref name="posto"/> conta dai prossimi).</summary>
    public void TogliDaiProssimi(int posto)
    {
        // in una jam la coda è della stanza: toccare la copia di qui la faceva ricomparire un secondo dopo
        if (Stanza is { } s) { s.TogliDaiProssimi(posto); return; }
        if (Qui() is not int qui || qui + 1 + posto >= coda.Count || posto < 0) return;
        var tolto = coda[qui + 1 + posto];
        coda.RemoveAt(qui + 1 + posto);
        scartati.Add(SongIdentity.Key(tolto));
        CodaCambiata();
        if (posto == 0)
        {
            // il motore non deve tenersi pronto il brano appena tolto, nemmeno per il tempo di cercare quello nuovo
            NienteDiPronto();
            PreparaSuccessivo();
        }
    }

    /// <summary>Sposta un brano fra i prossimi.</summary>
    public void SpostaNeiProssimi(int da, int a)
    {
        if (Stanza is { } s) { s.SpostaNeiProssimi(da, a); return; }
        if (Qui() is not int qui) return;
        var inizio = qui + 1;
        if (da < 0 || a < 0 || inizio + da >= coda.Count || inizio + a > coda.Count) return;
        var brano = coda[inizio + da];
        coda.RemoveAt(inizio + da);
        coda.Insert(Math.Min(coda.Count, inizio + a), brano);
        CodaCambiata();
        if (da == 0 || a == 0) PreparaSuccessivo();
    }

    /// <summary>Toglie tutto quello che deve ancora suonare.</summary>
    public void SvuotaProssimi()
    {
        if (Stanza is { } s) { s.SvuotaProssimi(); return; }
        if (Qui() is not int qui) return;
        foreach (var b in coda.Skip(qui + 1)) scartati.Add(SongIdentity.Key(b));
        coda = coda.Take(qui + 1).ToList();
        CodaCambiata();
        NienteDiPronto();
    }

    /// <summary>Salta a un brano che è già in coda.</summary>
    public void Salta(Track brano)
    {
        // in una jam si salta nella stanza, per tutti: suonarlo solo qui veniva annullato dal giro dopo
        if (Stanza is { } s) { s.SaltaA(coda.IndexOf(brano)); return; }
        // con la stessa canzone due volte, quella scelta fra i prossimi è la copia dopo il brano in corso
        var dove = Qui() is int qui && coda.FindIndex(qui + 1, b => b == brano) is var dopo and >= 0 ? dopo : coda.IndexOf(brano);
        if (dove < 0) return;
        posto = dove;
        Corrente = brano;
        Avvia(brano);
    }

    void NienteDiPronto()
    {
        motore?.Prepara("", null, null);
        if (motoreFile is not null) Osserva(motoreFile.PrepareNext(null));
    }

    /// <summary>Il brano che viene dopo, secondo ripetizione e coda. <paramref name="daSolo"/> è vero quando il brano è finito per conto suo.</summary>
    Track? Successivo(bool daSolo) => PostoSuccessivo(daSolo) is int i ? coda[i] : null;

    /// <summary>Dove sta nella coda il brano che viene dopo (vedi <see cref="Successivo"/>).</summary>
    int? PostoSuccessivo(bool daSolo)
    {
        if (Qui() is not int qui) return null;
        if (daSolo && Ripeti == Ripeti.Uno) return qui;
        if (qui + 1 < coda.Count) return qui + 1;
        if (Ripeti == Ripeti.Tutto) return 0;
        // in fondo con la riproduzione automatica non si ricomincia mai: si cercano brani nuovi
        if (RiproduzioneAutomatica) return null;
        // senza: da capo solo se l'ha chiesto la persona premendo avanti
        return !daSolo ? 0 : null;
    }

    /// <summary>Passa al brano dopo nella coda, segnando dove sta: torna il brano, o null se non ce n'è.</summary>
    Track? VaiAlSuccessivo(bool daSolo)
    {
        if (PostoSuccessivo(daSolo) is not int dopo) return null;
        posto = dopo;
        return coda[dopo];
    }

    /// <summary>
    /// Vero se in fondo alla coda si va avanti con brani nuovi: acceso, non in una jam (la stanza decide), senza
    /// ripetizione, e con chi li trova.
    /// </summary>
    bool RiproduzioneAutomatica => Continua && Stanza is null && Ripeti == Ripeti.No && TrovaAltri is not null;

    /// <summary>Un brano è partito: si segna come sentito, lo si dice alla cronologia e si guarda se la coda sta finendo.</summary>
    void Inizia(Track brano)
    {
        // partito: non è più fra quelli in attesa davanti agli altri
        accodati.Remove(brano.Key);
        suonati.Add(SongIdentity.Key(brano));
        artistiRecenti.Add(SongIdentity.ArtistKey(brano));
        if (artistiRecenti.Count > 12) artistiRecenti.RemoveRange(0, artistiRecenti.Count - 12);
        // conta come ascoltato solo dopo una trentina di secondi: i brani saltati non entrano nella cronologia
        var mio = ++tokenAscolto;
        _ = ContaAscolto(brano, mio);
        RifornisciSeServe();
    }

    async Task ContaAscolto(Track brano, int mio)
    {
        for (var giro = 0; giro < 60; giro++)
        {
            await Task.Delay(TimeSpan.FromSeconds(5));
            if (mio != tokenAscolto || Corrente?.Key != brano.Key) return;
            if (PosizioneOra() >= Math.Min(30, Math.Max(10, Durata * 0.5)))
            {
                HaSuonato?.Invoke(brano);
                return;
            }
        }
    }

    /// <summary>Quanti brani restano dopo quello in corso.</summary>
    int Restanti => Qui() is int qui ? coda.Count - qui - 1 : 0;

    /// <summary>Con meno di quattro brani davanti si chiedono i prossimi, così sono già lì (e preparati) prima che serva.</summary>
    void RifornisciSeServe()
    {
        if (!RiproduzioneAutomatica || riforniscePending || Restanti >= 4) return;
        RifornisciSubito();
    }

    void RifornisciSubito()
    {
        if (riforniscePending || !RiproduzioneAutomatica || TrovaAltri is not { } trova || Corrente is not { } c) return;
        // si continua da dove finisce la coda, così la radio si sposta piano piano invece di restare vicina al primo brano
        var seme = coda.Count > 0 ? coda[^1] : c;
        var evitare = new HashSet<string>(suonati);
        evitare.UnionWith(coda.Select(SongIdentity.Key));
        evitare.UnionWith(scartati);
        if (GiaAscoltate?.Invoke() is { } gia) evitare.UnionWith(gia);
        // gli artisti appena sentiti e quelli già in coda in fondo: non si ricomincia con lo stesso
        var recenti = new HashSet<string>(artistiRecenti.TakeLast(6));
        recenti.UnionWith(coda.TakeLast(2).Select(SongIdentity.ArtistKey));
        var mio = ++tokenRifornimento;
        riforniscePending = true;
        _ = Rifornisci(trova, seme, evitare, recenti, mio);
        // se il catalogo non risponde non si aspetta per sempre: dopo 25 secondi quel rifornimento si lascia, e al brano
        // dopo (o a un nuovo «avanti») si riprova
        _ = LasciaDopo(mio);
    }

    async Task Rifornisci(Func<Track, IReadOnlySet<string>, IReadOnlySet<string>, int, Task<IReadOnlyList<Track>>> trova, Track seme,
                          IReadOnlySet<string> evitare, IReadOnlySet<string> recenti, int mio)
    {
        IReadOnlyList<Track> nuovi;
        try { nuovi = await trova(seme, evitare, recenti, 10); } catch (Exception) { nuovi = []; }
        if (mio != tokenRifornimento) return;
        riforniscePending = false;
        AggiungiAutomatici(nuovi);
    }

    async Task LasciaDopo(int mio)
    {
        await Task.Delay(TimeSpan.FromSeconds(25));
        if (mio != tokenRifornimento || !riforniscePending) return;
        AnnullaRifornimento(rimettiInAttesa: true);
    }

    /// <summary>
    /// Lascia il rifornimento in corso: la risposta che arrivasse dopo non si usa. Se si aspettava per andare avanti,
    /// ci si ferma com'è a fine coda.
    /// </summary>
    void AnnullaRifornimento(bool rimettiInAttesa = false)
    {
        tokenRifornimento++;
        riforniscePending = false;
        var aspettava = aspettaAltri;
        aspettaAltri = false;
        if (rimettiInAttesa && aspettava) RaccontaOra();
    }

    /// <summary>
    /// I brani nuovi arrivati: in coda, senza mai una canzone già sentita, già in coda o tolta a mano. Se il brano era
    /// finito mentre si aspettava, si passa al primo.
    /// </summary>
    void AggiungiAutomatici(IReadOnlyList<Track> nuovi)
    {
        // nel frattempo può essere cambiato tutto (jam, ripetizione, interruttore): allora non si aggiunge niente
        if (!RiproduzioneAutomatica) { aspettaAltri = false; return; }
        var viste = new HashSet<string>(suonati);
        viste.UnionWith(coda.Select(SongIdentity.Key));
        viste.UnionWith(scartati);
        var veri = nuovi.Where(b => viste.Add(SongIdentity.Key(b))).ToList();
        var aspettava = aspettaAltri;
        aspettaAltri = false;
        if (veri.Count == 0)
        {
            if (aspettava) RaccontaOra();
            return;
        }
        coda.AddRange(veri);
        ordineOriginale?.AddRange(veri);
        foreach (var b in veri) Automatici.Add(b.Key);
        CodaCambiata();
        PreparaSuccessivo();
        if (aspettava && VaiAlSuccessivo(daSolo: true) is { } prossimo)
        {
            Corrente = prossimo;
            Avvia(prossimo);
        }
    }

    /// <summary>Un brano consigliato che non si riesce a suonare non ferma la musica: si toglie e si passa al prossimo.</summary>
    void ScartaAutomatico(Track brano)
    {
        var prossimo = Successivo(daSolo: true);
        coda.RemoveAll(b => b == brano);
        ordineOriginale?.RemoveAll(b => b == brano);
        Automatici.Remove(brano.Key);
        CodaCambiata();
        if (prossimo is not null && prossimo != brano)
        {
            Corrente = prossimo;
            Avvia(prossimo);
        }
        else if (coda.Count > 0)
        {
            // era l'ultimo: se ne chiedono altri, e si riparte dal primo che arriva
            Corrente = coda[^1];
            aspettaAltri = true;
            RifornisciSubito();
        }
    }

    /// <summary>Mescola quello che deve ancora suonare; tornando indietro rimette l'ordine di prima.</summary>
    void Mescola(bool acceso)
    {
        if (Qui() is not int qui) return;
        if (acceso)
        {
            ordineOriginale = coda.ToList();
            var dopo = coda.Skip(qui + 1).ToArray();
            Random.Shared.Shuffle(dopo);
            coda = [.. coda.Take(qui + 1), .. dopo];
        }
        else if (ordineOriginale is { } originale)
        {
            coda = originale;
            ordineOriginale = null;
        }
        CodaCambiata();
        PreparaSuccessivo();
    }

    // MARK: Partenza di un brano

    void Avvia(Track brano)
    {
        // chi ha scelto un brano con le sue mani non deve vedersi passare avanti dai brani che arrivano dopo
        aspettaAltri = false;
        Inizia(brano);
        AvvisoBrano = null;
        SoloAnteprima = false;
        VersioneAlternativa = false;
        VideoCorrente = null;
        SorgenteCorrente = null;
        CercaTesto(brano);
        if (PerFinta)
        {
            fintoDurata = brano.Duration ?? 0;
            fintoBase = 0;
            RipartiPerFinta();
            Avvisa(nameof(Durata));
            Avvisa(nameof(Suonando));
            Avvisa(nameof(Posizione));
            return;
        }
        var mia = ++richiesta;
        pausaInCaricamento = false;
        avviatoIl = Environment.TickCount64;
        InCaricamento = true;
        _ = Risolvi(brano, mia);
    }

    async Task Risolvi(Track brano, int mia)
    {
        var risolutore = Accendi();
        // chi preme play vuole che si riprovi: un errore di due minuti fa (il sito ancora chiuso) non deve contare
        risolutore.ForgetErrors(brano);
        // il lettore web appena acceso deve aprire il sito: a freddo (primo avvio, PC occupato) ci mette più dei quindici
        // secondi che ha la ricerca, e il brano risultava «non trovato». Si aspetta qui, col brano in caricamento, poi la
        // ricerca parte col suo tempo intero. I brani caricati sul server dell'app non passano dal sito: non aspettano.
        if (!brano.Key.StartsWith(HostedSource.KeyPrefix, StringComparison.Ordinal)) await AspettaIlSito();
        if (mia != richiesta || Corrente?.Key != brano.Key) return;
        var inizio = DateTimeOffset.UtcNow;
        SourceResolver.Resolution risposta;
        try { risposta = await risolutore.ResolveAsync(brano); }
        catch (Exception e)
        {
            DiarioAccesso.Scrivi("player", $"resolve threw {DiarioAccesso.Descrivi(e)}");
            risposta = new SourceResolver.Resolution();
        }
        Diario(brano, risposta, DateTimeOffset.UtcNow - inizio);
        if (mia != richiesta || Corrente?.Key != brano.Key) return;
        if (risposta.Playable is not { } trovato || !SiPuoSuonare(trovato))
        {
            InCaricamento = false;
            if ((Automatici.Contains(brano.Key) || SaltaSeIntrovabile?.Invoke(brano) == true) && Stanza is null) { ScartaAutomatico(brano); return; }
            // il sito che non risponde non è un brano che non c'è: si dice com'è, e premere play riprova
            AvvisoBrano = SitoNonRisponde(risposta) ? NonRaggiungibile : NonTrovato;
            RaccontaOra();
            return;
        }
        // la sorgente dice già quanto dura il suo audio: se è un'altra edizione, il testo si cambia subito
        if (trovato.DurationMs is int ms) ControllaDurataTesto(brano, ms / 1000.0);
        SorgenteCorrente = risposta.SourceName;
        SoloAnteprima = risposta.IsPreview;
        var sulSito = trovato.SourceId == "youtube" && motore is not null;
        VersioneAlternativa = sulSito && motore!.VersioneScelta(brano);
        VideoCorrente = sulSito ? motore!.VideoDi(trovato) : null;
        TestoSenzaTempiSeAnteprima();
        if (trovato.SourceId == "youtube" && motore is not null) await SuonaSulWebOra(brano, trovato, mia);
        else SuonaFile(brano, trovato);
    }

    /// <summary>Quanto si aspetta, al massimo, che il lettore web apra il sito prima di cercare il brano.</summary>
    static readonly TimeSpan AttesaSito = TimeSpan.FromSeconds(35);

    /// <summary>
    /// Il sito del lettore web pronto in entrambe le piastre, solo finché non si è aperto la prima volta: a freddo ci
    /// mette molto, e quel tempo non deve contare come tempo della ricerca. Dopo, non si tocca niente: una piastra che
    /// suona o ha un brano preparato non va disturbata. Se non si apre, la ricerca dirà com'è andata.
    /// </summary>
    async Task AspettaIlSito()
    {
        if (motore is not { SitoAperto: false } web) return;
        var inizio = DateTimeOffset.UtcNow;
        bool aperto;
        try { aperto = await web.Scalda().WaitAsync(AttesaSito); }
        catch (TimeoutException) { DiarioAccesso.Scrivi("player", $"site not ready after {AttesaSito.TotalSeconds:0} s"); return; }
        catch (Exception e) { DiarioAccesso.Scrivi("player", $"web engine failed: {DiarioAccesso.Descrivi(e)}"); return; }
        var secondi = (DateTimeOffset.UtcNow - inizio).TotalSeconds;
        if (!aperto) { DiarioAccesso.Scrivi("player", $"site did not open, gave up after {secondi:0.0} s"); return; }
        if (secondi > 1) DiarioAccesso.Scrivi("player", $"site ready after {secondi:0.0} s");
    }

    /// <summary>Una riga nel diario per ogni brano cercato: chi ha risposto, com'è andata con ogni sorgente e quanto ci ha messo.</summary>
    static void Diario(Track brano, SourceResolver.Resolution risposta, TimeSpan durata)
    {
        var tentativi = string.Join(" ", risposta.Attempts.Select(a => $"{a.SourceId}={a.Outcome}"));
        DiarioAccesso.Scrivi("player", $"resolve {brano.Key} -> {risposta.SourceId ?? "nothing"}{(risposta.FromMemory ? " (memory)" : "")} in {durata.TotalSeconds:0.0} s [{tentativi}]");
    }

    /// <summary>Vero se il lettore web non ha risposto (errore o tempo scaduto): allora il brano può esserci, non si è saputo.</summary>
    static bool SitoNonRisponde(SourceResolver.Resolution risposta) =>
        risposta.Attempts.Any(a => a.SourceId == "youtube" && a.Outcome is SourceResolver.Outcome.TimedOut or SourceResolver.Outcome.Failed);

    /// <summary>Il brano va sul lettore web: si ferma il motore dei file, se suonava.</summary>
    async Task SuonaSulWebOra(Track brano, Playable trovato, int mia)
    {
        if (motore is null) return;
        if (attivo == Quale.File) motoreFile?.Stop();
        attivo = Quale.Web;
        bool caricato;
        var inizio = DateTimeOffset.UtcNow;
        try { caricato = await motore.Carica(brano.Key, trovato, Album(brano), parte: !pausaInCaricamento); }
        catch (Exception e)
        {
            DiarioAccesso.Scrivi("player", $"web load threw {DiarioAccesso.Descrivi(e)}");
            if (mia != richiesta || Corrente?.Key != brano.Key) return;
            InCaricamento = false;
            AvvisoBrano = "Can't start this song";
            RaccontaOra();
            return;
        }
        if (mia != richiesta || Corrente?.Key != brano.Key) return;
        // i caricamenti lenti nel diario: senza, «parte piano» non si può capire dopo
        var secondi = (DateTimeOffset.UtcNow - inizio).TotalSeconds;
        if (secondi > 2) DiarioAccesso.Scrivi("player", $"web load {brano.Key} -> {motore.Stato} in {secondi:0.0} s");
        InCaricamento = false;
        if (!caricato)
        {
            AvvisoBrano = NonTrovato;
            return;
        }
        ApplicaPosizioneIniziale();
        ControllaDurataTesto(brano);
        if (motore.Stato is StatoWeb.Bloccato or StatoWeb.Errore) DiarioAccesso.Scrivi("player", $"web deck {motore.Stato} for {brano.Key}: {motore.Perche}");
        if (motore.Stato == StatoWeb.Bloccato)
            AvvisoBrano = motore.BloccatoPerAccesso ? "This song needs a YouTube sign-in" : "This song can't be played here";
        else if (motore.Stato == StatoWeb.Errore) AvvisoBrano = "Can't start this song";
        else if (SoloAnteprima) AvvisoBrano = "Preview only";
        Avvisa(nameof(Durata));
        RaccontaOra();
    }

    /// <summary>Il brano va sul motore dei file: si ferma il lettore web, se suonava.</summary>
    void SuonaFile(Track brano, Playable trovato)
    {
        var file = AccendiFile();
        if (attivo == Quale.Web) motore?.Ferma();
        attivo = Quale.File;
        Osserva(file.Load(VoceFile(brano, trovato), autoplay: !pausaInCaricamento));
        InCaricamento = false;
        if (SoloAnteprima) AvvisoBrano = "Preview only";
        RaccontaOra();
        _ = DopoIlCaricamento(brano, file);
    }

    async Task DopoIlCaricamento(Track brano, AudioEngine file)
    {
        // il motore dei file dice la durata vera quando ha aperto il file
        await Task.Delay(TimeSpan.FromSeconds(1.5));
        if (Corrente?.Key != brano.Key) return;
        ApplicaPosizioneIniziale();
        if (file.State.IsFailed) AvvisoBrano = "Can't start this song";
        ControllaDurataTesto(brano);
        Avvisa(nameof(Durata));
    }

    /// <summary>I compiti del motore che possono finire in errore (un brano sostituito, per esempio): l'errore lo dice già <c>OnFailed</c>.</summary>
    static void Osserva(Task compito) => compito.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);

    static string? Album(Track brano) => brano.Album?.Id ?? brano.Album?.Title;

    /// <summary>
    /// Vero se l'audio trovato si può dare a un motore: https, o un file di una sorgente di file scelti qui. I brani
    /// caricati sul server dell'app vengono dal suo indirizzo, che in prova può essere http (un server locale).
    /// </summary>
    bool SiPuoSuonare(Playable trovato) =>
        trovato.Url.IsFile ? !trovato.Url.IsUnc && SorgentiDiFile.Contains(trovato.SourceId)
            : RemoteAddress.IsAllowed(trovato.Url) || (trovato.SourceId == HostedSource.SourceId && Server.SiApreNelBrowser(trovato.Url));

    static EngineItem VoceFile(Track brano, Playable trovato) =>
        new(brano.Key, trovato.Url, trovato.Headers, trovato.DurationMs is int ms ? ms / 1000.0 : brano.Duration,
            trovato.LoudnessLufs, Album(brano), trovato.IsPreview, trovato.Mime);

    const string ChiaveSorgenti = "sorgenti";
    const string ChiaveAnteprimeSpente = "anteprimeSpenteDiSerie";

    /// <summary>
    /// Le scelte salvate per le sorgenti. Le anteprime di trenta secondi sono spente di serie (carpa, 28 nov): chi le
    /// vuole le riaccende. Chi aveva già delle scelte salvate le trova spente una volta sola.
    /// </summary>
    static SourceResolver.Settings ScelteSorgenti()
    {
        var scelte = new SourceResolver.Settings();
        if (Preferenze.Testo(ChiaveSorgenti) is { } salvate)
        {
            try { scelte = JsonSerializer.Deserialize<SourceResolver.Settings>(salvate, PlayerModels.Json.Options) ?? scelte; }
            catch (Exception) { }
        }
        if (Preferenze.Vero(ChiaveAnteprimeSpente) != true)
        {
            // "preview" è l'id di PreviewSource
            scelte = scelte with { Disabled = new HashSet<string>(scelte.Disabled) { "preview" } };
            Preferenze.Imposta(ChiaveAnteprimeSpente, true);
            Preferenze.Imposta(ChiaveSorgenti, JsonSerializer.Serialize(scelte, PlayerModels.Json.Options));
        }
        return scelte;
    }

    /// <summary>
    /// Accende la prima volta il lettore web e chi chiede alle sorgenti: il lettore web è la prima sorgente, perché ha
    /// il catalogo più largo; poi quelle aperte, per ultima l'anteprima.
    /// </summary>
    SourceResolver Accendi()
    {
        if (risolutore is not null) return risolutore;
        contesto ??= SynchronizationContext.Current;
        // i brani caricati sul server dell'app (`wv:`): li suona solo questa, dal server delle impostazioni, qualunque sia
        // l'ordine scelto. C'è anche senza il lettore web.
        var sorgenti = new List<IPlaybackSource> { new HostedSource(Server.Indirizzo, Marchio.Nome) };
        // per provare il motore dei file: senza il lettore web rispondono solo le sorgenti aperte
        if (CreaMotoreWeb is { } crea && Environment.GetEnvironmentVariable("SENZA_WEB") != "1")
        {
            var nuovo = crea(Regolazioni?.Invoke());
            nuovo.Volume = Volume;
            nuovo.ServeProssimo = PreparaSuccessivo;
            nuovo.Passato = Segui;
            nuovo.Finito = Finito;
            nuovo.PreparatoRifiutato = rifiutato =>
            {
                // il brano dopo non si può suonare: lo si toglie e si prepara quello dopo ancora
                coda.RemoveAll(b => b.Key == rifiutato && b != Corrente);
                CodaCambiata();
                PreparaSuccessivo();
            };
            nuovo.Cambiato = MotoreCambiato;
            nuovo.ComandoDiSistema = ComandoDiSistema;
            motore = nuovo;
            sorgenti.Add(nuovo.Sorgente);
        }
        sorgenti.AddRange(SorgentiAperte);
        // il lettore web la prima volta deve aprire il sito: ha più tempo delle altre prima che si passi oltre
        var creato = new SourceResolver(sorgenti, Cartella, timeouts: new Dictionary<string, double> { ["youtube"] = 15 });
        // l'ordine e le sorgenti spente scelti nelle impostazioni. Qui si mettono subito (sul Mac in un compito a parte, che
        // il primo brano doveva aspettare)
        creato.Apply(ScelteSorgenti());
        risolutore = creato;
        // il sito si apre subito, così il primo brano non aspetta
        if (motore is not null && !PerFinta) _ = Scalda(motore);
        return creato;
    }

    static async Task Scalda(IMotoreWeb motore)
    {
        try { await motore.Scalda(); } catch (Exception) { }
    }

    /// <summary>Accende il lettore web prima che serva (all'avvio dell'app): il primo brano parte prima.</summary>
    public void PreparaMotore()
    {
        if (PerFinta) return;
        Accendi();
    }

    void MotoreCambiato()
    {
        Avvisa(nameof(Suonando));
        Avvisa(nameof(Durata));
        // un motore che parte, si ferma o finisce da solo: lo sa anche il sistema (chi ascolta toglie i doppioni)
        var suona = Suonando && !InCaricamento;
        if (suona != ultimoRaccontato) RaccontaOra();
        WebGuasto();
    }

    /// <summary>Il brano per cui si è già detto che il lettore web si è rotto: lo stesso guasto si dice una volta sola.</summary>
    string? guastoDetto;

    /// <summary>
    /// Il lettore web che si rompe a metà brano (la pagina va in errore, chiede l'accesso o il controllo anti-robot):
    /// prima la musica si fermava senza un avviso e senza andare avanti. Il caricamento lo controlla SuonaSulWebOra.
    /// </summary>
    void WebGuasto()
    {
        if (PerFinta || attivo != Quale.Web || motore is null || InCaricamento || Stanza is not null || Corrente is not { } brano) return;
        var stato = motore.Stato;
        if (stato is not (StatoWeb.Errore or StatoWeb.Bloccato) || motore.DomandaDelSito) { guastoDetto = null; return; }
        if (guastoDetto == brano.Key) return;
        guastoDetto = brano.Key;
        DiarioAccesso.Scrivi("player", $"web deck {stato} while playing {brano.Key}: {motore.Perche}");
        if (stato == StatoWeb.Errore)
        {
            // come il motore dei file: si dice perché, la sorgente lo riprova la prossima volta, e si va avanti
            AvvisoBrano = "Can't play this song";
            risolutore?.Forget(brano);
            _ = AvantiDopoErrore(brano);
        }
        else
        {
            // un muro che vale per tutti i brani (accesso, anti-robot): andare avanti li salterebbe tutti
            AvvisoBrano = motore.BloccatoPerAccesso ? "This song needs a YouTube sign-in" : "This song can't be played here";
        }
    }

    /// <summary>L'ultimo «suona» detto a chi ascolta: un motore che cambia stato lo ridice solo se è cambiato.</summary>
    bool ultimoRaccontato;

    AudioEngine AccendiFile()
    {
        if (motoreFile is not null) return motoreFile;
        contesto ??= SynchronizationContext.Current;
        var nuovo = new AudioEngine(RegolazioniFile?.Invoke() ?? new AudioSettings(), output: UscitaFile?.Invoke(), eventContext: contesto)
        {
            Volume = InSilenzio ? 0 : (float)Volume,
            OnNeedsNext = _ => PreparaSuccessivo(),
            OnTransition = (_, nuova) => Segui(nuova.Id),
            OnItemEnded = finito => Finito(finito.Id),
        };
        // un brano che non parte o si rompe a metà: si dice perché, la sorgente lo riprova la prossima volta, e la
        // musica va avanti col brano dopo
        nuovo.OnFailed = (voce, perche) =>
        {
            if (voce is null || Corrente is not { } brano || brano.Key != voce.Id) return;
            AvvisoBrano = "Can't play this song";
            risolutore?.Forget(brano);
            _ = AvantiDopoErrore(brano);
        };
        nuovo.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(AudioEngine.State) or nameof(AudioEngine.Duration)) MotoreCambiato();
        };
        motoreFile = nuovo;
        return nuovo;
    }

    async Task AvantiDopoErrore(Track brano)
    {
        await Task.Delay(TimeSpan.FromSeconds(1.5));
        if (Corrente?.Key != brano.Key || Stanza is not null) return;
        Finito(brano.Key);
    }

    /// <summary>Un motore è passato da solo al brano preparato: l'interfaccia lo segue.</summary>
    void Segui(string chiave)
    {
        // il motore è passato al brano preparato, cioè a quello dopo: con la stessa canzone due volte in coda è quella
        // giusta, non la prima che si trova
        var dopo = PostoSuccessivo(daSolo: true) is int d && coda[d].Key == chiave ? d : coda.FindIndex(b => b.Key == chiave);
        if (dopo < 0 || coda[dopo] == Corrente) return;
        var brano = coda[dopo];
        posto = dopo;
        Corrente = brano;
        AvvisoBrano = null;
        // il brano preparato porta con sé se era una versione scelta
        var versione = preparatoVersione is { } p && p.Chiave == brano.Key ? p : default;
        VersioneAlternativa = versione.Alternativa;
        VideoCorrente = versione.Video;
        SoloAnteprima = versione.Anteprima;
        aspettaAltri = false;
        Inizia(brano);
        CercaTesto(brano);
        MotoreCambiato();
        RaccontaOra();
        // la durata del brano nuovo arriva poco dopo il passaggio
        _ = DurataDopoIlPassaggio(brano);
    }

    async Task DurataDopoIlPassaggio(Track brano)
    {
        await Task.Delay(TimeSpan.FromSeconds(1.5));
        ControllaDurataTesto(brano);
    }

    /// <summary>Un brano è finito e il motore non aveva niente di pronto: si va avanti a mano, o ci si ferma in fondo alla coda.</summary>
    void Finito(string chiave)
    {
        // in una jam il brano dopo lo decide la stanza: arriva con Allinea
        if (Corrente?.Key != chiave || Stanza is not null) return;
        if (VaiAlSuccessivo(daSolo: true) is { } prossimo)
        {
            Corrente = prossimo;
            Avvia(prossimo);
        }
        else if (RiproduzioneAutomatica)
        {
            // fine della coda: ne arrivano di nuovi, e si riparte da quelli
            aspettaAltri = true;
            RifornisciSubito();
        }
        else
        {
            MotoreCambiato();
            RaccontaOra();
        }
    }

    /// <summary>
    /// Cerca in anticipo il brano dopo e lo passa al motore che suona, così il cambio è senza attese (o in dissolvenza).
    /// Se il brano dopo sta sull'altro motore non si prepara niente: si passa di motore quando questo finisce.
    /// </summary>
    void PreparaSuccessivo()
    {
        // in una jam niente brano preparato: il motore non deve passare avanti prima della stanza
        if (PerFinta || Stanza is not null || risolutore is not { } r) return;
        if (Successivo(daSolo: true) is not { } prossimo || prossimo == Corrente)
        {
            NienteDiPronto();
            return;
        }
        _ = Prepara(r, prossimo);
    }

    async Task Prepara(SourceResolver r, Track prossimo)
    {
        SourceResolver.Resolution risposta;
        try { risposta = await r.ResolveAsync(prossimo); } catch (Exception) { return; }
        if (Successivo(daSolo: true) != prossimo) return;
        var trovato = risposta.Playable is { } p && SiPuoSuonare(p) ? p : null;
        var sulWeb = trovato?.SourceId == "youtube" && motore is not null;
        preparatoVersione = (prossimo.Key, sulWeb && motore!.VersioneScelta(prossimo), sulWeb ? motore!.VideoDi(trovato!) : null, risposta.IsPreview && trovato is not null);
        if (attivo == Quale.Web) motore?.Prepara(prossimo.Key, sulWeb ? trovato : null, Album(prossimo));
        else if (motoreFile is not null) Osserva(motoreFile.PrepareNext(!sulWeb && trovato is not null ? VoceFile(prossimo, trovato) : null));
    }

    void RaccontaOra()
    {
        ultimoRaccontato = Suonando && !InCaricamento;
        Racconta?.Invoke(Corrente, PosizioneOra(), Durata, ultimoRaccontato);
    }

    // MARK: Altre versioni

    /// <summary>
    /// Vero se del brano in corso suona solo l'anteprima, e quindi si può cercare un'altra versione sul sito (non in una
    /// jam: lì suona quello che decide la stanza).
    /// </summary>
    /// <remarks>
    /// Suona solo l'anteprima, o (con le anteprime spente) il brano non si trova: si può cercare un'altra versione. Anche
    /// quando suona una versione scelta: la scelta si può sempre cambiare.
    /// </remarks>
    public bool PuoCercareVersioni => (SoloAnteprima || AvvisoBrano == NonTrovato || VersioneAlternativa) && Corrente is not null && Stanza is null;

    public const string NonTrovato = "Can't find this song";
    /// <summary>YouTube Music non ha risposto in tempo: il brano non è «non trovato», si può riprovare.</summary>
    public const string NonRaggiungibile = "Can't reach YouTube Music. Press play to try again";

    /// <summary>Le altre versioni del brano in corso che ha il sito, anche caricate da altri; nullo se il sito non risponde.</summary>
    public async Task<IReadOnlyList<VersioneWeb>?> CercaVersioni()
    {
        if (Corrente is not { } brano) return null;
        if (TrovaVersioni is { } trova) return await trova(brano);
        if (PerFinta) return null;
        Accendi();
        if (motore is null) return null;
        try { return await motore.Versioni(brano); } catch (Exception) { return null; }
    }

    /// <summary>Suona quella versione al posto dell'anteprima e la ricorda per questo brano: le volte dopo parte da sola.</summary>
    public void SuonaVersione(VersioneWeb versione)
    {
        if (Corrente is not { } brano) return;
        if (motore is null)
        {
            // senza lettore web (prove, build per il Mac) si riparte e basta
            if (PerFinta) Avvia(brano);
            return;
        }
        _ = Scegli(motore, versione, brano);
    }

    async Task Scegli(IMotoreWeb web, VersioneWeb versione, Track brano)
    {
        web.Scegli(versione, brano);
        // quello che le sorgenti avevano risposto per questo brano non vale più
        risolutore?.Forget(brano);
        if (Corrente?.Key != brano.Key) return;
        Avvia(brano);
        // se quel video non parte (bloccato, tolto) la scelta non resta per mesi: dopo un po' si dimentica, e la volta
        // dopo il brano si cerca come prima
        await Task.Delay(TimeSpan.FromSeconds(15));
        if (Corrente?.Key != brano.Key || AvvisoBrano is not { } perche || perche == "Preview only") return;
        web.Dimentica(brano);
        risolutore?.Forget(brano);
    }

    /// <summary>Per le prove e gli scatti: il brano in corso suona solo l'anteprima.</summary>
    public void ProvaAnteprima()
    {
        SoloAnteprima = true;
        AvvisoBrano = "Preview only";
    }

    // MARK: Sorgenti, per le impostazioni

    /// <summary>Le sorgenti nell'ordine in cui si chiedono, con quelle spente.</summary>
    public IReadOnlyList<SourceResolver.SourceInfo> ElencoSorgenti() => Accendi().List();

    public void AccendiSorgente(string id, bool accesa)
    {
        var r = Accendi();
        r.SetEnabled(accesa, id);
        RicordaSorgenti(r);
    }

    public void OrdinaSorgenti(IReadOnlyList<string> ids)
    {
        var r = Accendi();
        r.SetOrder(ids);
        RicordaSorgenti(r);
    }

    static void RicordaSorgenti(SourceResolver r) =>
        Preferenze.Imposta(ChiaveSorgenti, JsonSerializer.Serialize(r.CurrentSettings, PlayerModels.Json.Options));

    /// <summary>Il lettore web (per entrare e uscire da YouTube, e per l'importazione); nullo dove non c'è.</summary>
    public IMotoreWeb? MotoreWeb
    {
        get
        {
            if (!PerFinta) Accendi();
            return motore;
        }
    }

    // MARK: Testo

    /// <summary>
    /// Il testo arriva dopo: intanto la vista è vuota, e se nel frattempo il brano è cambiato la risposta si butta.
    /// <paramref name="durata"/> è quella dell'audio vero; senza, vale quella del catalogo.
    /// </summary>
    void CercaTesto(Track brano, double? durata = null)
    {
        var mio = ++tokenTesto;
        durataTesto = durata;
        if (durata is null)
        {
            Righe = [];
            TestoSemplice = null;
            ParoleVere = false;
            ScartoUtenteMs = LeggiScarto?.Invoke(brano) ?? 0;
            ritardo = RitardoUscita?.Invoke() ?? 0;
        }
        if (CaricaTesto is not { } carica) return;
        Lavori.Avvia(async () =>
        {
            var esito = await carica(brano, durata);
            if (mio != tokenTesto || Corrente?.Key != brano.Key) return;
            // con la durata vera si cambia testo solo se ne arriva uno: meglio quello di prima che niente
            if (durata is not null && esito.Righe.Count == 0 && Righe.Count > 0) return;
            Righe = esito.Righe;
            TestoSemplice = esito.Semplice;
            ParoleVere = esito.ParoleVere;
            TestoSenzaTempiSeAnteprima();
            SenzaTesto = Righe.Count == 0 && TestoSemplice is null;
        });
    }

    /// <summary>
    /// Un'anteprima è un pezzo di trenta secondi preso chissà dove nel brano: i tempi del testo non valgono. Il testo
    /// resta, da leggere, senza righe che si accendono.
    /// </summary>
    void TestoSenzaTempiSeAnteprima()
    {
        if (!SoloAnteprima || Righe.Count == 0) return;
        TestoSemplice = string.Join("\n", Righe.Select(r => string.Join(" ", r.Parole.Select(p => p.Testo))));
        Righe = [];
    }

    /// <summary>
    /// Quando l'audio che suona è una versione più lunga o più corta di quella del catalogo, il testo scelto può avere i
    /// tempi di un'altra edizione: lo si richiede con la durata vera. Sotto il secondo e mezzo è la stessa versione.
    /// <paramref name="detta"/> è la durata detta dalla sorgente (appena trovato il brano); senza, quella del motore.
    /// </summary>
    void ControllaDurataTesto(Track brano, double? detta = null)
    {
        // un'anteprima dura sempre trenta secondi: non dice niente sull'edizione del brano
        if (Corrente?.Key != brano.Key || SoloAnteprima) return;
        var vera = detta ?? DurataDelMotore;
        if (vera <= 0 || (durataTesto ?? brano.Duration) is not double attuale || Math.Abs(vera - attuale) <= 1.5) return;
        CercaTesto(brano, vera);
    }

    // MARK: Il tempo per finta

    void RipartiPerFinta()
    {
        fintoSuona = true;
        fintoPartenza = Adesso();
        ControllaFinePerFinta();
    }

    /// <summary>A fine brano si va avanti da soli, come col motore vero. Un'attesa sola, fino alla fine prevista.</summary>
    void ControllaFinePerFinta()
    {
        var mio = ++tokenOrologio;
        if (fintoDurata <= 0) return;
        var manca = Math.Max(0.25, fintoDurata - PosizioneOra());
        if (manca > 24 * 3600) return;
        _ = FinePerFinta(mio, manca);
    }

    async Task FinePerFinta(int mio, double manca)
    {
        await Task.Delay(TimeSpan.FromSeconds(manca + 0.05));
        if (mio != tokenOrologio || !fintoSuona) return;
        if (PosizioneOra() >= fintoDurata) Avanti();
        else ControllaFinePerFinta();
    }
}
