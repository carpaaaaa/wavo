import Foundation
import PlayerCore
import PlayerImport
import PlayerModels

// Qui non entrano AppModel, viste o Scaffale: solo i tipi dei servizi. Così la prova fuori dall'app compila proprio
// questo file, con una libreria finta accanto. Il collegamento con l'app sta in ImportazioneApp.swift.

/// Porta nella libreria quello che una persona ha esportato da un altro servizio, o una playlist da un link pubblico:
/// legge, cerca ogni brano nel catalogo, poi scrive playlist, cuori, album e artisti attraverso il servizio della
/// libreria (quello di prova o quello del server, è uguale). Tiene l'ultima importazione per chiudere i brani incerti.
@MainActor
final class Importazione {
    /// Il link finto dei fogli di prova (`PROVA_IMPORTA`): quello non si legge davvero.
    static let linkDiProva = "https://example.com/playlist/notti"

    let lettore: LinkImporter
    /// Chiamato prima di accendere dei cuori nella libreria, e per spegnerli se la scrittura si ferma: il lettore deve
    /// conoscerli prima, se no chi allinea i cuori li toglierebbe.
    var cuori: (@MainActor (_ chiavi: [String], _ accesi: Bool) -> Void)?
    /// Vero quando l'ultima importazione (o l'ultima scelta) ha cambiato qualcosa nella libreria.
    private(set) var haScritto = false

    /// Dove resta quale playlist ha creato ogni importazione; `nil` per tenerlo solo in memoria (le prove).
    private let archivio: URL?
    private var registro: [String: String] = [:]
    private var sessione: Sessione?
    private var contatore = 0

    init(identita: PlayerImport.ClientIdentity, archivio: URL?) {
        lettore = LinkImporter(identity: identita)
        self.archivio = archivio
        if let archivio, let dati = try? Data(contentsOf: archivio),
           let letto = try? JSONDecoder().decode([String: String].self, from: dati) {
            registro = letto
        }
    }

    /// L'adattatore del catalogo, col lettore di Deezer di questa importazione.
    func catalogo(su provider: any CatalogProvider) -> CatalogoImportazione {
        CatalogoImportazione(catalogo: provider, deezer: lettore.deezer)
    }

    // MARK: - Importare

