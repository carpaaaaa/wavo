import Foundation
import PlayerCore
import PlayerImport
import PlayerModels
import os

// Qui non entrano AppModel, viste o Scaffale: solo i tipi dei servizi. Così la prova fuori dall'app compila proprio
// questo file, con una libreria finta accanto. Il collegamento con l'app sta in ImportazioneApp.swift.

/// Porta nella libreria quello che una persona ha esportato da un altro servizio, o una playlist da un link pubblico:
/// legge, cerca ogni brano nel catalogo, poi scrive playlist, cuori, album e artisti attraverso il servizio della
/// libreria (quello di prova o quello del server, è uguale). Tiene l'ultima importazione per chiudere i brani incerti.
@MainActor
final class Importazione {
    /// Il link finto dei fogli di prova (`PROVA_IMPORTA`): quello non si legge davvero.
    static let linkDiProva = "https://example.com/playlist/notti"

    private(set) var lettore: LinkImporter
    let identita: PlayerImport.ClientIdentity
    /// Chiamato prima di accendere dei cuori nella libreria, e per spegnerli se la scrittura si ferma: il lettore deve
    /// conoscerli prima, se no chi allinea i cuori li toglierebbe.
    var cuori: (@MainActor (_ chiavi: [String], _ accesi: Bool) -> Void)?
    /// Vero quando l'ultima importazione (o l'ultima scelta) ha cambiato qualcosa nella libreria.
    private(set) var haScritto = false

    /// Dove resta quale playlist ha creato ogni importazione; `nil` per tenerlo solo in memoria (le prove).
    private let archivio: URL?
    private var registro: [String: String] = [:]
    /// Le corrispondenze sicure delle importazioni passate, accanto al registro (senza registro, solo in memoria).
    private let memoria: MemoriaCorrispondenze
    private var sessione: Sessione?
    private var contatore = 0
    /// Che cosa è successo a ogni raccolta, nel registro di sistema: `/usr/bin/log show --predicate 'subsystem == "com.carpa.wavo"'`.
    nonisolated static let registro = Logger(subsystem: "com.carpa.wavo", category: "import")

    init(identita: PlayerImport.ClientIdentity, archivio: URL?) {
        lettore = LinkImporter(identity: identita)
        self.identita = identita
        self.archivio = archivio
        memoria = MemoriaCorrispondenze(file: archivio?.deletingLastPathComponent().appending(path: "Corrispondenze.json"))
        if let archivio, let dati = try? Data(contentsOf: archivio),
           let letto = try? JSONDecoder().decode([String: String].self, from: dati) {
            registro = letto
        }
    }

    /// L'adattatore del catalogo, col lettore di Deezer di questa importazione.
    func catalogo(su provider: any CatalogProvider) -> CatalogoImportazione {
        CatalogoImportazione(catalogo: provider, deezer: lettore.deezer)
    }

    // MARK: - Leggere

    /// La libreria di Spotify collegata (dalla pagina di Spotify dentro l'app), o `nil`.
    var spotify: (any SpotifyLibraryReading)? {
        // con l'app registrata collegata anche i link alle playlist di Spotify si leggono interi
        didSet { lettore = LinkImporter(identity: identita, spotify: spotify as? SpotifyWebAPI) }
    }
    /// La libreria di YouTube Music collegata (dalla pagina del sito, con l'accesso del lettore), o `nil`.
    var youtube: (any YouTubeLibraryReading)?
    /// La libreria di Apple Music sul Mac, col permesso di sistema, o `nil`.
    var appleMusic: LibreriaAppleMusic?
    /// Una chiave delle YouTube Data API, facoltativa: senza, i titoli delle playlist di Takeout arrivano dall'oEmbed.
    var chiaveYouTube: String?

    /// L'ultima lettura: quello che c'era nei file e nel link, e la panoramica di Spotify (le cui raccolte si leggono
    /// solo se scelte).
    private struct Lettura {
        var letto: ImportBundle
        var avvisiLink: [String]
        var spotify: SpotifyWebAPI.Overview?
        var youtube: YouTubeLibrary.Overview?
        var apple: [LibreriaAppleMusic.Lista]?
        /// I titoli che la libreria di Takeout dà già, per sigla di video.
        var titoli: [String: ImportedTrack]
    }
    private var lettura: Lettura?

