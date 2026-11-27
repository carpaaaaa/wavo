// Traduzione di apps/mac/Sources/App/Stato/AppModel.swift (senza i motori, che arrivano col porto dei pacchetti).
using PlayerModels;

namespace App.Stato;

public enum TipoPagina { Home, Cerca, Libreria, Amici, Classifica, Profilo, Suono, Impostazioni, Playlist, Album, Artista, Persona, Genere }

/// <summary>Dove siamo. Le pagine con un argomento: playlist, album, artista e persona per id o handle, il genere.</summary>
public sealed record Pagina(TipoPagina Tipo, string? Id = null, Genre? Genere = null)
{
    public static readonly Pagina Home = new(TipoPagina.Home);
    public static readonly Pagina Cerca = new(TipoPagina.Cerca);
    public static readonly Pagina Libreria = new(TipoPagina.Libreria);
    public static readonly Pagina Amici = new(TipoPagina.Amici);
    public static readonly Pagina Classifica = new(TipoPagina.Classifica);
    public static readonly Pagina Profilo = new(TipoPagina.Profilo);
    public static readonly Pagina Suono = new(TipoPagina.Suono);
    public static readonly Pagina Impostazioni = new(TipoPagina.Impostazioni);
    public static Pagina Playlist(string id) => new(TipoPagina.Playlist, id);
    public static Pagina Album(string id) => new(TipoPagina.Album, id);
    public static Pagina Artista(string id) => new(TipoPagina.Artista, id);
    public static Pagina Persona(string handle) => new(TipoPagina.Persona, handle);
    public static Pagina DelGenere(Genre genere) => new(TipoPagina.Genere, genere.Id.ToString(), genere);
}

/// <summary>Quello che si apre sopra la finestra come foglio.</summary>
public sealed record Foglio(string Tipo, string? Id = null)
{
    public static readonly Foglio ModificaProfilo = new("modificaProfilo");
    public static readonly Foglio Importa = new("importa");
    public static readonly Foglio NuovaPlaylist = new("nuovaPlaylist");
    public static Foglio ModificaPlaylist(string id) => new("modificaPlaylist", id);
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
    bool amiciAperti = true;
    string ricerca = "";
    IReadOnlyList<Album> riprendi = [];
    IReadOnlyList<Track> perTe = [];
    IReadOnlyList<PlaylistBreve> playlist = [];
    IReadOnlyList<AmicoInAscolto> amici = [];
    Profilo? profilo;
    Foglio? foglio;
    Pannello? pannello;
    Domanda? domanda;

    public Pagina PaginaAperta => storia[indice];
    public bool PuoIndietro => indice > 0;
    public bool PuoAvanti => indice < storia.Count - 1;

    /// <summary>La vista del brano in corso, col testo: si apre dal lettore e copre i contenuti.</summary>
    public bool TestoAperto { get => testoAperto; set => Imposta(ref testoAperto, value); }
    /// <summary>La lastra degli amici sulla Home.</summary>
    public bool AmiciAperti { get => amiciAperti; set => Imposta(ref amiciAperti, value); }
    public string Ricerca { get => ricerca; set => Imposta(ref ricerca, value); }
    public IReadOnlyList<Album> Riprendi { get => riprendi; set => Imposta(ref riprendi, value); }
    public IReadOnlyList<Track> PerTe { get => perTe; set => Imposta(ref perTe, value); }
    public IReadOnlyList<PlaylistBreve> Playlist { get => playlist; set => Imposta(ref playlist, value); }
    public IReadOnlyList<AmicoInAscolto> Amici { get => amici; set => Imposta(ref amici, value); }
    public Profilo? Profilo { get => profilo; set => Imposta(ref profilo, value); }
    public Foglio? Foglio { get => foglio; set => Imposta(ref foglio, value); }
    public Pannello? Pannello { get => pannello; set => Imposta(ref pannello, value); }
    public Domanda? Domanda { get => domanda; set => Imposta(ref domanda, value); }

    public Servizi Servizi { get; set; }
    public Rete Rete { get; }
    public Lettore Lettore { get; } = new();
    public Aspetto Aspetto { get; } = new();
    public Suono Suono { get; } = new();
    public Cronologia Cronologia { get; } = new();
    /// <summary>Le sezioni della Home.</summary>
    public Scoperta Scoperta { get; } = new();
    public Scaffale Scaffale { get; }

    public AppModel(Rete? rete = null, Servizi? servizi = null)
    {
        Rete = rete ?? new Rete();
        Servizi = servizi ?? ServiziProva.DiProva(Rete);
        Scaffale = new Scaffale(this);
        // finché non c'è il testo vero (PlayerCore): versi inventati con i tempi delle parole, per vedere il movimento
        Lettore.CaricaTesto = brano => Task.FromResult<(IReadOnlyList<RigaATempo>, string?)>((Dimostrazione.Versi(), null));
        // il lettore web (PlayerWeb) non c'è ancora: le versioni sono quelle di prova del Mac
        Lettore.TrovaVersioni = _ => Task.FromResult<IReadOnlyList<VersioneWeb>?>(Dimostrazione.Versioni);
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
