// Traduzione di apps/mac/Sources/App/Stato/Importazione.swift. Qui non entrano AppModel, viste o Scaffale: solo i
// tipi dei servizi, così le prove usano proprio questo file con una libreria finta accanto. Il collegamento con l'app
// sta in ImportazioneApp.cs. Apple Music non c'è: su Windows non ha MusicKit, la sua libreria arriva dal file XML.
using System.Globalization;
using System.Text.Json;
using PlayerImport;
using PlayerModels;
using ClientIdentity = PlayerImport.ClientIdentity;

namespace App.Stato;

/// <summary>
/// Porta nella libreria quello che una persona ha esportato da un altro servizio, una playlist da un link pubblico o
/// la libreria dell'account collegato: legge, cerca ogni brano nel catalogo, poi scrive playlist, cuori, album e
/// artisti attraverso il servizio della libreria (quello di prova o quello del server, è uguale). Tiene l'ultima
/// importazione per chiudere i brani incerti.
///
/// Si usa da un filo solo (quello dell'interfaccia nell'app): l'avanzamento arriva su quel filo.
/// </summary>
public sealed partial class Importazione
{
    /// <summary>Il link finto dei fogli di prova (<c>PROVA_IMPORTA</c>): quello non si legge davvero.</summary>
    public const string LinkDiProva = "https://example.com/playlist/notti";

    LinkImporter lettore;
    readonly HttpClient? rete;
    public ClientIdentity Identita { get; }
    /// <summary>
    /// Chiamato prima di accendere dei cuori nella libreria, e per spegnerli se la scrittura si ferma: il lettore deve
    /// conoscerli prima, se no chi allinea i cuori li toglierebbe.
    /// </summary>
    public Action<IReadOnlyList<string>, bool>? Cuori { get; set; }
    /// <summary>Vero quando l'ultima importazione (o l'ultima scelta) ha cambiato qualcosa nella libreria.</summary>
    public bool HaScritto { get; private set; }

    /// <summary>Dove resta quale playlist ha creato ogni importazione; null per tenerlo solo in memoria (le prove).</summary>
    readonly string? archivio;
    readonly Dictionary<string, string> registro = new(StringComparer.Ordinal);
    Sessione? sessione;
    int contatore;