    /// - Parameter ambito: chi possiede la libreria (tipo di servizio e account): le playlist create si riusano solo lì.
    func importa(file: [URL], link: String?, libreria: any ServizioLibreria, catalogo: CatalogoImportazione, ambito: String,
                 avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        haScritto = false
        let indirizzo = (link ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !file.isEmpty || !indirizzo.isEmpty else { throw Avviso("Choose a file or paste a link.") }

        // 1. Leggere i file e il link
        var letto = ImportBundle()
        var avvisi: [String] = []
        if !file.isEmpty {
            avanzamento(0, "Reading the files")
            do { letto.append(try await Self.leggi(file)) } catch {
                throw Avviso("A file couldn't be opened. Check that it's still there and try again.")
            }
        }
        if !indirizzo.isEmpty {
            avanzamento(0.01, "Opening the playlist page")
            do {
                letto.append(try await lettore.read(indirizzo))
            } catch {
                // fermata a metà: la richiesta può tornare come errore di rete, ma resta una fermata
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                // un link sbagliato accanto a dei file buoni è solo un avviso
                if file.isEmpty { throw Avviso(Self.spiega(error)) }
                avvisi.append(Self.spiega(error))
            }
        }
        try Task.checkCancellation()
        avvisi += Self.avvisi(di: letto)
        guard !letto.collections.isEmpty else {
            throw Avviso(avvisi.isEmpty ? "Nothing to import was found." : avvisi.joined(separator: " "))
        }

        // 2. Ogni brano nel catalogo. Di un album o di un artista si salva la voce, non i suoi brani.
        let raccolte = letto.collections.map { raccolta -> ImportedCollection in
            var pulita = raccolta
            if pulita.kind == .albums || pulita.kind == .artists { pulita.items = [] }
            return pulita
        }
        let brani = raccolte.reduce(0) { $0 + $1.items.count }
        let altri = raccolte.reduce(0) { $0 + $1.albums.count + $1.artists.count }
        let quotaBrani = 0.88 * Double(brani) / Double(max(1, brani + altri))
        let artisti = Dictionary(raccolte.flatMap(\.items).map { ($0.title, $0.artist) }, uniquingKeysWith: { primo, _ in primo })

        let corsa = ImportMatcher(catalog: catalogo).start(ImportBundle(collections: raccolte))
        let ascolto = Task { @MainActor in
            for await passo in corsa.progress {
                let artista = artisti[passo.currentTitle] ?? ""
                avanzamento(0.02 + passo.fraction * quotaBrani, artista.isEmpty ? passo.currentTitle : "\(passo.currentTitle), \(artista)")
            }
        }
        var confrontate: [MatchedCollection]
        do {
            // chi chiude il foglio ferma anche il confronto, che gira in un suo compito
            confrontate = try await withTaskCancellationHandler { try await corsa.result() } onCancel: { corsa.cancel() }
        } catch {
            ascolto.cancel()
            throw error
        }
        await ascolto.value

        // 3. Album salvati e artisti seguiti, uno alla volta: il catalogo ha il suo ritmo
        var album: [[Album?]] = confrontate.map { _ in [] }
        var seguiti: [[Artist?]] = confrontate.map { _ in [] }
        var fatti = 0
        let baseAltri = 0.02 + quotaBrani, quotaAltri = 0.88 - quotaBrani
        for (posto, raccolta) in confrontate.enumerated() {
            for voce in raccolta.albums {
                try Task.checkCancellation()
                avanzamento(baseAltri + quotaAltri * Double(fatti) / Double(max(1, altri)), "\(voce.title), \(voce.artist)")
                album[posto].append(try? await catalogo.album(voce))
                fatti += 1
            }
            for voce in raccolta.artists {
                try Task.checkCancellation()
                avanzamento(baseAltri + quotaAltri * Double(fatti) / Double(max(1, altri)), voce.name)
                seguiti[posto].append(try? await catalogo.artista(voce))
                fatti += 1
            }
        }
        try Task.checkCancellation()

        // 4. Scrivere nella libreria
        contatore += 1
        let numero = contatore
        var liste: [EsitoImportazione.Lista] = []
        var incerti: [EsitoImportazione.Incerto] = []
        var fatte: [ListaFatta] = []
        let esistenti = try await libreria.playlist()
        var create: [String: String] = [:]
        var amati: Impronte?
        var salvati: Set<String>?
        var seguitiPrima: Set<String>?

        for (posto, raccolta) in confrontate.enumerated() {
            try Task.checkCancellation()
            let nome = Self.nome(raccolta)
            let inizio = 0.9 + 0.1 * Double(posto) / Double(confrontate.count)
            avanzamento(inizio, "Saving to your library")
            var fatta = ListaFatta(nome: nome, tipo: raccolta.kind, raccolta: raccolta)

            switch raccolta.kind {
            case .playlist:
                // i brani non trovati restano fuori dalla playlist: compaiono fra i mancanti
                let prima = raccolta.report
                if prima.matched + prima.uncertain == 0 {
                    avvisi.append("\(nome): none of the songs are in the catalog, so the playlist wasn't made.")
                } else {
                    let (id, riusata) = try await playlist(per: raccolta, nome: nome, esistenti: esistenti, create: &create,
                                                           libreria: libreria, ambito: ambito)
                    fatta.playlist = id
                    var presenti = Impronte(try await libreria.playlist(id).voci.map(\.brano))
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
                try await accendi(nuovi, libreria: libreria) { quota in
                    avanzamento(inizio + 0.1 / Double(confrontate.count) * quota, "Saving to your library")
                }
                let conto = fatta.raccolta.report
                liste.append(.init(id: "\(numero).\(posto)", nome: nome, trovati: conto.matched, incerti: conto.uncertain, mancanti: conto.missing))

            case .albums:
                if salvati == nil { salvati = Set(try await libreria.albumSalvati().map(\.id)) }
                for (voce, trovato) in zip(raccolta.albums, album[posto]) {
                    fatta.album.append((voce, trovato))
                    guard let trovato, salvati!.insert(trovato.id).inserted else { continue }
                    try Task.checkCancellation()
                    try await libreria.imposta(salvato: true, trovato)
                    haScritto = true
                }
                let presi = album[posto].compactMap { $0 }.count
                liste.append(.init(id: "\(numero).\(posto)", nome: nome, trovati: presi, incerti: 0, mancanti: raccolta.albums.count - presi, diBrani: false))

            case .artists:
                if seguitiPrima == nil { seguitiPrima = Set(try await libreria.artistiSeguiti().map(\.id)) }
                for (voce, trovato) in zip(raccolta.artists, seguiti[posto]) {
                    fatta.artisti.append((voce, trovato))
                    guard let trovato, seguitiPrima!.insert(trovato.id).inserted else { continue }
                    try Task.checkCancellation()
                    try await libreria.imposta(seguito: true, trovato)
                    haScritto = true
                }
                let presi = seguiti[posto].compactMap { $0 }.count
                liste.append(.init(id: "\(numero).\(posto)", nome: nome, trovati: presi, incerti: 0, mancanti: raccolta.artists.count - presi, diBrani: false))
            }

            incerti += fatta.raccolta.uncertainItems.map { voce in
                let cercato = voce.imported.artist.isEmpty ? voce.imported.title : "\(voce.imported.title), \(voce.imported.artist)"
                return .init(id: "\(numero).\(posto).\(voce.id)", lista: nome, cercato: cercato, candidati: voce.candidates.prefix(3).map(\.track))
            }
            fatte.append(fatta)
        }
        sessione = Sessione(numero: numero, liste: fatte)
        avanzamento(1, "")
        return EsitoImportazione(liste: liste, avvisi: avvisi, incerti: incerti)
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
        var scritti = 0
        do {
            for brano in fila {
                try Task.checkCancellation()
                try await libreria.imposta(preferito: true, brano)
                scritti += 1
                haScritto = true
                if scritti % 20 == 0 { passo(Double(scritti) / Double(fila.count)) }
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
        var nuova = try await libreria.crea(nome: nome)
        haScritto = true
        create[chiave] = nuova.id
        registro[chiave] = nuova.id
        salvaRegistro()
        if let descrizione = raccolta.description?.trimmingCharacters(in: .whitespacesAndNewlines), !descrizione.isEmpty {
            nuova.descrizione = descrizione
            try? await libreria.salva(nuova)
        }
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
        switch raccolta.kind {
        case .liked: "Liked songs"
        case .albums: raccolta.name == "Saved Albums" ? "Saved albums" : raccolta.name
        case .artists: raccolta.name == "Followed Artists" ? "Followed artists" : raccolta.name
        case .playlist: raccolta.name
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
