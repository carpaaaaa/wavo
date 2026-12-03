using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using App.Stato;
using PlayerImport;
using PlayerModels;
using ClientIdentity = PlayerImport.ClientIdentity;

namespace App.Tests;

/// <summary>
/// L'importazione vera senza finestre, come la prova fuori dall'app del Mac (NOTES-import.md, «Rules» e «Proven»): file
/// veri su disco, un catalogo e una libreria finti in memoria, gli account con letture finte. Niente rete.
/// </summary>
public class Importazioni
{
    static readonly ClientIdentity Identita = new("TestPlayer", "0.1", new Uri("https://example.invalid"));

    internal static Track Brano(string titolo, string artista, string id, string? isrc = null) => new()
    {
        Key = isrc is null ? TrackKey.Provider("dz", id) : TrackKey.Isrc(isrc), Title = titolo, Artists = [new ArtistRef(artista)], Isrc = isrc,
        Refs = new Dictionary<string, string> { ["deezer"] = id },
    };

    static readonly Track Teardrop = Brano("Teardrop", "Massive Attack", "3", "GBBKS9700120");
    static readonly Track GloryBox = Brano("Glory Box", "Portishead", "7");
    static readonly Track StandByMe = Brano("Stand by Me", "Ben E. King", "5");
    static readonly Track StandByMeCover = Brano("Stand by Me", "Oasis", "6");
    static readonly Track Heroes = Brano("Heroes", "David Bowie", "1");
    static readonly Track[] Catalogo = [Teardrop, GloryBox, StandByMe, StandByMeCover, Heroes];

    const string RoadTrip = "Title,Artist\nTeardrop,Massive Attack\nGlory Box,Portishead\nStand by Me,\nHeroes,David Bowie\nCompletely Unknown,Nobody\n";
    const string Focus = "Title,Artist\nHeroes,David Bowie\nTeardrop,Massive Attack\n";

    static string NuovaCartella() => Directory.CreateTempSubdirectory("importa-prova-").FullName;

    static Uri File(string cartella, string nome, string testo)
    {
        var percorso = Path.Combine(cartella, nome);
        System.IO.File.WriteAllText(percorso, testo);
        return new Uri(percorso);
    }

    static (Importazione Motore, LibreriaFinta Libreria, CatalogoFinto Catalogo, Uri[] File) Prepara(string? archivio = null, double ritardo = 0)
    {
        var cartella = NuovaCartella();
        return (new Importazione(Identita, archivio), new LibreriaFinta(), new CatalogoFinto(Catalogo, ritardo),
                [File(cartella, "Road trip.csv", RoadTrip), File(cartella, "Focus.csv", Focus)]);
    }

    static void Niente(double quota, string voce) { }

    const string Ambito = "LibreriaFinta|local";

    // MARK: File

