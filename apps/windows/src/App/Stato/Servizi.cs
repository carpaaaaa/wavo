// Traduzione di apps/mac/Sources/App/Stato/Servizi.swift: quello che le pagine chiedono al resto dell'app.
// Le viste parlano solo con questi servizi: dietro possono esserci i dati di prova (per disegnare e provare) o quelli
// veri (catalogo, server, sorgenti). Allineato al commit 09be766 (importazione entrando con l'account del servizio).
using PlayerModels;

namespace App.Stato;

// MARK: - Tipi

public enum StatoAmicizia { Nessuno, RichiestaInviata, RichiestaRicevuta, Amico, Io }

/// <summary>Una persona come compare in ricerche, classifiche, jam.</summary>
public sealed record Persona
{
    public required string Id { get; init; }
    public required string Handle { get; init; }
    public required string Nome { get; init; }
    public Uri? Foto { get; init; }
    /// <summary>Il colore piatto dietro l'iniziale quando non c'è la foto.</summary>
    public uint Colore { get; init; } = Design.Tema.AccentoBase;
    public StatoAmicizia Amicizia { get; init; } = StatoAmicizia.Nessuno;
}

public sealed record RisultatiRicerca
{
    public IReadOnlyList<Track> Brani { get; init; } = [];
    public IReadOnlyList<Album> Album { get; init; } = [];
    public IReadOnlyList<Artist> Artisti { get; init; } = [];
    public IReadOnlyList<Persona> Persone { get; init; } = [];
    /// <summary>Le playlist pubbliche, le più seguite prima. Senza brani: la pagina li legge quando si apre.</summary>
    public IReadOnlyList<Raccolta> Playlist { get; init; } = [];
    public bool Vuoti => Brani.Count == 0 && Album.Count == 0 && Artisti.Count == 0 && Persone.Count == 0 && Playlist.Count == 0;
}

/// <summary>Un brano dentro una raccolta: chi l'ha messo e quando (nelle playlist).</summary>
/// <param name="Automatico">Nelle jam: messo dalla riproduzione automatica di chi ospita, non da una persona.</param>
public sealed record VoceRaccolta(string Id, Track Brano, Persona? AggiuntoDa = null, DateTimeOffset? AggiuntoIl = null, bool Automatico = false);

/// <summary>Il titolo, la riga e se una stanza sta in «Rooms for you». Sceglierli viene con qualsiasi sostegno; toglierli si può sempre.</summary>
public sealed record AnnuncioStanza(string Titolo = "", string Riga = "", bool Pubblica = false)
{
    public const int MassimoTitolo = 40;
    public const int MassimoRiga = 80;
    public bool Vuoto => Titolo.Trim().Length == 0 && Riga.Trim().Length == 0 && !Pubblica;
}

/// <summary>
/// Entrare in una stanza non riesce perché la stanza non c'è più (o c'è un blocco con chi la ospita: per il server è lo
/// stesso 404). Una scheda di «Rooms for you» che lo riceve si toglie dalla fila.
/// </summary>
public sealed class StanzaChiusa() : Exception("This room isn't open anymore.");

/// <summary>Una stanza pubblica degli altri: chi la ospita, quante persone ci sono e cosa suona.</summary>
public sealed record StanzaPubblica
{
    public required string Codice { get; init; }
    public required string Titolo { get; init; }
    public string Riga { get; init; } = "";
    public required Persona Ospite { get; init; }
    public int Ascoltano { get; init; }
    public string? Brano { get; init; }
    public string? Artista { get; init; }
    public Uri? Copertina { get; init; }
}

public enum TipoRaccolta { Playlist, Album }
public enum Visibilita { Privata, Link, Pubblica }

