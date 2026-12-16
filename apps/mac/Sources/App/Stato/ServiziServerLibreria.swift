import Foundation
import PlayerCloud
import PlayerModels

// Playlist, brani col cuore, album salvati e artisti seguiti sul server.

@MainActor
final class ServerLibreria: ServizioLibreria {
    private unowned let server: Server
    private var client: APIClient { server.client }

    /// Le playlist lette coi loro brani: l'elenco del server non li porta, le tessere sì (copertina e «suona»).
    /// Si rileggono solo quando `updated_at` cambia. Ogni cambiamento finisce anche nella copia su disco.
    private var lette: [String: (aggiornata: ServerTime, pagina: PlaylistPage)] = [:] { didSet { salvaPlaylistPoi() } }
    /// L'ultimo elenco delle mie playlist, nell'ordine del server.
    private var elenco: [Playlist]? { didSet { salvaPlaylistPoi() } }
    /// Le chiavi col cuore sul server all'ultima lettura. A ogni lettura il lettore riceve quelle nuove (messe da un
    /// altro dispositivo o da un'importazione) e perde quelle sparite: le pagine che confrontano i due elenchi
    /// (Scaffale.allineaPreferiti) toglierebbero dalla libreria quello che il lettore non sa ancora.
    private var cuoriServer: Set<String>?

    /// Una specie della libreria (cuori, album, artisti) com'era all'ultima lettura dal server: le voci per chiave,
    /// da dove ripartire con `since` e quando si è riletto tutto l'ultima volta.
    struct Specchio: Codable, Sendable {
        var voci: [String: LibraryEntry]
        var since: ServerTime?
        var completaIl: Date
    }
    private struct CopiaLibreria: Codable, Sendable { var specchi: [String: Specchio] }
    private struct CopiaPlaylist: Codable, Sendable { var elenco: [Playlist]; var pagine: [PlaylistPage] }

    private var specchi: [LibraryKind: Specchio] = [:] { didSet { salvaLibreriaPoi() } }
    /// Le scritture fatte da qui, per specie: una lettura partita prima di una scrittura non vale come lettura nuova.
    private var scritture: [LibraryKind: Int] = [:]
    /// La lettura in corso per specie: chi chiede mentre è in viaggio aspetta quella (all'avvio Libreria, Radio e
    /// `sincronizza` chiedono i cuori quasi insieme), se nel frattempo non si è scritto niente.
    private var inViaggio: [LibraryKind: (scrittura: Int, compito: Task<[LibraryEntry], Error>)] = [:]
    /// Di chi sono le copie in memoria, e la loro lettura dal disco.
    private var account: String?
    private var copieLette: Task<Void, Never>?
    /// Falso mentre le copie si leggono dal disco: intanto non si scrive niente (una copia vuota passerebbe sopra quella vera).
    private var copiePronte = false
    private var salvataggi: Set<String> = []

    init(server: Server) { self.server = server }

    func dimentica() {
        if let account { CopieLocali.cancella(account: account) }
        account = nil
        copieLette = nil
        copiePronte = false
        lette = [:]
        elenco = nil
        specchi = [:]
        inViaggio = [:]
        cuoriServer = nil
    }

    // MARK: Copie sull'apparecchio

    /// Apre le copie su disco dell'account (una volta): dopo, le pagine hanno subito le playlist e la libreria di
    /// ieri, e il server manda solo quello che è cambiato. Quello che è già arrivato dalla rete non si copre.
    func apriCopie(_ id: String) async {
        if account == id { await copieLette?.value; return }
        account = id
        copiePronte = false
        lette = [:]
        elenco = nil
        specchi = [:]
        inViaggio = [:]
        cuoriServer = nil
        let compito = Task { @MainActor [weak self] in
            async let libreria = CopieLocali.leggi(CopiaLibreria.self, "libreria", account: id)
            async let liste = CopieLocali.leggi(CopiaPlaylist.self, "playlist", account: id)
            let (copiaLibreria, copiaListe) = await (libreria, liste)
            guard let self, self.account == id else { return }
            for (specie, specchio) in copiaLibreria?.specchi ?? [:] where self.specchi[LibraryKind(rawValue: specie)] == nil {
                self.specchi[LibraryKind(rawValue: specie)] = specchio
            }
            if let copiaListe {
                if self.elenco == nil { self.elenco = copiaListe.elenco }
                for pagina in copiaListe.pagine where self.lette[pagina.playlist.id] == nil {
                    self.lette[pagina.playlist.id] = (pagina.playlist.updatedAt, pagina)
                }
            }
            self.copiePronte = true
        }
        copieLette = compito
        await compito.value
    }

