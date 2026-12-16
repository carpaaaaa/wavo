// Traduzione di apps/mac/Sources/App/Stato/Stazioni.swift.
using Avalonia.Threading;
using PlayerCore;
using PlayerModels;

namespace App.Stato;

/// <summary>Una stazione della pagina Radio: una radio a tema del catalogo, col nome nostro e i generi a cui somiglia.</summary>
public sealed record Stazione(int Id, string Nome, int[] Generi);

/// <summary>
/// La pagina Radio («Su misura», tavola del 13 dic): in cima «Your station», una radio fatta dagli artisti che ascolto di
/// più; sotto le stazioni a tema del catalogo, prima quelle più vicine ai miei gusti. Ogni stazione è un elenco chiuso, da
/// 40 a 126 brani (misurato il 13 dic), che a ogni domanda arriva in un ordine diverso: mentre una suona, il rifornimento
/// del lettore chiede prima i suoi brani non ancora passati e, finiti quelli, la radio di un artista già passato in onda,
/// così non si ferma e resta nello stesso genere.
/// </summary>
public sealed class Stazioni : Osservabile
{
    /// <summary>I mood, provati uno per uno sul catalogo il 13 dic: il nome dice quello che suonano davvero.</summary>
    public static readonly IReadOnlyList<Stazione> Mood =
    [
        new(40822, "Late night", [165, 85, 132]),
        new(38225, "Focus", [106, 85]),
        new(39041, "Feel good", [169, 165, 106]),
        new(39051, "Sad songs", [132, 85]),
        new(30951, "Party", [113, 106]),
        new(37091, "Sunday morning", [466, 85]),
    ];

    /// <summary>Le stazioni di genere, sotto i mood.</summary>
    public static readonly IReadOnlyList<Stazione> DiGenere =
    [
        new(31061, "Pop", [132]),
        new(30991, "Hip-hop", [116]),
        new(30881, "R&B", [165]),
        new(37765, "Rock classics", [152, 153]),
        new(30771, "Indie", [85]),
        new(30621, "Electronic", [106, 113]),
        new(30861, "Soul", [169, 153]),
        new(38305, "The '80s", [132, 152]),
        new(31031, "Jazz", [129]),
        new(31091, "Reggae", [144]),
    ];

    public static IEnumerable<Stazione> Tutte => Mood.Concat(DiGenere);
    public const int BraniPerVolta = 25;
    /// <summary>
    /// Quanti se ne chiedono dopo: con 100 arriva tutto l'elenco della stazione (quasi sempre), che si mescola.
    /// </summary>
    public const int BraniPerRifornimento = 100;
    public const int TuaId = -1;

    readonly Dictionary<int, IReadOnlyList<Track>> anteprime = [];
    readonly Dictionary<int, IReadOnlyList<Track>> prossime = [];
    readonly HashSet<int> vuote = [];
    Dictionary<string, double> conosciuti = [];
    HashSet<string> braniInOnda = [];
    int scelta;
    DateTimeOffset? lette;
    bool inLettura;
    CatalogRouter? catalogo;

    IReadOnlyList<Stazione> ordineMood = Mood, ordineGeneri = DiGenere;
    IReadOnlyList<Track> tua = [];
    IReadOnlyList<string> artistiTua = [];
    int? inOnda;
    int versione;

    /// <summary>Cresce a ogni cambiamento che la pagina deve ridisegnare (brani arrivati, stazione partita).</summary>
    public int Versione { get => versione; private set => Imposta(ref versione, value); }
    public IReadOnlyList<Track> Tua => tua;
    public IReadOnlyList<string> ArtistiTua => artistiTua;
    public IEnumerable<Stazione> MoodVisibili => ordineMood.Where(s => !vuote.Contains(s.Id));
    public IEnumerable<Stazione> GeneriVisibili => ordineGeneri.Where(s => !vuote.Contains(s.Id));