/// <summary>Una playlist o un album: la stessa pagina li mostra tutti e due.</summary>
public sealed record Raccolta
{
    public required string Id { get; init; }
    public required TipoRaccolta Tipo { get; init; }
    public required string Titolo { get; init; }
    /// <summary>L'artista per un album, chi l'ha fatta per una playlist.</summary>
    public required string Sottotitolo { get; init; }
    public string Descrizione { get; init; } = "";
    /// <summary>Un'immagine scelta (anche animata) o la copertina del disco.</summary>
    public Uri? Copertina { get; init; }
    public Visibilita Visibilita { get; init; } = Visibilita.Privata;
    public bool Collaborativa { get; init; }
    public IReadOnlyList<Persona> Collaboratori { get; init; } = [];
    /// <summary>Chi l'ha fatta (per le playlist degli altri).</summary>
    public Persona? Proprietario { get; init; }
    /// <summary>L'artista del disco, per aprire la sua pagina (per gli album).</summary>
    public string? ArtistaId { get; init; }
    /// <summary>Vero se è mia e la posso modificare.</summary>
    public bool Mia { get; init; }
    public bool Seguita { get; init; }
    /// <summary>Vero se l'ho fissata in cima alla libreria (si fissano solo le mie, al massimo <see cref="Scaffale.MassimoFissate"/>).</summary>
    public bool Fissata { get; init; }
    /// <summary>Quante persone la seguono; null dove non si sa.</summary>
    public int? Seguaci { get; init; }
    public IReadOnlyList<VoceRaccolta> Voci { get; init; } = [];

    /// <summary>La figura da mostrare: l'immagine scelta, se no la copertina del primo brano.</summary>
    public Uri? Figura => Copertina ?? (Voci.Count > 0 ? Voci[0].Brano.Artwork : null);
}

public static class VisibilitaTesti
{
    public static string Nome(this Visibilita v) => v switch { Visibilita.Privata => "Private", Visibilita.Link => "Link only", _ => "Public" };
    public static string Icona(this Visibilita v) => v switch { Visibilita.Privata => "lock", Visibilita.Link => "link", _ => "globe" };
    public static string Spiegazione(this Visibilita v) => v switch
    {
        Visibilita.Privata => "Only you can see it.",
        Visibilita.Link => "Anyone with the link can open it.",
        _ => "Shows on your profile and in search.",
    };
}

public sealed record PaginaArtista(Artist Artista, IReadOnlyList<Track> Brani, IReadOnlyList<Album> Album, IReadOnlyList<Artist> Simili);

public sealed record VoceClassifica(int Posto, Persona Persona, int Secondi, Profilo? Aspetto = null)
{
    public string Id => Persona.Id;
}

/// <summary>Una stagione della classifica: un mese. I badge dei primi dieci si danno solo quando finisce.</summary>
public sealed record Stagione(string Id, DateTimeOffset Fine, bool Definitiva, IReadOnlyList<VoceClassifica> Voci, VoceClassifica? Io);

public sealed record RichiestaAmicizia(string Id, Persona Persona, bool Ricevuta);

public enum Richieste { Tutti, AmiciDiAmici, Nessuno }

/// <summary>Chi può seguire la mia sessione di ascolto («Listen along»).</summary>
public enum ChiAscolta { Tutti, AmiciEFollower, Amici, Nessuno }

public static class ChiAscoltaTesti
{
    public static string Nome(this ChiAscolta c) => c switch
    {
        ChiAscolta.Tutti => "Everyone",
        ChiAscolta.AmiciEFollower => "Friends and followers",
        ChiAscolta.Amici => "Friends",
        _ => "Nobody",
    };
}

/// <summary>Le scelte su cosa far vedere agli altri.</summary>
public sealed record Riservatezza
{
    public bool CondividiAscolto { get; init; } = true;
    public bool SessionePrivata { get; init; }
    public bool InClassifica { get; init; } = true;
    public bool MostraVisite { get; init; } = true;
    public bool Trovabile { get; init; } = true;
    public Richieste Richieste { get; init; } = Richieste.Tutti;
    /// <summary>Chi può seguire la mia sessione. Vale solo con la condivisione dell'ascolto accesa.</summary>
    public ChiAscolta AscoltoInsieme { get; init; } = ChiAscolta.Amici;
    /// <summary>Se i miei gusti sono condivisi: su Windows si legge soltanto (la sintesi la pubblica il Mac).</summary>
    public bool CondividiGusti { get; init; }
    /// <summary>I gusti condivisi si mostrano a tutti, non solo agli amici. Vale solo con i gusti condivisi.</summary>
    public bool GustiATutti { get; init; }

