// Traduzione di apps/mac/Sources/App/Stato/ServiziServerLibreria.swift. Playlist, brani col cuore, album salvati e
// artisti seguiti sul server.
using App.Design;
using PlayerCloud;
using PlayerModels;

namespace App.Stato;

public sealed class ServerLibreria(Server server) : IServizioLibreria
{
    ApiClient Client => server.Client;

    /// <summary>
    /// Le playlist lette coi loro brani: l'elenco del server non li porta, le tessere sì (copertina e «suona»).
    /// Si rileggono solo quando <c>updated_at</c> cambia.
    /// </summary>
    readonly Dictionary<string, (ServerTime Aggiornata, PlaylistPage Pagina)> lette = [];
    /// <summary>
    /// Le chiavi col cuore sul server all'ultima lettura. A ogni lettura il lettore riceve quelle nuove (messe da un
    /// altro dispositivo o da un'importazione) e perde quelle sparite.
    /// </summary>
    HashSet<string>? cuoriServer;

    public void Dimentica()
    {
        lette.Clear();
        cuoriServer = null;
    }

    /// <summary>La figura di una playlist già letta: la copertina scelta o quella del primo brano.</summary>
    public Uri? Figura(string id)
    {
        if (!lette.TryGetValue(id, out var letta)) return null;
        return Converti.Media(letta.Pagina.Playlist.Cover, Client) ?? letta.Pagina.Items.FirstOrDefault()?.Track.Artwork;
    }

    static PlaylistPage Vuota(PlayerCloud.Playlist lista) => new() { Playlist = lista };

    // MARK: Playlist

    public async Task<IReadOnlyList<Raccolta>> Playlist()
    {
        var client = Client;
        var elenco = await AlServer.Fai(() => Pagination.CollectAsync(c => client.PlaylistsAsync(c)));
        var daLeggere = elenco.Where(l => !lette.TryGetValue(l.Id, out var v) || v.Aggiornata != l.UpdatedAt).Select(l => l.Id).ToList();
        // al massimo 4 insieme: con tante playlist (dopo un import) tutte in una volta passavano il limite di richieste
        // davanti al server, e la barra restava a metà
        var pagine = await AlPiuInsieme(daLeggere, 4, id => client.FullPlaylistAsync(id));
        foreach (var pagina in pagine) lette[pagina.Playlist.Id] = (pagina.Playlist.UpdatedAt, pagina);
        var viste = elenco.Select(l => l.Id).ToHashSet();
        foreach (var vecchia in lette.Keys.Where(k => !viste.Contains(k)).ToList()) lette.Remove(vecchia);
        IReadOnlyList<Persona> amici;
        try { amici = await server.Sociale.Amici(); } catch (Exception) { amici = []; }
        return elenco.Select(lista => lette.TryGetValue(lista.Id, out var letta) ? DaPagina(letta.Pagina, amici) : DaPagina(Vuota(lista), amici)).ToList();
    }

    /// <summary>
    /// Legge ogni id con <paramref name="leggi"/>, al massimo <paramref name="insieme"/> alla volta: appena una lettura
    /// finisce parte la prossima. Una lettura andata male resta fuori, come <c>try?</c>. L'ordine è quello di arrivo.
    /// </summary>
    internal static async Task<List<T>> AlPiuInsieme<T>(IReadOnlyList<string> ids, int insieme, Func<string, Task<T>> leggi) where T : class
    {
        async Task<T?> Prova(string id)
        {
            try { return await leggi(id); }
            catch (Exception) { return null; }
        }
        var coda = new Queue<string>(ids);
        var inCorso = new List<Task<T?>>();
        while (inCorso.Count < insieme && coda.Count > 0) inCorso.Add(Prova(coda.Dequeue()));
        var tutte = new List<T>();
        while (inCorso.Count > 0)
        {
            var finita = await Task.WhenAny(inCorso);
            inCorso.Remove(finita);
            if (await finita is { } letta) tutte.Add(letta);
            if (coda.Count > 0) inCorso.Add(Prova(coda.Dequeue()));
        }
        return tutte;
    }

    public async Task<Raccolta> Playlist(string id)
    {
        PlaylistPage pagina;
        try
        {
            pagina = await Client.FullPlaylistAsync(id);
        }
        catch (ApiError errore) when (errore.Kind == ApiErrorKind.NotFound)
        {
            throw new Avviso("This playlist is gone");
        }
        catch (Exception errore)
        {
            throw Testi.Avviso(errore);
        }
        lette[id] = (pagina.Playlist.UpdatedAt, pagina);
        IReadOnlyList<Persona> amici;
        try { amici = await server.Sociale.Amici(); } catch (Exception) { amici = []; }
        return DaPagina(pagina, amici);
    }