    /// <summary>Mette in ordine le stazioni sui gusti e, se è passato un po', rilegge i brani di tutte.</summary>
    public async Task Prepara(AppModel app)
    {
        await Dispatcher.UIThread.InvokeAsync(() =>
        {
            foreach (var (id, brani) in prossime) anteprime[id] = brani;
            prossime.Clear();
            Ordina(app);
        });
        if (lette is { } l && DateTimeOffset.Now - l < TimeSpan.FromMinutes(20) && anteprime.Count > 0) return;
        if (inLettura || app.Nucleo?.Catalogo is not { } cat) return;
        inLettura = true;
        catalogo = cat;
        try
        {
            var mia = PreparaTua(app, cat);
            var domande = Tutte.Select(async s =>
            {
                try { return (s.Id, (IReadOnlyList<Track>?)await cat.StationTracksAsync(s.Id, BraniPerVolta).ConfigureAwait(false)); }
                catch { return (s.Id, (IReadOnlyList<Track>?)null); }
            }).ToList();
            var risposte = await Task.WhenAll(domande).ConfigureAwait(false);
            await mia.ConfigureAwait(false);
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                foreach (var (id, brani) in risposte)
                {
                    if (brani is null) continue;
                    if (brani.Count == 0) vuote.Add(id); else { vuote.Remove(id); anteprime[id] = brani; }
                }
                lette = DateTimeOffset.Now;
                Versione++;
            });
        }
        finally { inLettura = false; }
    }

    /// <summary>L'ordine sui gusti: i generi che ascolto di più e gli artisti che conosco fra i brani già avuti.</summary>
    public void Ordina(AppModel app)
    {
        var generiMiei = app.Cronologia.GeneriPrincipali(limit: 8);
        var pesoGenere = new Dictionary<int, double>();
        for (var i = 0; i < generiMiei.Count; i++) pesoGenere[generiMiei[i].Id] = generiMiei.Count - i;
        conosciuti = Taste.TopArtists(app.Cronologia.Ascolti, limit: 40)
            .GroupBy(w => w.Artist.Name.ToLowerInvariant()).ToDictionary(g => g.Key, g => g.Max(w => w.Weight));
        double Punti(Stazione s)
        {
            var generi = s.Generi.Select((g, i) => (pesoGenere.TryGetValue(g, out var p) ? p : 0) / (i + 1)).Sum();
            var noti = (anteprime.TryGetValue(s.Id, out var b) ? b : [])
                .Select(t => t.Artists.FirstOrDefault()?.Name.ToLowerInvariant() ?? "").Where(conosciuti.ContainsKey).Distinct().Count();
            return generi + noti * 2;
        }
        // a pari punti resta l'ordine dell'elenco
        ordineMood = Mood.Select((s, i) => (s, i)).OrderByDescending(x => Punti(x.s)).ThenBy(x => x.i).Select(x => x.s).ToList();
        ordineGeneri = DiGenere.Select((s, i) => (s, i)).OrderByDescending(x => Punti(x.s)).ThenBy(x => x.i).Select(x => x.s).ToList();
        Versione++;
    }

    /// <summary>«Your station»: la radio dei miei tre artisti più ascoltati, a turno; senza gusti, le classifiche.</summary>
    async Task PreparaTua(AppModel app, CatalogRouter cat)
    {
        var semi = Taste.TopArtists(app.Cronologia.Ascolti, limit: 8).Where(w => w.Artist.Id is not null).Take(3).ToList();
        var file = await Task.WhenAll(semi.Select(async s =>
        {
            try { return await cat.ArtistRadioAsync(s.Artist.Id!, 30).ConfigureAwait(false); }
            catch { return (IReadOnlyList<Track>)[]; }
        })).ConfigureAwait(false);
        var brani = ATurno(file);
        var nomi = semi.Select(s => s.Artist.Name).ToList();
        if (brani.Count == 0)
        {
            IReadOnlyList<Track> classifiche = app.PerTe;
            if (classifiche.Count == 0)
            {
                try { classifiche = (await cat.ChartsAsync().ConfigureAwait(false)).Tracks; } catch { classifiche = []; }
            }
            brani = classifiche.OrderBy(_ => Random.Shared.Next()).ToList();
            nomi = brani.Select(b => b.Artists.FirstOrDefault()?.Name).OfType<string>().Distinct().Take(3).ToList();
        }
        await Dispatcher.UIThread.InvokeAsync(() =>
        {
            tua = SenzaRecenti(brani, app);
            artistiTua = nomi;
        });
    }

    /// <summary>Più elenchi messi insieme a turno, senza doppioni.</summary>
    static List<Track> ATurno(IEnumerable<IReadOnlyList<Track>> file)
    {
        var elenchi = file.ToList();
        var fuori = new List<Track>();
        var visti = new HashSet<string>();
        var lunghezza = elenchi.Count == 0 ? 0 : elenchi.Max(f => f.Count);
        for (var i = 0; i < lunghezza; i++)
            foreach (var fila in elenchi)
                if (i < fila.Count && visti.Add(SongIdentity.Key(fila[i]))) fuori.Add(fila[i]);
        return fuori;
    }

    /// <summary>Senza i brani sentiti da poco, se ne restano abbastanza; se no com'erano.</summary>
    static IReadOnlyList<Track> SenzaRecenti(IReadOnlyList<Track> brani, AppModel app, int almeno = 8)
    {
        var recenti = app.Cronologia.Recenti();
        var nuovi = brani.Where(b => !recenti.Contains(SongIdentity.Key(b))).ToList();
        return nuovi.Count >= almeno ? nuovi : brani;
    }

    // Tessere

    string Nome(Track t) => t.Artists.FirstOrDefault()?.Name.ToLowerInvariant() ?? "";

    /// <summary>La copertina di una tessera: il primo brano di un artista che conosco, se c'è.</summary>
    public Uri? Copertina(Stazione s)
    {
        var brani = anteprime.TryGetValue(s.Id, out var b) ? b : [];
        return (brani.FirstOrDefault(t => conosciuti.ContainsKey(Nome(t))) ?? brani.FirstOrDefault())?.Artwork;
    }

    /// <summary>Due artisti della stazione, prima quelli che conosco. Vuoto finché i brani non arrivano.</summary>
    public IReadOnlyList<string> Artisti(Stazione s) =>
        (anteprime.TryGetValue(s.Id, out var b) ? b : [])
            .OrderByDescending(t => conosciuti.TryGetValue(Nome(t), out var p) ? p : 0)
            .Select(t => t.Artists.FirstOrDefault()?.Name).OfType<string>()
            .DistinctBy(n => n.ToLowerInvariant()).Take(2).ToList();

    /// <summary>Le copertine del mosaico di «Your station»: una per album, le prime otto.</summary>
    public IReadOnlyList<Uri> CopertineTua =>
        tua.Where(t => t.Artwork is not null).DistinctBy(t => t.Album?.Id ?? t.Artwork!.ToString()).Select(t => t.Artwork!).Take(8).ToList();

    /// <summary>Vero se suona adesso un brano di questa stazione, partito da qui.</summary>
    public bool Suona(int id, AppModel app) =>
        inOnda == id && app.Lettore.Corrente is { } c && braniInOnda.Contains(SongIdentity.Key(c));

    // Ascolto

    /// <summary>La radio è di chi ascolta da solo, come «Play radio»: in una jam la coda è della stanza.</summary>
    public bool Disponibile(AppModel app) => app.Servizi.Jam.Stato is null;

    /// <summary>Fa partire una stazione coi brani già avuti; intanto se ne chiedono altri, che vanno in coda dopo.</summary>
    public void Suona(Stazione stazione, AppModel app)
    {
        if (!Disponibile(app) || app.Nucleo?.Catalogo is not { } cat) return;
        catalogo = cat;
        var questa = ++scelta;
        var pronti = SenzaRecenti(anteprime.TryGetValue(stazione.Id, out var b) ? b : [], app);
        Lavori.Avvia(async () =>
        {
            var primi = pronti;
            if (primi.Count == 0)
            {
                // senza rete non si sa niente: la tessera resta; sparisce solo se il catalogo risponde senza brani
                IReadOnlyList<Track>? arrivati;
                try { arrivati = await cat.StationTracksAsync(stazione.Id, BraniPerVolta).ConfigureAwait(false); } catch { arrivati = null; }
                if (arrivati is null) return;
                primi = SenzaRecenti(arrivati, app);
                var fermo = await Dispatcher.UIThread.InvokeAsync(() =>
                {
                    if (questa != scelta) return true;
                    if (arrivati.Count == 0) { vuote.Add(stazione.Id); Versione++; return true; }
                    anteprime[stazione.Id] = primi;
                    return false;
                });
                if (fermo) return;
            }
            var partita = await Dispatcher.UIThread.InvokeAsync(() =>
            {
                if (questa != scelta) return false;
                Parti(primi, stazione.Id, app);
                return true;
            });
            if (!partita) return;
            // la seconda mandata: il resto dell'elenco della stazione, mescolato
            IReadOnlyList<Track> altri;
            try { altri = (await cat.StationTracksAsync(stazione.Id, BraniPerRifornimento).ConfigureAwait(false)).OrderBy(_ => Random.Shared.Next()).ToList(); }
            catch { altri = []; }
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                if (questa != scelta || primi.Count == 0) return;
                var primo = primi[0];
                var giaDentro = primi.Select(SongIdentity.Key).ToHashSet();
                var nuovi = SenzaRecenti(altri.Where(t => !giaDentro.Contains(SongIdentity.Key(t))).ToList(), app, almeno: 1).Take(40).ToList();
                var insieme = ATurno([primi.Skip(1).ToList(), nuovi]);
                braniInOnda.UnionWith(insieme.Select(SongIdentity.Key));
                RicordaArtisti(insieme);
                app.Lettore.ContinuaCon(insieme, primo);
                // la prossima volta che la pagina si apre: la tessera non cambia sotto il puntatore
                if (altri.Count > 0) prossime[stazione.Id] = altri.Take(BraniPerVolta).ToList();
            });
        });
    }

    /// <summary>Fa partire «Your station».</summary>
    public void SuonaTua(AppModel app)
    {
        if (!Disponibile(app) || tua.Count == 0) return;
        scelta++;
        Parti(SenzaRecenti(tua, app), TuaId, app);
    }

    void Parti(IReadOnlyList<Track> brani, int id, AppModel app)
    {
        if (brani.Count == 0) return;
        inOnda = id;
        braniInOnda = brani.Select(SongIdentity.Key).ToHashSet();
        artistiInOnda.Clear();
        RicordaArtisti(brani);
        app.Lettore.Suona(brani[0], brani);
        Versione++;
    }

    /// <summary>
    /// Un brano di una radio partita da qui che non si trova fra le sorgenti: il lettore lo salta da solo, come quelli
    /// arrivati col rifornimento, invece di fermare la radio.
    /// </summary>
    public bool DaSaltare(Track brano) => inOnda is not null && braniInOnda.Contains(SongIdentity.Key(brano));

    /// <summary>
    /// Il rifornimento del lettore mentre suona una stazione del catalogo: i suoi brani non ancora passati e, finiti
    /// quelli, la radio di un artista della stazione. Null se suona altro (allora il lettore cerca i simili come sempre).
    /// </summary>
    public async Task<IReadOnlyList<Track>?> Altri(Track dopo, IReadOnlySet<string> evitando, int quanti)
    {
        var (id, cat, sua, semi) = await Dispatcher.UIThread.InvokeAsync(() => (inOnda, catalogo, braniInOnda.Contains(SongIdentity.Key(dopo)), artistiInOnda.ToList()));
        if (id is not int numero || numero == TuaId || !sua || cat is null) return null;
        IReadOnlyList<Track> arrivati;
        try { arrivati = await cat.StationTracksAsync(numero, BraniPerRifornimento).ConfigureAwait(false); } catch { return null; }
        var nuovi = arrivati.OrderBy(_ => Random.Shared.Next()).Where(t => !evitando.Contains(SongIdentity.Key(t))).Take(Math.Max(quanti, 10)).ToList();
        var dallaStazione = nuovi.Count > 0;
        if (!dallaStazione && semi.Count > 0)
        {
            // l'elenco è finito: le radio di tre artisti passati in onda, a turno, tengono l'aria della stazione (una
            // sola la tirava verso il suo artista: da Post Malone in Late night arrivavano Ed Sheeran e Drake)
            var scelti = semi.OrderBy(_ => Random.Shared.Next()).Take(3).ToList();
            var radio = await Task.WhenAll(scelti.Select(async seme =>
            {
                try { return (IReadOnlyList<Track>)(await cat.ArtistRadioAsync(seme, 25).ConfigureAwait(false)).OrderBy(_ => Random.Shared.Next()).ToList(); }
                catch { return []; }
            })).ConfigureAwait(false);
            nuovi = ATurno(radio).Where(t => !evitando.Contains(SongIdentity.Key(t))).Take(Math.Max(quanti, 10)).ToList();
        }
        if (nuovi.Count == 0) return null;
        return await Dispatcher.UIThread.InvokeAsync(() =>
        {
            if (inOnda != numero) return (IReadOnlyList<Track>?)null;
            braniInOnda.UnionWith(nuovi.Select(SongIdentity.Key));
            // i semi restano gli artisti della stazione: con quelli delle radio degli artisti si andrebbe alla deriva
            if (dallaStazione) RicordaArtisti(nuovi);
            return nuovi;
        });
    }

    /// <summary>Gli artisti passati in onda nella stazione (gli identificativi del catalogo): i semi quando il suo elenco finisce.</summary>
    readonly List<string> artistiInOnda = [];
    void RicordaArtisti(IEnumerable<Track> brani)
    {
        foreach (var id in brani.Select(b => b.Artists.FirstOrDefault()?.Id).OfType<string>())
            if (!artistiInOnda.Contains(id)) artistiInOnda.Add(id);
    }
}