    /// <param name="rete">La rete dei link e dei titoli di YouTube; senza, quella di serie di PlayerImport.</param>
    public Importazione(ClientIdentity identita, string? archivio, HttpClient? rete = null)
    {
        Identita = identita;
        this.archivio = archivio;
        this.rete = rete;
        lettore = new LinkImporter(identita, rete);
        if (archivio is not null && File.Exists(archivio))
        {
            try
            {
                if (JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(archivio), PlayerModels.Json.Options) is { } letto)
                    foreach (var (chiave, valore) in letto) registro[chiave] = valore;
            }
            catch (Exception) { }
        }
    }

    /// <summary>L'adattatore del catalogo, col lettore di Deezer di questa importazione.</summary>
    public CatalogoImportazione Catalogo(PlayerCore.ICatalogProvider provider) => new(provider, lettore.Deezer);

    // MARK: Leggere

    ISpotifyLibraryReading? spotify;
    /// <summary>La libreria di Spotify collegata (dalla pagina di Spotify dentro l'app), o null.</summary>
    public ISpotifyLibraryReading? Spotify
    {
        get => spotify;
        set
        {
            spotify = value;
            // con l'app registrata collegata anche i link alle playlist di Spotify si leggono interi
            lettore = new LinkImporter(Identita, rete, spotify: value as SpotifyWebApi);
        }
    }

    /// <summary>La libreria di YouTube Music collegata (dalla pagina del sito, con l'accesso del lettore), o null.</summary>
    public IYouTubeLibraryReading? YouTube { get; set; }
    /// <summary>Una chiave delle YouTube Data API, facoltativa: senza, i titoli delle playlist di Takeout arrivano dall'oEmbed.</summary>
    public string? ChiaveYouTube { get; set; }

    /// <summary>
    /// L'ultima lettura: quello che c'era nei file e nel link, e le panoramiche degli account (le cui raccolte si
    /// leggono solo se scelte).
    /// </summary>
    sealed record Lettura(ImportBundle Letto, IReadOnlyList<string> AvvisiLink, SpotifyWebApi.Overview? Spotify, YouTubeLibrary.Overview? YouTube,
                          IReadOnlyDictionary<string, ImportedTrack> Titoli);
    Lettura? lettura;

    /// <summary>Legge file, link e account collegati, e dice cosa c'è. Non scrive niente.</summary>
    public async Task<AnteprimaImportazione> Leggi(IReadOnlyList<Uri> file, string? link, Action<double, string>? avanzamento = null,
                                                   CancellationToken annulla = default)
    {
        avanzamento ??= (_, _) => { };
        lettura = null;
        var indirizzo = (link ?? "").Trim();
        if (file.Count == 0 && indirizzo.Length == 0 && Spotify is null && YouTube is null)
            throw new Avviso("Connect an account, choose a file or paste a link.");

        var letto = new ImportBundle();
        var avvisiLink = new List<string>();
        if (file.Count > 0)
        {
            avanzamento(0, "Reading the files");
            try { letto.Append(await LeggiFile(file, annulla)); }
            catch (Exception) when (!annulla.IsCancellationRequested)
            {
                throw new Avviso("A file couldn't be opened. Check that it's still there and try again.");
            }
        }
        if (indirizzo.Length > 0)
        {
            avanzamento(0.3, "Opening the playlist page");
            try
            {
                letto.Append(await lettore.ReadAsync(indirizzo, annulla));
            }
            catch (Exception e) when (e is not Avviso)
            {
                // fermata a metà: la richiesta può tornare come errore di rete, ma resta una fermata
                annulla.ThrowIfCancellationRequested();
                // un link sbagliato accanto a dei file buoni è solo un avviso
                if (file.Count == 0 && Spotify is null && YouTube is null) throw new Avviso(Spiega(e));
                avvisiLink.Add(Spiega(e));
            }
        }
        SpotifyWebApi.Overview? panoramica = null;
        if (Spotify is { } libreriaSpotify)
        {
            avanzamento(0.6, "Reading your Spotify library");
            try
            {
                panoramica = await libreriaSpotify.OverviewAsync(annulla);
            }
            catch (Exception e) when (e is not Avviso)
            {
                annulla.ThrowIfCancellationRequested();
                Spotify = null;
                var frase = NonAutorizzato(e) ? "Your Spotify access expired. Connect your account again."
                    : $"Your Spotify library couldn't be read. {Spiega(e)}";
                if (file.Count == 0 && indirizzo.Length == 0 && YouTube is null) throw new Avviso(frase);
                avvisiLink.Add(frase);
            }
        }
        YouTubeLibrary.Overview? libreriaYouTube = null;
        if (YouTube is { } youtube)
        {
            avanzamento(0.8, "Reading your YouTube Music library");
            try
            {
                libreriaYouTube = await youtube.OverviewAsync(annulla);
            }
            catch (Exception e) when (e is not Avviso)
            {
                annulla.ThrowIfCancellationRequested();
                YouTube = null;
                var frase = NonAutorizzato(e) ? "You're not signed in to YouTube Music anymore. Connect it again."
                    : $"Your YouTube Music library couldn't be read. {Spiega(e)}";
                if (file.Count == 0 && indirizzo.Length == 0 && panoramica is null) throw new Avviso(frase);
                avvisiLink.Add(frase);
            }
        }
        annulla.ThrowIfCancellationRequested();

        var voci = letto.Rows.Select(riga => new AnteprimaImportazione.Voce(
            "f" + riga.Id, Tipo(riga.Kind), Nome(riga.Kind, riga.Name, letto.Collections[int.Parse(riga.Id, CultureInfo.InvariantCulture)].Origin),
            riga.Count, riga.ArtworkUrl)).ToList();
        if (panoramica is not null)
        {
            if (panoramica.LikedCount > 0) voci.Add(new("s:liked", AnteprimaImportazione.Tipo.Preferiti, "Liked songs", panoramica.LikedCount));
            // senza conteggio si mostra lo stesso: le playlist degli altri spesso non lo dicono
            foreach (var lista in panoramica.Playlists.Where(l => l.TrackCount != 0 || !panoramica.CanReadTracks(l)))
                voci.Add(new("s:p:" + lista.Id, AnteprimaImportazione.Tipo.Playlist, lista.Name, lista.TrackCount ?? 0, lista.ArtworkUrl,
                    panoramica.CanReadTracks(lista) ? null : "Spotify only shares playlists you made. Add your Spotify data export to bring them."));
            if (panoramica.AlbumCount > 0) voci.Add(new("s:albums", AnteprimaImportazione.Tipo.Album, "Saved albums", panoramica.AlbumCount));
            if (panoramica.ArtistCount > 0) voci.Add(new("s:artists", AnteprimaImportazione.Tipo.Artisti, "Followed artists", panoramica.ArtistCount));
        }
        if (libreriaYouTube is not null)
        {
            if (libreriaYouTube.LikedCount > 0)
                voci.Add(new("y:liked", AnteprimaImportazione.Tipo.Preferiti, libreriaYouTube.LikesTitle, libreriaYouTube.LikedCount));
            foreach (var lista in libreriaYouTube.Playlists.Where(l => l.ItemCount != 0))
                voci.Add(new("y:p:" + lista.Id, AnteprimaImportazione.Tipo.Playlist, lista.Title, lista.ItemCount ?? 0, lista.ArtworkUrl));
        }
        var avvisi = avvisiLink.Concat(Avvisi(letto)).ToList();
        if (voci.Count == 0) throw new Avviso(avvisi.Count == 0 ? "Nothing to import was found." : string.Join(" ", avvisi));
        lettura = new Lettura(letto, avvisiLink, panoramica, libreriaYouTube, YouTubeTitles.Library(letto));
        avanzamento(1, "");
        return new AnteprimaImportazione(voci, avvisi);
    }

    // MARK: Importare

    /// <summary>Legge e porta tutto quello che si può portare, senza scelta (le prove senza finestre).</summary>
    public async Task<EsitoImportazione> Importa(IReadOnlyList<Uri> file, string? link, IServizioLibreria libreria, ICatalogoImportazione catalogo, string ambito,
                                                 Action<double, string> avanzamento, CancellationToken annulla = default)
    {
        var anteprima = await Leggi(file, link, null, annulla);
        return await Importa(anteprima.Sceglibili.Select(v => v.Id).ToHashSet(), libreria, catalogo, ambito, avanzamento, annulla);
    }

    /// <summary>Porta nella libreria solo le righe scelte dell'ultima lettura.</summary>
    /// <param name="ambito">Chi possiede la libreria (tipo di servizio e account): le playlist create si riusano solo lì.</param>
    public async Task<EsitoImportazione> Importa(IReadOnlySet<string> scelte, IServizioLibreria libreria, ICatalogoImportazione catalogo, string ambito,
                                                 Action<double, string> avanzamento, CancellationToken annulla = default)
    {
        HaScritto = false;
        if (lettura is not { } letta) throw new Avviso("Read your files again, then choose what to import.");
        if (scelte.Count == 0) throw new Avviso("Choose at least one list to import.");

        // 1. Le raccolte scelte: quelle dei file subito, quelle degli account lette adesso
        var letto = letta.Letto.Selecting(scelte.Where(s => s.StartsWith('f')).Select(s => s[1..]).ToHashSet());
        var avvisi = letta.AvvisiLink.ToList();
        var daSpotify = scelte.Where(s => s.StartsWith("s:", StringComparison.Ordinal)).OrderBy(OrdineSpotify).ThenBy(s => s, StringComparer.Ordinal).ToList();
        var daYouTube = scelte.Where(s => s.StartsWith("y:", StringComparison.Ordinal))
            .OrderBy(s => s == "y:liked" ? 0 : 1).ThenBy(s => s, StringComparer.Ordinal).ToList();
        var senzaTitolo = YouTubeTitles.UntitledCount(letto);
        // la parte prima del confronto: un po' per gli account, di più per i titoli di YouTube (una richiesta a video)
        var quotaPrima = (daSpotify.Count == 0 && daYouTube.Count == 0 ? 0 : 0.08) + (senzaTitolo == 0 ? 0 : 0.3);
        var lettureAccount = daSpotify.Count + daYouTube.Count;
        if (Spotify is { } libreriaSpotify && letta.Spotify is { } panoramica && daSpotify.Count > 0)
        {
            for (var posto = 0; posto < daSpotify.Count; posto++)
            {
                annulla.ThrowIfCancellationRequested();
                avanzamento(0.08 * posto / lettureAccount, "Reading your Spotify library");
                var scelta = daSpotify[posto];
                try
                {
                    switch (scelta)
                    {
                        case "s:liked": letto.Append(await libreriaSpotify.LikedSongsAsync(annulla)); break;
                        case "s:albums": letto.Append(await libreriaSpotify.SavedAlbumsAsync(annulla)); break;
                        case "s:artists": letto.Append(await libreriaSpotify.FollowedArtistsAsync(annulla)); break;
                        default:
                            var id = scelta["s:p:".Length..];
                            if (panoramica.Playlists.FirstOrDefault(l => l.Id == id) is { } lista && panoramica.CanReadTracks(lista))
                                letto.Append(await libreriaSpotify.PlaylistAsync(lista, annulla));
                            break;
                    }
                }
                catch (Exception e) when (e is not Avviso)
                {
                    annulla.ThrowIfCancellationRequested();
                    if (NonAutorizzato(e)) throw new Avviso("Your Spotify access expired. Connect your account again.");
                    // il nome della lista che manca, così si sa quale reimportare
                    avvisi.Add($"{NomeSpotify(scelta, panoramica)} couldn't be read from Spotify. {Spiega(e)} Import it again to bring it.");
                }
            }
        }
        if (YouTube is { } youtube && letta.YouTube is { } libreriaYouTube && daYouTube.Count > 0)
        {
            for (var posto = 0; posto < daYouTube.Count; posto++)
            {
                annulla.ThrowIfCancellationRequested();
                avanzamento(0.08 * (daSpotify.Count + posto) / lettureAccount, "Reading your YouTube Music library");
                var scelta = daYouTube[posto];
                try
                {
                    if (scelta == "y:liked") letto.Append(await youtube.LikesAsync(libreriaYouTube, annulla));
                    else if (libreriaYouTube.Playlists.FirstOrDefault(l => "y:p:" + l.Id == scelta) is { } lista)
                        letto.Append(await youtube.PlaylistAsync(lista, annulla));
                }
                catch (Exception e) when (e is not Avviso)
                {
                    annulla.ThrowIfCancellationRequested();
                    if (NonAutorizzato(e)) throw new Avviso("You're not signed in to YouTube Music anymore. Connect it again.");
                    avvisi.Add($"Part of your YouTube Music library couldn't be read. {Spiega(e)}");
                }
            }
        }
        if (senzaTitolo > 0)
        {
            var inizio = daSpotify.Count == 0 && daYouTube.Count == 0 ? 0 : 0.08;
            var titoli = new YouTubeTitles(Identita, rete, ChiaveYouTube);
            // i titoli arrivano da altri fili: l'avanzamento torna su quello di chi ha chiamato
            var filo = SynchronizationContext.Current;
            void Passo(int fatti, int tutti)
            {
                void Di() => avanzamento(inizio + 0.3 * fatti / Math.Max(1, tutti), $"Looking up song titles on YouTube, {fatti} of {tutti}");
                if (filo is null) Di(); else filo.Post(_ => Di(), null);
            }
            try
            {
                letto = await titoli.FillAsync(letto, letta.Titoli, Passo, annulla);
            }
            catch (Exception e) when (e is not Avviso)
            {
                annulla.ThrowIfCancellationRequested();
                throw new Avviso($"The song titles couldn't be found on YouTube. {Spiega(e)}");
            }
        }
        annulla.ThrowIfCancellationRequested();
        avvisi.AddRange(Avvisi(letto));
        if (letto.Collections.Count == 0) throw new Avviso(avvisi.Count == 0 ? "Nothing to import was found." : string.Join(" ", avvisi));
        void Resto(double quota, string voce) => avanzamento(quotaPrima + (1 - quotaPrima) * quota, voce);
        return await Scrivi(letto, avvisi, libreria, catalogo, ambito, Resto, annulla);
    }

    /// <summary>Come si chiama, per chi legge, una scelta della libreria di Spotify.</summary>
    static string NomeSpotify(string scelta, SpotifyWebApi.Overview panoramica) => scelta switch
    {
        "s:liked" => "Liked songs",
        "s:albums" => "Saved albums",
        "s:artists" => "Followed artists",
        _ => panoramica.Playlists.FirstOrDefault(l => l.Id == scelta["s:p:".Length..])?.Name ?? "A playlist",
    };

    static int OrdineSpotify(string id) => id switch { "s:liked" => 0, "s:albums" => 2, "s:artists" => 3, _ => 1 };

    /// <summary>
    /// Confronta col catalogo e scrive, una raccolta alla volta: ogni playlist finisce nella libreria appena è confrontata
    /// (traduzione dello scrivi del Mac). Prima si scriveva tutto alla fine, dopo il confronto di ogni brano di ogni
    /// raccolta: con una libreria grande bastava un intoppo verso la fine, o chiudere l'app, per non trovarsi niente.
    /// Così quello che è fatto resta, e importando di nuovo si riprende da lì. <c>avanzamento</c> va da 0 a 1 per questa parte.
    /// </summary>
    async Task<EsitoImportazione> Scrivi(ImportBundle letto, List<string> avvisi, IServizioLibreria libreria, ICatalogoImportazione catalogo, string ambito,
                                         Action<double, string> avanzamento, CancellationToken annulla)
    {
        // Di un album o di un artista si salva la voce, non i suoi brani.
        var raccolte = letto.Collections.Select(r => r.Kind is CollectionKind.Albums or CollectionKind.Artists ? r with { Items = [] } : r).ToList();
        var totale = (double)Math.Max(1, raccolte.Sum(r => r.Items.Count + r.Albums.Count + r.Artists.Count));
        var artisti = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var voce in raccolte.SelectMany(r => r.Items)) artisti.TryAdd(voce.Title, voce.Artist);
        // quanto è fatto, in brani, album e artisti: la barra va da 0,02 a 0,98 su questo
        var fatti = 0;
        double Quota(int quanti) => 0.02 + 0.96 * quanti / totale;
        // un matcher solo: le ricerche uguali in due playlist si fanno una volta
        var matcher = new ImportMatcher(catalogo);

        contatore++;
        var numero = contatore;
        var liste = new List<EsitoImportazione.Lista>();
        var incerti = new List<EsitoImportazione.Incerto>();
        var fatte = new List<ListaFatta>();
        // le playlist che ci sono già, chieste subito: se il server non risponde lo si dice adesso, non dopo il confronto
        var esistenti = await libreria.Playlist();
        var create = new Dictionary<string, string>(StringComparer.Ordinal);
        Impronte? amati = null;
        HashSet<string>? salvati = null, seguitiPrima = null;

        for (var posto = 0; posto < raccolte.Count; posto++)
        {
            annulla.ThrowIfCancellationRequested();
            var importata = raccolte[posto];
            var nome = Nome(importata.Kind, importata.Name, importata.Origin);

            // 1. Il confronto di questa raccolta
            MatchedCollection raccolta;
            var album = new List<Album?>();
            var seguiti = new List<Artist?>();
            if (importata.Kind is CollectionKind.Playlist or CollectionKind.Liked)
            {
                var base_ = fatti;
                // chi chiude il foglio ferma anche il confronto, che gira in un suo compito
                var corsa = matcher.Start(new ImportBundle([importata]), annulla);
                var ascolto = Ascolta(corsa, artisti, passo => Quota(base_ + passo.Done), avanzamento);
                try
                {
                    raccolta = (await corsa.ResultAsync())[0];
                }
                finally
                {
                    // il flusso finisce col confronto, anche fermato
                    await ascolto;
                }
                annulla.ThrowIfCancellationRequested();
                // il catalogo non ha risposto per qualche brano anche dopo i suoi tentativi: si aspetta un po' e si rifanno
                // solo quelli (le ricerche riuscite restano nel matcher e non si ripetono)
                if (raccolta.Items.Any(NonControllato))
                {
                    avanzamento(Quota(base_ + importata.Items.Count), "Waiting for the catalog, then trying again");
                    await Task.Delay(TimeSpan.FromSeconds(20), annulla);
                    raccolta = await matcher.RematchAsync(raccolta, annulla);
                }
                fatti = base_ + importata.Items.Count;
            }
            else
            {
                raccolta = await matcher.MatchAsync(importata, cancellationToken: annulla);
                foreach (var voce in raccolta.Albums)
                {
                    annulla.ThrowIfCancellationRequested();
                    avanzamento(Quota(fatti), $"{voce.Title}, {voce.Artist}");
                    album.Add(await OppureNiente(() => catalogo.AlbumAsync(voce, annulla), annulla));
                    fatti++;
                }
                foreach (var voce in raccolta.Artists)
                {
                    annulla.ThrowIfCancellationRequested();
                    avanzamento(Quota(fatti), voce.Name);
                    seguiti.Add(await OppureNiente(() => catalogo.ArtistaAsync(voce, annulla), annulla));
                    fatti++;
                }
                annulla.ThrowIfCancellationRequested();
            }

            // 2. Subito nella libreria. Una raccolta che non si riesce a salvare non ferma le altre: diventa un avviso.
            // Importando di nuovo si riprende da lì (la playlist creata si riusa, i brani già dentro non si ripetono).
            avanzamento(Quota(fatti), $"Saving {nome}");
            var fatta = new ListaFatta(nome, raccolta.Kind, raccolta);
            var id = $"{numero}.{posto}";
            try
            {
                switch (raccolta.Kind)
                {
                    case CollectionKind.Playlist:
                    {
                        // i brani non trovati restano fuori dalla playlist: compaiono fra i mancanti
                        var prima = raccolta.Report;
                        if (prima.Matched + prima.Uncertain == 0)
                        {
                            avvisi.Add(raccolta.Items.Any(NonControllato)
                                ? $"{nome} couldn't be checked against the catalog. Import it again later."
                                : $"{nome}: none of the songs are in the catalog, so the playlist wasn't made.");
                        }
                        else
                        {
                            var (playlist, riusata, nuova) = await Playlist(raccolta, nome, esistenti, create, libreria, ambito);
                            fatta.Playlist = playlist;
                            // appena creata è vuota: si legge solo quella che c'era già (una richiesta in meno a playlist)
                            var presenti = new Impronte(nuova ? [] : (await libreria.Playlist(playlist)).Voci.Select(v => v.Brano));
                            GiaScelti(fatta, presenti);
                            var nuovi = new List<Track>();
                            foreach (var voce in raccolta.Items.Where(v => v.IsMatched))
                            {
                                fatta.Posti[voce.Id] = voce.Track;
                                if (presenti.Aggiungi(voce.Track)) nuovi.Add(voce.Track);
                            }
                            if (nuovi.Count > 0)
                            {
                                await libreria.Aggiungi(nuovi, playlist);
                                HaScritto = true;
                            }
                            if (riusata)
                                avvisi.Add(nuovi.Count == 0 ? $"{nome} was imported before. Nothing new to add."
                                    : $"{nome} was imported before, so only the {Quanti(nuovi.Count, "new song")} were added.");
                        }
                        var conto = fatta.Raccolta.Report;
                        liste.Add(new(id, nome, conto.Matched, conto.Uncertain, conto.Missing));
                        break;
                    }
                    case CollectionKind.Liked:
                    {
                        amati ??= new Impronte(await libreria.Preferiti());
                        GiaScelti(fatta, amati);
                        var nuovi = new List<Track>();
                        foreach (var voce in raccolta.Items.Where(v => v.IsMatched))
                        {
                            fatta.Posti[voce.Id] = voce.Track;
                            if (amati.Aggiungi(voce.Track)) nuovi.Add(voce.Track);
                        }
                        await Accendi(nuovi, libreria, _ => avanzamento(Quota(fatti), $"Saving {nome}"), annulla);
                        var conto = fatta.Raccolta.Report;
                        liste.Add(new(id, nome, conto.Matched, conto.Uncertain, conto.Missing));
                        break;
                    }
                    case CollectionKind.Albums:
                    {
                        salvati ??= (await libreria.AlbumSalvati()).Select(a => a.Id).ToHashSet(StringComparer.Ordinal);
                        for (var i = 0; i < raccolta.Albums.Count; i++)
                        {
                            var trovato = album[i];
                            fatta.Album.Add((raccolta.Albums[i], trovato));
                            if (trovato is null || !salvati.Add(trovato.Id)) continue;
                            annulla.ThrowIfCancellationRequested();
                            await libreria.ImpostaSalvato(true, trovato);
                            HaScritto = true;
                        }
                        var presi = album.Count(a => a is not null);
                        liste.Add(new(id, nome, presi, 0, raccolta.Albums.Count - presi, DiBrani: false));
                        break;
                    }
                    case CollectionKind.Artists:
                    {
                        seguitiPrima ??= (await libreria.ArtistiSeguiti()).Select(a => a.Id).ToHashSet(StringComparer.Ordinal);
                        for (var i = 0; i < raccolta.Artists.Count; i++)
                        {
                            var trovato = seguiti[i];
                            fatta.Artisti.Add((raccolta.Artists[i], trovato));
                            if (trovato is null || !seguitiPrima.Add(trovato.Id)) continue;
                            annulla.ThrowIfCancellationRequested();
                            await libreria.ImpostaSeguito(true, trovato);
                            HaScritto = true;
                        }
                        var presi = seguiti.Count(a => a is not null);
                        liste.Add(new(id, nome, presi, 0, raccolta.Artists.Count - presi, DiBrani: false));
                        break;
                    }
                }
            }
            catch (Exception e) when (e is not OperationCanceledException && !annulla.IsCancellationRequested)
            {
                System.Diagnostics.Trace.WriteLine($"import: raccolta {posto + 1} di {raccolte.Count} non salvata: {Testi.Errore(e)}");
                avvisi.Add($"{nome} couldn't be saved. {Testi.Errore(e)} Import again to finish it.");
                // resta nella sessione senza incerti: i numeri degli incerti delle raccolte dopo indicano il loro posto
                fatte.Add(fatta);
                sessione = new Sessione(numero, fatte.ToList());
                continue;
            }

            incerti.AddRange(fatta.Raccolta.UncertainItems.Select(voce =>
            {
                var cercato = voce.Imported.Artist.Length == 0 ? voce.Imported.Title : $"{voce.Imported.Title}, {voce.Imported.Artist}";
                return new EsitoImportazione.Incerto($"{numero}.{posto}.{voce.Id}", nome, cercato, voce.Candidates.Take(3).Select(c => c.Track).ToList());
            }));
            fatte.Add(fatta);
            // una sessione sempre aggiornata: anche fermandosi a metà, gli incerti di quello che è salvato si chiudono
            sessione = new Sessione(numero, fatte.ToList());
        }
        // brani che il catalogo non ha lasciato controllare neanche al secondo giro: lo si dice, non sono «mancanti»
        var nonControllati = fatte.Sum(f => f.Raccolta.Items.Count(NonControllato));
        if (nonControllati > 0) avvisi.Add($"The catalog didn't answer for {Quanti(nonControllati, "song")}. Import again later to add them.");
        sessione = new Sessione(numero, fatte);
        avanzamento(1, "");
        return new EsitoImportazione(liste, avvisi, incerti);
    }

    /// <summary>Un brano che il catalogo non ha lasciato controllare (troppe richieste, rete): non è detto che manchi.</summary>
    static bool NonControllato(MatchedItem voce) =>
        voce.Outcome is MatchOutcome.Missing { Reason: MissingReason.LookupFailed } && !voce.ChosenByPerson;

    /// <summary>Il progresso del confronto, detto con «Titolo, Artista».</summary>
    static async Task Ascolta(ImportRun corsa, Dictionary<string, string> artisti, Func<ImportProgress, double> quota, Action<double, string> avanzamento)
    {
        await foreach (var passo in corsa.Progress)
        {
            var artista = artisti.GetValueOrDefault(passo.CurrentTitle, "");
            avanzamento(quota(passo), artista.Length == 0 ? passo.CurrentTitle : $"{passo.CurrentTitle}, {artista}");
        }
    }

    /// <summary>Come <c>try?</c>: un album o un artista che non si trova non ferma l'importazione, una fermata sì.</summary>
    static async Task<T?> OppureNiente<T>(Func<Task<T?>> cerca, CancellationToken annulla) where T : class
    {
        try { return await cerca(); }
        catch (Exception) when (!annulla.IsCancellationRequested) { return null; }
    }

    // MARK: Chiudere un incerto

    /// <summary>
    /// Mette il brano scelto dove stava nella sorgente (o lo salta con null). Falso se l'incerto non è di questa
    /// importazione: allora non è roba sua.
    /// </summary>
    public async Task<bool> Risolvi(string id, Track? brano, IServizioLibreria libreria)
    {
        var parti = id.Split('.').Select(p => int.TryParse(p, NumberStyles.None, CultureInfo.InvariantCulture, out var n) ? n : (int?)null).ToList();
        if (parti.Count != 3 || parti.Any(p => p is null) || sessione is not { } s || s.Numero != parti[0] || parti[1] < 0 || parti[1] >= s.Liste.Count) return false;
        HaScritto = false;
        var posto = parti[2]!.Value;
        var lista = s.Liste[parti[1]!.Value];
        if (!lista.Raccolta.Resolve(posto, brano)) return false;
        if (brano is null) return true;
        try
        {
            switch (lista.Tipo)
            {
                case CollectionKind.Liked:
                    var amati = new Impronte(await libreria.Preferiti());
                    if (amati.Aggiungi(brano)) await Accendi([brano], libreria, _ => { }, CancellationToken.None);
                    lista.Posti[posto] = brano;
                    break;
                case CollectionKind.Playlist:
                    if (lista.Playlist is { } playlist) await Metti(brano, posto, lista, playlist, libreria);
                    lista.Posti[posto] = brano;
                    break;
            }
        }
        catch (Exception)
        {
            // il protocollo non lancia: il brano resta da rimettere a mano
        }
        return true;
    }

    /// <summary>Aggiunge il brano in fondo e lo sposta subito dopo il più vicino dei brani che lo precedevano nella sorgente.</summary>
    async Task Metti(Track brano, int posto, ListaFatta lista, string playlist, IServizioLibreria libreria)
    {
        var voci = (await libreria.Playlist(playlist)).Voci;
        if (voci.Any(v => Impronte.Stesso(v.Brano, brano))) return;
        await libreria.Aggiungi([brano], playlist);
        HaScritto = true;
        voci = (await libreria.Playlist(playlist)).Voci;
        if (voci.LastOrDefault(v => Impronte.Stesso(v.Brano, brano)) is not { } nuova) return;
        string? dopo = null;
        foreach (var (_, precedente) in lista.Posti.Where(p => p.Key < posto).OrderByDescending(p => p.Key))
        {
            if (voci.FirstOrDefault(v => v.Id != nuova.Id && Impronte.Stesso(v.Brano, precedente)) is { } voce) { dopo = voce.Id; break; }
        }
        // senza nessuno prima va in cima
        await libreria.Sposta(nuova.Id, dopo, playlist);
    }

    // MARK: Pezzi

    sealed class ListaFatta(string nome, CollectionKind tipo, MatchedCollection raccolta)
    {
        public string Nome { get; } = nome;
        public CollectionKind Tipo { get; } = tipo;
        public MatchedCollection Raccolta { get; } = raccolta;
        public string? Playlist { get; set; }
        /// <summary>Per posizione nella sorgente, il brano messo in playlist o fra i preferiti.</summary>
        public Dictionary<int, Track> Posti { get; } = [];
        public List<(ImportedAlbum Voce, Album? Trovato)> Album { get; } = [];
        public List<(ImportedArtist Voce, Artist? Trovato)> Artisti { get; } = [];
    }

    sealed record Sessione(int Numero, IReadOnlyList<ListaFatta> Liste);

    /// <summary>
    /// Accende i cuori: prima li dice al lettore, poi li scrive. Al contrario, perché chi mette in cima ogni nuovo
    /// cuore finisca con l'ordine della sorgente.
    /// </summary>
    internal async Task Accendi(IReadOnlyList<Track> brani, IServizioLibreria libreria, Action<double> passo, CancellationToken annulla)
    {
        if (brani.Count == 0) return;
        Cuori?.Invoke(brani.Select(b => b.Key).ToList(), true);
        var fila = brani.Reverse().ToList();
        // a pezzi da 500 alla volta (una richiesta per pezzo, non una a brano): mille cuori uno per uno passavano il
        // limite di richieste del server e l'import si fermava a metà
        const int pezzo = 500;
        var scritti = 0;
        try
        {
            while (scritti < fila.Count)
            {
                annulla.ThrowIfCancellationRequested();
                var fine = Math.Min(scritti + pezzo, fila.Count);
                await libreria.ImportaPreferiti(fila.GetRange(scritti, fine - scritti));
                scritti = fine;
                HaScritto = true;
                passo((double)scritti / fila.Count);
            }
        }
        catch (Exception)
        {
            Cuori?.Invoke(fila.Skip(scritti).Select(b => b.Key).ToList(), false);
            throw;
        }
    }

    /// <summary>
    /// Un incerto con uno dei candidati già nella playlist (o fra i cuori): è stato scelto in un'importazione
    /// precedente, e non si richiede.
    /// </summary>
    static void GiaScelti(ListaFatta fatta, Impronte presenti)
    {
        foreach (var voce in fatta.Raccolta.UncertainItems)
        {
            if (voce.Candidates.FirstOrDefault(c => presenti.Contiene(c.Track))?.Track is not { } scelto) continue;
            fatta.Raccolta.Resolve(voce.Id, scelto);
            fatta.Posti[voce.Id] = scelto;
        }
    }

    /// <summary>
    /// La playlist in cui scrivere: quella creata da un'importazione precedente della stessa sorgente, se c'è ancora,
    /// è mia e ha lo stesso nome; se no una nuova.
    /// </summary>
    /// <c>Nuova</c> è vero solo per quella creata adesso, ancora vuota.
    async Task<(string Id, bool Riusata, bool Nuova)> Playlist(MatchedCollection raccolta, string nome, IReadOnlyList<Raccolta> esistenti,
                                                               Dictionary<string, string> create, IServizioLibreria libreria, string ambito)
    {
        var chiave = ambito + "|" + Impronta(raccolta);
        if (create.TryGetValue(chiave, out var gia)) return (gia, false, false);
        if (registro.TryGetValue(chiave, out var vecchiaId) && esistenti.FirstOrDefault(r => r.Id == vecchiaId) is { Mia: true } vecchia && vecchia.Titolo == nome)
            return (vecchiaId, true, false);
        var nuova = await libreria.Crea(nome);
        HaScritto = true;
        create[chiave] = nuova.Id;
        registro[chiave] = nuova.Id;
        SalvaRegistro();
        if (raccolta.Description?.Trim() is { Length: > 0 } descrizione)
        {
            try { await libreria.Salva(nuova with { Descrizione = descrizione }); } catch (Exception) { }
        }
        return (nuova.Id, false, true);
    }

    void SalvaRegistro()
    {
        if (archivio is null) return;
        try
        {
            var temporaneo = archivio + ".nuovo";
            File.WriteAllText(temporaneo, JsonSerializer.Serialize(registro, PlayerModels.Json.Options));
            File.Move(temporaneo, archivio, overwrite: true);
        }
        catch (Exception) { }
    }

    /// <summary>Da dove viene una raccolta: provenienza, indirizzo e nome.</summary>
    public static string Impronta(MatchedCollection raccolta) =>
        string.Join("|", raccolta.Origin, raccolta.SourceUrl?.AbsoluteUri ?? "", Normalize.Fold(raccolta.Name));

    /// <summary>I file si leggono lontano dal filo dell'interfaccia: un archivio intero può essere grande.</summary>
    static Task<ImportBundle> LeggiFile(IReadOnlyList<Uri> file, CancellationToken annulla) =>
        Task.Run(() => FileImporter.ReadPaths(file.Select(u => u.IsFile ? u.LocalPath : u.OriginalString)), annulla);

    /// <summary>I nomi delle raccolte come li mostra il foglio, con la maiuscola solo all'inizio.</summary>
    public static string Nome(MatchedCollection raccolta) => Nome(raccolta.Kind, raccolta.Name, raccolta.Origin);

    public static string Nome(CollectionKind tipo, string nome, string origine) => tipo switch
    {
        // i brani della libreria di YouTube Music non sono i suoi «Liked music», che Takeout non esporta
        CollectionKind.Liked => origine == ImportOrigin.YouTubeTakeout && nome == "Library Songs" ? "Library songs"
            : origine == ImportOrigin.YouTubeApi ? "Liked videos" : "Liked songs",
        CollectionKind.Albums => nome == "Saved Albums" ? "Saved albums" : nome,
        CollectionKind.Artists => nome == "Followed Artists" ? "Followed artists" : nome,
        _ => nome == "Uploaded Songs" ? "Uploaded songs" : nome,
    };

    public static AnteprimaImportazione.Tipo Tipo(CollectionKind kind) => kind switch
    {
        CollectionKind.Liked => AnteprimaImportazione.Tipo.Preferiti,
        CollectionKind.Albums => AnteprimaImportazione.Tipo.Album,
        CollectionKind.Artists => AnteprimaImportazione.Tipo.Artisti,
        _ => AnteprimaImportazione.Tipo.Playlist,
    };

    public static string Quanti(int numero, string cosa) => numero == 1 ? $"1 {cosa}" : $"{numero} {cosa}s";

    static bool NonAutorizzato(Exception e) => e is ImportException { Error: ImportError.UnauthorizedCase };

    /// <summary>Gli avvisi della lettura, detti per chi usa l'app: la pagina pubblica di Spotify mostra solo l'inizio.</summary>
    public static List<string> Avvisi(ImportBundle letto)
    {
        var avvisi = letto.Warnings.Where(a => !a.Contains("the public page shows only the first", StringComparison.Ordinal)).Select(Americano).ToList();
        if (letto.Collections.Any(c => c.Origin == ImportOrigin.SpotifyPage && c.Completeness == ImportCompleteness.Partial))
            avvisi.Add("This Spotify link only shows the first 100 songs. Export your data from Spotify to bring the whole playlist.");
        return avvisi;
    }

    /// <summary>Un errore di lettura del link, in parole semplici.</summary>
    public static string Spiega(Exception errore)
    {
        if (errore is not ImportException { Error: var e })
        {
            return errore is HttpRequestException or TimeoutException or OperationCanceledException
                ? "The page couldn't be opened. Check your connection and try again."
                : "The link couldn't be read. Try again, or import a file instead.";
        }
        return e switch
        {
            ImportError.NoHonestReader n => n.Service == MusicService.YouTube ? "YouTube Music links can't be read. Export from Google Takeout instead." : Americano(n.Suggestion),
            ImportError.UnrecognizedLink => "This link can't be read. Paste a public playlist or album link from Spotify, Apple Music or Deezer.",
            ImportError.UnsupportedLinkKind u => $"This kind of {u.Service.DisplayName()} link can't be read. Paste a playlist or album link.",
            ImportError.NotFoundCase => "Nothing was found at this link. Check that the playlist is public.",
            ImportError.NotPublicCase => "This playlist isn't public, so it can't be read from a link. Make it public or import a file.",
            ImportError.RateLimited => "The service is busy right now. Try again in a little while.",
            ImportError.Transport => "The page couldn't be opened. Check your connection and try again.",
            _ => Americano(e.Description),
        };
    }

    /// <summary>Il modulo scrive all'inglese britannico in un paio di punti, e al plurale anche quando la voce è una sola.</summary>
    public static string Americano(string testo)
    {
        var frase = testo.Replace("recognised", "recognized").Replace("catalogue", "catalog");
        if (!frase.StartsWith("1 ", StringComparison.Ordinal) && !frase.Contains(": 1 ", StringComparison.Ordinal)) return frase;
        (string Molti, string Uno)[] cambi =
        [
            ("1 lines", "1 line"), ("1 entries", "1 entry"), ("1 rows", "1 row"), ("1 items", "1 item"),
            ("1 podcast episodes", "1 podcast episode"), ("1 videos", "1 video"),
            (" have no artist. They are kept", " has no artist. It is kept"), (" that are not songs", " that is not a song"),
            (" are links and were skipped", " is a link and was skipped"), (" were skipped", " was skipped"),
            (" were left out", " was left out"),
        ];
        foreach (var (molti, uno) in cambi) frase = frase.Replace(molti, uno);
        return frase;
    }
}