    [Fact]
    public async Task LeggeIFileEPortaSoloLeRigheScelte()
    {
        var (motore, libreria, catalogo, file) = Prepara();
        var anteprima = await motore.Leggi(file, null);
        Assert.Equal(["f0", "f1"], anteprima.Voci.Select(v => v.Id));
        Assert.Equal(["Road trip", "Focus"], anteprima.Voci.Select(v => v.Nome));
        Assert.Equal([5, 2], anteprima.Voci.Select(v => v.Quanti));
        // si scrive solo dopo la scelta
        Assert.Empty(libreria.Liste);

        var quote = new List<double>();
        var esito = await motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, (q, _) => quote.Add(q));
        var playlist = Assert.Single(libreria.Liste);
        Assert.Equal("Road trip", playlist.Titolo);
        // i mancanti e gli incerti restano fuori, l'ordine è quello del file
        Assert.Equal(["Teardrop", "Glory Box", "Heroes"], playlist.Voci.Select(v => v.Brano.Title));
        var lista = Assert.Single(esito.Liste);
        Assert.Equal(("Road trip", 3, 1, 1, true), (lista.Nome, lista.Trovati, lista.Incerti, lista.Mancanti, lista.DiBrani));
        var incerto = Assert.Single(esito.Incerti);
        Assert.Equal(("1.0.2", "Stand by Me", "Road trip"), (incerto.Id, incerto.Cercato, incerto.Lista));
        Assert.Contains(StandByMe, incerto.Candidati);
        Assert.Equal(1, quote[^1]);
        Assert.True(quote.Zip(quote.Skip(1)).All(p => p.Second >= p.First - 1e-9));
        Assert.True(motore.HaScritto);
    }

    [Fact]
    public async Task SecondoGiroNonAggiungeNiente()
    {
        var (motore, libreria, catalogo, file) = Prepara();
        await motore.Leggi(file, null);
        await motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente);
        var prima = libreria.Liste.Single();

        await motore.Leggi(file, null);
        var secondo = await motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente);
        var dopo = Assert.Single(libreria.Liste);
        Assert.Equal(prima.Id, dopo.Id);
        Assert.Equal(3, dopo.Voci.Count);
        Assert.Contains("Road trip was imported before. Nothing new to add.", secondo.Avvisi);
        Assert.False(motore.HaScritto);
    }

    [Fact]
    public async Task SiRiusaSoloQuelloCheHaCreatoUnImportazione()
    {
        var archivio = Path.Combine(NuovaCartella(), "Importazioni.json");
        var (motore, libreria, catalogo, file) = Prepara(archivio);
        // una playlist fatta a mano con lo stesso nome non si tocca mai
        var aMano = await libreria.Crea("Road trip");
        await motore.Leggi(file, null);
        await motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente);
        Assert.Equal(2, libreria.Liste.Count);
        Assert.Empty(libreria.Liste.Single(l => l.Id == aMano.Id).Voci);
        var creata = libreria.Liste.Single(l => l.Id != aMano.Id);

        // il ricordo resta su disco: un'altra importazione (un altro avvio) la ritrova
        var altra = new Importazione(Identita, archivio);
        await altra.Leggi(file, null);
        var esito = await altra.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente);
        Assert.Equal(2, libreria.Liste.Count);
        Assert.Contains("Road trip was imported before. Nothing new to add.", esito.Avvisi);

        // in un'altra libreria (un altro account) non vale
        await altra.Leggi(file, null);
        await altra.Importa(new HashSet<string> { "f0" }, libreria, catalogo, "LibreriaFinta|altro", Niente);
        Assert.Equal(3, libreria.Liste.Count);
        Assert.Equal(3, libreria.Liste.Single(l => l.Id == creata.Id).Voci.Count);
    }

    [Fact]
    public async Task IncertoSceltoTornaAlSuoPosto()
    {
        var (motore, libreria, catalogo, file) = Prepara();
        await motore.Leggi(file, null);
        var esito = await motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente);
        Assert.False(await motore.Risolvi("9.0.2", StandByMe, libreria));
        Assert.True(await motore.Risolvi(esito.Incerti[0].Id, StandByMe, libreria));
        // fra Glory Box e Heroes, come nel file
        Assert.Equal(["Teardrop", "Glory Box", "Stand by Me", "Heroes"], libreria.Liste.Single().Voci.Select(v => v.Brano.Title));

        // la volta dopo il brano scelto conta come trovato, e non si richiede
        await motore.Leggi(file, null);
        var secondo = await motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente);
        Assert.Equal((4, 0), (secondo.Liste[0].Trovati, secondo.Liste[0].Incerti));
        Assert.Empty(secondo.Incerti);
        Assert.Equal(4, libreria.Liste.Single().Voci.Count);
    }

    [Fact]
    public async Task SaltareUnIncertoLoContaFraIMancanti()
    {
        var (motore, libreria, catalogo, file) = Prepara();
        await motore.Leggi(file, null);
        var esito = await motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente);
        Assert.True(await motore.Risolvi(esito.Incerti[0].Id, null, libreria));
        Assert.Equal(3, libreria.Liste.Single().Voci.Count);
    }

    [Fact]
    public async Task FermataAMetaNonScrive()
    {
        var (motore, libreria, catalogo, file) = Prepara(ritardo: 0.05);
        await motore.Leggi(file, null);
        using var ferma = new CancellationTokenSource();
        var lavoro = motore.Importa(new HashSet<string> { "f0", "f1" }, libreria, catalogo, Ambito, (q, _) => { if (q > 0.02) ferma.Cancel(); }, ferma.Token);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => lavoro);
        Assert.Empty(libreria.Liste);
    }

    [Fact]
    public async Task SenzaSorgentiEConSceltaVuota()
    {
        var (motore, libreria, catalogo, file) = Prepara();
        var vuoto = await Assert.ThrowsAsync<Avviso>(() => motore.Leggi([], null));
        Assert.Equal("Connect an account, choose a file or paste a link.", vuoto.Testo);
        var prima = await Assert.ThrowsAsync<Avviso>(() => motore.Importa(new HashSet<string> { "f0" }, libreria, catalogo, Ambito, Niente));
        Assert.Equal("Read your files again, then choose what to import.", prima.Testo);
        await motore.Leggi(file, null);
        var nessuna = await Assert.ThrowsAsync<Avviso>(() => motore.Importa(new HashSet<string>(), libreria, catalogo, Ambito, Niente));
        Assert.Equal("Choose at least one list to import.", nessuna.Testo);
    }

    [Fact]
    public void TestiDelModuloAllAmericana()
    {
        Assert.Equal("Road trip: 1 row without a title was skipped.", Importazione.Americano("Road trip: 1 rows without a title were skipped."));
        Assert.Equal("Not recognized in the catalog", Importazione.Americano("Not recognised in the catalogue"));
        Assert.Equal("This playlist isn't public, so it can't be read from a link. Make it public or import a file.",
            Importazione.Spiega(new ImportException(ImportError.NotPublic)));
        Assert.Equal("YouTube Music links can't be read. Export from Google Takeout instead.",
            Importazione.Spiega(new ImportException(new ImportError.NoHonestReader(MusicService.YouTube, "x"))));
        Assert.Equal("The page couldn't be opened. Check your connection and try again.", Importazione.Spiega(new HttpRequestException()));
        Assert.Equal(("Library songs", "Liked videos", "Saved albums"),
            (Importazione.Nome(CollectionKind.Liked, "Library Songs", ImportOrigin.YouTubeTakeout), Importazione.Nome(CollectionKind.Liked, "x", ImportOrigin.YouTubeApi),
             Importazione.Nome(CollectionKind.Albums, "Saved Albums", ImportOrigin.SpotifyExport)));
    }

    [Fact]
    public void ImpronteRiconosconoLoStessoBrano()
    {
        // la stessa registrazione da una ricerca (dz:) e dal codice (isrc:)
        var daRicerca = Teardrop with { Key = "dz:3" };
        var dalCodice = Teardrop with { Refs = new Dictionary<string, string>() };
        Assert.True(Impronte.Stesso(daRicerca, dalCodice));
        Assert.True(Impronte.Stesso(daRicerca, Brano("Teardrop (live)", "Massive Attack", "3")));
        Assert.False(Impronte.Stesso(StandByMe, StandByMeCover));
    }

    [Fact]
    public void AlbumUgualiSoloSeLoSonoDavvero()
    {
        static Album Disco(string titolo, string artista) => new() { Id = "dz:" + titolo, Title = titolo, Artists = [new ArtistRef(artista)] };
        Assert.True(CatalogoImportazione.Punteggio(new ImportedAlbum("Mezzanine (Deluxe)", "Massive Attack"), Disco("Mezzanine", "Massive Attack")) >= 0.85);
        Assert.True(CatalogoImportazione.Punteggio(new ImportedAlbum("Mezzanine", "Massive Attack"), Disco("Mezzanine (Live)", "Massive Attack")) < 0.85);
        Assert.True(CatalogoImportazione.Punteggio(new ImportedAlbum("Mezzanine", "Massive Attack"), Disco("Mezzanine", "Portishead")) < 0.85);
        Assert.Equal(1, CatalogoImportazione.Somiglianza(["blink", "182"], ["blink182"]));
    }

    // MARK: Account

    [Fact]
    public async Task SpotifyPanoramicaPoiSoloLeScelte()
    {
        var (motore, libreria, catalogo, _) = Prepara();
        var spotify = new SpotifyFinto();
        motore.Spotify = spotify;
        var accesi = new List<(IReadOnlyList<string> Chiavi, bool Accesi)>();
        motore.Cuori = (chiavi, acceso) => accesi.Add((chiavi, acceso));

        var anteprima = await motore.Leggi([], null);
        Assert.Equal(["s:liked", "s:p:mia", "s:p:altrui", "s:albums", "s:artists"], anteprima.Voci.Select(v => v.Id));
        var altrui = anteprima.Voci.Single(v => v.Id == "s:p:altrui");
        Assert.NotNull(altrui.Bloccata);
        Assert.Equal(0, altrui.Quanti);
        Assert.DoesNotContain(altrui, anteprima.Sceglibili);
        // la panoramica non legge i brani
        Assert.Empty(spotify.Lette);

        var esito = await motore.Importa(anteprima.Sceglibili.Select(v => v.Id).ToHashSet(), libreria, catalogo, Ambito, Niente);
        Assert.Equal(["liked", "playlist:mia", "albums", "artists"], spotify.Lette);
        Assert.Equal(["Liked songs", "Night drive", "Saved albums", "Followed artists"], esito.Liste.Select(l => l.Nome));
        Assert.Equal([true, true, false, false], esito.Liste.Select(l => l.DiBrani));
        // i cuori: il lettore li sa prima, e a scrittura finita l'ordine è quello della sorgente
        Assert.Equal([GloryBox.Key, Teardrop.Key], accesi.Single().Chiavi);
        Assert.True(accesi.Single().Accesi);
        Assert.Equal(["Glory Box", "Teardrop"], libreria.Amati.Select(b => b.Title));
        Assert.Equal(["Mezzanine"], libreria.Salvati.Select(a => a.Title));
        Assert.Equal(["Portishead"], libreria.Seguiti.Select(a => a.Name));
        Assert.Equal(["Teardrop", "Heroes"], libreria.Liste.Single().Voci.Select(v => v.Brano.Title));
    }

    [Fact]
    public async Task SpotifyScadutoSiScollega()
    {
        var (motore, _, _, file) = Prepara();
        motore.Spotify = new SpotifyFinto { Errore = new ImportException(ImportError.Unauthorized) };
        var avviso = await Assert.ThrowsAsync<Avviso>(() => motore.Leggi([], null));
        Assert.Equal("Your Spotify access expired. Connect your account again.", avviso.Testo);
        Assert.Null(motore.Spotify);

        // accanto a dei file è solo un avviso
        motore.Spotify = new SpotifyFinto { Errore = new ImportException(ImportError.Unauthorized) };
        var anteprima = await motore.Leggi(file, null);
        Assert.Contains("Your Spotify access expired. Connect your account again.", anteprima.Avvisi!);
        Assert.Equal(2, anteprima.Voci.Count);
    }

    [Fact]
    public async Task YouTubeMusicPlaylistEPiaciuti()
    {
        var (motore, libreria, catalogo, _) = Prepara();
        var youtube = new YouTubeFinto();
        motore.YouTube = youtube;
        var anteprima = await motore.Leggi([], null);
        // le playlist vuote non si mostrano
        Assert.Equal(["y:liked", "y:p:treno"], anteprima.Voci.Select(v => v.Id));
        Assert.Equal(("Liked music", 3), (anteprima.Voci[0].Nome, anteprima.Voci[0].Quanti));
        var esito = await motore.Importa(new HashSet<string> { "y:p:treno" }, libreria, catalogo, Ambito, Niente);
        Assert.Equal(["treno"], youtube.Lette);
        Assert.Equal("in treno", libreria.Liste.Single().Titolo);
        Assert.Equal(2, esito.Liste.Single().Trovati);

        youtube.Errore = new ImportException(ImportError.Unauthorized);
        await motore.Leggi([], null);
        var scaduto = await Assert.ThrowsAsync<Avviso>(() => motore.Importa(new HashSet<string> { "y:liked" }, libreria, catalogo, Ambito, Niente));
        Assert.Equal("You're not signed in to YouTube Music anymore. Connect it again.", scaduto.Testo);
    }

    [Fact]
    public async Task YouTubeRiprovaDueVoltePrimaDiDireCheLAccessoManca()
    {
        var sito = new SitoFinto();
        sito.Risposte.Enqueue(() => throw new ImportException(ImportError.Unauthorized));
        sito.Risposte.Enqueue(() => throw new ImportException(ImportError.Unauthorized));
        sito.Risposte.Enqueue(() => "{}"u8.ToArray());
        var trasporto = new TrasportoYouTube(sito) { Pausa = TimeSpan.Zero };
        Assert.Equal("{}"u8.ToArray(), await trasporto.BrowseJsonAsync("FEmusic_liked_playlists", null));
        Assert.Equal(3, sito.Chiamate);

        var sempre = new SitoFinto();
        await Assert.ThrowsAsync<ImportException>(() => new TrasportoYouTube(sempre) { Pausa = TimeSpan.Zero }.BrowseJsonAsync("VLLM", null));
        Assert.Equal(3, sempre.Chiamate);
    }

    [Fact]
    public async Task YouTubeChiedeLAccessoSoloSeServe()
    {
        // senza accesso la pagina della libreria non risponde: si apre la finestra e si aspetta
        var fuori = new SitoFinto { Entrato = false };
        await ImpostazioniVere.CollegaYouTube(fuori, CancellationToken.None, TimeSpan.Zero);
        Assert.Equal((3, 1), (fuori.Chiamate, fuori.Entrate));

        // col lettore già dentro non si chiede niente
        var dentro = new SitoFinto { Entrato = true };
        await ImpostazioniVere.CollegaYouTube(dentro, CancellationToken.None, TimeSpan.Zero);
        Assert.Equal((0, 0), (dentro.Chiamate, dentro.Entrate));

        // il sito non sa ancora se c'è l'accesso, ma la libreria risponde: niente finestra
        var forse = new SitoFinto();
        forse.Risposte.Enqueue(() => "{}"u8.ToArray());
        await ImpostazioniVere.CollegaYouTube(forse, CancellationToken.None, TimeSpan.Zero);
        Assert.Equal((1, 0), (forse.Chiamate, forse.Entrate));
    }

    // MARK: La pagina di Spotify

    const string Porta = "https://api-partner.spotify.com/pathfinder/v2/query";

    static string Vista(string operazione, object variabili, string url = Porta) => JsonSerializer.Serialize(new
    {
        operation = operazione, url,
        headers = new Dictionary<string, string> { ["authorization"] = "Bearer prova", ["client-token"] = "gettone" },
        body = new { operationName = operazione, variables = variabili, extensions = new { persistedQuery = new { version = 1, sha256Hash = "abc" } } },
    });

    static string Risposta(int stato, string corpo = "{}") => JsonSerializer.Serialize(new { status = stato, body = corpo });

    /// <summary>Il lettore già dentro: aprendo il sito chiede la Libreria (con un nome di versione nuovo).</summary>
    static (AccessoSpotify Accesso, PaginaFinta Pagina) GiaDentro()
    {
        var pagina = new PaginaFinta();
        pagina.AlCarica = url =>
        {
            if (url == AccessoSpotify.Sito) pagina.Manda(Vista("libraryV4", new { offset = 0, limit = 50, filters = Array.Empty<string>() }));
            if (url.AbsolutePath.StartsWith("/playlist/", StringComparison.Ordinal))
                pagina.Manda(Vista("fetchPlaylist", new { uri = "spotify:playlist:" + url.Segments[^1], offset = 0, limit = 25, enableWatchFeedEntrypoint = false }));
        };
        return (new AccessoSpotify(() => Task.FromResult<IPaginaSpotify>(pagina)), pagina);
    }

    [Fact]
    public async Task ConLAccessoFattoNonSiVedeNessunaFinestra()
    {
        var (accesso, pagina) = GiaDentro();
        await accesso.Collega();
        Assert.True(accesso.Collegato);
        Assert.Equal(["carica https://open.spotify.com/", "nascondi"], pagina.Fatti);

        // «libraryV4» vale come «libraryV3»; si cambiano solo cosa, pagina e misura, più le variabili che il lettore usa già
        pagina.Risposte.Enqueue(Risposta(200, """{"ok":true}"""));
        var dati = await accesso.Richiesta("libraryV3", """{"uri":"spotify:user:x","offset":50,"limit":50,"inventata":1,"filters":["Playlists"]}""", "/collection");
        Assert.Equal("""{"ok":true}""", Encoding.UTF8.GetString(dati));
        var (indirizzo, intestazioni, corpo) = pagina.Valutate.Single();
        Assert.Equal(Porta, indirizzo);
        Assert.Equal("Bearer prova", intestazioni["authorization"]);
        var variabili = JsonNode.Parse(corpo)!["variables"]!.AsObject();
        Assert.Equal(("spotify:user:x", 50, 50, "Playlists"), ((string)variabili["uri"]!, (int)variabili["offset"]!, (int)variabili["limit"]!, (string)variabili["filters"]![0]!));
        Assert.False(variabili.ContainsKey("inventata"));
        Assert.Equal("libraryV4", (string)JsonNode.Parse(corpo)!["operationName"]!);
    }

    [Fact]
    public async Task SenzaAccessoSiEntraNellaFinestra()
    {
        var pagina = new PaginaFinta();
        pagina.AlCarica = url =>
        {
            // il lettore senza accesso fa richieste anche lui, con un permesso anonimo: non vuol dire dentro
            if (url == AccessoSpotify.Sito) pagina.Manda(Vista("home", new { timeZone = "Europe/Rome" }));
            if (url == AccessoSpotify.Ingresso)
                _ = Task.Run(async () =>
                {
                    await Task.Delay(50);
                    // la persona entra: c'è il cookie della sessione e il lettore torna a chiedere qualcosa
                    pagina.Cookie = true;
                    pagina.Manda(Vista("profileAttributes", new { }));
                });
        };
        var accesso = new AccessoSpotify(() => Task.FromResult<IPaginaSpotify>(pagina)) { AttesaSenzaFinestra = TimeSpan.FromMilliseconds(100) };
        await accesso.Collega();
        Assert.True(accesso.Collegato);
        Assert.Equal(["carica https://open.spotify.com/", "mostra", "carica " + AccessoSpotify.Ingresso.AbsoluteUri, "nascondi"], pagina.Fatti);
    }

    [Fact]
    public async Task ChiudereLaFinestraFermaLAttesa()
    {
        var pagina = new PaginaFinta();
        pagina.AlCarica = url =>
        {
            if (url == AccessoSpotify.Ingresso) _ = Task.Run(async () => { await Task.Delay(50); pagina.ChiusaDallaPersona(); });
        };
        var aperte = 0;
        var accesso = new AccessoSpotify(() => { aperte++; return Task.FromResult<IPaginaSpotify>(pagina); }) { AttesaSenzaFinestra = TimeSpan.FromMilliseconds(50) };
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => accesso.Collega());
        Assert.False(accesso.Collegato);
        // la pagina chiusa non c'è più: il prossimo Connect ne apre un'altra
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => accesso.Collega());
        Assert.Equal(2, aperte);
    }

    [Fact]
    public async Task CancelNelFoglioFermaENascondeLaFinestra()
    {
        var pagina = new PaginaFinta();
        var accesso = new AccessoSpotify(() => Task.FromResult<IPaginaSpotify>(pagina)) { AttesaSenzaFinestra = TimeSpan.FromMilliseconds(50) };
        using var ferma = new CancellationTokenSource();
        pagina.AlCarica = url => { if (url == AccessoSpotify.Ingresso) ferma.CancelAfter(50); };
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => accesso.Collega(ferma.Token));
        Assert.Equal("nascondi", pagina.Fatti[^1]);
    }

    [Fact]
    public async Task PermessoScadutoSiRiprovaUnaVoltaSola()
    {
        var (accesso, pagina) = GiaDentro();
        await accesso.Collega();
        pagina.Risposte.Enqueue(Risposta(401));
        pagina.Risposte.Enqueue(Risposta(401));
        var errore = await Assert.ThrowsAsync<ImportException>(() => accesso.Richiesta("fetchPlaylist", """{"uri":"spotify:playlist:abc","offset":0,"limit":50}""", "/playlist/abc"));
        Assert.IsType<ImportError.UnauthorizedCase>(errore.Error);
        // la seconda volta la pagina della playlist si è riaperta per prendere un permesso nuovo
        Assert.Equal(2, pagina.Valutate.Count);
        Assert.Equal(2, pagina.Fatti.Count(f => f == "carica https://open.spotify.com/playlist/abc"));
        Assert.False(accesso.Collegato);
    }

    [Fact]
    public async Task TroppeRichieste()
    {
        var (accesso, pagina) = GiaDentro();
        accesso.Attese = [0, 0, 0];
        await accesso.Collega();
        // tre volte si aspetta e si riprova; alla quarta «troppe richieste» si lascia perdere
        for (var i = 0; i < 4; i++) pagina.Risposte.Enqueue(Risposta(429));
        var errore = await Assert.ThrowsAsync<ImportException>(() => accesso.Richiesta("fetchPlaylist", "{}", "/playlist/abc"));
        Assert.IsType<ImportError.RateLimited>(errore.Error);
    }

    /// <summary>Un «troppe richieste» di passaggio non fa perdere la playlist: prima la si saltava al primo.</summary>
    [Fact]
    public async Task TroppeRichiesteDiPassaggioSiAspettano()
    {
        var (accesso, pagina) = GiaDentro();
        accesso.Attese = [0, 0, 0];
        await accesso.Collega();
        pagina.Risposte.Enqueue(Risposta(429));
        pagina.Risposte.Enqueue(Risposta(503));
        pagina.Risposte.Enqueue(Risposta(200, "{}"));
        var dati = await accesso.Richiesta("fetchPlaylist", "{}", "/playlist/abc");
        Assert.Equal("{}", System.Text.Encoding.UTF8.GetString(dati));
    }

    [Fact]
    public async Task RichiesteFuoriDaSpotifyNonSInsegnano()
    {
        var (accesso, pagina) = GiaDentro();
        await accesso.Collega();
        pagina.Manda(Vista("fetchPlaylist", new { uri = "x" }, "http://api-partner.spotify.com/pathfinder/v2/query"));
        pagina.Manda(Vista("fetchPlaylist", new { uri = "x" }, "https://api-partner.spotify.com.example.com/pathfinder/v2/query"));
        pagina.Manda("non è JSON");
        var errore = await Assert.ThrowsAsync<ImportException>(() => accesso.Richiesta("fetchPlaylist", "{}", null));
        Assert.IsType<ImportError.ShapeChanged>(errore.Error);
    }

    [Fact]
    public async Task LaLibreriaDiSpotifyLettaDallaPagina()
    {
        // la risposta vera del lettore (accorciata a due brani, più un episodio), la stessa delle prove di PlayerImport
        var (accesso, pagina) = GiaDentro();
        await accesso.Collega();
        pagina.Risposte.Enqueue(Risposta(200, System.IO.File.ReadAllText(Fixture("spotify_web_fetchPlaylist.json"))));
        var libreria = new SpotifyWebLibrary(new TrasportoSpotify(accesso));
        var letto = await libreria.PlaylistAsync(new SpotifyWebApi.PlaylistSummary("37i9dQZF1DXcBWIGoYBM5M", "Today's Top Hits", TrackCount: 3));
        Assert.Equal(["Babydoll", "Jamie Miller"], new[] { letto.Collections[0].Items[0].Title, letto.Collections[0].Items[0].Artist });
        Assert.Equal(2, letto.Collections[0].Items.Count);
        Assert.Equal("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M", (string)JsonNode.Parse(pagina.Valutate.Single().Corpo)!["variables"]!["uri"]!);
    }

    static string Fixture(string nome, [System.Runtime.CompilerServices.CallerFilePath] string qui = "") =>
        Path.Combine(Path.GetDirectoryName(qui)!, "..", "PlayerImport.Tests", "Fixtures", nome);

    [Fact]
    public async Task ScollegareCancellaLaSessioneEChiudeLaPagina()
    {
        var (accesso, pagina) = GiaDentro();
        await accesso.Collega();
        await accesso.Scollega();
        Assert.False(accesso.Collegato);
        // come sul Mac: prima si cancella il profilo (la sessione di Spotify compresa), poi si chiude
        Assert.Equal(["svuota", "chiudi"], pagina.Fatti.TakeLast(2));
    }

    [Fact]
    public async Task ScollegareSenzaPaginaApertaCancellaComunque()
    {
        var pagina = new PaginaFinta();
        var aperte = 0;
        var accesso = new AccessoSpotify(() => { aperte++; return Task.FromResult<IPaginaSpotify>(pagina); });
        await accesso.Scollega();
        Assert.Equal(1, aperte);
        Assert.Equal(["svuota", "chiudi"], pagina.Fatti);
    }
}

