// Traduzione di apps/mac/Sources/App/Stato/Scoperta.swift (e di una parte di Cronologia.swift).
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
/// Cosa si è ascoltato qui, per i consigli e per non rimettere le stesse canzoni. Per ora sta solo in memoria (sul Mac
/// anche su disco, un file per account): basta alla Home e agli scatti.
/// </summary>
public sealed class Cronologia : Osservabile
{
    readonly List<Track> ascolti = [];
    readonly Dictionary<string, int> conteggi = [];
    int versione;

    public int Versione { get => versione; private set => Imposta(ref versione, value); }
    public IReadOnlyList<Track> Ascolti => ascolti;

    public void Registra(Track brano)
    {
        ascolti.Insert(0, brano);
        if (ascolti.Count > 600) ascolti.RemoveRange(600, ascolti.Count - 600);
        var chiave = SongIdentity.Key(brano);
        conteggi[chiave] = conteggi.GetValueOrDefault(chiave) + 1;
        Versione++;
    }

    /// <summary>Le ultime canzoni diverse, dalla più recente.</summary>
    public IReadOnlyList<Track> Ultime(int quante)
    {
        var visti = new HashSet<string>();
        return ascolti.Where(b => visti.Add(SongIdentity.Key(b))).Take(quante).ToList();
    }

    /// <summary>Le canzoni sentite almeno due volte, dalla più sentita.</summary>
    public IReadOnlyList<Track> PiuAscoltate(int quante)
    {
        var visti = new HashSet<string>();
        return ascolti.Where(b => conteggi.GetValueOrDefault(SongIdentity.Key(b)) >= 2 && visti.Add(SongIdentity.Key(b)))
            .OrderByDescending(b => conteggi[SongIdentity.Key(b)]).Take(quante).ToList();
    }

    public IReadOnlySet<string> Recenti() => ascolti.Take(150).Select(SongIdentity.Key).ToHashSet();

    /// <summary>I generi più ascoltati: senza i generi degli album (che sa PlayerCore) per ora nessuno.</summary>
    public IReadOnlyList<Genre> GeneriPrincipali(int limit) => [];
}

/// <summary>
/// Quello che sta sulla Home: sezioni fatte sui gusti di chi ascolta e sulle classifiche, un genere alla volta.
/// Le sezioni arrivano una per volta, appena pronte.
/// </summary>
public sealed class Scoperta : Osservabile
{
    readonly Dictionary<string, SezioneHome> parti = [];
    bool caricando;
    bool provato;
    int generazione;
    DateTimeOffset? ultimoCarico;

    public bool Caricando { get => caricando; private set => Imposta(ref caricando, value); }
    /// <summary>Falso finché non si è provato almeno una volta: la Home non dice «niente da mostrare» prima di aver chiesto.</summary>
    public bool Provato { get => provato; private set => Imposta(ref provato, value); }

    /// <summary>Le sezioni nell'ordine della pagina.</summary>
    public IReadOnlyList<SezioneHome> Sezioni => parti.Values.OrderBy(s => s.Posto).ThenBy(s => s.Id, StringComparer.Ordinal).ToList();

    /// <summary>I generi di base, per chi non ha ancora ascoltato abbastanza: i più larghi del catalogo.</summary>
    public static readonly Genre[] GeneriDiBase = [new(132, "Pop"), new(116, "Rap/Hip Hop"), new(152, "Rock"), new(113, "Dance")];