    /// <summary>
    /// Le scelte vere del server con sopra solo quelle che la persona ha toccato (diverse dai valori di serie). Serve
    /// quando il foglio non è riuscito a leggerle: prima si salvavano i valori di serie interi, e chi aveva tolto la
    /// classifica o la ricerca se le ritrovava accese, senza saperlo.
    /// </summary>
    public static Riservatezza Unite(Riservatezza vere, Riservatezza toccate)
    {
        var serie = new Riservatezza();
        return vere with
        {
            CondividiAscolto = toccate.CondividiAscolto != serie.CondividiAscolto ? toccate.CondividiAscolto : vere.CondividiAscolto,
            SessionePrivata = toccate.SessionePrivata != serie.SessionePrivata ? toccate.SessionePrivata : vere.SessionePrivata,
            InClassifica = toccate.InClassifica != serie.InClassifica ? toccate.InClassifica : vere.InClassifica,
            MostraVisite = toccate.MostraVisite != serie.MostraVisite ? toccate.MostraVisite : vere.MostraVisite,
            Trovabile = toccate.Trovabile != serie.Trovabile ? toccate.Trovabile : vere.Trovabile,
            Richieste = toccate.Richieste != serie.Richieste ? toccate.Richieste : vere.Richieste,
            AscoltoInsieme = toccate.AscoltoInsieme != serie.AscoltoInsieme ? toccate.AscoltoInsieme : vere.AscoltoInsieme,
            GustiATutti = toccate.GustiATutti != serie.GustiATutti ? toccate.GustiATutti : vere.GustiATutti,
        };
    }
}

/// <summary>
/// Quello che si può cambiare del proprio profilo. Le immagini sono file scelti dal disco (anche GIF animate): un file
/// nuovo le sostituisce, <c>Togli…</c> le leva.
/// </summary>
public sealed record ModificaProfilo
{
    public required string Nome { get; init; }
    public required string Handle { get; init; }
    public string Bio { get; init; } = "";
    public string Pronomi { get; init; } = "";
    public string Luogo { get; init; } = "";
    public required uint Accento { get; init; }
    public IReadOnlyList<uint> Sfumatura { get; init; } = [];
    public double Verso { get; init; } = 135;
    public Uri? NuovaFoto { get; init; }
    public bool TogliFoto { get; init; }
    public Uri? NuovoBanner { get; init; }
    public bool TogliBanner { get; init; }
    public Uri? NuovoSfondo { get; init; }
    public bool TogliSfondo { get; init; }
    public double SchedaOpacita { get; init; } = 1;
    public double SchedaSfocatura { get; init; }
    public Profilo.EffettoNome Effetto { get; init; } = Profilo.EffettoNome.Nessuno;
    public Profilo.CarattereNome Carattere { get; init; } = Profilo.CarattereNome.Jakarta;
    public Profilo.Anello? Anello { get; init; }
    /// <summary>Le canzoni del profilo, fino a 3.</summary>
    public IReadOnlyList<Track> Inni { get; init; } = [];
    public IReadOnlyList<Album> Vetrina { get; init; } = [];
    public IReadOnlyList<Profilo.Legame> Legami { get; init; } = [];
    /// <summary>Il nome su Discord, mostrato fra i legami; vuoto per non mostrarlo.</summary>
    public string Discord { get; init; } = "";
    /// <summary>I badge da mostrare per primi, nell'ordine scelto (al massimo sei).</summary>
    public IReadOnlyList<Badge> BadgeInVista { get; init; } = [];
}