    /// Legge file, link e account collegato, e dice cosa c'è. Non scrive niente.
    func leggi(file: [URL], link: String?, avanzamento: @escaping @MainActor (Double, String) -> Void = { _, _ in }) async throws -> AnteprimaImportazione {
        lettura = nil
        let indirizzo = (link ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !file.isEmpty || !indirizzo.isEmpty || spotify != nil || youtube != nil || appleMusic != nil else {
            throw Avviso("Connect an account, choose a file or paste a link.")
        }

        var letto = ImportBundle()
        var avvisiLink: [String] = []
        if !file.isEmpty {
            avanzamento(0, "Reading the files")
            do { letto.append(try await Self.leggi(file)) } catch {
                throw Avviso("A file couldn't be opened. Check that it's still there and try again.")
            }
        }
        if !indirizzo.isEmpty {
            avanzamento(0.3, "Opening the playlist page")
            do {
                letto.append(try await lettore.read(indirizzo))
            } catch {
                // fermata a metà: la richiesta può tornare come errore di rete, ma resta una fermata
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                // un link sbagliato accanto a dei file buoni è solo un avviso
                if file.isEmpty, spotify == nil, youtube == nil, appleMusic == nil { throw Avviso(Self.spiega(error)) }
                avvisiLink.append(Self.spiega(error))
            }
        }
        var panoramica: SpotifyWebAPI.Overview?
        if let spotify {
            avanzamento(0.6, "Reading your Spotify library")
            do {
                panoramica = try await spotify.overview()
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                self.spotify = nil
                let frase = (error as? ImportError) == .unauthorized ? "Your Spotify access expired. Connect your account again."
                    : "Your Spotify library couldn't be read. \(Self.spiega(error))"
                if file.isEmpty, indirizzo.isEmpty, youtube == nil, appleMusic == nil { throw Avviso(frase) }
                avvisiLink.append(frase)
            }
        }
        var libreriaYouTube: YouTubeLibrary.Overview?
        if let youtube {
            avanzamento(0.8, "Reading your YouTube Music library")
            do {
                libreriaYouTube = try await youtube.overview()
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                self.youtube = nil
                let frase = (error as? ImportError) == .unauthorized ? "You're not signed in to YouTube Music anymore. Connect it again."
                    : "Your YouTube Music library couldn't be read. \(Self.spiega(error))"
                if file.isEmpty, indirizzo.isEmpty, panoramica == nil, appleMusic == nil { throw Avviso(frase) }
                avvisiLink.append(frase)
            }
        }
        var listeApple: [LibreriaAppleMusic.Lista]?
        if let appleMusic {
            avanzamento(0.9, "Reading your Apple Music library")
            do {
                listeApple = try await appleMusic.panoramica()
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                let frase = Self.spiega(error)
                if file.isEmpty, indirizzo.isEmpty, panoramica == nil, libreriaYouTube == nil { throw Avviso(frase) }
                avvisiLink.append(frase)
            }
        }
        try Task.checkCancellation()

        var voci = letto.rows.map { riga in
            AnteprimaImportazione.Voce(id: "f" + riga.id, tipo: Self.tipo(riga.kind),
                                       nome: Self.nome(tipo: riga.kind, nome: riga.name, origine: letto.collections[Int(riga.id)!].origin),
                                       quanti: riga.count, copertina: riga.artworkURL)
        }
        if let panoramica {
            if panoramica.likedCount > 0 {
                voci.append(.init(id: "s:liked", tipo: .preferiti, nome: "Liked songs", quanti: panoramica.likedCount))
            }
            // senza conteggio si mostra lo stesso: le playlist degli altri spesso non lo dicono
            for lista in panoramica.playlists where lista.trackCount != 0 || !panoramica.canReadTracks(of: lista) {
                voci.append(.init(id: "s:p:" + lista.id, tipo: .playlist, nome: lista.name, quanti: lista.trackCount ?? 0, copertina: lista.artworkURL,
                                  bloccata: panoramica.canReadTracks(of: lista) ? nil
                                      : "Spotify only shares playlists you made. Add your Spotify data export to bring them."))
            }
            if panoramica.albumCount > 0 { voci.append(.init(id: "s:albums", tipo: .album, nome: "Saved albums", quanti: panoramica.albumCount)) }
            if panoramica.artistCount > 0 { voci.append(.init(id: "s:artists", tipo: .artisti, nome: "Followed artists", quanti: panoramica.artistCount)) }
        }
        if let libreriaYouTube {
            if libreriaYouTube.likedCount > 0 {
                voci.append(.init(id: "y:liked", tipo: .preferiti, nome: libreriaYouTube.likesTitle, quanti: libreriaYouTube.likedCount))
            }
            for lista in libreriaYouTube.playlists where lista.itemCount != 0 {
                voci.append(.init(id: "y:p:" + lista.id, tipo: .playlist, nome: lista.title, quanti: lista.itemCount ?? 0, copertina: lista.artworkURL))
            }
        }
        for lista in listeApple ?? [] where lista.quanti > 0 {
            voci.append(.init(id: "a:" + lista.id, tipo: .playlist, nome: lista.nome, quanti: lista.quanti))
        }
        let avvisi = avvisiLink + Self.avvisi(di: letto)
        guard !voci.isEmpty else {
            throw Avviso(avvisi.isEmpty ? "Nothing to import was found." : avvisi.joined(separator: " "))
        }
        lettura = Lettura(letto: letto, avvisiLink: avvisiLink, spotify: panoramica, youtube: libreriaYouTube, apple: listeApple,
                          titoli: YouTubeTitles.library(in: letto))
        avanzamento(1, "")
        return AnteprimaImportazione(voci: voci, avvisi: avvisi)
    }

    // MARK: - Importare

    /// Legge e porta tutto quello che si può portare, senza scelta (le prove senza finestre).
    func importa(file: [URL], link: String?, libreria: any ServizioLibreria, catalogo: CatalogoImportazione, ambito: String,
                 avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        let anteprima = try await leggi(file: file, link: link)
        return try await importa(scelte: Set(anteprima.sceglibili.map(\.id)), libreria: libreria, catalogo: catalogo, ambito: ambito,
                                 avanzamento: avanzamento)
    }

    /// Porta nella libreria solo le righe scelte dell'ultima lettura.
    /// - Parameter ambito: chi possiede la libreria (tipo di servizio e account): le playlist create si riusano solo lì.
    func importa(scelte: Set<String>, libreria: any ServizioLibreria, catalogo: CatalogoImportazione, ambito: String,
                 avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        haScritto = false
        guard let lettura else { throw Avviso("Read your files again, then choose what to import.") }
        guard !scelte.isEmpty else { throw Avviso("Choose at least one list to import.") }

        // 1. Le raccolte scelte: quelle dei file subito, quelle di Spotify lette adesso
        var letto = lettura.letto.selecting(Set(scelte.compactMap { $0.hasPrefix("f") ? String($0.dropFirst()) : nil }))
        var avvisi = lettura.avvisiLink
        let daSpotify = scelte.filter { $0.hasPrefix("s:") }.sorted { Self.ordineSpotify($0) < Self.ordineSpotify($1) }
        let daYouTube = scelte.filter { $0.hasPrefix("y:") }.sorted { ($0 == "y:liked" ? 0 : 1, $0) < ($1 == "y:liked" ? 0 : 1, $1) }
        let senzaTitolo = YouTubeTitles.untitledCount(in: letto)
        // la parte prima del confronto: un po' per Spotify, di più per i titoli di YouTube (una richiesta a video)
        let quotaPrima = (daSpotify.isEmpty && daYouTube.isEmpty ? 0 : 0.08) + (senzaTitolo == 0 ? 0 : 0.3)
        let lettureAccount = daSpotify.count + daYouTube.count
        if let spotify, let panoramica = lettura.spotify, !daSpotify.isEmpty {
            let leggiUna: @Sendable (String) async throws -> ImportBundle = { scelta in
                switch scelta {
                case "s:liked": return try await spotify.likedSongs()
                case "s:albums": return try await spotify.savedAlbums()
                case "s:artists": return try await spotify.followedArtists()
                default:
                    let id = String(scelta.dropFirst("s:p:".count))
                    guard let lista = panoramica.playlists.first(where: { $0.id == id }), panoramica.canReadTracks(of: lista) else { return ImportBundle() }
                    return try await spotify.playlist(lista)
                }
            }
            var lette = [Result<ImportBundle, Error>?](repeating: nil, count: daSpotify.count)
            var finite = 0
            func segna(_ posto: Int, _ esito: Result<ImportBundle, Error>) {
                lette[posto] = esito
                finite += 1
                avanzamento(0.08 * Double(finite) / Double(lettureAccount), "Reading your Spotify library")
            }
            // Da sole le prime di ogni tipo (la pagina del lettore impara lì la richiesta da rifare), poi le altre
            // playlist tre alla volta. L'ordine delle raccolte resta quello scelto.
            let primaPlaylist = daSpotify.firstIndex { $0.hasPrefix("s:p:") }
            let insieme = daSpotify.indices.filter { daSpotify[$0].hasPrefix("s:p:") && $0 != primaPlaylist }
            for posto in daSpotify.indices where !insieme.contains(posto) {
                try Task.checkCancellation()
                do { segna(posto, .success(try await leggiUna(daSpotify[posto]))) } catch { segna(posto, .failure(error)) }
            }
            await withTaskGroup(of: (Int, Result<ImportBundle, Error>).self) { gruppo in
                var coda = insieme[...]
                func aggiungi() {
                    guard let posto = coda.popFirst() else { return }
                    let scelta = daSpotify[posto]
                    gruppo.addTask {
                        do { return (posto, .success(try await leggiUna(scelta))) } catch { return (posto, .failure(error)) }
                    }
                }
                for _ in 0..<3 { aggiungi() }
                while let (posto, esito) = await gruppo.next() {
                    segna(posto, esito)
                    aggiungi()
                }
            }
            for (posto, esito) in lette.enumerated() {
                switch esito {
                case .success(let raccolte)?:
                    letto.append(raccolte)
                case .failure(let error)?:
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    if (error as? ImportError) == .unauthorized { throw Avviso("Your Spotify access expired. Connect your account again.") }
                    Self.registro.error("import: lettura da Spotify fallita: \(Self.spiega(error), privacy: .public)")
                    // il nome della lista che manca, così si sa quale reimportare
                    avvisi.append("\(Self.nomeSpotify(daSpotify[posto], in: panoramica)) couldn't be read from Spotify. \(Self.spiega(error)) Import it again to bring it.")
                case nil:
                    break
                }
            }
        }
        if let youtube, let libreria = lettura.youtube, !daYouTube.isEmpty {
            for (posto, scelta) in daYouTube.enumerated() {
                try Task.checkCancellation()
                avanzamento(0.08 * Double(daSpotify.count + posto) / Double(lettureAccount), "Reading your YouTube Music library")
                do {
                    if scelta == "y:liked" {
                        letto.append(try await youtube.likes(libreria))
                    } else if let lista = libreria.playlists.first(where: { "y:p:" + $0.id == scelta }) {
                        letto.append(try await youtube.playlist(lista))
                    }
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    if (error as? ImportError) == .unauthorized { throw Avviso("You're not signed in to YouTube Music anymore. Connect it again.") }
                    avvisi.append("Part of your YouTube Music library couldn't be read. \(Self.spiega(error))")
                }
            }
        }
        if let appleMusic, let liste = lettura.apple {
            for lista in liste where scelte.contains("a:" + lista.id) {
                try Task.checkCancellation()
                avanzamento(0.08, "Reading your Apple Music library")
                do {
                    letto.append(try await appleMusic.raccolta(lista))
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    avvisi.append("\(lista.nome) couldn't be read from Apple Music. \(Self.spiega(error))")
                }
            }
        }
        if senzaTitolo > 0 {
            let inizio = daSpotify.isEmpty && daYouTube.isEmpty ? 0 : 0.08
            let titoli = YouTubeTitles(identity: identita, apiKey: chiaveYouTube)
            let passo: @Sendable (Int, Int) -> Void = { fatti, tutti in
                Task { @MainActor in
                    avanzamento(inizio + 0.3 * Double(fatti) / Double(max(1, tutti)), "Looking up song titles on YouTube, \(fatti) of \(tutti)")
                }
            }
            do {
                letto = try await titoli.fill(letto, library: lettura.titoli, progress: passo)
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                throw Avviso("The song titles couldn't be found on YouTube. \(Self.spiega(error))")
            }
        }
        try Task.checkCancellation()
        avvisi += Self.avvisi(di: letto)
        guard !letto.collections.isEmpty else {
            throw Avviso(avvisi.isEmpty ? "Nothing to import was found." : avvisi.joined(separator: " "))
        }
        let resto: @MainActor (Double, String) -> Void = { quota, voce in avanzamento(quotaPrima + (1 - quotaPrima) * quota, voce) }
        return try await scrivi(letto, avvisi: avvisi, libreria: libreria, catalogo: catalogo, ambito: ambito, avanzamento: resto)
    }

    /// Come si chiama, per chi legge, una scelta della libreria di Spotify.
    private static func nomeSpotify(_ scelta: String, in panoramica: SpotifyWebAPI.Overview) -> String {
        switch scelta {
        case "s:liked": return "Liked songs"
        case "s:albums": return "Saved albums"
        case "s:artists": return "Followed artists"
        default:
            let id = String(scelta.dropFirst("s:p:".count))
            return panoramica.playlists.first { $0.id == id }?.name ?? "A playlist"
        }
    }

    private static func ordineSpotify(_ id: String) -> Int {
        switch id { case "s:liked": 0; case "s:albums": 2; case "s:artists": 3; default: 1 }
    }

    /// Confronta col catalogo e scrive, una raccolta alla volta: ogni playlist finisce nella libreria appena è
    /// confrontata. Prima si scriveva tutto alla fine, dopo il confronto di ogni brano di ogni raccolta (con una
    /// libreria grande, mezz'ora): bastava un intoppo verso la fine, o chiudere l'app, per non trovarsi niente.
    /// Così quello che è fatto resta, e importando di nuovo si riprende da lì. `avanzamento` va da 0 a 1 per questa parte.
    private func scrivi(_ letto: ImportBundle, avvisi avvisiLettura: [String], libreria: any ServizioLibreria, catalogo: CatalogoImportazione,
                        ambito: String, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        var avvisi = avvisiLettura

        // Di un album o di un artista si salva la voce, non i suoi brani.
        let raccolte = letto.collections.map { raccolta -> ImportedCollection in
            var pulita = raccolta
            if pulita.kind == .albums || pulita.kind == .artists { pulita.items = [] }
            return pulita
        }
        let totale = Double(max(1, raccolte.reduce(0) { $0 + $1.items.count + $1.albums.count + $1.artists.count }))
        let artisti = Dictionary(raccolte.flatMap(\.items).map { ($0.title, $0.artist) }, uniquingKeysWith: { primo, _ in primo })
        // quanto è fatto, in brani, album e artisti: la barra va da 0,02 a 0,98 su questo
        var fatti = 0
        let quota: (Int) -> Double = { 0.02 + 0.96 * Double($0) / totale }

        // le corrispondenze già trovate in passato non si cercano più; sei brani in lavorazione insieme (il ritmo vero
        // lo dà il limite del catalogo, che resta sotto quello di Deezer). Un matcher solo: le ricerche uguali in due
        // playlist si fanno una volta.
        var opzioni = ImportMatcher.Options()
        opzioni.concurrency = 6
        let matcher = ImportMatcher(catalog: catalogo, options: opzioni, memory: memoria)

        contatore += 1
        let numero = contatore
        var liste: [EsitoImportazione.Lista] = []
        var incerti: [EsitoImportazione.Incerto] = []
        var fatte: [ListaFatta] = []
        // le playlist che ci sono già, chieste subito: se il server non risponde lo si dice adesso, non dopo il confronto
        let esistenti = try await libreria.playlist()
        var create: [String: String] = [:]
        var amati: Impronte?
        var salvati: Set<String>?
        var seguitiPrima: Set<String>?

        for (posto, importata) in raccolte.enumerated() {
            try Task.checkCancellation()
            let nome = Self.nome(tipo: importata.kind, nome: importata.name, origine: importata.origin)

            // 1. Il confronto di questa raccolta
            var raccolta: MatchedCollection
            var album: [Album?] = []
            var seguiti: [Artist?] = []
            switch importata.kind {
            case .playlist, .liked:
                let base = fatti
                let corsa = matcher.start(ImportBundle(collections: [importata]))
                let ascolto = Task { @MainActor in
                    for await passo in corsa.progress {
                        let artista = artisti[passo.currentTitle] ?? ""
                        avanzamento(quota(base + passo.done), artista.isEmpty ? passo.currentTitle : "\(passo.currentTitle), \(artista)")
                    }
                }
                do {
                    // chi ferma l'importazione ferma anche il confronto, che gira in un suo compito
                    raccolta = try await withTaskCancellationHandler { try await corsa.result() } onCancel: { corsa.cancel() }[0]
                    await ascolto.value
                    // il catalogo non ha risposto per qualche brano anche dopo i suoi tentativi: si aspetta un po' e si
                    // rifanno solo quelli (le ricerche riuscite restano in memoria e non si ripetono)
                    if raccolta.items.contains(where: Self.nonControllato) {
                        avanzamento(quota(base + importata.items.count), "Waiting for the catalog, then trying again")
                        try await Task.sleep(for: .seconds(20))
                        raccolta = try await matcher.rematch(raccolta)
                    }
                } catch {
                    ascolto.cancel()
                    await memoria.salva()
                    throw error
                }
                await memoria.salva()
                fatti = base + importata.items.count

            case .albums, .artists:
                raccolta = try await matcher.match(importata)
                // quattro alla volta: uno per uno aspettavano ognuno la sua risposta
                enum Voce: Sendable { case album(ImportedAlbum), artista(ImportedArtist) }
                enum Trovato: Sendable { case album(Album?), artista(Artist?) }
                let lavori: [Voce] = raccolta.albums.map(Voce.album) + raccolta.artists.map(Voce.artista)
                album = [Album?](repeating: nil, count: raccolta.albums.count)
                seguiti = [Artist?](repeating: nil, count: raccolta.artists.count)
                let quantiAlbum = raccolta.albums.count
                await withTaskGroup(of: (Int, Trovato).self) { gruppo in
                    var prossimo = 0
                    func aggiungi() {
                        guard prossimo < lavori.count else { return }
                        let indice = prossimo, voce = lavori[prossimo]
                        prossimo += 1
                        gruppo.addTask {
                            switch voce {
                            case .album(let cercato): return (indice, .album(try? await catalogo.album(cercato)))
                            case .artista(let cercato): return (indice, .artista(try? await catalogo.artista(cercato)))
                            }
                        }
                    }
                    for _ in 0..<4 { aggiungi() }
                    while let (indice, trovato) = await gruppo.next() {
                        switch trovato {
                        case .album(let disco): album[indice] = disco
                        case .artista(let artista): seguiti[indice - quantiAlbum] = artista
                        }
                        fatti += 1
                        let voce: String = switch lavori[indice] {
                        case .album(let cercato): "\(cercato.title), \(cercato.artist)"
                        case .artista(let cercato): cercato.name
                        }
                        avanzamento(quota(fatti), voce)
                        aggiungi()
                    }
                }
                try Task.checkCancellation()
            }

            // 2. Subito nella libreria. Una raccolta che non si riesce a salvare non ferma le altre: diventa un avviso.
            // Importando di nuovo si riprende da lì (la playlist creata si riusa, i brani già dentro non si ripetono).
            avanzamento(quota(fatti), "Saving \(nome)")
            var fatta = ListaFatta(nome: nome, tipo: raccolta.kind, raccolta: raccolta)
            do {
                switch raccolta.kind {
                case .playlist:
                    // i brani non trovati restano fuori dalla playlist: compaiono fra i mancanti
                    let prima = raccolta.report
                    if prima.matched + prima.uncertain == 0 {
                        avvisi.append(raccolta.items.contains(where: Self.nonControllato)
                                      ? "\(nome) couldn't be checked against the catalog. Import it again later."
                                      : "\(nome): none of the songs are in the catalog, so the playlist wasn't made.")
                    } else {
                        let (id, riusata) = try await playlist(per: raccolta, nome: nome, esistenti: esistenti, create: &create,
                                                               libreria: libreria, ambito: ambito)
                        fatta.playlist = id
                        // appena creata è vuota: si legge solo quella riusata (una richiesta in meno a playlist)
                        var presenti = Impronte(riusata ? try await libreria.playlist(id).voci.map(\.brano) : [])
                        Self.giaScelti(in: &fatta, fra: presenti)
                        var nuovi: [Track] = []
                        for voce in raccolta.items where voce.isMatched {
                            fatta.posti[voce.id] = voce.track
                            if presenti.aggiungi(voce.track) { nuovi.append(voce.track) }
                        }
                        if !nuovi.isEmpty {
                            try await libreria.aggiungi(nuovi, a: id)
                            haScritto = true
                        }
                        if riusata {
                            avvisi.append(nuovi.isEmpty ? "\(nome) was imported before. Nothing new to add."
                                          : "\(nome) was imported before, so only the \(Self.quanti(nuovi.count, "new song")) were added.")
                        }
                    }
                    let conto = fatta.raccolta.report
                    liste.append(.init(id: "\(numero).\(posto)", nome: nome, trovati: conto.matched, incerti: conto.uncertain, mancanti: conto.missing))

                case .liked:
                    if amati == nil { amati = Impronte(try await libreria.preferiti()) }
                    Self.giaScelti(in: &fatta, fra: amati!)
                    var nuovi: [Track] = []
                    for voce in raccolta.items where voce.isMatched {
                        fatta.posti[voce.id] = voce.track
                        if amati!.aggiungi(voce.track) { nuovi.append(voce.track) }
                    }
                    try await accendi(nuovi, libreria: libreria) { _ in avanzamento(quota(fatti), "Saving \(nome)") }
                    let conto = fatta.raccolta.report
                    liste.append(.init(id: "\(numero).\(posto)", nome: nome, trovati: conto.matched, incerti: conto.uncertain, mancanti: conto.missing))

                case .albums:
                    if salvati == nil { salvati = Set(try await libreria.albumSalvati().map(\.id)) }
                    var nuovi: [Album] = []
                    for (voce, trovato) in zip(raccolta.albums, album) {
                        fatta.album.append((voce, trovato))
                        guard let trovato, salvati!.insert(trovato.id).inserted else { continue }
                        nuovi.append(trovato)
                    }
                    // tutti insieme, a pezzi da 500: l'ultimo diventa il più recente, come i cuori
                    for pezzo in stride(from: 0, to: nuovi.count, by: 500) {
                        try Task.checkCancellation()
                        try await libreria.importa(album: Array(nuovi[pezzo..<min(pezzo + 500, nuovi.count)].reversed()), artisti: [])
                        haScritto = true
                    }
                    let presi = album.compactMap { $0 }.count
                    liste.append(.init(id: "\(numero).\(posto)", nome: nome, trovati: presi, incerti: 0, mancanti: raccolta.albums.count - presi, diBrani: false))

                case .artists:
                    if seguitiPrima == nil { seguitiPrima = Set(try await libreria.artistiSeguiti().map(\.id)) }
                    var nuovi: [Artist] = []
                    for (voce, trovato) in zip(raccolta.artists, seguiti) {
                        fatta.artisti.append((voce, trovato))
                        guard let trovato, seguitiPrima!.insert(trovato.id).inserted else { continue }
                        nuovi.append(trovato)
                    }
                    for pezzo in stride(from: 0, to: nuovi.count, by: 500) {
                        try Task.checkCancellation()
                        try await libreria.importa(album: [], artisti: Array(nuovi[pezzo..<min(pezzo + 500, nuovi.count)].reversed()))
                        haScritto = true
                    }
                    let presi = seguiti.compactMap { $0 }.count
                    liste.append(.init(id: "\(numero).\(posto)", nome: nome, trovati: presi, incerti: 0, mancanti: raccolta.artists.count - presi, diBrani: false))
                }
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                let motivo = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                Self.registro.error("import: \(nome, privacy: .private) non salvata: \(motivo, privacy: .public)")
                avvisi.append("\(nome) couldn't be saved. \(motivo) Import again to finish it.")
                continue
            }

            incerti += fatta.raccolta.uncertainItems.map { voce in
                let cercato = voce.imported.artist.isEmpty ? voce.imported.title : "\(voce.imported.title), \(voce.imported.artist)"
                // il posto è quello in `fatte` (che `risolvi` legge), non fra le raccolte: una non salvata lì non c'è
                return .init(id: "\(numero).\(fatte.count).\(voce.id)", lista: nome, cercato: cercato, candidati: voce.candidates.prefix(3).map(\.track))
            }
            let conto = fatta.raccolta.report
            Self.registro.notice("import: raccolta \(posto + 1, privacy: .public) di \(raccolte.count, privacy: .public) salvata, \(conto.matched, privacy: .public) trovati, \(conto.uncertain, privacy: .public) incerti, \(conto.missing, privacy: .public) mancanti, \(fatta.raccolta.items.filter(Self.nonControllato).count, privacy: .public) non controllati")
            fatte.append(fatta)
            // una sessione sempre aggiornata: anche fermandosi a metà, gli incerti di quello che è salvato si chiudono
            sessione = Sessione(numero: numero, liste: fatte)
        }
        // brani che il catalogo non ha lasciato controllare neanche al secondo giro: lo si dice, non sono «mancanti»
        let nonControllati = fatte.reduce(0) { $0 + $1.raccolta.items.filter(Self.nonControllato).count }
        if nonControllati > 0 {
            avvisi.append("The catalog didn't answer for \(Self.quanti(nonControllati, "song")). Import again later to add them.")
        }
        sessione = Sessione(numero: numero, liste: fatte)
        avanzamento(1, "")
        return EsitoImportazione(liste: liste, avvisi: avvisi, incerti: incerti)
    }

    /// Un brano che il catalogo non ha lasciato controllare (troppe richieste, rete): non è detto che manchi.
    nonisolated static func nonControllato(_ voce: MatchedItem) -> Bool {
        if case .missing(reason: .lookupFailed) = voce.outcome, !voce.chosenByPerson { return true }
        return false
    }

    // MARK: - Chiudere un incerto

    /// Mette il brano scelto dove stava nella sorgente (o lo salta con `nil`). Falso se l'incerto non è di questa
    /// importazione: allora non è roba sua.
    func risolvi(incerto id: String, con brano: Track?, libreria: any ServizioLibreria) async -> Bool {
        let parti = id.split(separator: ".").compactMap { Int($0) }
        guard parti.count == 3, var sessione, sessione.numero == parti[0], sessione.liste.indices.contains(parti[1]) else { return false }
        haScritto = false
        let posto = parti[2]
        var lista = sessione.liste[parti[1]]
        guard lista.raccolta.resolve(item: posto, with: brano) else { return false }
        if let brano {
            do {
                switch lista.tipo {
                case .liked:
                    var amati = Impronte(try await libreria.preferiti())
                    if amati.aggiungi(brano) { try await accendi([brano], libreria: libreria) { _ in } }
                    lista.posti[posto] = brano
                case .playlist:
                    if let playlist = lista.playlist { try await metti(brano, al: posto, di: lista, in: playlist, libreria: libreria) }
                    lista.posti[posto] = brano
                case .albums, .artists:
                    break
                }
            } catch {
                // il protocollo non lancia: il brano resta da rimettere a mano
            }
        }
        sessione.liste[parti[1]] = lista
        self.sessione = sessione
        return true
    }

    /// Aggiunge il brano in fondo e lo sposta subito dopo il più vicino dei brani che lo precedevano nella sorgente.
    private func metti(_ brano: Track, al posto: Int, di lista: ListaFatta, in playlist: String, libreria: any ServizioLibreria) async throws {
        var voci = try await libreria.playlist(playlist).voci
        guard !voci.contains(where: { Impronte.stesso($0.brano, brano) }) else { return }
        try await libreria.aggiungi([brano], a: playlist)
        haScritto = true
        voci = try await libreria.playlist(playlist).voci
        guard let nuova = voci.last(where: { Impronte.stesso($0.brano, brano) }) else { return }
        let prima = lista.posti.filter { $0.key < posto }.sorted { $0.key > $1.key }
        var dopo: String?
        for (_, precedente) in prima {
            if let voce = voci.first(where: { $0.id != nuova.id && Impronte.stesso($0.brano, precedente) }) { dopo = voce.id; break }
        }
        // senza nessuno prima va in cima
        try await libreria.sposta(voce: nuova.id, dopo: dopo, in: playlist)
    }

    // MARK: - Pezzi

    private struct ListaFatta {
        var nome: String
        var tipo: CollectionKind
        var raccolta: MatchedCollection
        var playlist: String?
        /// Per posizione nella sorgente, il brano messo in playlist o fra i preferiti.
        var posti: [Int: Track] = [:]
        var album: [(ImportedAlbum, Album?)] = []
        var artisti: [(ImportedArtist, Artist?)] = []
    }

    private struct Sessione {
        var numero: Int
        var liste: [ListaFatta]
    }

    /// Accende i cuori: prima li dice al lettore, poi li scrive. Al contrario, perché chi mette in cima ogni nuovo
    /// cuore finisca con l'ordine della sorgente.
    private func accendi(_ brani: [Track], libreria: any ServizioLibreria, passo: (Double) -> Void) async throws {
        guard !brani.isEmpty else { return }
        cuori?(brani.map(\.key), true)
        let fila = Array(brani.reversed())
        // a pezzi da 500 alla volta (una richiesta per pezzo, non una a brano): mille cuori uno per uno passavano il
        // limite di richieste del server e l'import si fermava a metà
        let pezzo = 500
        var scritti = 0
        do {
            while scritti < fila.count {
                try Task.checkCancellation()
                let fine = min(scritti + pezzo, fila.count)
                try await libreria.importa(preferiti: Array(fila[scritti..<fine]))
                scritti = fine
                haScritto = true
                passo(Double(scritti) / Double(fila.count))
            }
        } catch {
            cuori?(fila.dropFirst(scritti).map(\.key), false)
            throw error
        }
    }

    /// Un incerto con uno dei candidati già nella playlist (o fra i cuori): è stato scelto in un'importazione
    /// precedente, e non si richiede.
    private static func giaScelti(in fatta: inout ListaFatta, fra presenti: Impronte) {
        for voce in fatta.raccolta.uncertainItems {
            guard let scelto = voce.candidates.first(where: { presenti.contiene($0.track) })?.track else { continue }
            fatta.raccolta.resolve(item: voce.id, with: scelto)
            fatta.posti[voce.id] = scelto
        }
    }

    /// La playlist in cui scrivere: quella creata da un'importazione precedente della stessa sorgente, se c'è ancora,
    /// è mia e ha lo stesso nome; se no una nuova.
    private func playlist(per raccolta: MatchedCollection, nome: String, esistenti: [Raccolta], create: inout [String: String],
                          libreria: any ServizioLibreria, ambito: String) async throws -> (id: String, riusata: Bool) {
        let chiave = ambito + "|" + Self.impronta(raccolta)
        if let id = create[chiave] { return (id, false) }
        if let id = registro[chiave], let vecchia = esistenti.first(where: { $0.id == id }), vecchia.mia, vecchia.titolo == nome {
            return (id, true)
        }
        // la descrizione nasce con la playlist: una richiesta sola invece di tre
        let descrizione = raccolta.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nuova = try await libreria.crea(nome: nome, descrizione: descrizione?.isEmpty == false ? descrizione : nil)
        haScritto = true
        create[chiave] = nuova.id
        registro[chiave] = nuova.id
        salvaRegistro()
        return (nuova.id, false)
    }

    private func salvaRegistro() {
        guard let archivio, let dati = try? JSONEncoder().encode(registro) else { return }
        try? dati.write(to: archivio, options: .atomic)
    }

    /// Da dove viene una raccolta: provenienza, indirizzo e nome.
    static func impronta(_ raccolta: MatchedCollection) -> String {
        [raccolta.origin, raccolta.sourceURL?.absoluteString ?? "", Normalize.fold(raccolta.name)].joined(separator: "|")
    }

    /// I file si leggono lontano dal filo principale: un archivio intero può essere grande.
    nonisolated static func leggi(_ file: [URL]) async throws -> ImportBundle {
        try await Task.detached(priority: .userInitiated) { try FileImporter.read(at: file) }.value
    }

    /// I nomi delle raccolte come li mostra il foglio, con la maiuscola solo all'inizio.
    static func nome(_ raccolta: MatchedCollection) -> String {
        nome(tipo: raccolta.kind, nome: raccolta.name, origine: raccolta.origin)
    }

    static func nome(tipo: CollectionKind, nome: String, origine: String) -> String {
        switch tipo {
        // i brani della libreria di YouTube Music non sono i suoi «Liked music», che Takeout non esporta
        case .liked: origine == ImportOrigin.youtubeTakeout && nome == "Library Songs" ? "Library songs"
            : origine == ImportOrigin.youtubeAPI ? "Liked videos" : "Liked songs"
        case .albums: nome == "Saved Albums" ? "Saved albums" : nome
        case .artists: nome == "Followed Artists" ? "Followed artists" : nome
        case .playlist: nome == "Uploaded Songs" ? "Uploaded songs" : nome
        }
    }

    static func tipo(_ kind: CollectionKind) -> AnteprimaImportazione.Tipo {
        switch kind {
        case .playlist: .playlist
        case .liked: .preferiti
        case .albums: .album
        case .artists: .artisti
        }
    }

    static func quanti(_ numero: Int, _ cosa: String) -> String {
        numero == 1 ? "1 \(cosa)" : "\(numero) \(cosa)s"
    }

    /// Gli avvisi della lettura, detti per chi usa l'app: la pagina pubblica di Spotify mostra solo l'inizio.
    static func avvisi(di letto: ImportBundle) -> [String] {
        var avvisi = letto.warnings.filter { !$0.contains("the public page shows only the first") }.map(americano)
        if letto.collections.contains(where: { $0.origin == ImportOrigin.spotifyPage && $0.completeness == .partial }) {
            avvisi.append("This Spotify link only shows the first 100 songs. Export your data from Spotify to bring the whole playlist.")
        }
        return avvisi
    }

    /// Un errore di lettura del link, in parole semplici.
    static func spiega(_ errore: Error) -> String {
        guard let errore = errore as? ImportError else {
            return errore is URLError ? "The page couldn't be opened. Check your connection and try again."
                : "The link couldn't be read. Try again, or import a file instead."
        }
        switch errore {
        case .noHonestReader(let servizio, let consiglio):
            return servizio == .youtube ? "YouTube Music links can't be read. Export from Google Takeout instead." : americano(consiglio)
        case .unrecognizedLink:
            return "This link can't be read. Paste a public playlist or album link from Spotify, Apple Music or Deezer."
        case .unsupportedLinkKind(let servizio, _):
            return "This kind of \(servizio.displayName) link can't be read. Paste a playlist or album link."
        case .notFound:
            return "Nothing was found at this link. Check that the playlist is public."
        case .notPublic:
            return "This playlist isn't public, so it can't be read from a link. Make it public or import a file."
        case .rateLimited:
            return "The service is busy right now. Try again in a little while."
        case .transport:
            return "The page couldn't be opened. Check your connection and try again."
        default:
            return americano(errore.localizedDescription)
        }
    }

    /// Il modulo scrive all'inglese britannico in un paio di punti, e al plurale anche quando la voce è una sola.
    static func americano(_ testo: String) -> String {
        var frase = testo.replacingOccurrences(of: "recognised", with: "recognized").replacingOccurrences(of: "catalogue", with: "catalog")
        guard frase.hasPrefix("1 ") || frase.contains(": 1 ") else { return frase }
        let cambi = [("1 lines", "1 line"), ("1 entries", "1 entry"), ("1 rows", "1 row"), ("1 items", "1 item"),
                     ("1 podcast episodes", "1 podcast episode"), ("1 videos", "1 video"),
                     (" have no artist. They are kept", " has no artist. It is kept"), (" that are not songs", " that is not a song"),
                     (" are links and were skipped", " is a link and was skipped"), (" were skipped", " was skipped"),
                     (" were left out", " was left out")]
        for (molti, uno) in cambi { frase = frase.replacingOccurrences(of: molti, with: uno) }
        return frase
    }
}

/// Quello che basta a riconoscere un brano già messo: chiave, codice ISRC o identificativo in un catalogo. La stessa
/// registrazione può avere chiavi diverse (`dz:…` da una ricerca, `isrc:…` dal codice).
struct Impronte {
    private var chiavi: Set<String> = []
    private var codici: Set<String> = []
    private var riferimenti: Set<String> = []

