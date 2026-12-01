// Traduzione di apps/mac/Sources/App/Stato/ServiziProvaCatalogo.swift. Catalogo e libreria di prova: brani, dischi e
// artisti veri presi dal catalogo pubblico, e una libreria tenuta in memoria. Servono a disegnare e provare le pagine:
// restano semplici apposta, si buttano quando arrivano i servizi veri.
using System.Text.Json;
using PlayerModels;

namespace App.Stato;

// MARK: - Il catalogo pubblico

/// <summary>Legge il catalogo pubblico e lo traduce nei tipi dell'app.</summary>
public sealed class CatalogoPubblico(Rete rete)
{
    const string Base = "https://api.deezer.com";

    public async Task<List<Track>> Brani(string percorso) => (await Elenco(percorso)).Select(o => Brano(o)).OfType<Track>().ToList();
    public async Task<List<Album>> Dischi(string percorso, Artist? di = null) => (await Elenco(percorso)).Select(o => Disco(o, di)).OfType<Album>().ToList();
    public async Task<List<Artist>> Artisti(string percorso) => (await Elenco(percorso)).Select(ArtistaDa).OfType<Artist>().ToList();

    /// <summary>Una classifica: i brani e, senza doppioni, chi li suona (con la foto).</summary>
    public async Task<(List<Track> Brani, List<Artist> Artisti)> Classifica(string percorso)
    {
        var righe = await Elenco(percorso);
        var visti = new HashSet<string>();
        var artisti = righe.Select(r => r.TryGetProperty("artist", out var a) ? ArtistaDa(a) : null).OfType<Artist>().Where(a => visti.Add(a.Id)).ToList();
        return (righe.Select(o => Brano(o)).OfType<Track>().ToList(), artisti);
    }

    /// <summary>Un disco con i suoi brani.</summary>
    public async Task<Album?> Disco(string id)
    {
        if (await Oggetto($"/album/{id}") is not { } o || Disco(o) is not { } trovato) return null;
        var righe = o.TryGetProperty("tracks", out var t) && t.TryGetProperty("data", out var d) && d.ValueKind == JsonValueKind.Array ? d.EnumerateArray().ToList() : [];
        return trovato with { Tracks = righe.Select(r => Brano(r, trovato)).OfType<Track>().ToList() };
    }

    public async Task<Artist?> Artista(string id) => await Oggetto($"/artist/{id}") is { } o ? ArtistaDa(o) : null;

    /// <summary>Il percorso di una ricerca, col testo scritto in modo che un indirizzo lo regga.</summary>
    public static string Ricerca(string percorso, string testo, int limite) => $"{percorso}?q={Uri.EscapeDataString(testo)}&limit={limite}";

    async Task<JsonElement?> Oggetto(string percorso)
    {
        if (await rete.Json(Base + percorso) is not { } json || json.ValueKind != JsonValueKind.Object || json.TryGetProperty("error", out _)) return null;
        return json;
    }

    async Task<List<JsonElement>> Elenco(string percorso) =>
        await Oggetto(percorso) is { } o && o.TryGetProperty("data", out var d) && d.ValueKind == JsonValueKind.Array ? d.EnumerateArray().ToList() : [];