// MARK: - I finti

/// <summary>Una libreria in memoria che non toglie i doppioni da sola: i doppioni li deve evitare l'importazione.</summary>
sealed class LibreriaFinta : IServizioLibreria
{
    public List<Raccolta> Liste { get; } = [];
    /// <summary>I cuori, il più recente in cima (come il server).</summary>
    public List<Track> Amati { get; } = [];
    public List<Album> Salvati { get; } = [];
    public List<Artist> Seguiti { get; } = [];
    int contatore;

    public Task<IReadOnlyList<Raccolta>> Playlist() => Task.FromResult<IReadOnlyList<Raccolta>>(Liste.ToList());
    public Task<Raccolta> Playlist(string id) => Task.FromResult(Liste.Single(l => l.Id == id));
    public Task<IReadOnlyList<Raccolta>> CercaPlaylist(string testo) => Task.FromResult<IReadOnlyList<Raccolta>>([]);
    public Task<IReadOnlyList<Raccolta>> PlaylistPopolari() => Task.FromResult<IReadOnlyList<Raccolta>>([]);

    public Task<Raccolta> Crea(string nome)
    {
        var nuova = new Raccolta { Id = $"p{++contatore}", Tipo = TipoRaccolta.Playlist, Titolo = nome, Sottotitolo = "", Mia = true };
        Liste.Add(nuova);
        return Task.FromResult(nuova);
    }

