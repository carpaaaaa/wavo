// Traduzione di apps/mac/Sources/App/Stato/Scaffale.swift. Sul Mac è uno solo (`Scaffale.comune`); qui sta dentro
// l'AppModel, così ogni finestra di prova ha il suo.
using PlayerModels;

namespace App.Stato;

/// <summary>
/// Quello che le pagine di libreria e catalogo tengono in comune: le playlist, per il menu «Add to playlist», e due
/// contatori che dicono alle pagine aperte di rileggere quando la libreria cambia.
/// </summary>
public sealed class Scaffale(AppModel app) : Osservabile
{
    public enum Scheda { Playlist, Brani, Album, Artisti }

    IReadOnlyList<Raccolta> playlist = [];
    int versione;
    int cuori;
    Scheda scheda = Scheda.Playlist;
    Task? prima;

    public IReadOnlyList<Raccolta> PlaylistLette => playlist;
    /// <summary>Cresce quando cambiano le playlist, gli album salvati o gli artisti seguiti.</summary>
    public int Versione { get => versione; private set => Imposta(ref versione, value); }
    /// <summary>Cresce quando cambia un cuore.</summary>
    public int Cuori { get => cuori; private set => Imposta(ref cuori, value); }
    /// <summary>La scheda aperta in Libreria: resta quella anche tornando indietro da un'altra pagina.</summary>
    public Scheda SchedaAperta { get => scheda; set => Imposta(ref scheda, value); }
    /// <summary>L'ultima ricerca fatta, per ritrovarla tornando alla pagina.</summary>
    public (string Testo, RisultatiRicerca Risultati)? UltimaRicerca { get; set; }

    /// <summary>Quante playlist si possono fissare in cima alla libreria.</summary>
    public const int MassimoFissate = 3;

    /// <summary>Le playlist con quelle fissate in cima; fra loro e fra le altre l'ordine resta quello di prima.</summary>
    public static IReadOnlyList<Raccolta> Ordina(IReadOnlyList<Raccolta> elenco) => elenco.OrderByDescending(r => r.Mia && r.Fissata).ToList();

    /// <summary>Quante delle mie sono fissate adesso.</summary>
    public int QuanteFissate => playlist.Count(r => r.Mia && r.Fissata);

    /// <summary>Si può fissare se è mia e c'è ancora posto; una già fissata si può sempre togliere.</summary>
    public bool PuoFissare(Raccolta lista) => lista.Mia && (lista.Fissata || QuanteFissate < MassimoFissate);

    /// <summary>
    /// Fissa o toglie una playlist mia dalla cima della libreria. Il server tiene la scelta (<c>pinned</c>): la vedono anche
    /// gli altri apparecchi. Oltre il massimo non fa niente: l'interfaccia non lo offre nemmeno.
    /// </summary>
    public void Fissa(Raccolta lista, bool fissa)
    {
        if (!lista.Mia || lista.Fissata == fissa || (fissa && !PuoFissare(lista))) return;
        Lavori.Avvia(async () =>
        {
            try { await app.Servizi.Libreria.Salva(lista with { Fissata = fissa }); }
            catch (Exception) { }
            // com'è davvero sul server, anche se non è andata
            await Cambiata();
        });
    }

    /// <summary>Le playlist mie.</summary>
    public IReadOnlyList<Raccolta> Mie => playlist.Where(p => p.Mia).ToList();

    /// <summary>Le playlist in cui posso mettere brani: le mie e quelle a più mani di cui sono collaboratore.</summary>
    public IReadOnlyList<Raccolta> Modificabili(string? io) =>
        playlist.Where(p => p.Mia || (p.Collaborativa && io is not null && p.Collaboratori.Any(c => c.Id == io))).ToList();

    /// <summary>Vero se il brano sta già nella playlist. La stessa chiave con cui la libreria evita i doppioni.</summary>
    public static bool Contiene(Track brano, Raccolta lista) => lista.Voci.Any(v => v.Brano.Key == brano.Key);

    /// <summary>Rilegge le playlist senza avvisare le pagine aperte: per il selettore, che deve sapere dove il brano c'è già.</summary>
    public async Task Rileggi()
    {
        await Prepara();
        await Leggi();
    }

