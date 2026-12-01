import Foundation
import PlayerCloud
import PlayerModels

// Playlist, brani col cuore, album salvati e artisti seguiti sul server.

@MainActor
final class ServerLibreria: ServizioLibreria {
    private unowned let server: Server
    private var client: APIClient { server.client }

    /// Le playlist lette coi loro brani: l'elenco del server non li porta, le tessere sì (copertina e «suona»).
    /// Si rileggono solo quando `updated_at` cambia.
    private var lette: [String: (aggiornata: ServerTime, pagina: PlaylistPage)] = [:]
    /// Le chiavi col cuore sul server all'ultima lettura. A ogni lettura il lettore riceve quelle nuove (messe da un
    /// altro dispositivo o da un'importazione) e perde quelle sparite: le pagine che confrontano i due elenchi
    /// (Scaffale.allineaPreferiti) toglierebbero dalla libreria quello che il lettore non sa ancora.
    private var cuoriServer: Set<String>?

    init(server: Server) { self.server = server }

    func dimentica() {
        lette = [:]
        cuoriServer = nil
    }

    /// La figura di una playlist già letta: la copertina scelta o quella del primo brano.
    func figura(di id: String) -> URL? {
        guard let letta = lette[id]?.pagina else { return nil }
        return Converti.media(letta.playlist.cover, client) ?? letta.items.first?.track.artwork
    }

    // MARK: Playlist

    func playlist() async throws -> [Raccolta] {
        let client = self.client
        let elenco = try await alServer { try await Pagination.collect { try await client.playlists(cursor: $0) } }
        let daLeggere = elenco.filter { lette[$0.id]?.aggiornata != $0.updatedAt }.map(\.id)
        // al massimo 4 insieme: con tante playlist (dopo un import) tutte in una volta passavano il limite di richieste
        // davanti al server, e la barra restava a metà
        let pagine = await withTaskGroup(of: PlaylistPage?.self) { gruppo in
            var coda = daLeggere[...]
            for _ in 0..<min(4, coda.count) {
                let id = coda.removeFirst()
                gruppo.addTask { try? await client.fullPlaylist(id: id) }
            }
            var tutte: [PlaylistPage] = []
            for await pagina in gruppo {
                if let pagina { tutte.append(pagina) }
                if let id = coda.popFirst() { gruppo.addTask { try? await client.fullPlaylist(id: id) } }
            }
            return tutte
        }
        for pagina in pagine { lette[pagina.playlist.id] = (pagina.playlist.updatedAt, pagina) }
        let viste = Set(elenco.map(\.id))
        lette = lette.filter { viste.contains($0.key) }
        let amici = (try? await server.sociale.amici()) ?? []
        return elenco.map { lista in
            guard let pagina = lette[lista.id]?.pagina else { return raccolta(PlaylistPage(playlist: lista, items: [], nextCursor: nil), amici) }
            return raccolta(pagina, amici)
        }
    }

    func playlist(_ id: String) async throws -> Raccolta {
        let client = self.client
        let pagina: PlaylistPage
        do {
            pagina = try await client.fullPlaylist(id: id)
        } catch APIError.notFound {
            throw Avviso("This playlist is gone")
        } catch {
            throw Testi.avviso(error)
        }
        lette[id] = (pagina.playlist.updatedAt, pagina)
        let amici = (try? await server.sociale.amici()) ?? []
        return raccolta(pagina, amici)
    }

    /// Dalla playlist del server alla raccolta delle pagine. Chi ha messo ogni brano si riconosce fra il
    /// proprietario, i collaboratori, gli amici e me.
    private func raccolta(_ pagina: PlaylistPage, _ amici: [Persona]) -> Raccolta {
        let lista = pagina.playlist
        let mioID = server.account.account?.id
        func amicizia(_ id: String) -> StatoAmicizia {
            if id == mioID { return .io }
            return amici.contains { $0.id == id } ? .amico : .nessuno
        }
        let proprietario = Converti.persona(lista.owner, amicizia(lista.owner.id), client)
        let collaboratori = (lista.collaborators ?? []).map { Converti.persona($0, amicizia($0.id), client) }
        var chi: [String: Persona] = [:]
        for persona in amici + collaboratori + [proprietario] { chi[persona.id] = persona }
        if let profilo = server.app?.profilo, let mioID, chi[mioID] == nil {
            chi[mioID] = Persona(id: mioID, handle: profilo.handle, nome: profilo.nome, foto: profilo.foto, colore: profilo.tinta, amicizia: .io)
        }
        let visibilita: Raccolta.Visibilita = switch lista.visibility {
        case .public: .pubblica
        case .link: .link
        default: .privata
        }
        return Raccolta(id: lista.id, tipo: .playlist, titolo: lista.name, sottotitolo: lista.owner.displayName, descrizione: lista.description,
                        copertina: Converti.media(lista.cover, client), visibilita: visibilita, collaborativa: lista.collaborative,
                        collaboratori: collaboratori, proprietario: proprietario, mia: lista.role == .owner, seguita: lista.role == .follower,
                        fissata: lista.role == .owner && lista.pinned,
                        seguaci: lista.visibility == .public ? lista.followers : nil,
                        voci: pagina.items.map { voce in
                            VoceRaccolta(id: voce.id, brano: voce.track, aggiuntoDa: voce.addedBy.flatMap { chi[$0] }, aggiuntoIl: voce.addedAt.date)
                        })
    }