    public Task Salva(Raccolta raccolta) { Cambia(raccolta.Id, r => raccolta with { Voci = r.Voci }); return Task.CompletedTask; }
    public Task<Uri?> ImpostaCopertina(string id, Uri? file) => Task.FromResult<Uri?>(null);
    public Task Elimina(string id) { Liste.RemoveAll(l => l.Id == id); return Task.CompletedTask; }

    public Task Aggiungi(IReadOnlyList<Track> brani, string id)
    {
        Cambia(id, r => r with { Voci = r.Voci.Concat(brani.Select(b => new VoceRaccolta($"v{++contatore}", b))).ToList() });
        return Task.CompletedTask;
    }

    public Task Togli(IReadOnlyList<string> voci, string id) { Cambia(id, r => r with { Voci = r.Voci.Where(v => !voci.Contains(v.Id)).ToList() }); return Task.CompletedTask; }

    public Task Sposta(string voce, string? dopo, string id)
    {
        Cambia(id, r =>
        {
            var voci = r.Voci.ToList();
            var mossa = voci.Single(v => v.Id == voce);
            voci.Remove(mossa);
            voci.Insert(dopo is null ? 0 : voci.FindIndex(v => v.Id == dopo) + 1, mossa);
            return r with { Voci = voci };
        });
        return Task.CompletedTask;
    }

