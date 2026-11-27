// Il lettore come lo vede l'interfaccia: la stessa forma di apps/mac/Sources/App/Stato/Lettore.swift, ma per ora
// senza motori. Il tempo scorre per finta (come `perFinta` sul Mac), la coda e i comandi sono veri. Il lettore vero
// (motore web, motore dei file, riproduzione automatica, jam) arriva col porto di PlayerCore e PlayerAudio.
using PlayerModels;

namespace App.Stato;

public sealed record ParolaATempo(string Testo, double Inizio, double Fine);

public sealed record RigaATempo(int Id, double Inizio, double Fine, IReadOnlyList<ParolaATempo> Parole);

/// <summary>Una versione del brano che ha il sito (sul Mac <c>PlayerWeb.WebVersion</c>).</summary>
public sealed record VersioneWeb(string VideoId, string Title, string ArtistLine, int? DurationMs = null, bool IsOfficial = false, Uri? Artwork = null)
{
    public string Id => VideoId;
}

public enum Ripeti { No, Tutto, Uno }

/// <summary>
/// Quello che l'interfaccia sa del lettore: il brano, la coda, il tempo, il testo. Le viste parlano solo con lui.
/// </summary>
public sealed class Lettore : Osservabile
{
    Track? corrente;
    List<Track> coda = [];
    bool inCaricamento;
    string? avviso;
    double volume = 1;
    bool soloAnteprima;
    bool casuale;
    Ripeti ripeti = Ripeti.No;
    bool continua = true;
    IReadOnlyList<RigaATempo> righe = [];
    string? testoSemplice;
    bool senzaTesto;
    int scartoUtenteMs;
    List<Track>? ordineOriginale;

    // il tempo per finta
    bool fintoSuona;
    double fintoBase;
    DateTimeOffset fintoPartenza;

    /// <summary>L'orologio: le prove lo fermano, così lo scatto è sempre uguale.</summary>
    public Func<DateTimeOffset> Adesso { get; set; } = () => DateTimeOffset.Now;
    /// <summary>Chi va a prendere il testo di un brano (lo imposta l'app).</summary>
    public Func<Track, Task<(IReadOnlyList<RigaATempo> Righe, string? Semplice)>>? CaricaTesto { get; set; }
    /// <summary>Le altre versioni del brano in corso (lo imposta l'app, col lettore web).</summary>
    public Func<Track, Task<IReadOnlyList<VersioneWeb>?>>? TrovaVersioni { get; set; }

    public Track? Corrente { get => corrente; private set => Imposta(ref corrente, value); }
    public IReadOnlyList<Track> Coda => coda;
    /// <summary>Vero mentre si cerca e si carica il brano.</summary>
    public bool InCaricamento { get => inCaricamento; private set => Imposta(ref inCaricamento, value); }
    /// <summary>Una frase da mostrare quando un brano non si riesce a suonare.</summary>
    public string? AvvisoBrano { get => avviso; private set => Imposta(ref avviso, value); }
    public double Volume { get => volume; set => Imposta(ref volume, Math.Clamp(value, 0, 1)); }
    public bool SoloAnteprima { get => soloAnteprima; private set { if (Imposta(ref soloAnteprima, value)) Avvisa(nameof(PuoCercareVersioni)); } }
    public bool Casuale { get => casuale; set { if (Imposta(ref casuale, value)) Mescola(value); } }
    public Ripeti Ripeti { get => ripeti; set => Imposta(ref ripeti, value); }
    /// <summary>La riproduzione automatica: finiti i brani della coda ne arrivano di nuovi, mai uno già sentito.</summary>
    public bool Continua { get => continua; set => Imposta(ref continua, value); }
    /// <summary>I brani della coda arrivati da soli: il pannello li mette sotto un titolo a parte.</summary>
    public HashSet<string> Automatici { get; } = [];
    /// <summary>I brani col cuore: il lettore li conosce per disegnarlo pieno.</summary>
    public HashSet<string> Preferiti { get; } = [];
    public IReadOnlyList<RigaATempo> Righe { get => righe; private set => Imposta(ref righe, value); }
    /// <summary>Il testo senza tempi, quando è l'unico che c'è.</summary>
    public string? TestoSemplice { get => testoSemplice; private set => Imposta(ref testoSemplice, value); }
    /// <summary>Vero quando la ricerca è finita e di questo brano non c'è nessun testo.</summary>
    public bool SenzaTesto { get => senzaTesto; private set => Imposta(ref senzaTesto, value); }
    /// <summary>La correzione del brano in corso: positiva fa arrivare il testo prima.</summary>
    public int ScartoUtenteMs { get => scartoUtenteMs; private set => Imposta(ref scartoUtenteMs, value); }