    /// I cuori della copia nel lettore, finché il server non risponde: il cuore pieno si vede subito, anche senza rete.
    /// Diventano anche il «prima» dei confronti, così all'arrivo del server passa solo la differenza.
    func seminaCuori() {
        guard let app = server.app, app.lettore.preferiti.isEmpty, cuoriServer == nil, let specchio = specchi[.track] else { return }
        let chiavi = Set(ordinate(specchio).compactMap(\.track).map(\.key))
        app.lettore.preferiti = chiavi
        cuoriServer = chiavi
    }

    /// Una copia da mostrare (mai da usare per scrivere): le mie playlist come all'ultima lettura.
    func copiaPlaylist() -> [Raccolta]? {
        guard let elenco else { return nil }
        let amici = server.sociale.amiciInMemoria
        return elenco.map { lista in raccolta(lette[lista.id]?.pagina ?? PlaylistPage(playlist: lista, items: [], nextCursor: nil), amici) }
    }

    /// Una playlist come all'ultima lettura, se la si è già aperta (o è fra le mie).
    func copia(playlist id: String) -> Raccolta? {
        guard let pagina = lette[id]?.pagina else { return nil }
        return raccolta(pagina, server.sociale.amiciInMemoria)
    }

    /// I gusti come all'ultima lettura (cuori, album salvati, artisti seguiti): per la Home, che non deve aspettare la
    /// rete per sapere cosa mi piace.
    func copiaGusti() -> (preferiti: [Track], album: [Album], artisti: [Artist])? {
        // tutte e tre, o nessuna: con i soli cuori (appena entrati) la Home si farebbe senza artisti e dischi
        guard specchi[.track] != nil, specchi[.album] != nil, specchi[.artist] != nil else { return nil }
        return (specchi[.track].map { ordinate($0).compactMap(\.track) } ?? [],
                specchi[.album].map { ordinate($0).compactMap(\.album).map(Self.album) } ?? [],
                specchi[.artist].map { ordinate($0).compactMap(\.artist).map(Self.artista) } ?? [])
    }