    public Task<IReadOnlyList<Track>> Preferiti() => Task.FromResult<IReadOnlyList<Track>>(Amati.ToList());
    public Task ImpostaPreferito(bool preferito, Track brano) { if (preferito) Amati.Insert(0, brano); else Amati.RemoveAll(b => b.Key == brano.Key); return Task.CompletedTask; }
    public Task<IReadOnlyList<Album>> AlbumSalvati() => Task.FromResult<IReadOnlyList<Album>>(Salvati.ToList());
    public Task<IReadOnlyList<Artist>> ArtistiSeguiti() => Task.FromResult<IReadOnlyList<Artist>>(Seguiti.ToList());
    public Task ImpostaSalvato(bool salvato, Album album) { if (salvato) Salvati.Add(album); return Task.CompletedTask; }
    public Task ImpostaSeguito(bool seguito, Artist artista) { if (seguito) Seguiti.Add(artista); return Task.CompletedTask; }
    public Task ImpostaCollaboratori(IReadOnlyList<Persona> collaboratori, string id) => Task.CompletedTask;

    void Cambia(string id, Func<Raccolta, Raccolta> cambia)
    {
        var posto = Liste.FindIndex(l => l.Id == id);
        Liste[posto] = cambia(Liste[posto]);
    }
}

/// <summary>Il catalogo in memoria di PlayerImport, più un album e un artista da salvare.</summary>
sealed class CatalogoFinto(IReadOnlyList<Track> brani, double ritardo) : ICatalogoImportazione
{
    readonly InMemoryImportCatalog dentro = new(brani, delay: ritardo);
    static readonly Album[] Dischi = [new() { Id = "dz:mezz", Title = "Mezzanine", Artists = [new ArtistRef("Massive Attack")] }];
    static readonly Artist[] Artisti = [new() { Id = "dz:port", Name = "Portishead" }];

