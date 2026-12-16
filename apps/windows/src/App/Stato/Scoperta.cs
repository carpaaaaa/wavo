// Traduzione di apps/mac/Sources/App/Stato/Scoperta.swift.
using PlayerModels;

namespace App.Stato;

/// <summary>Una sezione della Home: un titolo e quello che ci sta dentro.</summary>
public sealed record SezioneHome(string Id, int Posto, string Titolo, SezioneHome.Contenuto Dentro, Genre? Genere = null)
{
    public abstract record Contenuto;
    public sealed record Brani(IReadOnlyList<Track> Elenco) : Contenuto;
    public sealed record Dischi(IReadOnlyList<Album> Elenco) : Contenuto;
    public sealed record Artisti(IReadOnlyList<Artist> Elenco) : Contenuto;
    public sealed record Playlist(IReadOnlyList<Raccolta> Elenco) : Contenuto;
    public sealed record Generi(IReadOnlyList<Genre> Elenco) : Contenuto;
}

/// <summary>
/// Quello che sta sulla Home: sezioni fatte sui gusti di chi ascolta (cosa ha suonato, a cosa ha messo il cuore, chi
/// segue) e sulle classifiche, un genere alla volta. Le sezioni arrivano una per volta, appena pronte.
///
/// Tutto viene dal catalogo pubblico, chiesto da questo computer: il server dell'app non vede né i gusti né le domande.
/// </summary>
public sealed class Scoperta : Osservabile
{
    readonly Dictionary<string, SezioneHome> parti = [];
    bool caricando;
    bool provato;
    int generazione;
    DateTimeOffset? ultimoCarico;
    int versioneCarico = -1;
    string? account;

    public bool Caricando { get => caricando; private set => Imposta(ref caricando, value); }
    /// <summary>Falso finché non si è provato almeno una volta: la Home non dice «niente da mostrare» prima di aver chiesto.</summary>
    public bool Provato { get => provato; private set => Imposta(ref provato, value); }

    /// <summary>Le sezioni nell'ordine della pagina.</summary>
    public IReadOnlyList<SezioneHome> Sezioni => parti.Values.OrderBy(s => s.Posto).ThenBy(s => s.Id, StringComparer.Ordinal).ToList();

    // «Rooms for you»: le stanze pubbliche aperte adesso
    IReadOnlyList<StanzaPubblica> stanze = [];
    bool stanzeProvate;
    DateTimeOffset? stanzeLette;
    readonly HashSet<string> stanzeChiuse = [];

    /// <summary>Le stanze pubbliche degli altri, più persone prima (l'ordine del server). Quelle trovate chiuse si tolgono.</summary>
    public IReadOnlyList<StanzaPubblica> Stanze { get => stanze; private set => Imposta(ref stanze, value); }
    /// <summary>Falso finché non si è chiesto almeno una volta: la pagina Rooms non dice «nessuna» prima.</summary>
    public bool StanzeProvate { get => stanzeProvate; private set => Imposta(ref stanzeProvate, value); }

    /// <summary>Rilegge le stanze pubbliche: al massimo ogni 30 secondi, salvo <paramref name="forza"/> (il server le tiene in cache 30 secondi).</summary>
    public async Task CaricaStanze(AppModel app, bool forza = false)
    {
        if (!forza && stanzeLette is { } l && DateTimeOffset.Now - l < TimeSpan.FromSeconds(30)) return;
        stanzeLette = DateTimeOffset.Now;
        try
        {
            var lette = await app.Servizi.Jam.StanzePubbliche();
            await Avalonia.Threading.Dispatcher.UIThread.InvokeAsync(() => Stanze = lette.Where(s => !stanzeChiuse.Contains(s.Codice)).ToList());
        }
        catch (Exception) { }
        await Avalonia.Threading.Dispatcher.UIThread.InvokeAsync(() => StanzeProvate = true);
    }

    /// <summary>Una stanza in cui non si è potuti entrare perché non c'è più: esce dalla fila subito.</summary>
    public void StanzaChiusa(string codice)
    {
        stanzeChiuse.Add(codice);
        Stanze = Stanze.Where(s => s.Codice != codice).ToList();
    }

    /// <summary>I generi di base, per chi non ha ancora ascoltato abbastanza: i più larghi del catalogo.</summary>
    public static readonly Genre[] GeneriDiBase = [new(132, "Pop"), new(116, "Rap/Hip Hop"), new(152, "Rock"), new(113, "Dance")];

