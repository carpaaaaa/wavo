// «Listen along»: seguire la sessione di qualcuno in sola lettura. Non è una jam: non c'è stanza, non si aggiunge niente,
// si sente quello che suona lui dal punto in cui è e si seguono i suoi salti e le sue pause. Il server dice chi può farlo
// (la scelta di chi è ascoltato) e gli mostra chi lo sta ascoltando (docs/API.md, «Listening along»).
//
// Come funziona qui: mentre si segue, questo oggetto fa da «stanza» del lettore (IStanza). Il lettore suona quello che
// dice la sessione con Lettore.Allinea, e ogni comando della persona (un altro brano, pausa, salto, un punto della barra)
// arriva qui: vuol dire che ha ripreso in mano la musica, quindi si smette di seguire e il comando si fa sul lettore.
using PlayerModels;

namespace App.Stato;

public sealed class AscoltoInsieme : Osservabile, IStanza
{
    /// <summary>Ogni quanto si richiede la sessione: il server considera fuori chi non chiede da 45 secondi.</summary>
    public static readonly TimeSpan Intervallo = TimeSpan.FromSeconds(12);

    readonly Lettore lettore;
    readonly Func<IServizioSociale> sociale;
    readonly Func<TimeSpan, CancellationToken, Task> attesa;
    CancellationTokenSource? giro;
    Persona? chi;
    string? avviso;
    int ascoltatori;

    /// <param name="attesa">Come si aspetta fra una richiesta e l'altra (le prove la comandano a mano).</param>
    public AscoltoInsieme(Lettore lettore, Func<IServizioSociale> sociale, Func<TimeSpan, CancellationToken, Task>? attesa = null)
    {
        this.lettore = lettore;
        this.sociale = sociale;
        this.attesa = attesa ?? ((tempo, annulla) => Task.Delay(tempo, annulla));
    }

    /// <summary>La persona che sto ascoltando, o null.</summary>
    public Persona? Chi { get => chi; private set { if (Imposta(ref chi, value)) Avvisa(nameof(Attivo)); } }
    public bool Attivo => Chi is not null;
    /// <summary>Quante persone la stanno ascoltando, io compreso (l'ultima risposta del server).</summary>
    public int Ascoltatori { get => ascoltatori; private set => Imposta(ref ascoltatori, value); }
    /// <summary>Una frase da mostrare una volta: «{nome} stopped sharing…», o perché non si è potuto cominciare.</summary>
    public string? Avviso { get => avviso; set => Imposta(ref avviso, value); }

    /// <summary>Vero se sto ascoltando proprio questa persona.</summary>
    public bool Segue(string id) => Chi?.Id == id;

    /// <summary>
    /// Comincia a seguire la sessione di <paramref name="persona"/>. Falso se adesso non si può (il server risponde 404:
    /// non lo permette o non sta ascoltando): chi chiama decide cosa fare al posto. Dentro una jam non si comincia.
    /// </summary>
    public async Task<bool> Inizia(Persona persona)
    {
        if (lettore.Stanza is { } altra && !ReferenceEquals(altra, this))
            throw new Avviso($"Leave the jam first to listen along with {persona.Nome}.");
        if (Segue(persona.Id)) return true;
        var prima = Chi;
        var sessione = await sociale().Sessione(persona.Handle);
        if (sessione is null) return false;
        // passando da una persona all'altra il server toglie già dalla lista di prima: niente DELETE
        if (prima is not null) Smetti(manda: false);
        Avviso = null;
        Chi = sessione.Ospite with { Amicizia = persona.Amicizia };
        lettore.Stanza = this;
        Applica(sessione);
        var mio = giro = new CancellationTokenSource();
        _ = Segui(mio.Token);
        return true;
    }

    /// <summary>Smetto di ascoltare (il tasto «Stop», l'uscita dall'account): il server lo sa subito.</summary>
    public void Ferma() => Smetti(manda: true);

    /// <summary>Come <see cref="Ferma"/>, ma aspetta che il server l'abbia saputo (prima di chiudere la sessione dell'account).</summary>
    public async Task FermaEAspetta()
    {
        var handle = Chi?.Handle;
        Smetti(manda: false);
        if (handle is null) return;
        try { await sociale().LasciaSessione(handle); } catch (Exception) { }
    }

    async Task Segui(CancellationToken fine)
    {
        while (!fine.IsCancellationRequested)
        {
            try { await attesa(Intervallo, fine); }
            catch (OperationCanceledException) { return; }
            if (fine.IsCancellationRequested || Chi is not { } persona) return;
            // si è entrati in una jam nel frattempo: la jam vince, e si smette di seguire
            if (!ReferenceEquals(lettore.Stanza, this)) { Smetti(manda: true, togliStanza: false); return; }
            SessioneAscolto? sessione;
            try { sessione = await sociale().Sessione(persona.Handle); }
            // la rete che manca per un giro non ferma niente: si riprova al prossimo
            catch (Exception) { continue; }
            if (fine.IsCancellationRequested || !Segue(persona.Id)) return;
            if (sessione is null)
            {
                Smetti(manda: false);
                Avviso = $"{persona.Nome} stopped sharing. You're listening on your own now.";
                return;
            }
            Applica(sessione);
        }
    }

    void Applica(SessioneAscolto sessione)
    {
        Ascoltatori = sessione.Ascoltatori;
        lettore.Allinea(sessione.Brano, [sessione.Brano], sessione.Posizione, sessione.Suona);
    }

    void Smetti(bool manda, bool togliStanza = true)
    {
        var persona = Chi;
        giro?.Cancel();
        giro = null;
        Chi = null;
        Ascoltatori = 0;
        if (togliStanza && ReferenceEquals(lettore.Stanza, this)) lettore.Stanza = null;
        if (manda && persona is not null) _ = Lascia(sociale(), persona.Handle);
    }

    static async Task Lascia(IServizioSociale servizio, string handle)
    {
        try { await servizio.LasciaSessione(handle); } catch (Exception) { }
    }

    // MARK: I comandi della persona: ha ripreso in mano la musica

    void Riprendi(Action comando)
    {
        Smetti(manda: true);
        comando();
    }

    void IStanza.Suona(double da) => Riprendi(lettore.Alterna);
    void IStanza.Pausa() => Riprendi(lettore.Alterna);
    void IStanza.Vai(double a) => Riprendi(() => lettore.Cerca(a));
    void IStanza.Avanti() => Riprendi(lettore.Avanti);
    void IStanza.Indietro() => Riprendi(lettore.Indietro);
    void IStanza.SuonaSubito(Track brano) => Riprendi(() => lettore.Suona(brano));
    void IStanza.Aggiungi(Track brano, bool subitoDopo) => Riprendi(() => { if (subitoDopo) lettore.RiproduciDopo(brano); else lettore.Accoda(brano); });
    void IStanza.SaltaA(int indice) => Riprendi(() => { });
    void IStanza.TogliDaiProssimi(int posto) => Riprendi(() => lettore.TogliDaiProssimi(posto));
    void IStanza.SvuotaProssimi() => Riprendi(lettore.SvuotaProssimi);
    void IStanza.SpostaNeiProssimi(int da, int a) => Riprendi(() => lettore.SpostaNeiProssimi(da, a));
}