    init(_ brani: [Track] = []) {
        for brano in brani { _ = aggiungi(brano) }
    }

    func contiene(_ brano: Track) -> Bool {
        if chiavi.contains(brano.key) { return true }
        if let codice = Self.codice(brano), codici.contains(codice) { return true }
        return brano.refs.contains { riferimenti.contains("\($0.key):\($0.value)") }
    }

    /// Lo aggiunge e dice se era nuovo.
    mutating func aggiungi(_ brano: Track) -> Bool {
        guard !contiene(brano) else { return false }
        chiavi.insert(brano.key)
        if let codice = Self.codice(brano) { codici.insert(codice) }
        for (catalogo, id) in brano.refs { riferimenti.insert("\(catalogo):\(id)") }
        return true
    }

    static func stesso(_ a: Track, _ b: Track) -> Bool {
        Impronte([a]).contiene(b)
    }

    private static func codice(_ brano: Track) -> String? {
        guard let isrc = brano.isrc?.uppercased(), isrc.count >= 12 else { return nil }
        return isrc
    }
}

// MARK: - Resoconto (per le prove)

extension Importazione {
    /// L'ultima importazione voce per voce: cosa c'era nella sorgente e cosa è stato scelto nel catalogo.
    struct Resoconto: Encodable {
        struct Voce: Encodable {
            var posto: Int
            var titolo: String
            var artista: String
            var album: String?
            var esito: String
            var punteggio: Double?
            var motivo: String?
            var trovato: String?
            var trovatoArtista: String?
            var trovatoAlbum: String?
            var trovatoDurata: Int?
            var chiave: String?
            var candidati: [String]
        }
        struct Lista: Encodable {
            var nome: String
            var tipo: String
            var playlist: String?
            var trovati: Int
            var incerti: Int
            var mancanti: Int
            var doppioniTolti: Int
            var voci: [Voce]
            var album: [String]
            var artisti: [String]
        }
        var liste: [Lista]
    }