public enum EsitoHandleTipo { Libero, Occupato, Riservato, NonValido }
public sealed record EsitoHandle(EsitoHandleTipo Tipo, string? Difetto = null);

/// <summary>
/// Le regole del nome con la chiocciola, uguali a quelle del server: fino a 24 caratteri fra lettere minuscole,
/// numeri, punto e trattino basso; niente punto ai bordi, niente due punti di fila.
/// </summary>
public static class RegoleHandle
{
    public const string Spiegazione = "Up to 24 characters: lowercase letters, numbers, periods and underscores.";
    public const string InBreve = "Up to 24: lowercase, digits, period and _. Two changes every 14 days.";

    /// <summary>Cosa non va, in parole semplici; <c>null</c> se è scritto bene.</summary>
    public static string? Difetto(string handle)
    {
        if (handle.Length == 0) return "Write a name";
        if (handle.Length > 24) return "24 characters at most";
        if (handle.Any(c => !"abcdefghijklmnopqrstuvwxyz0123456789_.".Contains(c))) return "Only lowercase letters, numbers, periods and underscores";
        if (handle.StartsWith('.') || handle.EndsWith('.')) return "A period can't be first or last";
        if (handle.Contains("..")) return "No two periods in a row";
        return null;
    }
}

public sealed record Account
{
    public required string Id { get; init; }
    public required string Email { get; init; }
    public required string Handle { get; init; }
    public required string Nome { get; init; }
    /// <summary>Vero per chi è entrato con Google o Discord e non ha ancora scelto il suo @nome.</summary>
    public bool ScegliHandle { get; init; }
    public bool Google { get; init; }
    public string? Discord { get; init; }
    public bool Password { get; init; }
}

/// <summary>Un account esterno che si può collegare a quello dell'app, per entrare anche da lì.</summary>
public enum AccountEsterno { Google, Discord }

/// <summary>Una jam: la stanza in cui si ascolta insieme.</summary>
public sealed record StatoJam
{
    public required string Codice { get; init; }
    public required Persona Padrone { get; init; }
    public IReadOnlyList<Persona> Persone { get; init; } = [];
    public IReadOnlyList<VoceRaccolta> Coda { get; init; } = [];
    public Track? Corrente { get; init; }
    public bool OspitiAggiungono { get; init; } = true;
    public bool OspitiControllano { get; init; }
    /// <summary>Solo gli amici di chi ospita aggiungono brani; gli altri entrano e ascoltano.</summary>
    public bool SoloAmiciAggiungono { get; init; }
    /// <summary>Vero se sono amico di chi ospita (dalla mia lista di amici; il server ricontrolla comunque).</summary>
    public bool AmicoDelPadrone { get; init; }
    public bool SonoIlPadrone { get; init; }
    /// <summary>Se posso aggiungere brani alla coda: chi ospita sempre, gli altri secondo le sue scelte.</summary>
    public bool PossoAggiungere => SonoIlPadrone || (OspitiAggiungono && (!SoloAmiciAggiungono || AmicoDelPadrone));
    /// <summary>Gli amici a cui è già partito l'invito.</summary>
    public IReadOnlySet<string> Invitati { get; init; } = new HashSet<string>();
    /// <summary>Titolo, riga e se è pubblica: non passano dal WebSocket, li tiene il servizio e li rimette in ogni stato.</summary>
    public AnnuncioStanza Annuncio { get; init; } = new();
}

/// <summary>Una sorgente da cui può arrivare l'audio, com'è elencata nelle Impostazioni.</summary>
public sealed record VoceSorgente
{
    public required string Id { get; init; }
    public required string Nome { get; init; }
    public required string Spiegazione { get; init; }
    public bool Accesa { get; init; }
    public bool ChiedeAccesso { get; init; }
    public bool AccessoFatto { get; init; }
    /// <summary>Solo per la sorgente che passa dal lettore web: se le pubblicità vengono bloccate.</summary>
    public bool? BloccaPubblicita { get; init; }
}