    /// <summary>Mette i brani nella playlist e aspetta com'è andata: un errore arriva a chi l'ha chiesto (la spunta o il perché).</summary>
    public async Task AggiungiAdesso(IReadOnlyList<Track> brani, string id)
    {
        try { await app.Servizi.Libreria.Aggiungi(brani, id); }
        finally { Lavori.Avvia(Cambiata); }
    }

    /// <summary>La prima lettura: le playlist, e i brani col cuore che il lettore deve conoscere per disegnarlo pieno.</summary>
    public Task Prepara() => prima ??= Lavori.Segui(PrimaLettura());

    async Task PrimaLettura()
    {
        await Leggi();
        try
        {
            var amati = await app.Servizi.Libreria.Preferiti();
            foreach (var b in amati) app.Lettore.Preferiti.Add(b.Key);
            app.Lettore.PreferitiCambiati();
        }
        catch (Exception) { }
    }

    /// <summary>Dopo un cambiamento: rilegge le playlist e avvisa le pagine aperte.</summary>
    public async Task Cambiata()
    {
        await Leggi();
        Versione++;
    }

    async Task Leggi()
    {
        try
        {
            playlist = Ordina(await app.Servizi.Libreria.Playlist());
            // la fila a sinistra mostra le stesse playlist
            app.Playlist = playlist.Select(p => new PlaylistBreve(p.Id, p.Titolo, p.Figura)).ToList();
            Avvisa(nameof(PlaylistLette));
        }
        catch (Exception) { }
    }

    // MARK: Azioni

    public void AlternaPreferito(Track brano)
    {
        var piace = !app.Lettore.Preferiti.Contains(brano.Key);
        if (piace) app.Lettore.Preferiti.Add(brano.Key); else app.Lettore.Preferiti.Remove(brano.Key);
        app.Lettore.PreferitiCambiati();
        Lavori.Avvia(async () =>
        {
            await app.Servizi.Libreria.ImpostaPreferito(piace, brano);
            Cuori++;
        });
    }

    /// <summary>
    /// Porta nella libreria i cuori che il lettore conosce e la libreria no (o il contrario). Sul Mac la pagina della
    /// libreria lo chiama quando cambiano i cuori del lettore; qui i cuori passano già da <see cref="AlternaPreferito"/>.
    /// </summary>
    public async Task AllineaPreferiti()
    {
        // prima che il lettore conosca i cuori della libreria non c'è niente da confrontare
        await Prepara();
        IReadOnlyList<Track> amati;
        try { amati = await app.Servizi.Libreria.Preferiti(); } catch (Exception) { return; }
        var chiavi = app.Lettore.Preferiti.ToHashSet();
        var cambiato = false;
        foreach (var brano in amati.Where(b => !chiavi.Contains(b.Key)))
        {
            try { await app.Servizi.Libreria.ImpostaPreferito(false, brano); cambiato = true; } catch (Exception) { }
        }
        if (app.Lettore.Corrente is { } corrente && chiavi.Contains(corrente.Key) && !amati.Any(b => b.Key == corrente.Key))
        {
            try { await app.Servizi.Libreria.ImpostaPreferito(true, corrente); cambiato = true; } catch (Exception) { }
        }
        if (cambiato) Cuori++;
    }

    public void Aggiungi(IReadOnlyList<Track> brani, string id) => Lavori.Avvia(async () =>
    {
        await app.Servizi.Libreria.Aggiungi(brani, id);
        await Cambiata();
    });

    /// <summary>Fa partire una lista: dal primo brano, o mescolata.</summary>
    public void Suona(IReadOnlyList<Track> brani, bool casuale = false)
    {
        var lista = casuale ? brani.OrderBy(_ => Random.Shared.Next()).ToList() : brani.ToList();
        if (lista.Count == 0) return;
        app.Lettore.Casuale = casuale;
        app.Lettore.Suona(lista[0], lista);
    }

    /// <summary>Fa partire un album preso dal catalogo.</summary>
    public void SuonaAlbum(string id) => Lavori.Avvia(async () =>
    {
        var disco = await app.Servizi.Catalogo.Album(id);
        Suona(disco.Voci.Select(v => v.Brano).ToList());
    });

    /// <summary>Fa partire una playlist della libreria.</summary>
    public void SuonaPlaylist(string id) => Lavori.Avvia(async () =>
    {
        var lista = await app.Servizi.Libreria.Playlist(id);
        Suona(lista.Voci.Select(v => v.Brano).ToList());
    });
}