    func resoconto() -> Resoconto? {
        guard let sessione else { return nil }
        return Resoconto(liste: sessione.liste.map { lista in
            let conto = lista.raccolta.report
            let voci = lista.raccolta.items.map { voce -> Resoconto.Voce in
                var riga = Resoconto.Voce(posto: voce.id, titolo: voce.imported.title, artista: voce.imported.artist, album: voce.imported.album,
                                          esito: "", candidati: [])
                switch voce.outcome {
                case .matched(let brano, let punteggio):
                    riga.esito = voce.chosenByPerson ? "chosen" : "matched"
                    riga.punteggio = (punteggio * 1000).rounded() / 1000
                    riga.trovato = brano.title
                    riga.trovatoArtista = brano.artistLine
                    riga.trovatoAlbum = brano.album?.title
                    riga.trovatoDurata = brano.durationMs
                    riga.chiave = brano.key
                case .uncertain(let candidati):
                    riga.esito = "uncertain"
                    riga.candidati = candidati.map { "\($0.track.title), \($0.track.artistLine) [\($0.track.album?.title ?? "")] \(String(format: "%.3f", $0.score))" }
                case .missing(let motivo):
                    riga.esito = "missing"
                    riga.motivo = motivo.text
                }
                return riga
            }
            let presi = lista.album.map { voce, trovato in "\(voce.title), \(voce.artist) -> \(trovato.map { "\($0.title), \($0.artistLine) (\($0.id))" } ?? "missing")" }
            let seguiti = lista.artisti.map { voce, trovato in "\(voce.name) -> \(trovato.map { "\($0.name) (\($0.id))" } ?? "missing")" }
            // album e artisti non passano dal confronto dei brani: si contano dalle loro ricerche
            let voceSola = lista.tipo == .albums || lista.tipo == .artists
            let presiAltri = lista.album.filter { $0.1 != nil }.count + lista.artisti.filter { $0.1 != nil }.count
            let tuttiAltri = lista.album.count + lista.artisti.count
            return Resoconto.Lista(nome: lista.nome, tipo: lista.tipo.rawValue, playlist: lista.playlist,
                                   trovati: voceSola ? presiAltri : conto.matched, incerti: voceSola ? 0 : conto.uncertain,
                                   mancanti: voceSola ? tuttiAltri - presiAltri : conto.missing, doppioniTolti: conto.duplicatesRemoved,
                                   voci: voci, album: presi, artisti: seguiti)
        })
    }
}