    public Task<Track?> TrackAsync(string isrc, CancellationToken cancellationToken = default) => dentro.TrackAsync(isrc, cancellationToken);
    public Task<IReadOnlyList<Track>> SearchAsync(string title, string artist, int limit, CancellationToken cancellationToken = default) =>
        dentro.SearchAsync(title, artist, limit, cancellationToken);
    public Task<ImportedTrack?> EnrichAsync(string sourceService, string sourceId, CancellationToken cancellationToken = default) =>
        dentro.EnrichAsync(sourceService, sourceId, cancellationToken);
    public Task<Album?> AlbumAsync(ImportedAlbum cercato, CancellationToken annulla = default) =>
        Task.FromResult(Dischi.FirstOrDefault(d => Normalize.Fold(d.Title) == Normalize.Fold(cercato.Title)));
    public Task<Artist?> ArtistaAsync(ImportedArtist cercato, CancellationToken annulla = default) =>
        Task.FromResult(Artisti.FirstOrDefault(a => Normalize.Fold(a.Name) == Normalize.Fold(cercato.Name)));
}

/// <summary>La libreria di Spotify letta dalla pagina, finta: due playlist (una di un altro), cuori, un album, un artista.</summary>
sealed class SpotifyFinto : ISpotifyLibraryReading
{
    public Exception? Errore { get; set; }
    public List<string> Lette { get; } = [];