    public async Task Carica(AppModel app)
    {
        AggiornaLocali(app);
        if (ultimoCarico is { } u && DateTimeOffset.Now - u < TimeSpan.FromMinutes(10) && parti.Count > 0) return;
        var mia = ++generazione;
        Caricando = true;
        bool Fermato() => mia != generazione;
        try
        {
            var scoperta = app.Servizi.Scoperta;
            var libreria = app.Servizi.Libreria;
            var freddo = app.Cronologia.Ultime(1).Count == 0;

            // le classifiche e l'elenco dei generi non dipendono da chi ascolta: partono subito
            var classifiche = scoperta.Charts();
            var elenco = scoperta.Genres();

            // i gusti: i cuori, gli artisti seguiti, gli album salvati
            var preferiti = await Prova(libreria.Preferiti());
            var seguiti = await Prova(libreria.ArtistiSeguiti());
            var salvati = await Prova(libreria.AlbumSalvati());
            var riferimenti = Taste.TopArtists(preferiti, seguiti, salvati, 8);
            if (Fermato()) return;
            var propri = app.Cronologia.GeneriPrincipali(3);
            var generi = propri.Count == 0 ? GeneriDiBase.Take(3).ToList() : propri.ToList();
            // chi ha già ascoltato brani non se li sente riproporre
            var gia = app.Cronologia.Recenti().Union(preferiti.Select(SongIdentity.Key)).ToHashSet();

            // 1. le classifiche: bastano per riempire la pagina a chi comincia adesso
            if (await classifiche is { } globali)
            {
                if (globali.Tracks.Count > 0) Metti(new SezioneHome("popolari", freddo ? 10 : 100, "Popular right now", new SezioneHome.Brani(globali.Tracks.Take(16).ToList())));
                if (globali.Albums.Count > 0) Metti(new SezioneHome("dischi", 110, "Popular albums", new SezioneHome.Dischi(globali.Albums.Take(12).ToList())));
            }
            if (Fermato()) return;

            // 2. quello che è fatto sui gusti, tutto insieme
            var scelta = riferimenti.Count == 0 ? Task.FromResult<IReadOnlyList<Track>>([]) : scoperta.Mix(riferimenti, gia, 16);
            var perPrimo = riferimenti.Count > 0 ? scoperta.BecauseYouListen(riferimenti[0], gia, 12) : Task.FromResult<IReadOnlyList<Track>>([]);
            var perSecondo = riferimenti.Count > 1 ? scoperta.BecauseYouListen(riferimenti[1], gia, 12) : Task.FromResult<IReadOnlyList<Track>>([]);
            var seguitiNomi = seguiti.SelectMany(a => new[] { a.Id, Normalize.Fold(a.Name) })
                .Concat(riferimenti.SelectMany(a => new[] { a.Id ?? "", Normalize.Fold(a.Name) })).ToHashSet();
            var simili = riferimenti.Count == 0 ? Task.FromResult<IReadOnlyList<Artist>>([]) : scoperta.SimilarArtists(riferimenti, seguitiNomi, 12);

            // 3. i generi di chi ascolta, uno per uno, con la classifica del genere
            var perGenere = new List<(Genre, Charts)>();
            foreach (var genere in generi)
            {
                if (await scoperta.GenreCharts(genere.Id, 24) is { } letta) perGenere.Add((genere, letta));
                if (Fermato()) return;
            }
            foreach (var ((genere, letta), posto) in perGenere.Select((g, i) => (g, i)))
                if (letta.Tracks.Count > 0)
                    Metti(new SezioneHome($"genere-{genere.Id}", 70 + posto * 10, $"Trending in {genere.Name}", new SezioneHome.Brani(letta.Tracks.Take(16).ToList()), genere));
            if (perGenere.Count > 0 && perGenere[0].Item2.Albums.Count > 0)
                Metti(new SezioneHome("dischi-genere", 105, $"Top {perGenere[0].Item1.Name} albums", new SezioneHome.Dischi(perGenere[0].Item2.Albums.Take(12).ToList()), perGenere[0].Item1));

            if (await scelta is { Count: > 0 } pronta) Metti(new SezioneHome("scelta", 20, "Picked for you", new SezioneHome.Brani(pronta)));
            if (await perPrimo is { Count: > 0 } primo) Metti(new SezioneHome("perche-1", 30, $"Because you listen to {riferimenti[0].Name}", new SezioneHome.Brani(primo)));
            if (await perSecondo is { Count: > 0 } secondo) Metti(new SezioneHome("perche-2", 60, $"Because you listen to {riferimenti[1].Name}", new SezioneHome.Brani(secondo)));
            if (await simili is { Count: > 0 } vicini) Metti(new SezioneHome("simili", 50, "Artists you might like", new SezioneHome.Artisti(vicini)));
            if (Fermato()) return;

            // 4. le playlist delle altre persone e tutti i generi
            var popolari = await Prova(libreria.PlaylistPopolari());
            if (popolari.Count > 0) Metti(new SezioneHome("playlist", 120, "Popular playlists", new SezioneHome.Playlist(popolari.Take(12).ToList())));
            if (await elenco is { Count: > 0 } tutti) Metti(new SezioneHome("generi", 200, "Browse by genre", new SezioneHome.Generi(tutti)));
            ultimoCarico = DateTimeOffset.Now;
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