    /// <summary>
    /// Dalla playlist del server alla raccolta delle pagine. Chi ha messo ogni brano si riconosce fra il proprietario,
    /// i collaboratori, gli amici e me.
    /// </summary>
    Raccolta DaPagina(PlaylistPage pagina, IReadOnlyList<Persona> amici)
    {
        var lista = pagina.Playlist;
        var mioId = server.Account.Account?.Id;
        StatoAmicizia Amicizia(string id) => id == mioId ? StatoAmicizia.Io : amici.Any(a => a.Id == id) ? StatoAmicizia.Amico : StatoAmicizia.Nessuno;
        var proprietario = Converti.Persona(lista.Owner, Amicizia(lista.Owner.Id), Client);
        var collaboratori = (lista.Collaborators ?? (IReadOnlyList<CompactUser>)[]).Select(c => Converti.Persona(c, Amicizia(c.Id), Client)).ToList();
        var chi = new Dictionary<string, Persona>();
        foreach (var persona in amici.Concat(collaboratori).Append(proprietario)) chi[persona.Id] = persona;
        if (server.App?.Profilo is { } profilo && mioId is not null && !chi.ContainsKey(mioId))
            chi[mioId] = new Persona { Id = mioId, Handle = profilo.Handle, Nome = profilo.Nome, Foto = profilo.Foto, Colore = profilo.Tinta(), Amicizia = StatoAmicizia.Io };
        var visibilita = lista.Visibility == PlaylistVisibility.Public ? Visibilita.Pubblica
            : lista.Visibility == PlaylistVisibility.Link ? Visibilita.Link
            : Visibilita.Privata;
        return new Raccolta
        {
            Id = lista.Id, Tipo = TipoRaccolta.Playlist, Titolo = lista.Name, Sottotitolo = lista.Owner.DisplayName, Descrizione = lista.Description,
            Copertina = Converti.Media(lista.Cover, Client), Visibilita = visibilita, Collaborativa = lista.Collaborative,
            Collaboratori = collaboratori, Proprietario = proprietario, Mia = lista.Role == PlaylistRole.Owner, Seguita = lista.Role == PlaylistRole.Follower,
            Fissata = lista.Role == PlaylistRole.Owner && lista.Pinned,
            Seguaci = lista.Visibility == PlaylistVisibility.Public ? lista.Followers : null,
            Voci = pagina.Items.Select(voce => new VoceRaccolta(voce.Id, voce.Track,
                voce.AddedBy is { } da && chi.TryGetValue(da, out var p) ? p : null, voce.AddedAt.Date)).ToList(),
        };
    }

    /// <summary>
    /// Le playlist pubbliche trovate sul server, le più seguite prima (al massimo 20). Senza brani: la pagina li legge
    /// quando si apre. Per quelle senza copertina la figura è quella del primo brano, che il server manda già.
    /// </summary>
    public async Task<IReadOnlyList<Raccolta>> CercaPlaylist(string testo)
    {
        var client = Client;
        var pulito = testo.Trim();
        if (Converti.Caratteri(pulito) < 2) return [];
        return Schede((await AlServer.Fai(() => client.SearchPlaylistsAsync(pulito, limit: 20))).Items);
    }

    /// <summary>Le pubbliche più seguite degli altri, per la fila sulla Home (al massimo 12).</summary>
    public async Task<IReadOnlyList<Raccolta>> PlaylistPopolari()
    {
        var client = Client;
        return Schede((await AlServer.Fai(() => client.PopularPlaylistsAsync(limit: 12))).Items);
    }

    /// <summary>Le playlist della scoperta come schede, senza brani. Senza copertina, la figura che il server manda già.</summary>
    IReadOnlyList<Raccolta> Schede(IEnumerable<PlayerCloud.Playlist> elenco) => elenco.Select(lista =>
    {
        var scheda = DaPagina(Vuota(lista), []);
        return scheda.Copertina is null ? scheda with { Copertina = lista.Artwork ?? Figura(lista.Id) } : scheda;
    }).ToList();

    public async Task<Raccolta> Crea(string nome)
    {
        var client = Client;
        var pulito = nome.Trim();
        if (Converti.Caratteri(pulito) is < 1 or > 100) throw new Avviso("The name must be 1 to 100 characters.");
        var nuova = await AlServer.Fai(() => client.CreatePlaylistAsync(pulito));
        var pagina = Vuota(nuova);
        lette[nuova.Id] = (nuova.UpdatedAt, pagina);
        return DaPagina(pagina, []);
    }