    /// Le playlist pubbliche trovate sul server, le più seguite prima (al massimo 20). Senza brani: la pagina li legge
    /// quando si apre. Per quelle senza copertina la figura è quella del primo brano, che il server manda già.
    func cercaPlaylist(_ testo: String) async throws -> [Raccolta] {
        let client = self.client
        let pulito = testo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pulito.count >= 2 else { return [] }
        return schede(try await alServer { try await client.searchPlaylists(pulito, limit: 20) }.items)
    }

    /// Le pubbliche più seguite degli altri, per la fila sulla Home (al massimo 12).
    func playlistPopolari() async throws -> [Raccolta] {
        let client = self.client
        return schede(try await alServer { try await client.popularPlaylists(limit: 12) }.items)
    }

    /// Le playlist della scoperta come schede, senza brani. Senza copertina, la figura che il server manda già.
    private func schede(_ elenco: [Playlist]) -> [Raccolta] {
        elenco.map { lista in
            var scheda = raccolta(PlaylistPage(playlist: lista, items: [], nextCursor: nil), [])
            if scheda.copertina == nil { scheda.copertina = lista.artwork ?? figura(di: lista.id) }
            return scheda
        }
    }

    func crea(nome: String) async throws -> Raccolta {
        try await crea(nome: nome, descrizione: nil)
    }

    func crea(nome: String, descrizione: String?) async throws -> Raccolta {
        let client = self.client
        let pulito = nome.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(pulito.count) else { throw Avviso("The name must be 1 to 100 characters.") }
        // il server tiene descrizioni fino a 300 caratteri: una più lunga o che non gli va non deve far perdere la playlist
        let testo = descrizione.map { String($0.prefix(280)) }
        let nuova: Playlist
        do {
            nuova = try await client.createPlaylist(name: pulito, description: testo)
        } catch let errore as APIError where testo != nil && errore.status == 400 {
            nuova = try await alServer { try await client.createPlaylist(name: pulito) }
        } catch {
            throw Testi.avviso(error)
        }
        let pagina = PlaylistPage(playlist: nuova, items: [], nextCursor: nil)
        lette[nuova.id] = (nuova.updatedAt, pagina)
        return raccolta(pagina, [])
    }

    func salva(_ raccolta: Raccolta) async throws {
        let client = self.client
        let id = raccolta.id
        let prima = try await alServer { try await client.playlist(id: id, limit: 1).playlist }
        if prima.role == .owner {
            var patch = PlaylistPatch()
            if raccolta.titolo != prima.name { patch.name = raccolta.titolo }
            if raccolta.descrizione != prima.description { patch.description = String(raccolta.descrizione.prefix(300)) }
            let visibilita: PlaylistVisibility = switch raccolta.visibilita {
            case .pubblica: .public
            case .link: .link
            case .privata: .private
            }
            if visibilita != prima.visibility { patch.visibility = visibilita }
            if raccolta.collaborativa != prima.collaborative { patch.collaborative = raccolta.collaborativa }
            if raccolta.fissata != prima.pinned { patch.pinned = raccolta.fissata }
            guard patch != PlaylistPatch() else { return }
            _ = try await alServer { try await client.updatePlaylist(id: id, patch) }
        } else if raccolta.seguita != (prima.role == .follower) {
            // di una playlist degli altri si cambia solo se la seguo
            if raccolta.seguita {
                try await alServer { try await client.followPlaylist(id: id) }
            } else {
                try await alServer { try await client.unfollowPlaylist(id: id) }
            }
        }
        lette[id] = nil
    }

    func imposta(collaboratori: [Persona], in id: String) async throws {
        let client = self.client
        defer { lette[id] = nil }
        let prima = try await alServer { try await client.playlist(id: id, limit: 1).playlist }
        let adesso = Set((prima.collaborators ?? []).map(\.id))
        let voluti = Set(collaboratori.map(\.id))
        // prima chi esce, così il tetto dei cinquanta non ferma chi entra
        for utente in adesso.subtracting(voluti).sorted() {
            try await alServer { try await client.removePlaylistCollaborator(id: id, userID: utente) }
        }
        for persona in collaboratori where !adesso.contains(persona.id) {
            do {
                try await alServer { try await client.addPlaylistCollaborator(id: id, userID: persona.id) }
            } catch let errore as Avviso {
                throw Avviso("\(persona.nome) couldn't be added. \(errore.testo)")
            }
        }
    }