/// <summary>Com'è andata un'importazione da un altro servizio.</summary>
public sealed record EsitoImportazione(IReadOnlyList<EsitoImportazione.Lista> Liste, IReadOnlyList<string> Avvisi, IReadOnlyList<EsitoImportazione.Incerto> Incerti)
{
    /// <param name="DiBrani">Falso per gli album salvati e gli artisti seguiti: non sono brani e non si contano nel titolo.</param>
    public sealed record Lista(string Id, string Nome, int Trovati, int Incerti, int Mancanti, bool DiBrani = true);

    /// <summary>Un brano trovato senza certezza: chi importa sceglie quello giusto o lo salta.</summary>
    /// <param name="Cercato">Com'era scritto nel file o nella pagina d'origine.</param>
    public sealed record Incerto(string Id, string Lista, string Cercato, IReadOnlyList<Track> Candidati);
}

/// <summary>Quello che una lettura ha trovato, prima di scrivere: ogni raccolta è una riga da scegliere.</summary>
public sealed record AnteprimaImportazione(IReadOnlyList<AnteprimaImportazione.Voce> Voci, IReadOnlyList<string>? Avvisi = null)
{
    public enum Tipo { Playlist, Preferiti, Album, Artisti }

    /// <param name="Quanti">Brani, album o artisti, secondo il tipo.</param>
    /// <param name="Bloccata">Perché non si può portare (detto in chiaro); null se si può.</param>
    public sealed record Voce(string Id, Tipo Tipo, string Nome, int Quanti, Uri? Copertina = null, string? Bloccata = null);

    /// <summary>Le righe che si possono scegliere.</summary>
    public IReadOnlyList<Voce> Sceglibili => Voci.Where(v => v.Bloccata is null).ToList();
}

/// <summary>I servizi di musica da cui si importa entrando con il proprio account.</summary>
public enum ServizioMusica { Spotify, Youtube, Apple }

public static class ServizioMusicaTesti
{
    public static string Id(this ServizioMusica m) => m switch { ServizioMusica.Spotify => "spotify", ServizioMusica.Youtube => "youtube", _ => "apple" };
    public static string Nome(this ServizioMusica m) => m switch { ServizioMusica.Spotify => "Spotify", ServizioMusica.Youtube => "YouTube Music", _ => "Apple Music" };
    /// <summary>Cosa si porta da lì, detto in breve.</summary>
    public static string Cosa(this ServizioMusica m) => m switch
    {
        ServizioMusica.Spotify => "Playlists, liked songs, albums and artists",
        ServizioMusica.Youtube => "Playlists and liked music",
        _ => "Playlists in your library",
    };
}

/// <summary>La sessione di qualcuno che sto seguendo: cosa suona, dov'è arrivato adesso (in secondi) e quanti la ascoltano.</summary>
public sealed record SessioneAscolto(Persona Ospite, Track Brano, bool Suona, double Posizione, int Ascoltatori);

/// <summary>Chi mi sta ascoltando adesso: il numero vero e le prime persone, dalla prima arrivata.</summary>
public sealed record Ascoltatori(int Quanti, IReadOnlyList<Persona> Persone)
{
    public static readonly Ascoltatori Nessuno = new(0, []);
}

/// <summary>Un amico e quello che sta ascoltando.</summary>
public sealed record AmicoInAscolto(string Id, string Nome, string Handle, Uri? Foto, uint Colore, Track? Brano, bool Suona)
{
    /// <summary>La nota veloce e l'ascolto con la posizione (per muovere la barra del profilo).</summary>
    public Vivo Vivo { get; init; } = new();
}

/// <summary>Una playlist come compare nella barra laterale.</summary>
public sealed record PlaylistBreve(string Id, string Nome, Uri? Copertina);