    public bool HaBrano => Corrente is not null;
    public bool CorrentePreferito => Corrente is { } c && Preferiti.Contains(c.Key);
    /// <summary>Vero mentre suona (sul Mac `suona`).</summary>
    public bool Suonando => fintoSuona;
    public double Durata => Corrente?.Duration ?? 0;
    public double Posizione => PosizioneOra();

    /// <summary>La posizione in questo istante.</summary>
    public double PosizioneOra()
    {
        if (!fintoSuona) return fintoBase;
        return Math.Min(Durata, fintoBase + (Adesso() - fintoPartenza).TotalSeconds);
    }

    /// <summary>Il tempo del testo in questo istante: la posizione più la correzione del brano.</summary>
    public double PosizioneTesto() => PosizioneOra() + ScartoUtenteMs / 1000.0;

    /// <summary>Dove portare la riproduzione perché si senta l'inizio di una riga del testo.</summary>
    public void CercaRigaChe(double inizia) => Cerca(inizia - ScartoUtenteMs / 1000.0);

    /// <summary>Sposta il testo del brano in corso di <paramref name="ms"/> millisecondi (positivo: arriva prima).</summary>
    public void SpostaTesto(int ms)
    {
        if (Corrente is null) return;
        ScartoUtenteMs = ms == 0 ? 0 : Math.Clamp(ScartoUtenteMs + ms, -10_000, 10_000);
    }

    // MARK: Comandi

    public void Suona(Track brano, IReadOnlyList<Track>? nuova = null)
    {
        Corrente = brano;
        coda = nuova is { Count: > 0 } ? nuova.ToList() : [brano];
        ordineOriginale = null;
        Automatici.Clear();
        if (Casuale) Mescola(true);
        Avvia(brano);
        Avvisa(nameof(Coda));
    }

    public void Alterna()
    {
        if (!HaBrano) return;
        if (fintoSuona) { fintoBase = PosizioneOra(); fintoSuona = false; }
        else Riparti();
        Avvisa(nameof(Suonando));
    }

    public void Cerca(double secondi)
    {
        fintoBase = Math.Clamp(secondi, 0, Durata);
        fintoPartenza = Adesso();
        Avvisa(nameof(Posizione));
    }

    public void Avanti()
    {
        if (Successivo(daSolo: false) is not { } prossimo) return;
        Corrente = prossimo;
        Avvia(prossimo);
    }

    public void Indietro()
    {
        if (PosizioneOra() > 3) { Cerca(0); return; }
        if (Corrente is not { } c || coda.IndexOf(c) is var qui && qui < 0) return;
        var prima = coda[(qui - 1 + coda.Count) % coda.Count];
        Corrente = prima;
        Avvia(prima);
    }

    public void AlternaPreferito()
    {
        if (Corrente?.Key is not { } chiave) return;
        if (!Preferiti.Remove(chiave)) Preferiti.Add(chiave);
        Avvisa(nameof(Preferiti));
    }

    /// <summary>Un cuore cambiato da fuori (le righe, la libreria): chi disegna il lettore lo deve sapere.</summary>
    public void PreferitiCambiati() => Avvisa(nameof(Preferiti));

    // MARK: Coda

    /// <summary>I brani che vengono dopo quello in corso.</summary>
    public IReadOnlyList<Track> Prossimi
    {
        get
        {
            if (Corrente is not { } c || coda.IndexOf(c) is var qui && qui < 0) return coda;
            return coda.Skip(qui + 1).ToList();
        }
    }

    /// <summary>Mette un brano subito dopo quello in corso.</summary>
    public void RiproduciDopo(Track brano)
    {
        if (Corrente is not { } c || coda.IndexOf(c) is var qui && qui < 0) { Suona(brano); return; }
        coda.Insert(qui + 1, brano);
        Avvisa(nameof(Coda));
    }

    /// <summary>Mette un brano in fondo alla coda.</summary>
    public void Accoda(Track brano)
    {
        if (Corrente is null) { Suona(brano); return; }
        coda.Add(brano);
        Avvisa(nameof(Coda));
    }