    /// <summary>
    /// Chi legge i brani in evidenza (le prove ne danno uno finto). Senza, si chiedono al server in uso
    /// (<see cref="AppModel.ServerInUso"/>): niente coi dati di prova, nelle prove e prima che l'app parta davvero.
    /// </summary>
    public Func<CancellationToken, Task<IReadOnlyList<Track>>>? LeggiInEvidenza { get; set; }
    /// <summary>Quanto la Home aspetta, al massimo, i brani in evidenza: poi la fila resta quella delle classifiche.</summary>
    public TimeSpan AttesaInEvidenza { get; set; } = TimeSpan.FromSeconds(3);

    /// <summary>
    /// I brani caricati sul server dell'app (<c>GET /v1/featured</c>), da mettere in cima a «Popular right now». Vuoti
    /// coi dati di prova, senza server o se il server non risponde entro <see cref="AttesaInEvidenza"/>.
    /// </summary>
    async Task<IReadOnlyList<Track>> InEvidenza(AppModel app)
    {
#if DEBUG
        // per gli scatti: un brano in evidenza finto, senza server
        if (Environment.GetEnvironmentVariable("PROVA_EVIDENZA") == "1")
            return [new Track { Key = "wv:aaaaaaaaaaaaaaaa", Title = $"Featured on {Marchio.Nome}", Artists = [new ArtistRef(Marchio.Nome)], DurationMs = 141_000 }];
#endif
        var leggi = LeggiInEvidenza;
        if (leggi is null && app.ServerInUso is { } server) leggi = fine => server.Client.FeaturedTracksAsync(fine);
        if (leggi is null) return [];
        return await EntroIlLimite(leggi, AttesaInEvidenza);
    }

    /// <summary>Quello che <paramref name="leggi"/> rende entro <paramref name="limite"/>; vuoto se ci mette di più o se dà errore.</summary>
    internal static async Task<IReadOnlyList<Track>> EntroIlLimite(Func<CancellationToken, Task<IReadOnlyList<Track>>> leggi, TimeSpan limite)
    {
        using var fine = new CancellationTokenSource(limite);
        Task<IReadOnlyList<Track>>? lettura = null;
        try
        {
            lettura = leggi(fine.Token);
            return await lettura.WaitAsync(fine.Token);
        }
        catch (Exception)
        {
            // una risposta che arriva tardi e va male non deve restare un errore che nessuno guarda
            _ = lettura?.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
            return [];
        }
    }

    /// <summary>
    /// «Popular right now»: prima i brani in evidenza, poi fino a 16 brani della classifica che non sono già fra quelli
    /// (stessa chiave). Senza brani in evidenza è la classifica di sempre.
    /// </summary>
    internal static IReadOnlyList<Track> Popolari(IReadOnlyList<Track> inEvidenza, IReadOnlyList<Track>? classifica)
    {
        var chiavi = inEvidenza.Select(b => b.Key).ToHashSet();
        return inEvidenza.Concat((classifica ?? []).Where(b => !chiavi.Contains(b.Key)).Take(16)).ToList();
    }