/// <summary>Un errore da mostrare così com'è, già in parole semplici.</summary>
public sealed class Avviso(string testo) : Exception(testo)
{
    public string Testo => Message;
}

// MARK: - Servizi

public interface IServizioCatalogo
{
    Task<RisultatiRicerca> Cerca(string testo, CancellationToken annulla = default);
    Task<Raccolta> Album(string id);
    Task<PaginaArtista> Artista(string id);
}

public interface IServizioLibreria
{
    Task<IReadOnlyList<Raccolta>> Playlist();
    Task<Raccolta> Playlist(string id);
    /// <summary>Le playlist pubbliche (anche degli altri) per pezzo del nome o della descrizione, le più seguite prima.</summary>
    Task<IReadOnlyList<Raccolta>> CercaPlaylist(string testo);
    /// <summary>Le playlist pubbliche più seguite degli altri, con almeno un brano (la fila sulla Home).</summary>
    Task<IReadOnlyList<Raccolta>> PlaylistPopolari();
    Task<Raccolta> Crea(string nome);
    /// <summary>Nome, descrizione, visibilità, collaborativa: quello che cambia nella raccolta passata.</summary>
    Task Salva(Raccolta raccolta);
    Task<Uri?> ImpostaCopertina(string id, Uri? file);
    Task Elimina(string id);
    Task Aggiungi(IReadOnlyList<Track> brani, string id);
    Task Togli(IReadOnlyList<string> voci, string id);
    Task Sposta(string voce, string? dopo, string id);
    Task<IReadOnlyList<Track>> Preferiti();
    Task ImpostaPreferito(bool preferito, Track brano);

    /// <summary>Tanti cuori insieme (un import): l'ultimo dell'elenco diventa il più recente. Di base uno alla volta, nell'ordine dell'elenco.</summary>
    async Task ImportaPreferiti(IReadOnlyList<Track> brani)
    {
        foreach (var brano in brani) await ImpostaPreferito(true, brano);
    }

    Task<IReadOnlyList<Album>> AlbumSalvati();
    Task<IReadOnlyList<Artist>> ArtistiSeguiti();
    Task ImpostaSalvato(bool salvato, Album album);
    Task ImpostaSeguito(bool seguito, Artist artista);
    /// <summary>Gli amici che possono cambiare i brani di una mia playlist a più mani.</summary>
    Task ImpostaCollaboratori(IReadOnlyList<Persona> collaboratori, string id);
}

public interface IServizioSociale
{
    Task<IReadOnlyList<AmicoInAscolto>> AmiciInAscolto();
    Task<IReadOnlyList<Persona>> Amici();
    Task<IReadOnlyList<RichiestaAmicizia>> Richieste();
    Task ChiediAmicizia(string handle);
    Task Rispondi(string richiesta, bool accetta);
    /// <summary>Ritira una richiesta che ho mandato io.</summary>
    Task Annulla(string richiesta);
    Task RimuoviAmico(string id);
    Task<IReadOnlyList<Persona>> CercaPersone(string testo);
    Task<Profilo> Profilo(string? handle);
    Task<Profilo> Salva(ModificaProfilo modifica);
    Task<Riservatezza> Riservatezza();
    Task SalvaRiservatezza(Riservatezza riservatezza);
    /// <summary><c>stagione</c> null è quella in corso.</summary>
    Task<Stagione> Classifica(string? stagione, bool soloAmici);
    Task<IReadOnlyList<string>> StagioniPassate();

    /// <summary>
    /// La sessione di una persona da seguire («Listen along»), e mi tiene fra chi la ascolta. Null quando non si può (non lo
    /// permette, non ascolta adesso, c'è un blocco): il server risponde sempre lo stesso 404.
    /// </summary>
    Task<SessioneAscolto?> Sessione(string handle) => Task.FromResult<SessioneAscolto?>(null);
    /// <summary>Smetto di ascoltarla: esco subito dalla sua lista.</summary>
    Task LasciaSessione(string handle) => Task.CompletedTask;
}