    static string? Testo(JsonElement? o, string chiave) =>
        o is { ValueKind: JsonValueKind.Object } x && x.TryGetProperty(chiave, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    static long? Numero(JsonElement? o, string chiave) =>
        o is { ValueKind: JsonValueKind.Object } x && x.TryGetProperty(chiave, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetInt64() : null;

    static JsonElement? Figlio(JsonElement o, string chiave) => o.TryGetProperty(chiave, out var v) && v.ValueKind == JsonValueKind.Object ? v : null;

    static Uri? Indirizzo(JsonElement? o, params string[] chiavi) =>
        chiavi.Select(k => Testo(o, k)).FirstOrDefault(t => !string.IsNullOrEmpty(t)) is { } s && Uri.TryCreate(s, UriKind.Absolute, out var u) ? u : null;

    /// <summary>Un brano. Dentro un disco le righe non ripetono copertina e titolo dell'album: arrivano dal disco.</summary>
    static Track? Brano(JsonElement o, Album? disco = null)
    {
        if (Numero(o, "id") is not long id || Testo(o, "title") is not { } titolo) return null;
        var artista = Figlio(o, "artist");
        var album = Figlio(o, "album");
        var nomeAlbum = Testo(album, "title") ?? disco?.Title;
        return new Track
        {
            Key = TrackKey.Provider("dz", id.ToString()),
            Title = titolo,
            Artists = Contributori(o) is { Count: > 1 } tutti ? tutti : [new ArtistRef(Testo(artista, "name") ?? disco?.ArtistLine ?? "", Numero(artista, "id")?.ToString())],
            Album = nomeAlbum is null ? null : new AlbumRef(nomeAlbum, Numero(album, "id")?.ToString() ?? disco?.Id),
            DurationMs = Numero(o, "duration") is long s ? (int)s * 1000 : null,
            Isrc = Testo(o, "isrc"),
            Artwork = Indirizzo(album, "cover_xl", "cover_big") ?? disco?.Artwork,
            Explicit = o.TryGetProperty("explicit_lyrics", out var e) && e.ValueKind is JsonValueKind.True or JsonValueKind.False ? e.GetBoolean() : null,
            Refs = new Dictionary<string, string> { ["deezer"] = id.ToString() },
            Preview = Indirizzo(o, "preview"),
        };
    }

    /// <summary>Chi suona nel brano, quando il catalogo lo dice (le classifiche degli artisti sì, la ricerca no).</summary>
    static List<ArtistRef> Contributori(JsonElement o) =>
        o.TryGetProperty("contributors", out var c) && c.ValueKind == JsonValueKind.Array
            ? c.EnumerateArray().Select(a => Testo(a, "name") is { } n ? new ArtistRef(n, Numero(a, "id")?.ToString()) : null).OfType<ArtistRef>().ToList()
            : [];

    /// <summary>Un disco. Nell'elenco dei dischi di un artista il nome dell'artista non c'è: lo si passa.</summary>
    static Album? Disco(JsonElement o, Artist? di = null)
    {
        if (Numero(o, "id") is not long id || Testo(o, "title") is not { } titolo) return null;
        var artista = Figlio(o, "artist");
        var anno = Testo(o, "release_date") is { Length: >= 4 } data && int.TryParse(data[..4], out var a) ? a : (int?)null;
        return new Album
        {
            Id = id.ToString(),
            Title = titolo,
            Artists = [new ArtistRef(Testo(artista, "name") ?? di?.Name ?? "", Numero(artista, "id")?.ToString() ?? di?.Id)],
            Artwork = Indirizzo(o, "cover_xl", "cover_big"),
            Year = anno,
            TrackCount = Numero(o, "nb_tracks") is long n ? (int)n : null,
            Kind = Testo(o, "record_type"),
            Refs = new Dictionary<string, string> { ["deezer"] = id.ToString() },
        };
    }

    static Artist? ArtistaDa(JsonElement o)
    {
        if (Numero(o, "id") is not long id || Testo(o, "name") is not { } nome) return null;
        return new Artist
        {
            Id = id.ToString(), Name = nome, Image = Indirizzo(o, "picture_xl", "picture_big"),
            Fans = Numero(o, "nb_fan") is long f ? (int)f : null, Refs = new Dictionary<string, string> { ["deezer"] = id.ToString() },
        };
    }

    /// <summary>I generi del catalogo, senza «All».</summary>
    public async Task<List<Genre>> Generi() =>
        (await Elenco("/genre")).Select(o => Numero(o, "id") is long id && Testo(o, "name") is { } n && id != 0 ? new Genre((int)id, n) : null).OfType<Genre>().ToList();
}

// MARK: - Le persone inventate

/// <summary>Le stesse persone della Home, più due che non sono ancora amici.</summary>
public static class PersoneProva
{
    public static readonly Persona Io = new() { Id = "io", Handle = "carpa", Nome = "carpa", Amicizia = StatoAmicizia.Io };
    public static readonly Persona Giulia = new() { Id = "giuli", Handle = "giuli", Nome = "Giulia", Colore = 0xFFB199, Amicizia = StatoAmicizia.Amico };
    public static readonly Persona Tommi = new() { Id = "tommi.wav", Handle = "tommi.wav", Nome = "Tommi", Colore = 0xB6D7A8, Amicizia = StatoAmicizia.Amico };
    public static readonly Persona Sara = new() { Id = "sarabanda", Handle = "sarabanda", Nome = "Sara", Colore = 0xA7C7FF, Amicizia = StatoAmicizia.Amico };
    public static readonly Persona Leo = new() { Id = "leo_nardo", Handle = "leo_nardo", Nome = "Leo", Colore = 0xE8C1FF, Amicizia = StatoAmicizia.RichiestaInviata };
    public static readonly Persona Bea = new() { Id = "bea.trice", Handle = "bea.trice", Nome = "Bea", Colore = 0xF3D9A4 };
    public static readonly Persona Dario = new() { Id = "dariolino", Handle = "dariolino", Nome = "Dario", Colore = 0xBFD7EA, Amicizia = StatoAmicizia.RichiestaRicevuta };
    public static readonly Persona[] Tutte = [Giulia, Tommi, Sara, Leo, Bea, Dario];

    /// <summary>Con la chiocciola si cerca per handle; senza, per come comincia il nome o l'handle.</summary>
    public static List<Persona> Cerca(string testo)
    {
        var cercato = Normalize.Fold(testo);
        if (testo.StartsWith('@'))
            return cercato.Length == 0 ? [.. Tutte] : Tutte.Where(p => Normalize.Fold(p.Handle).Contains(cercato) || Normalize.Fold(p.Nome).StartsWith(cercato)).ToList();
        if (cercato.Length < 2) return [];
        return Tutte.Where(p => Normalize.Fold(p.Nome).StartsWith(cercato) || Normalize.Fold(p.Handle).StartsWith(cercato)).ToList();
    }
}

// MARK: - Catalogo

public sealed class ProvaCatalogo(CatalogoPubblico pubblico) : IServizioCatalogo
{
    // Le pagine già lette restano in memoria: tornando indietro si ritrovano subito.
    readonly Dictionary<string, Raccolta> album = [];
    readonly Dictionary<string, PaginaArtista> artisti = [];

    public async Task<RisultatiRicerca> Cerca(string testo, CancellationToken annulla = default)
    {
        var domanda = testo.Trim();
        if (domanda.Length == 0) return new RisultatiRicerca();
        var persone = PersoneProva.Cerca(domanda);
        // con la chiocciola si cercano solo le persone
        if (domanda.StartsWith('@')) return new RisultatiRicerca { Persone = persone };
        var brani = pubblico.Brani(CatalogoPubblico.Ricerca("/search", domanda, 20));
        var dischi = pubblico.Dischi(CatalogoPubblico.Ricerca("/search/album", domanda, 12));
        var artisti = pubblico.Artisti(CatalogoPubblico.Ricerca("/search/artist", domanda, 12));
        var esito = new RisultatiRicerca { Brani = await brani, Album = await dischi, Artisti = await artisti, Persone = persone };
        // una ricerca superata non deve sostituire quella nuova
        annulla.ThrowIfCancellationRequested();
        return esito;
    }

    public async Task<Raccolta> Album(string id)
    {
        if (album.TryGetValue(id, out var letto)) return letto;
        var disco = await pubblico.Disco(id) ?? throw new Avviso("Can't open this album");
        var raccolta = new Raccolta
        {
            Id = disco.Id, Tipo = TipoRaccolta.Album, Titolo = disco.Title, Sottotitolo = disco.ArtistLine, Copertina = disco.Artwork,
            Visibilita = Visibilita.Pubblica, Voci = (disco.Tracks ?? []).Select(b => new VoceRaccolta(b.Key, b)).ToList(),
        };
        album[id] = raccolta;
        return raccolta;
    }

    public async Task<PaginaArtista> Artista(string id)
    {
        if (artisti.TryGetValue(id, out var letto)) return letto;
        var chi = pubblico.Artista(id);
        var brani = pubblico.Brani($"/artist/{id}/top?limit=10");
        var simili = pubblico.Artisti($"/artist/{id}/related?limit=12");
        var artista = await chi ?? throw new Avviso("Can't open this artist");
        var dischi = await pubblico.Dischi($"/artist/{id}/albums?limit=40", artista);
        var pagina = new PaginaArtista(artista, await brani, dischi, await simili);
        artisti[id] = pagina;
        return pagina;
    }
}

// MARK: - Libreria

/// <summary>Una libreria in memoria, riempita la prima volta con le classifiche del catalogo.</summary>
public sealed class ProvaLibreria(CatalogoPubblico pubblico) : IServizioLibreria
{
    readonly List<Raccolta> raccolte = [];
    List<Track> amati = [];
    List<Album> dischi = [];
    List<Artist> artisti = [];
    Task? semina;
    int contatore;

    public async Task<IReadOnlyList<Raccolta>> Playlist()
    {
        await Pronta();
        return raccolte.Where(r => r.Mia || r.Seguita).ToList();
    }

    public async Task<Raccolta> Playlist(string id)
    {
        await Pronta();
        return raccolte.FirstOrDefault(r => r.Id == id) ?? throw new Avviso("This playlist is gone");
    }

    /// <summary>Come il server: le pubbliche (anche le mie) per pezzo del nome o della descrizione, le più seguite prima.</summary>
    public async Task<IReadOnlyList<Raccolta>> CercaPlaylist(string testo)
    {
        var cercato = Normalize.Fold(testo.Trim());
        if (cercato.Length < 2) return [];
        await Pronta();
        return raccolte
            .Where(r => r.Visibilita == Visibilita.Pubblica && (Normalize.Fold(r.Titolo).Contains(cercato) || Normalize.Fold(r.Descrizione).Contains(cercato)))
            .OrderByDescending(r => r.Seguaci ?? 0)
            .Select(r => r with { Voci = [], Copertina = r.Figura })
            .ToList();
    }

    /// <summary>Come il server: le pubbliche degli altri con almeno un brano, le più seguite prima.</summary>
    public async Task<IReadOnlyList<Raccolta>> PlaylistPopolari()
    {
        await Pronta();
        return raccolte
            .Where(r => r.Visibilita == Visibilita.Pubblica && !r.Mia && r.Voci.Count > 0)
            .OrderByDescending(r => r.Seguaci ?? 0)
            .Take(12)
            .Select(r => r with { Voci = [], Copertina = r.Figura })
            .ToList();
    }

    public async Task<Raccolta> Crea(string nome)
    {
        await Pronta();
#if DEBUG
        // per provare un import in cui una playlist non si salva: `PROVA_IMPORTA_ROTTA=<nome>`
        if (Environment.GetEnvironmentVariable("PROVA_IMPORTA_ROTTA") is { Length: > 0 } rotta && rotta == nome)
            throw new Avviso("The server is busy right now. Try again in a moment.");
#endif
        contatore++;
        var nuova = new Raccolta { Id = $"nuova-{contatore}", Tipo = TipoRaccolta.Playlist, Titolo = nome, Sottotitolo = PersoneProva.Io.Nome, Mia = true };
        raccolte.Insert(0, nuova);
        return nuova;
    }

    public async Task Salva(Raccolta raccolta)
    {
        await Pronta();
        Cambia(raccolta.Id, r =>
        {
            var seguaci = r.Seguaci;
            // seguirla conta una persona in più, come sul server
            if (r.Seguita != raccolta.Seguita && seguaci is int s) seguaci = Math.Max(0, s + (raccolta.Seguita ? 1 : -1));
            return r with
            {
                Titolo = raccolta.Titolo, Descrizione = raccolta.Descrizione, Visibilita = raccolta.Visibilita,
                Collaborativa = raccolta.Collaborativa, Seguita = raccolta.Seguita, Seguaci = seguaci, Fissata = raccolta.Fissata,
            };
        });
    }

    public async Task<Uri?> ImpostaCopertina(string id, Uri? file)
    {
        await Pronta();
        // un servizio vero carica il file e rende l'indirizzo in rete: qui resta il file sul disco
        Cambia(id, r => r with { Copertina = file });
        return file;
    }

    public async Task Elimina(string id)
    {
        await Pronta();
        raccolte.RemoveAll(r => r.Id == id);
    }

    public async Task Aggiungi(IReadOnlyList<Track> brani, string id)
    {
        await Pronta();
        Cambia(id, r =>
        {
            var voci = r.Voci.ToList();
            foreach (var brano in brani.Where(b => voci.All(v => v.Brano.Key != b.Key)))
            {
                contatore++;
                voci.Add(new VoceRaccolta($"{id}-n{contatore}", brano, PersoneProva.Io, DateTimeOffset.Now));
            }
            return r with { Voci = voci };
        });
    }

    public async Task Togli(IReadOnlyList<string> voci, string id)
    {
        await Pronta();
        Cambia(id, r => r with { Voci = r.Voci.Where(v => !voci.Contains(v.Id)).ToList() });
    }

    public async Task Sposta(string voce, string? dopo, string id)
    {
        await Pronta();
        Cambia(id, r =>
        {
            var voci = r.Voci.ToList();
            var da = voci.FindIndex(v => v.Id == voce);
            if (da < 0) return r;
            var presa = voci[da];
            voci.RemoveAt(da);
            var posto = dopo is null ? 0 : voci.FindIndex(v => v.Id == dopo) + 1;
            voci.Insert(Math.Max(0, posto), presa);
            return r with { Voci = voci };
        });
    }

    public async Task<IReadOnlyList<Track>> Preferiti()
    {
        await Pronta();
        return amati.ToList();
    }

    public async Task ImpostaPreferito(bool preferito, Track brano)
    {
        await Pronta();
        amati.RemoveAll(b => b.Key == brano.Key);
        if (preferito) amati.Insert(0, brano);
    }

    public async Task<IReadOnlyList<Album>> AlbumSalvati()
    {
        await Pronta();
        return dischi.ToList();
    }

    public async Task<IReadOnlyList<Artist>> ArtistiSeguiti()
    {
        await Pronta();
        return artisti.ToList();
    }

    public async Task ImpostaSalvato(bool salvato, Album album)
    {
        await Pronta();
        dischi.RemoveAll(d => d.Id == album.Id);
        if (salvato) dischi.Insert(0, album);
    }

    public async Task ImpostaSeguito(bool seguito, Artist artista)
    {
        await Pronta();
        artisti.RemoveAll(a => a.Id == artista.Id);
        if (seguito) artisti.Insert(0, artista);
    }

    public async Task ImpostaCollaboratori(IReadOnlyList<Persona> collaboratori, string id)
    {
        await Pronta();
        // come sul server: solo amici, al massimo cinquanta
        if (collaboratori.Count > 50) throw new Avviso("A playlist can have up to 50 collaborators.");
        Cambia(id, r => r with { Collaboratori = collaboratori });
    }

    void Cambia(string id, Func<Raccolta, Raccolta> modifica)
    {
        var posto = raccolte.FindIndex(r => r.Id == id);
        if (posto < 0) throw new Avviso("This playlist is gone");
        raccolte[posto] = modifica(raccolte[posto]);
    }

    /// <summary>La prima volta riempie la libreria; chi arriva nel frattempo aspetta la stessa lettura.</summary>
    Task Pronta() => semina ??= Riempi();

    async Task Riempi()
    {
        var generale = pubblico.Classifica("/chart/0/tracks?limit=60");
        var notte = pubblico.Brani("/chart/165/tracks?limit=18");
        var allegre = pubblico.Brani("/chart/132/tracks?limit=20");
        var svelte = pubblico.Brani("/chart/113/tracks?limit=46");
        var rime = pubblico.Brani("/chart/116/tracks?limit=22");
        var corde = pubblico.Brani("/chart/152/tracks?limit=16");
        var lente = pubblico.Brani("/chart/85/tracks?limit=14");
        // le stesse copertine che la fila a sinistra dà alle playlist
        var copertine = pubblico.Dischi("/chart/0/albums?limit=20");
        var tutti = await generale;
        var figure = (await copertine).Skip(2).ToList();
        var (blu, pop, dance, rap, rock, quiete) = (await notte, await allegre, await svelte, await rime, await corde, await lente);

        var io = PersoneProva.Io; var giulia = PersoneProva.Giulia; var tommi = PersoneProva.Tommi; var sara = PersoneProva.Sara;
        var leo = PersoneProva.Leo; var bea = PersoneProva.Bea; var dario = PersoneProva.Dario;
        // `seguita` di base: le mie no, quelle degli altri sì (stanno nella libreria perché le seguo)
        Raccolta Lista(string nome, string testo, List<Track> scelti, Persona[] da, Visibilita visibilita, Persona padrone,
                       Persona[]? con = null, bool insieme = false, bool? seguita = null, int? seguaci = null, int? figura = null)
        {
            var posto = raccolte.Count;
            // se una classifica di genere non risponde, un pezzo di quella generale
            var brani = scelti.Count >= 6 ? scelti : tutti.Brani.Skip(posto * 7).Take(14).ToList();
            var ora = DateTimeOffset.Now;
            // l'identificativo è il nome, come nella fila a sinistra
            return new Raccolta
            {
                Id = nome, Tipo = TipoRaccolta.Playlist, Titolo = nome, Sottotitolo = padrone.Nome, Descrizione = testo,
                Copertina = figure.Skip(figura ?? posto).FirstOrDefault()?.Artwork, Visibilita = visibilita, Collaborativa = insieme,
                Collaboratori = con ?? [], Proprietario = padrone, Mia = padrone.Id == io.Id,
                Seguita = seguita ?? (padrone.Id != io.Id), Seguaci = visibilita == Visibilita.Pubblica ? (seguaci ?? 0) : null,
                Voci = brani.Select((brano, riga) => new VoceRaccolta($"{nome}-{riga}", brano, da[riga % da.Length], ora.AddHours(-(riga * 41 + 9)))).ToList(),
            };
        }
        raccolte.Add(Lista("notti in tangenziale", "For when you're heading home late and the road is empty.", blu, [io], Visibilita.Privata, io));
        raccolte.Add(Lista("buonumore", "Three of us keep it: everyone adds whatever they feel like.", pop,
                           [io, giulia, io, tommi, giulia, io, io, tommi], Visibilita.Pubblica, io, [giulia, tommi], insieme: true, seguaci: 12));
        raccolte.Add(Lista("da corsa", "", dance, [io], Visibilita.Link, io));
        // nelle playlist degli altri il primo collaboratore è chi l'ha fatta
        raccolte.Add(Lista("rap ita", "Only stuff that hits, updated whenever something good comes out.", rap, [sara], Visibilita.Pubblica, sara, [sara], seguaci: 845));
        raccolte.Add(Lista("chitarre", "", rock, [io], Visibilita.Privata, io));
        raccolte.Add(Lista("piano piano", "Slow Sundays.", quiete, [leo], Visibilita.Pubblica, leo, [leo], seguaci: 156));
        // pubbliche degli altri che non seguo: non stanno nella libreria, si trovano cercando (e si possono seguire)
        List<Track> Fette(int da) => tutti.Brani.Skip(da).Take(12).ToList();
        raccolte.Add(Lista("late night drives", "Empty roads, low lights, one more song before home.", blu.Count >= 6 ? blu : Fette(4),
                           [tommi], Visibilita.Pubblica, tommi, [tommi], seguita: false, seguaci: 1284, figura: 8));
        raccolte.Add(Lista("night swim", "Warm water, cold drinks, slow synths after midnight.", Fette(16),
                           [giulia], Visibilita.Pubblica, giulia, [giulia], seguita: false, seguaci: 362, figura: 9));
        raccolte.Add(Lista("focus, no lyrics", "Instrumental only. For deep work and long reads.", quiete.Count >= 6 ? quiete : Fette(28),
                           [bea], Visibilita.Pubblica, bea, [bea], seguita: false, seguaci: 2041, figura: 10));
        raccolte.Add(Lista("sunday reset", "Coffee, plants, laundry. Nothing loud, all night long if needed.", Fette(40),
                           [dario], Visibilita.Pubblica, dario, [dario], seguita: false, seguaci: 97, figura: 11));
        var palestra = dance.Skip(23).ToList();
        raccolte.Add(Lista("gym at night", "", palestra.Count >= 6 ? palestra : Fette(48),
                           [leo], Visibilita.Pubblica, leo, [leo], seguita: false, seguaci: 0, figura: 12));

        amati = new[] { 0, 2, 3, 5, 7, 8, 10, 11, 13, 15, 18, 21 }.Where(i => i < tutti.Brani.Count).Select(i => tutti.Brani[i]).ToList();
        var visti = new HashSet<string>();
        dischi = tutti.Brani.Skip(1)
            .Select(b => b.Album is { Id: { } id } disco && visti.Add(id) ? new Album { Id = id, Title = disco.Title, Artists = b.Artists, Artwork = b.Artwork } : null)
            .OfType<Album>().Take(10).ToList();
        artisti = tutti.Artisti.Take(12).ToList();
    }
}