    public async Task Salva(Raccolta raccolta)
    {
        var client = Client;
        var id = raccolta.Id;
        var prima = (await AlServer.Fai(() => client.PlaylistAsync(id, limit: 1))).Playlist;
        if (prima.Role == PlaylistRole.Owner)
        {
            var patch = new PlaylistPatch();
            if (raccolta.Titolo != prima.Name) patch = patch with { Name = raccolta.Titolo };
            if (raccolta.Descrizione != prima.Description) patch = patch with { Description = Converti.Prefisso(raccolta.Descrizione, 300) };
            var visibilita = raccolta.Visibilita switch
            {
                Visibilita.Pubblica => PlaylistVisibility.Public,
                Visibilita.Link => PlaylistVisibility.Link,
                _ => PlaylistVisibility.Private,
            };
            if (visibilita != prima.Visibility) patch = patch with { Visibility = visibilita };
            if (raccolta.Collaborativa != prima.Collaborative) patch = patch with { Collaborative = raccolta.Collaborativa };
            if (raccolta.Fissata != prima.Pinned) patch = patch with { Pinned = raccolta.Fissata };
            if (patch == new PlaylistPatch()) return;
            await AlServer.Fai(() => client.UpdatePlaylistAsync(id, patch));
        }
        else if (raccolta.Seguita != (prima.Role == PlaylistRole.Follower))
        {
            // di una playlist degli altri si cambia solo se la seguo
            if (raccolta.Seguita) await AlServer.Fai(() => client.FollowPlaylistAsync(id));
            else await AlServer.Fai(() => client.UnfollowPlaylistAsync(id));
        }
        lette.Remove(id);
    }

    public async Task ImpostaCollaboratori(IReadOnlyList<Persona> collaboratori, string id)
    {
        var client = Client;
        try
        {
            var prima = (await AlServer.Fai(() => client.PlaylistAsync(id, limit: 1))).Playlist;
            var adesso = (prima.Collaborators ?? (IReadOnlyList<CompactUser>)[]).Select(c => c.Id).ToHashSet();
            var voluti = collaboratori.Select(c => c.Id).ToHashSet();
            // prima chi esce, così il tetto dei cinquanta non ferma chi entra
            foreach (var utente in adesso.Except(voluti).Order(StringComparer.Ordinal))
                await AlServer.Fai(() => client.RemovePlaylistCollaboratorAsync(id, utente));
            foreach (var persona in collaboratori.Where(p => !adesso.Contains(p.Id)))
            {
                try
                {
                    await AlServer.Fai(() => client.AddPlaylistCollaboratorAsync(id, persona.Id));
                }
                catch (Avviso errore)
                {
                    throw new Avviso($"{persona.Nome} couldn't be added. {errore.Testo}");
                }
            }
        }
        finally
        {
            lette.Remove(id);
        }
    }

    public async Task<Uri?> ImpostaCopertina(string id, Uri? file)
    {
        var client = Client;
        try
        {
            if (file is null)
            {
                await AlServer.Fai(() => client.DeletePlaylistCoverAsync(id));
                return null;
            }
            var immagine = Converti.Immagine(file);
            if (immagine.Dati.Length > 4 * 1024 * 1024) throw new Avviso("The cover can be up to 4 MB.");
            var caricata = await AlServer.Fai(() => client.UploadPlaylistCoverAsync(id, immagine.Dati, immagine.Tipo));
            return client.MediaUrl(caricata);
        }
        finally
        {
            lette.Remove(id);
        }
    }

    public async Task Elimina(string id)
    {
        var client = Client;
        await AlServer.Fai(() => client.DeletePlaylistAsync(id));
        lette.Remove(id);
    }

    public async Task Aggiungi(IReadOnlyList<Track> brani, string id)
    {
        var client = Client;
        // come prima: un brano che c'è già non si ripete
        PlaylistPage? pagina = lette.TryGetValue(id, out var letta) ? letta.Pagina : null;
        if (pagina is null)
        {
            try { pagina = await client.FullPlaylistAsync(id); } catch (Exception) { }
        }
        var visti = (pagina?.Items.Select(v => v.Track.Key) ?? []).ToHashSet();
        var nuovi = brani.Where(b => visti.Add(b.Key)).ToList();
        if (nuovi.Count == 0) return;
        await AlServer.Fai(() => client.AddAllPlaylistItemsAsync(id, nuovi));
        lette.Remove(id);
    }