/// <summary>
/// Quello che basta a riconoscere un brano già messo: chiave, codice ISRC o identificativo in un catalogo. La stessa
/// registrazione può avere chiavi diverse (<c>dz:…</c> da una ricerca, <c>isrc:…</c> dal codice).
/// </summary>
public sealed class Impronte
{
    readonly HashSet<string> chiavi = new(StringComparer.Ordinal);
    readonly HashSet<string> codici = new(StringComparer.Ordinal);
    readonly HashSet<string> riferimenti = new(StringComparer.Ordinal);

    public Impronte(IEnumerable<Track>? brani = null)
    {
        foreach (var brano in brani ?? []) Aggiungi(brano);
    }

    public bool Contiene(Track brano)
    {
        if (chiavi.Contains(brano.Key)) return true;
        if (Codice(brano) is { } codice && codici.Contains(codice)) return true;
        return brano.Refs.Any(r => riferimenti.Contains($"{r.Key}:{r.Value}"));
    }

    /// <summary>Lo aggiunge e dice se era nuovo.</summary>
    public bool Aggiungi(Track brano)
    {
        if (Contiene(brano)) return false;
        chiavi.Add(brano.Key);
        if (Codice(brano) is { } codice) codici.Add(codice);
        foreach (var (catalogo, id) in brano.Refs) riferimenti.Add($"{catalogo}:{id}");
        return true;
    }

    public static bool Stesso(Track a, Track b) => new Impronte([a]).Contiene(b);

    static string? Codice(Track brano) => brano.Isrc?.ToUpperInvariant() is { Length: >= 12 } isrc ? isrc : null;
}