    /// <summary>
    /// Legge cosa ha già ascoltato chi usa l'app e costruisce la Home. Una Home appena fatta (meno di dieci minuti e
    /// senza ascolti nuovi) si lascia com'è; altrimenti si rifà, tenendo le sezioni vecchie finché arrivano le nuove.
    /// </summary>
    public async Task Carica(AppModel app)
    {
        var chi = app.Servizi.Account.Account?.Id;
        // un altro account: i consigli di chi c'era prima non restano
        if (chi != account) { account = chi; ultimoCarico = null; parti.Clear(); }
        app.Cronologia.Usa(chi);
        AggiornaLocali(app);
        if (ultimoCarico is { } u && DateTimeOffset.Now - u < TimeSpan.FromMinutes(10) && app.Cronologia.Versione - versioneCarico < 3 && parti.Count > 0) return;
        // una lettura nuova prende il posto di quella in corso (la Home riparte quando arriva il profilo)
        var mia = ++generazione;
        Caricando = true;
        bool Fermato() => mia != generazione;
        try
        {
            // le sezioni dei generi di prima: a fine lettura quelle che non sono tornate si tolgono (un genere non più
            // fra i primi). Le altre restano se la rete non risponde: meglio una sezione di ieri che una Home vuota.
            var vecchie = parti.Keys.Where(k => k.StartsWith("genere-", StringComparison.Ordinal) || k == "dischi-genere").ToHashSet();
            var rifatte = new HashSet<string>();
            void MettiNuova(SezioneHome sezione) { rifatte.Add(sezione.Id); Metti(sezione); }

            var scoperta = app.Servizi.Scoperta;
            var libreria = app.Servizi.Libreria;
            var freddo = app.Cronologia.Ultime(1).Count == 0;

            // le classifiche, i brani in evidenza e l'elenco dei generi non dipendono da chi ascolta: partono subito
            var classifiche = Prova(scoperta.Charts());
            var evidenza = InEvidenza(app);
            var elenco = Prova<IReadOnlyList<Genre>>(scoperta.Genres());

            // i gusti: cosa ha ascoltato, i cuori, gli artisti seguiti, gli album salvati
            var preferiti = await Prova(libreria.Preferiti());
            var seguiti = await Prova(libreria.ArtistiSeguiti());
            var salvati = await Prova(libreria.AlbumSalvati());
            var riferimenti = Taste.TopArtists(app.Cronologia.Ascolti, preferiti, seguiti, salvati, limit: 8).Select(w => w.Artist).ToList();
            if (Fermato()) return;

            // il genere dei dischi dei cuori e degli album salvati, se ancora non si sa (pochi, e si ricorda su disco)
            await app.Cronologia.CompletaGeneri(preferiti.Take(8).Select(b => b.Album?.Id).OfType<string>().Concat(salvati.Take(4).Select(a => a.Id)));
            var propri = app.Cronologia.GeneriPrincipali(3);
            var generi = propri.Count == 0 ? GeneriDiBase.Take(3).ToList() : propri.ToList();
            // chi ha già ascoltato brani non se li sente riproporre
            var gia = app.Cronologia.Recenti().Union(preferiti.Select(SongIdentity.Key)).ToHashSet();

            // 1. le classifiche: bastano per riempire la pagina a chi comincia adesso
            var globali = await classifiche;
            // i brani caricati sul server dell'app vanno per primi nella fila delle classifiche (partiti insieme, di
            // solito sono già qui); anche se le classifiche non arrivano
            var primi = await evidenza;
            if (Fermato()) return;
            var fila = Popolari(primi, globali?.Tracks);
            if (fila.Count > 0) MettiNuova(new SezioneHome("popolari", freddo ? 10 : 100, "Popular right now", new SezioneHome.Brani(fila)));
            if (globali is { Albums.Count: > 0 }) MettiNuova(new SezioneHome("dischi", 110, "Popular albums", new SezioneHome.Dischi(globali.Albums.Take(12).ToList())));
            if (Fermato()) return;

            // 2. quello che è fatto sui gusti, tutto insieme
            var scelta = riferimenti.Count == 0 ? Task.FromResult<IReadOnlyList<Track>>([]) : Prova(scoperta.Mix(riferimenti, gia, 16));
            var perPrimo = riferimenti.Count > 0 ? Prova(scoperta.BecauseYouListen(riferimenti[0], gia, 12)) : Task.FromResult<IReadOnlyList<Track>>([]);
            var perSecondo = riferimenti.Count > 1 ? Prova(scoperta.BecauseYouListen(riferimenti[1], gia, 12)) : Task.FromResult<IReadOnlyList<Track>>([]);
            var seguitiNomi = seguiti.SelectMany(a => new[] { a.Id, Normalize.Fold(a.Name) })
                .Concat(riferimenti.SelectMany(a => new[] { a.Id ?? "", Normalize.Fold(a.Name) })).ToHashSet();
            var simili = riferimenti.Count == 0 ? Task.FromResult<IReadOnlyList<Artist>>([]) : Prova(scoperta.SimilarArtists(riferimenti, seguitiNomi, 12));

            // 3. i generi di chi ascolta, uno per uno, con la classifica del genere
            var perGenere = new List<(Genre Genere, Charts Letta)>();
            foreach (var genere in generi)
            {
                if (await Prova(scoperta.GenreCharts(genere.Id, 24)) is { } letta) perGenere.Add((genere, letta));
                if (Fermato()) return;
            }
            foreach (var ((genere, letta), posto) in perGenere.Select((g, i) => (g, i)))
                if (letta.Tracks.Count > 0)
                    MettiNuova(new SezioneHome($"genere-{genere.Id}", 70 + posto * 10, $"Trending in {genere.Name}", new SezioneHome.Brani(letta.Tracks.Take(16).ToList()), genere));
            if (perGenere.Count > 0 && perGenere[0].Letta.Albums.Count > 0)
                MettiNuova(new SezioneHome("dischi-genere", 105, $"Top {perGenere[0].Genere.Name} albums", new SezioneHome.Dischi(perGenere[0].Letta.Albums.Take(12).ToList()), perGenere[0].Genere));

            var sceltaPronta = await scelta;
            if (Fermato()) return;
            if (sceltaPronta.Count > 0) MettiNuova(new SezioneHome("scelta", 20, "Picked for you", new SezioneHome.Brani(sceltaPronta)));
            var primo = await perPrimo;
            if (Fermato()) return;
            if (primo.Count > 0) MettiNuova(new SezioneHome("perche-1", 30, $"Because you listen to {riferimenti[0].Name}", new SezioneHome.Brani(primo)));
            var secondo = await perSecondo;
            if (Fermato()) return;
            if (secondo.Count > 0 && riferimenti.Count > 1) MettiNuova(new SezioneHome("perche-2", 60, $"Because you listen to {riferimenti[1].Name}", new SezioneHome.Brani(secondo)));
            var vicini = await simili;
            if (Fermato()) return;
            if (vicini.Count > 0) MettiNuova(new SezioneHome("simili", 50, "Artists you might like", new SezioneHome.Artisti(vicini)));

            // 4. le playlist delle altre persone e tutti i generi
            var popolari = await Prova(libreria.PlaylistPopolari());
            var tutti = await elenco;
            if (Fermato()) return;
            if (popolari.Count > 0) MettiNuova(new SezioneHome("playlist", 120, "Popular playlists", new SezioneHome.Playlist(popolari.Take(12).ToList())));
            if (tutti is { Count: > 0 }) MettiNuova(new SezioneHome("generi", 200, "Browse by genre", new SezioneHome.Generi(tutti)));

            foreach (var id in vecchie.Except(rifatte)) parti.Remove(id);
            Avvisa(nameof(Sezioni));
            ultimoCarico = DateTimeOffset.Now;
            versioneCarico = app.Cronologia.Versione;
        }
        finally
        {
            if (mia == generazione) { Caricando = false; Provato = true; }
        }
    }