    public async Task Togli(IReadOnlyList<string> voci, string id)
    {
        var client = Client;
        await AlServer.Fai(() => client.RemovePlaylistItemsAsync(id, voci));
        lette.Remove(id);
    }

    public async Task Sposta(string voce, string? dopo, string id)
    {
        var client = Client;
        await AlServer.Fai(() => client.MovePlaylistItemAsync(id, voce, dopo));
        lette.Remove(id);
    }

    // MARK: Libreria

    async Task<IReadOnlyList<LibraryEntry>> Voci(LibraryKind tipo)
    {
        var client = Client;
        // il server le dà in ordine di modifica: le pagine vogliono le più recenti per prime
        var cambi = await AlServer.Fai(() => client.LibraryChangesAsync(tipo));
        return cambi.Entries.Where(e => !e.Removed).Reverse().ToList();
    }

    /// <summary>All'ingresso: i cuori della libreria diventano quelli del lettore, che li disegna pieni.</summary>
    public async Task CaricaCuori()
    {
        List<Track> brani;
        try { brani = (await Voci(LibraryKind.Track)).Select(e => e.Track).OfType<Track>().ToList(); }
        catch (Exception) { return; }
        if (server.App is not { } app) return;
        var chiavi = brani.Select(b => b.Key).ToHashSet();
        app.Lettore.Preferiti.Clear();
        app.Lettore.Preferiti.UnionWith(chiavi);
        app.Lettore.PreferitiCambiati();
        cuoriServer = chiavi;
    }

    public async Task<IReadOnlyList<Track>> Preferiti()
    {
        var brani = (await Voci(LibraryKind.Track)).Select(e => e.Track).OfType<Track>().ToList();
        var chiavi = brani.Select(b => b.Key).ToHashSet();
        if (server.App is { } app)
        {
            var prima = cuoriServer ?? [];
            app.Lettore.Preferiti.UnionWith(chiavi.Except(prima));
            app.Lettore.Preferiti.ExceptWith(prima.Except(chiavi));
            app.Lettore.PreferitiCambiati();
        }
        cuoriServer = chiavi;
        return brani;
    }

    public async Task ImpostaPreferito(bool preferito, Track brano)
    {
        var client = Client;
        if (preferito)
        {
            await AlServer.Fai(() => client.SaveToLibraryAsync(brano));
            cuoriServer?.Add(brano.Key);
        }
        else
        {
            await AlServer.Fai(() => client.RemoveFromLibraryAsync(LibraryKind.Track, brano.Key));
            cuoriServer?.Remove(brano.Key);
        }
    }

    /// <summary>A pezzi da 500 con l'import della libreria: una richiesta ogni 500 cuori, non una a brano.</summary>
    public async Task ImportaPreferiti(IReadOnlyList<Track> brani)
    {
        if (brani.Count == 0) return;
        var client = Client;
        await AlServer.Fai(() => client.ImportAllLibraryAsync(brani));
        cuoriServer?.UnionWith(brani.Select(b => b.Key));
    }

    public async Task<IReadOnlyList<Album>> AlbumSalvati() =>
        (await Voci(LibraryKind.Album)).Select(e => e.Album).OfType<AlbumSnapshot>()
            .Select(d => new Album { Id = d.Key, Title = d.Title, Artists = d.Artists, Artwork = d.Artwork, Year = d.Year, Refs = d.Refs }).ToList();

    public async Task<IReadOnlyList<Artist>> ArtistiSeguiti() =>
        (await Voci(LibraryKind.Artist)).Select(e => e.Artist).OfType<ArtistSnapshot>()
            .Select(a => new Artist { Id = a.Key, Name = a.Name, Image = a.Image, Refs = a.Refs }).ToList();

    public async Task ImpostaSalvato(bool salvato, Album album)
    {
        var client = Client;
        // la chiave è l'id del catalogo (`dz:…`): così la pagina dell'album si riapre e si riconosce salvato
        if (salvato) await AlServer.Fai(() => client.SaveToLibraryAsync(new AlbumSnapshot(album, album.Id)));
        else await AlServer.Fai(() => client.RemoveFromLibraryAsync(LibraryKind.Album, album.Id));
    }

    public async Task ImpostaSeguito(bool seguito, Artist artista)
    {
        var client = Client;
        if (seguito) await AlServer.Fai(() => client.SaveToLibraryAsync(new ArtistSnapshot(artista, artista.Id)));
        else await AlServer.Fai(() => client.RemoveFromLibraryAsync(LibraryKind.Artist, artista.Id));
    }
}