public interface IServizioAccount
{
    Account? Account { get; }
    Task Registra(string email, string password, string handle, string nome);
    Task Verifica(string email, string codice);
    Task RimandaCodice(string email);
    Task Entra(string login, string password);
    /// <summary>Entra con Discord nel browser; annullare chiude l'attesa e dimentica il tentativo.</summary>
    Task EntraConDiscord(CancellationToken annulla = default);
    /// <summary>Entra con Google nel browser; annullare chiude l'attesa e dimentica il tentativo.</summary>
    Task EntraConGoogle(CancellationToken annulla = default);
    /// <summary>Il primo @nome di chi è entrato con Google o Discord.</summary>
    Task ScegliHandle(string handle);
    Task Collega(AccountEsterno esterno, CancellationToken annulla = default);
    Task Scollega(AccountEsterno esterno);
    Task Esci();
    /// <summary>Un account con la password la vuole qui (la pagina la fa scrivere); uno nato da Discord o Google no.</summary>
    Task Elimina(string? password = null);
    Task<EsitoHandle> HandleLibero(string handle);
}

public interface IServizioJam
{
    StatoJam? Stato { get; }
    /// <summary>Un comando rifiutato dalla stanza (un ospite che non può comandare, la coda piena), da mostrare una volta.</summary>
    string? Rifiuto => null;
    void RifiutoVisto() { }
    Task Apri();
    /// <summary>Apre una stanza col suo titolo, la sua riga e, se pubblica, in «Rooms for you» (con qualsiasi sostegno: senza, «supporters_only»).</summary>
    Task Apri(AnnuncioStanza annuncio) => Apri();
    /// <summary>Cambia titolo, riga e pubblica della stanza che ospito: parte solo quello che cambia.</summary>
    Task ImpostaAnnuncio(AnnuncioStanza annuncio) => Task.CompletedTask;
    /// <summary>Le stanze pubbliche degli altri (al massimo 20, più persone prima).</summary>
    Task<IReadOnlyList<StanzaPubblica>> StanzePubbliche() => Task.FromResult<IReadOnlyList<StanzaPubblica>>([]);
    /// <summary>Vero se chi è entrato può dare un titolo alla stanza e metterla in «Rooms for you» (qualsiasi sostegno).</summary>
    Task<bool> PuoAnnunciare() => Task.FromResult(false);
    Task Entra(string codice);
    Task Esci();
    Task Aggiungi(IReadOnlyList<Track> brani);
    Task Togli(string voce);
    Task Imposta(bool ospitiAggiungono, bool ospitiControllano);
    Task Invita(IReadOnlyList<string> persone);

    /// <summary>Accende o spegne «Only friends add songs» (solo chi ospita).</summary>
    Task ImpostaSoloAmici(bool soloAmici) => Task.CompletedTask;

    /// <summary>
    /// «Invite to jam»: invita quella persona nella jam in cui sono, o ne apre una mia se non sono in nessuna. Non cambia la
    /// musica: niente brano aggiunto, niente salti. Chi ospita sceglie poi se gli altri aggiungono brani. Ascoltare quello
    /// che ascolta lei è un'altra cosa: «Listen along» (<see cref="AscoltoInsieme"/>).
    /// </summary>
    async Task InvitaInJam(Persona persona)
    {
        if (Stato is null) await Apri();
        if (Stato is null) throw new Avviso("Couldn't open a jam. Try again.");
        await Invita([persona.Id]);
    }
}