    static async Task<IReadOnlyList<T>> Prova<T>(Task<IReadOnlyList<T>> compito)
    {
        try { return await compito; }
        catch (Exception) { return []; }
    }

    static async Task<T?> Prova<T>(Task<T?> compito) where T : class
    {
        try { return await compito; }
        catch (Exception) { return null; }
    }

    /// <summary>Le sezioni che vengono solo da quello che si è ascoltato qui: si rifanno subito, senza rete.</summary>
    public void AggiornaLocali(AppModel app)
    {
        var ultime = app.Cronologia.Ultime(20);
        if (ultime.Count == 0) parti.Remove("recenti");
        else parti["recenti"] = new SezioneHome("recenti", 0, "Recently played", new SezioneHome.Brani(ultime));
        // «le più ascoltate»: servono almeno quattro canzoni ripetute, se no sarebbe la stessa fila di sopra
        var ripetute = app.Cronologia.PiuAscoltate(20);
        if (ripetute.Count >= 4) parti["piu-ascoltate"] = new SezioneHome("piu-ascoltate", 40, "Your most played", new SezioneHome.Brani(ripetute));
        else parti.Remove("piu-ascoltate");
        Avvisa(nameof(Sezioni));
    }

    /// <summary>Si ricomincia da capo: chi esce dall'account non deve vedere i consigli di chi c'era prima.</summary>
    public void Svuota()
    {
        parti.Clear();
        ultimoCarico = null;
        Provato = false;
        Avvisa(nameof(Sezioni));
    }

    void Metti(SezioneHome sezione)
    {
        parti[sezione.Id] = sezione;
        Avvisa(nameof(Sezioni));
    }
}

/// <summary>Il colore di un genere: pieno, scuro abbastanza per il testo bianco (contrasto 4,5 a 1 o più).</summary>
public static class ColoreGenere
{
    static readonly Dictionary<int, uint> Tinte = new()
    {
        [132] = 0xB83A5E, [116] = 0x3A3F4A, [152] = 0x9A3B2B, [113] = 0x4F46A5, [165] = 0x7A3F8F, [85] = 0x3E6B5A, [106] = 0x2F6F8F,
        [466] = 0x8A6A2F, [144] = 0x3F7A45, [129] = 0x7B4B2A, [98] = 0x55606E, [173] = 0x6B4C9A, [464] = 0x2E2E33, [169] = 0xA4502B,
        [2] = 0x9B6A12, [16] = 0xB03D4D, [153] = 0x2F5A8A, [75] = 0x2F7D5B, [81] = 0xA8512F, [95] = 0x2F7F96, [197] = 0xB8452F,
    };
    /// <summary>Per un genere che non è in elenco: una tinta qualunque ma sempre la stessa.</summary>
    static readonly uint[] Riserva = [0x3E6B5A, 0x7A3F8F, 0x2F6F8F, 0xA4502B, 0x4F46A5];

    public static uint Colore(Genre genere) => Tinte.TryGetValue(genere.Id, out var t) ? t : Riserva[Math.Abs(genere.Id) % Riserva.Length];
}