    /// Le scritture su disco si raccolgono: tante modifiche di fila diventano una scrittura sola, mezzo secondo dopo.
    private func salvaPlaylistPoi() { salvaPoi("playlist") }
    private func salvaLibreriaPoi() { salvaPoi("libreria") }
    private func salvaPoi(_ nome: String) {
        guard account != nil, copiePronte, salvataggi.insert(nome).inserted else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            // il nome si toglie sempre, anche se nel frattempo si è usciti: se no le copie non si scriverebbero più
            self.salvataggi.remove(nome)
            guard let account = self.account, self.copiePronte else { return }
            if nome == "playlist" {
                guard let elenco = self.elenco else { return }
                let mie = Set(elenco.map(\.id))
                CopieLocali.scrivi(CopiaPlaylist(elenco: elenco, pagine: self.lette.values.map(\.pagina).filter { mie.contains($0.playlist.id) }),
                                   "playlist", account: account)
            } else {
                CopieLocali.scrivi(CopiaLibreria(specchi: Dictionary(uniqueKeysWithValues: self.specchi.map { ($0.key.rawValue, $0.value) })),
                                   "libreria", account: account)
            }
        }
    }

    /// La figura di una playlist già letta: la copertina scelta o quella del primo brano.
    func figura(di id: String) -> URL? {
        guard let letta = lette[id]?.pagina else { return nil }
        return Converti.media(letta.playlist.cover, client) ?? letta.items.first?.track.artwork
    }

    // MARK: Playlist

    func playlist() async throws -> [Raccolta] {
        await copieLette?.value
        let chi = account
        let client = self.client
        let elenco: [Playlist]
        do {
            elenco = try await alServer { try await Pagination.collect { try await client.playlists(cursor: $0) } }
        } catch {
            // senza rete: le playlist di ieri, invece di niente
            if Self.passeggero(error), let copia = copiaPlaylist() { return copia }
            throw error
        }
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
        // nel frattempo è entrato un altro account: quello che è tornato non è suo
        guard chi == account else { throw CancellationError() }
        for pagina in pagine { lette[pagina.playlist.id] = (pagina.playlist.updatedAt, pagina) }
        let viste = Set(elenco.map(\.id))
        lette = lette.filter { viste.contains($0.key) }
        self.elenco = elenco
        let amici = await server.sociale.amiciRecenti()
        return elenco.map { lista in
            guard let pagina = lette[lista.id]?.pagina else { return raccolta(PlaylistPage(playlist: lista, items: [], nextCursor: nil), amici) }
            return raccolta(pagina, amici)
        }
    }

    func playlist(_ id: String) async throws -> Raccolta {
        await copieLette?.value
        let chi = account
        let client = self.client
        let pagina: PlaylistPage
        do {
            pagina = try await client.fullPlaylist(id: id)
        } catch APIError.notFound {
            lette[id] = nil
            elenco?.removeAll { $0.id == id }
            throw Avviso("This playlist is gone")
        } catch {
            // senza rete (o col server che non risponde): com'era all'ultima lettura. Un «non puoi vederla» resta un errore.
            if Self.passeggero(error), let copia = copia(playlist: id) { return copia }
            throw Testi.avviso(error)
        }
        guard chi == account else { throw CancellationError() }
        lette[id] = (pagina.playlist.updatedAt, pagina)
        let amici = await server.sociale.amiciRecenti()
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
        let originale = try Converti.immagine(file)
        // rimpicciolita e in JPEG fuori dal thread principale: una foto da 48 megapixel chiede un attimo
        let immagine = await Task.detached(priority: .userInitiated) {
            CopertinaLeggera.prepara(originale.dati, tipo: originale.tipo)
        }.value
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

    /// Le voci di una specie come le ha il server adesso, le più recenti prima. Il server manda solo quello che è cambiato
    /// dall'ultima lettura (`since`, le cose tolte comprese); una volta al giorno si rilegge tutto. Senza rete l'errore
    /// resta: chi deve mostrare qualcosa lo stesso usa le copie (`copiaGusti`).
    private func voci(_ tipo: LibraryKind) async throws -> [LibraryEntry] {
        await copieLette?.value
        // si legge finché nessuna scrittura cade durante la lettura: così il risultato la comprende sempre
        while true {
            let scrittura = scritture[tipo, default: 0]
            let compito: Task<[LibraryEntry], Error>
            if let viaggio = inViaggio[tipo], viaggio.scrittura == scrittura {
                compito = viaggio.compito
            } else {
                compito = Task { @MainActor in try await self.rileggi(tipo) }
                inViaggio[tipo] = (scrittura, compito)
            }
            let risultato: [LibraryEntry]
            do {
                risultato = try await compito.value
            } catch {
                if inViaggio[tipo]?.compito == compito { inViaggio[tipo] = nil }
                throw error
            }
            if inViaggio[tipo]?.compito == compito { inViaggio[tipo] = nil }
            if scritture[tipo, default: 0] == scrittura { return risultato }
        }
    }

    private func rileggi(_ tipo: LibraryKind) async throws -> [LibraryEntry] {
        let client = self.client
        let chi = account
        let scrittura = scritture[tipo, default: 0]
        let prima = specchi[tipo]
        // tutto da capo senza copia, o se l'ultima volta è di più di un giorno fa: le cose tolte restano sul server
        // 90 giorni, e una modifica nello stesso millesimo dell'ultima letta sfuggirebbe a `since`
        let tutto = prima?.since == nil || Date().timeIntervalSince(prima?.completaIl ?? .distantPast) > 86_400
        let cambi = try await alServer { try await client.libraryChanges(kind: tipo, since: tutto ? nil : prima?.since) }
        // nel frattempo è entrato un altro account: la sua libreria non si mescola con questa
        guard chi == account else { throw CancellationError() }
        // una scrittura è caduta durante la lettura: quello che è tornato è più vecchio di lei, e mescolarlo riporterebbe
        // indietro la copia (un cuore tolto che torna). Chi aspettava rilegge (`voci`), questa lettura non conta
        guard scritture[tipo, default: 0] == scrittura else { return [] }
        // la copia può essere cambiata mentre si aspettava (un'altra lettura): si parte dall'ultima
        let base = tutto ? nil : (specchi[tipo] ?? prima)
        var voci = base?.voci ?? [:]
        for voce in cambi.entries { voci[voce.key] = voce.removed ? nil : voce }
        let since = [cambi.since, base?.since].compactMap { $0 }.max()
        let nuovo = Specchio(voci: voci, since: since, completaIl: tutto ? Date() : (base?.completaIl ?? Date()))
        specchi[tipo] = nuovo
        return ordinate(nuovo)
    }

    /// Un guasto che passa (rete, server che non risponde, troppe richieste): allora le copie valgono come risposta.
    static func passeggero(_ errore: Error) -> Bool {
        switch errore {
        case APIError.networkDown, APIError.server, APIError.rateLimited: return true
        case let errore as URLError: return errore.code != .cancelled
        default: return false
        }
    }

    /// Le più recenti prima, come le dava il server rovesciato (in ordine di modifica, poi di chiave).
    private func ordinate(_ specchio: Specchio) -> [LibraryEntry] {
        specchio.voci.values.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.key > $1.key }
    }

    /// Dopo una scrittura: la prossima lettura (e chi aspettava quella in viaggio) chiede di nuovo e trova la scrittura.
    private func cambiata(_ tipo: LibraryKind) {
        scritture[tipo, default: 0] += 1
    }

    private static func album(_ disco: AlbumSnapshot) -> Album {
        Album(id: disco.key, title: disco.title, artists: disco.artists, artwork: disco.artwork, year: disco.year, refs: disco.refs)
    }

    private static func artista(_ artista: ArtistSnapshot) -> Artist {
        Artist(id: artista.key, name: artista.name, image: artista.image, refs: artista.refs)
    }

    /// All'ingresso: i cuori della libreria diventano quelli del lettore, che li disegna pieni.
    func caricaCuori() async {
        guard let brani = try? await voci(.track).compactMap(\.track), let app = server.app else { return }
        let chiavi = Set(brani.map(\.key))
        if let prima = cuoriServer {
            // il lettore aveva già i cuori della copia (`seminaCuori`): passa solo la differenza, così un cuore messo qui
            // mentre il server rispondeva resta
            app.lettore.preferiti.formUnion(chiavi.subtracting(prima))
            app.lettore.preferiti.subtract(prima.subtracting(chiavi))
        } else {
            app.lettore.preferiti = chiavi
        }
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
        defer { cambiata(.track) }
        // il lettore sa sempre i cuori scritti da qui, da qualunque strada arrivino (il tasto, il menu, un'importazione):
        // il confronto di `Scaffale.allineaPreferiti` toglierebbe dal server un cuore che il lettore non conosce
        if preferito {
            _ = try await alServer { try await client.saveToLibrary(brano) }
            cuoriServer?.insert(brano.key)
            server.app?.lettore.preferiti.insert(brano.key)
        } else {
            try await alServer { try await client.removeFromLibrary(kind: .track, key: brano.key) }
            cuoriServer?.remove(brano.key)
            server.app?.lettore.preferiti.remove(brano.key)
        }
    }

    /// A pezzi da 500 con l'import della libreria: una richiesta ogni 500 cuori, non una a brano.
    func importa(preferiti brani: [Track]) async throws {
        guard !brani.isEmpty else { return }
        let client = self.client
        defer { cambiata(.track) }
        _ = try await alServer { try await client.importLibrary(allTracks: brani) }
        cuoriServer?.formUnion(brani.map(\.key))
        server.app?.lettore.preferiti.formUnion(brani.map(\.key))
    }

    /// In blocco con l'import della libreria: una richiesta ogni 500, non una per album o artista.
    func importa(album: [Album], artisti: [Artist]) async throws {
        guard !album.isEmpty || !artisti.isEmpty else { return }
        let client = self.client
        defer { cambiata(.album); cambiata(.artist) }
        _ = try await alServer {
            try await client.importLibrary(albums: album.map { AlbumSnapshot($0, key: $0.id) },
                                           artists: artisti.map { ArtistSnapshot($0, key: $0.id) })
        }
    }

    func albumSalvati() async throws -> [Album] {
        try await voci(.album).compactMap(\.album).map(Self.album)
    }

    func artistiSeguiti() async throws -> [Artist] {
        try await voci(.artist).compactMap(\.artist).map(Self.artista)
    }

    func imposta(salvato: Bool, _ album: Album) async throws {
        let client = self.client
        // la chiave è l'id del catalogo (`dz:…`): così la pagina dell'album si riapre e si riconosce salvato
        defer { cambiata(.album) }
        if salvato {
            _ = try await alServer { try await client.saveToLibrary(AlbumSnapshot(album, key: album.id)) }
        } else {
            try await alServer { try await client.removeFromLibrary(kind: .album, key: album.id) }
        }
    }

    func imposta(seguito: Bool, _ artista: Artist) async throws {
        let client = self.client
        defer { cambiata(.artist) }
        if seguito {
            _ = try await alServer { try await client.saveToLibrary(ArtistSnapshot(artista, key: artista.id)) }
        } else {
            try await alServer { try await client.removeFromLibrary(kind: .artist, key: artista.id) }
        }
    }
}