    static ImportBundle Pacco(string nome, CollectionKind tipo, params ImportedTrack[] brani) =>
        new([new ImportedCollection(nome, tipo, ImportOrigin.SpotifyApi, items: brani)]);

    public Task<SpotifyWebApi.Overview> OverviewAsync(CancellationToken cancellationToken = default)
    {
        if (Errore is not null) throw Errore;
        return Task.FromResult(new SpotifyWebApi.Overview(2,
            [new SpotifyWebApi.PlaylistSummary("mia", "Night drive", TrackCount: 2) { OwnerId = "me" },
             new SpotifyWebApi.PlaylistSummary("altrui", "Their mix", Owner: "x") { OwnerId = "x" }], 1, 1, "me"));
    }

    public Task<ImportBundle> PlaylistAsync(SpotifyWebApi.PlaylistSummary summary, CancellationToken cancellationToken = default)
    {
        Lette.Add("playlist:" + summary.Id);
        return Task.FromResult(Pacco(summary.Name, CollectionKind.Playlist, new ImportedTrack("Teardrop", "Massive Attack"), new ImportedTrack("Heroes", "David Bowie")));
    }

    public Task<ImportBundle> LikedSongsAsync(CancellationToken cancellationToken = default)
    {
        Lette.Add("liked");
        return Task.FromResult(Pacco("Liked Songs", CollectionKind.Liked, new ImportedTrack("Glory Box", "Portishead"), new ImportedTrack("Teardrop", "Massive Attack")));
    }