    /// <summary>Toglie dalla coda un brano che deve ancora suonare (<paramref name="posto"/> conta dai prossimi).</summary>
    public void TogliDaiProssimi(int posto)
    {
        if (Corrente is not { } c || coda.IndexOf(c) is var qui && qui < 0 || qui + 1 + posto >= coda.Count) return;
        coda.RemoveAt(qui + 1 + posto);
        Avvisa(nameof(Coda));
    }

    /// <summary>Sposta un brano fra i prossimi.</summary>
    public void SpostaNeiProssimi(int da, int a)
    {
        if (Corrente is not { } c || coda.IndexOf(c) is var qui && qui < 0) return;
        var inizio = qui + 1;
        if (inizio + da >= coda.Count || inizio + a > coda.Count) return;
        var brano = coda[inizio + da];
        coda.RemoveAt(inizio + da);
        coda.Insert(Math.Min(coda.Count, inizio + a), brano);
        Avvisa(nameof(Coda));
    }

    /// <summary>Toglie tutto quello che deve ancora suonare.</summary>
    public void SvuotaProssimi()
    {
        if (Corrente is not { } c || coda.IndexOf(c) is var qui && qui < 0) return;
        coda = coda.Take(qui + 1).ToList();
        Avvisa(nameof(Coda));
    }

    /// <summary>Salta a un brano che è già in coda.</summary>
    public void Salta(Track brano)
    {
        if (!coda.Contains(brano)) return;
        Corrente = brano;
        Avvia(brano);
    }

    // MARK: Altre versioni

    /// <summary>Vero se del brano in corso suona solo l'anteprima, e quindi si può cercare un'altra versione.</summary>
    public bool PuoCercareVersioni => SoloAnteprima && Corrente is not null;

    public async Task<IReadOnlyList<VersioneWeb>?> CercaVersioni() =>
        Corrente is { } brano && TrovaVersioni is { } trova ? await trova(brano) : null;

    /// <summary>Suona quella versione al posto dell'anteprima.</summary>
    public void SuonaVersione(VersioneWeb versione)
    {
        if (Corrente is not { } brano) return;
        Avvia(brano);
    }

    /// <summary>Per le prove: il brano in corso suona solo l'anteprima.</summary>
    public void ProvaAnteprima()
    {
        SoloAnteprima = true;
        AvvisoBrano = "Preview only";
    }

    // MARK: Dentro

    /// <summary>Il brano che viene dopo, secondo ripetizione e coda.</summary>
    Track? Successivo(bool daSolo)
    {
        if (Corrente is not { } c || coda.IndexOf(c) is var qui && qui < 0) return null;
        if (daSolo && Ripeti == Ripeti.Uno) return c;
        if (qui + 1 < coda.Count) return coda[qui + 1];
        if (Ripeti == Ripeti.Tutto) return coda[0];
        return !daSolo ? coda[0] : null;
    }

    void Avvia(Track brano)
    {
        AvvisoBrano = null;
        SoloAnteprima = false;
        CercaTesto(brano);
        fintoBase = 0;
        Riparti();
        Avvisa(nameof(Durata));
        Avvisa(nameof(Suonando));
    }

    void Riparti()
    {
        fintoSuona = true;
        fintoPartenza = Adesso();
    }

    void Mescola(bool acceso)
    {
        if (Corrente is not { } c) return;
        if (acceso)
        {
            ordineOriginale ??= coda.ToList();
            var altri = coda.Where(b => b != c).OrderBy(_ => Random.Shared.Next()).ToList();
            coda = [c, .. altri];
        }
        else if (ordineOriginale is { } prima)
        {
            coda = prima;
            ordineOriginale = null;
        }
        Avvisa(nameof(Coda));
    }

    /// <summary>Il testo arriva dopo: intanto la vista è vuota, e se nel frattempo il brano è cambiato la risposta si butta.</summary>
    void CercaTesto(Track brano)
    {
        Righe = [];
        TestoSemplice = null;
        ScartoUtenteMs = 0;
        if (CaricaTesto is not { } carica) return;
        Lavori.Avvia(async () =>
        {
            var esito = await carica(brano);
            if (Corrente?.Key != brano.Key) return;
            Righe = esito.Righe;
            TestoSemplice = esito.Semplice;
            SenzaTesto = Righe.Count == 0 && TestoSemplice is null;
        });
    }
}