/// <summary>Le sorgenti e l'importazione. <c>avanzamento</c> riceve la parte fatta (da 0 a 1) e cosa si sta leggendo.</summary>
public interface IServizioImpostazioni
{
    Task<IReadOnlyList<VoceSorgente>> Sorgenti();
    Task ImpostaSorgente(string id, bool accesa);
    Task OrdinaSorgenti(IReadOnlyList<string> ids);
    Task ImpostaBloccaPubblicita(string id, bool bloccaPubblicita);
    Task ImpostaAccessoFatto(string id, bool accessoFatto);
    /// <summary>Legge file esportati o un link pubblico e porta playlist e preferiti nella libreria.</summary>
    Task<EsitoImportazione> Importa(IReadOnlyList<Uri> file, string? link, Action<double, string> avanzamento, CancellationToken annulla = default);
    /// <summary>Legge file esportati, un link o l'account collegato e dice cosa c'è, senza scrivere niente.</summary>
    Task<AnteprimaImportazione> AnteprimaImportazione(IReadOnlyList<Uri> file, string? link, CancellationToken annulla = default);
    /// <summary>Porta nella libreria solo le righe scelte dell'ultima anteprima.</summary>
    Task<EsitoImportazione> Importa(IReadOnlySet<string> scelte, Action<double, string> avanzamento, CancellationToken annulla = default);
    /// <summary>
    /// Collega l'account di un servizio di musica per importare da lì: si entra nella pagina vera del servizio
    /// (Spotify, YouTube Music). Nessuna credenziale passa dall'app. <c>annulla</c> ferma l'attesa e chiude la finestra
    /// d'accesso («Cancel» nel foglio, o il foglio chiuso).
    /// </summary>
    Task Collega(ServizioMusica musica, CancellationToken annulla = default);
    /// <summary>Esce dall'account del servizio, per questa importazione e per le prossime.</summary>
    Task Scollega(ServizioMusica musica);
    /// <summary>Vero se da quel servizio si può già leggere la libreria.</summary>
    bool Collegato(ServizioMusica musica);
    /// <summary>Chiude un brano incerto dell'ultima importazione: con quello giusto, o saltandolo (null).</summary>
    Task Risolvi(string incerto, Track? brano);
}

/// <summary>
/// Le domande al catalogo pubblico che sul Mac fanno direttamente <c>CatalogRouter</c> e <c>Discovery</c> di PlayerCore: classifiche,
/// generi e consigli. Le usa la Home (<c>Scoperta</c>) e la pagina di un genere.
/// </summary>
public interface IServizioScoperta
{
    Task<Charts?> Charts();
    Task<IReadOnlyList<Genre>?> Genres();
    Task<Charts?> GenreCharts(int id, int limit);
    /// <summary>«Picked for you»: brani nuovi dagli artisti che piacciono, senza quelli già sentiti.</summary>
    Task<IReadOnlyList<Track>> Mix(IReadOnlyList<ArtistRef> taste, IReadOnlySet<string> avoiding, int count);
    /// <summary>«Because you listen to X»: brani di artisti vicini a X.</summary>
    Task<IReadOnlyList<Track>> BecauseYouListen(ArtistRef artist, IReadOnlySet<string> avoiding, int count);
    Task<IReadOnlyList<Artist>> SimilarArtists(IReadOnlyList<ArtistRef> to, IReadOnlySet<string> excluding, int count);
}

/// <summary>Tutti i servizi insieme, come li riceve l'app.</summary>
public sealed class Servizi
{
    public required IServizioCatalogo Catalogo { get; set; }
    public required IServizioLibreria Libreria { get; set; }
    public required IServizioSociale Sociale { get; set; }
    public required IServizioAccount Account { get; set; }
    public required IServizioJam Jam { get; set; }
    public required IServizioImpostazioni Impostazioni { get; set; }
    /// <summary>
    /// Le domande al catalogo pubblico che la Home e la pagina di un genere fanno oltre ai servizi del Mac
    /// (sul Mac le fa direttamente <c>PlayerCore</c>: classifiche, generi, consigli).
    /// </summary>
    public required IServizioScoperta Scoperta { get; set; }
    /// <summary>Il mondo di prova dietro ai servizi di prova (null con quelli veri): la dimostrazione gli passa le classifiche.</summary>
    public MondoProva? Mondo { get; init; }
}