    public Task<ImportBundle> SavedAlbumsAsync(CancellationToken cancellationToken = default)
    {
        Lette.Add("albums");
        return Task.FromResult(new ImportBundle([new ImportedCollection("Saved Albums", CollectionKind.Albums, ImportOrigin.SpotifyApi,
            albums: [new ImportedAlbum("Mezzanine", "Massive Attack")])]));
    }

    public Task<ImportBundle> FollowedArtistsAsync(CancellationToken cancellationToken = default)
    {
        Lette.Add("artists");
        return Task.FromResult(new ImportBundle([new ImportedCollection("Followed Artists", CollectionKind.Artists, ImportOrigin.SpotifyApi,
            artists: [new ImportedArtist("Portishead")])]));
    }
}

/// <summary>La libreria di YouTube Music letta dalla pagina, finta.</summary>
sealed class YouTubeFinto : IYouTubeLibraryReading
{
    public Exception? Errore { get; set; }
    public List<string> Lette { get; } = [];

    public Task<YouTubeLibrary.Overview> OverviewAsync(CancellationToken cancellationToken = default) =>
        Task.FromResult(new YouTubeLibrary.Overview(YouTubeMusicWebLibrary.LikesId, 3,
            [new YouTubeLibrary.PlaylistSummary("treno", "in treno", ItemCount: 2), new YouTubeLibrary.PlaylistSummary("vuota", "nothing yet", ItemCount: 0)],
            YouTubeMusicWebLibrary.LikesTitle));

    public Task<ImportBundle> PlaylistAsync(YouTubeLibrary.PlaylistSummary summary, CancellationToken cancellationToken = default)
    {
        if (Errore is not null) throw Errore;
        Lette.Add(summary.Id);
        return Task.FromResult(new ImportBundle([new ImportedCollection(summary.Title, CollectionKind.Playlist, ImportOrigin.YouTubeWeb,
            items: [new ImportedTrack("Heroes", "David Bowie"), new ImportedTrack("Glory Box", "Portishead")])]));
    }

    public Task<ImportBundle> LikesAsync(YouTubeLibrary.Overview overview, CancellationToken cancellationToken = default)
    {
        if (Errore is not null) throw Errore;
        Lette.Add("liked");
        return Task.FromResult(new ImportBundle());
    }
}

/// <summary>Il lettore web visto dall'importazione: le risposte in fila, poi «accesso mancante».</summary>
sealed class SitoFinto : ISitoImportazione
{
    public bool? Entrato { get; set; }
    public Queue<Func<byte[]>> Risposte { get; } = new();
    public int Chiamate { get; private set; }
    public int Entrate { get; private set; }

    public Task<byte[]> SfogliaLibreria(string? browseId, string? continuation, CancellationToken annulla)
    {
        Chiamate++;
        return Risposte.Count > 0 ? Task.FromResult(Risposte.Dequeue()()) : throw new ImportException(ImportError.Unauthorized);
    }

    public Task EntraEAspetta(CancellationToken annulla)
    {
        Entrate++;
        Entrato = true;
        return Task.CompletedTask;
    }

    public Task<IPaginaSpotify> ApriPaginaSpotify() => throw new NotSupportedException();
}

/// <summary>La pagina di Spotify finta: annota cosa le si chiede e manda i messaggi che il lettore manderebbe.</summary>
sealed class PaginaFinta : IPaginaSpotify
{
    readonly object lucchetto = new();
    readonly List<string> fatti = [];
    public List<string> Fatti { get { lock (lucchetto) return fatti.ToList(); } }
    public Action<Uri>? AlCarica { get; set; }
    public volatile bool Cookie;
    public Queue<string> Risposte { get; } = new();
    public List<(string Indirizzo, Dictionary<string, string> Intestazioni, string Corpo)> Valutate { get; } = [];

    public event Action<string>? Messaggio;
    public event Action? Chiusa;

    void Annota(string fatto) { lock (lucchetto) fatti.Add(fatto); }

    public void Carica(Uri indirizzo)
    {
        Annota("carica " + indirizzo.AbsoluteUri);
        AlCarica?.Invoke(indirizzo);
    }

    public void Mostra() => Annota("mostra");
    public void Nascondi() => Annota("nascondi");

    public Task<string?> Valuta(string corpo, IReadOnlyList<KeyValuePair<string, object?>> argomenti, CancellationToken annulla)
    {
        var valori = argomenti.ToDictionary(a => a.Key, a => a.Value);
        Valutate.Add(((string)valori["url"]!, (Dictionary<string, string>)valori["headers"]!, (string)valori["body"]!));
        return Task.FromResult<string?>(Risposte.Count > 0 ? Risposte.Dequeue() : null);
    }

    public Task<bool> HaAccesso() => Task.FromResult(Cookie);

    public Task Svuota()
    {
        Annota("svuota");
        Cookie = false;
        return Task.CompletedTask;
    }

    public void Chiudi()
    {
        Annota("chiudi");
        Chiusa?.Invoke();
    }

    public void Manda(string testo) => Messaggio?.Invoke(testo);
    public void ChiusaDallaPersona() => Chiusa?.Invoke();
}