    func impostaCopertina(_ id: String, file: URL?) async throws -> URL? {
        let client = self.client
        defer { lette[id] = nil }
        guard let file else {
            try await alServer { try await client.deletePlaylistCover(id: id) }
            return nil
        }
        let immagine = try Converti.immagine(file)
        guard immagine.dati.count <= 4 * 1024 * 1024 else { throw Avviso("The cover can be up to 4 MB.") }
        let caricata = try await alServer { try await client.uploadPlaylistCover(id: id, data: immagine.dati, contentType: immagine.tipo) }
        return client.mediaURL(caricata)
    }

    func elimina(_ id: String) async throws {
        let client = self.client
        try await alServer { try await client.deletePlaylist(id: id) }
        lette[id] = nil
    }

    func aggiungi(_ brani: [Track], a id: String) async throws {
        let client = self.client
        // come prima: un brano che c'è già non si ripete
        var pagina = lette[id]?.pagina
        if pagina == nil { pagina = try? await client.fullPlaylist(id: id) }
        var visti = Set(pagina?.items.map(\.track.key) ?? [])
        let nuovi = brani.filter { visti.insert($0.key).inserted }
        guard !nuovi.isEmpty else { return }
        _ = try await alServer { try await client.addPlaylistItems(id: id, allTracks: nuovi) }
        lette[id] = nil
    }

    func togli(voci: [String], da id: String) async throws {
        let client = self.client
        try await alServer { try await client.removePlaylistItems(id: id, itemIDs: voci) }
        lette[id] = nil
    }

    func sposta(voce: String, dopo: String?, in id: String) async throws {
        let client = self.client
        try await alServer { try await client.movePlaylistItem(id: id, itemID: voce, after: dopo) }
        lette[id] = nil
    }

    // MARK: Libreria

    private func voci(_ tipo: LibraryKind) async throws -> [LibraryEntry] {
        let client = self.client
        // il server le dà in ordine di modifica: le pagine vogliono le più recenti per prime
        return try await alServer { try await client.libraryChanges(kind: tipo).entries }.filter { !$0.removed }.reversed()
    }

    /// All'ingresso: i cuori della libreria diventano quelli del lettore, che li disegna pieni.
    func caricaCuori() async {
        guard let brani = try? await voci(.track).compactMap(\.track), let app = server.app else { return }
        let chiavi = Set(brani.map(\.key))
        app.lettore.preferiti = chiavi
        cuoriServer = chiavi
    }

    func preferiti() async throws -> [Track] {
        let brani = try await voci(.track).compactMap(\.track)
        let chiavi = Set(brani.map(\.key))
        if let app = server.app {
            let prima = cuoriServer ?? []
            app.lettore.preferiti.formUnion(chiavi.subtracting(prima))
            app.lettore.preferiti.subtract(prima.subtracting(chiavi))
        }
        cuoriServer = chiavi
        return brani
    }

    func imposta(preferito: Bool, _ brano: Track) async throws {
        let client = self.client
        if preferito {
            _ = try await alServer { try await client.saveToLibrary(brano) }
            cuoriServer?.insert(brano.key)
        } else {
            try await alServer { try await client.removeFromLibrary(kind: .track, key: brano.key) }
            cuoriServer?.remove(brano.key)
        }
    }

    /// A pezzi da 500 con l'import della libreria: una richiesta ogni 500 cuori, non una a brano.
    func importa(preferiti brani: [Track]) async throws {
        guard !brani.isEmpty else { return }
        let client = self.client
        _ = try await alServer { try await client.importLibrary(allTracks: brani) }
        cuoriServer?.formUnion(brani.map(\.key))
    }

    /// In blocco con l'import della libreria: una richiesta ogni 500, non una per album o artista.
    func importa(album: [Album], artisti: [Artist]) async throws {
        guard !album.isEmpty || !artisti.isEmpty else { return }
        let client = self.client
        _ = try await alServer {
            try await client.importLibrary(albums: album.map { AlbumSnapshot($0, key: $0.id) },
                                           artists: artisti.map { ArtistSnapshot($0, key: $0.id) })
        }
    }

    func albumSalvati() async throws -> [Album] {
        try await voci(.album).compactMap(\.album).map { disco in
            Album(id: disco.key, title: disco.title, artists: disco.artists, artwork: disco.artwork, year: disco.year, refs: disco.refs)
        }
    }

    func artistiSeguiti() async throws -> [Artist] {
        try await voci(.artist).compactMap(\.artist).map { Artist(id: $0.key, name: $0.name, image: $0.image, refs: $0.refs) }
    }

    func imposta(salvato: Bool, _ album: Album) async throws {
        let client = self.client
        // la chiave è l'id del catalogo (`dz:…`): così la pagina dell'album si riapre e si riconosce salvato
        if salvato {
            _ = try await alServer { try await client.saveToLibrary(AlbumSnapshot(album, key: album.id)) }
        } else {
            try await alServer { try await client.removeFromLibrary(kind: .album, key: album.id) }
        }
    }

    func imposta(seguito: Bool, _ artista: Artist) async throws {
        let client = self.client
        if seguito {
            _ = try await alServer { try await client.saveToLibrary(ArtistSnapshot(artista, key: artista.id)) }
        } else {
            try await alServer { try await client.removeFromLibrary(kind: .artist, key: artista.id) }
        }
    }
}
