import Foundation
import PlayerModels
import SwiftUI

/// Quello che le pagine di libreria e catalogo tengono in comune: le playlist, per il menu «Aggiungi a una
/// playlist», e due contatori che dicono alle pagine aperte di rileggere quando la libreria cambia.
/// Sta qui, da solo, finché l'AppModel non ha un posto suo per queste cose.
@MainActor @Observable
final class Scaffale {
    static let comune = Scaffale()

    enum Scheda: String, Hashable, CaseIterable { case playlist, brani, album, artisti }

    private(set) var playlist: [Raccolta] = []
    /// Cresce quando cambiano le playlist, gli album salvati o gli artisti seguiti.
    private(set) var versione = 0
    /// Cresce quando cambia un cuore.
    private(set) var cuori = 0
    /// La scheda aperta in Libreria: resta quella anche tornando indietro da un'altra pagina.
    var scheda: Scheda
    /// Il selettore «Add to playlist» della barra del lettore è aperto: sta qui perché lo apre anche il menu Playback.
    var sceltaNellaBarra = false
    /// L'ultima ricerca fatta, per ritrovarla tornando alla pagina.
    @ObservationIgnored var ultimaRicerca: (testo: String, risultati: RisultatiRicerca)?

    private var prima: Task<Void, Never>?

    private init() {
        // per gli scatti fuori schermo: `SCATTO_SCHEDA=brani` apre la Libreria su quella scheda
        scheda = Scheda(rawValue: ProcessInfo.processInfo.environment["SCATTO_SCHEDA"] ?? "") ?? .playlist
    }

    /// Le playlist che ho fatto io.
    var mie: [Raccolta] { playlist.filter(\.mia) }

    /// Le playlist in cui posso mettere brani: le mie, e quelle a più mani di cui sono collaboratore (la stessa regola
    /// del server, `canEditItems`: le altre seguite si leggono e basta).
    func modificabili(io: String?) -> [Raccolta] {
        playlist.filter { $0.mia || ($0.collaborativa && $0.collaboratori.contains { $0.id == io }) }
    }

    /// Vero se il brano sta già nella playlist. La stessa chiave con cui la libreria evita i doppioni.
    func contiene(_ brano: Track, in lista: Raccolta) -> Bool {
        lista.voci.contains { $0.brano.key == brano.key }
    }

    /// Rilegge le playlist senza avvisare le pagine aperte: per il selettore, che deve sapere dove il brano c'è già.
    func rileggi(_ app: AppModel) async {
        await prepara(app)
        await leggi(app)
    }

    /// La prima lettura: le playlist, e i brani col cuore che il lettore deve conoscere per disegnarlo pieno.
    /// Chi arriva mentre è in corso aspetta la stessa lettura.
    func prepara(_ app: AppModel) async {
        // le playlist di ieri, subito: la lettura dal server le aggiorna quando arriva
        if playlist.isEmpty, let copia = app.servizi.libreria.copiaPlaylist() { playlist = Self.ordina(copia) }
        if prima == nil {
            prima = Task {
                await leggi(app)
                if let amati = try? await app.servizi.libreria.preferiti() {
                    app.lettore.preferiti.formUnion(amati.map(\.key))
                }
            }
        }
        await prima?.value
    }

    /// Dopo un cambiamento: rilegge le playlist e avvisa le pagine aperte.
    func cambiata(_ app: AppModel) async {
        await leggi(app)
        versione += 1
    }

    private func leggi(_ app: AppModel) async {
        guard let lette = try? await app.servizi.libreria.playlist() else { return }
        let ordinate = Self.ordina(lette)
        playlist = ordinate
        // la fila a sinistra mostra le stesse playlist
        app.playlist = ordinate.map { PlaylistBreve(id: $0.id, nome: $0.titolo, copertina: $0.figura) }
    }

    // MARK: Playlist fissate

    /// Quante playlist si possono fissare in cima alla libreria.
    static let massimoFissate = 3

    /// Le playlist con quelle fissate in cima; fra loro e fra le altre l'ordine resta quello di prima.
    static func ordina(_ elenco: [Raccolta]) -> [Raccolta] {
        elenco.filter { $0.mia && $0.fissata } + elenco.filter { !($0.mia && $0.fissata) }
    }

    /// Quante delle mie sono fissate adesso.
    var quanteFissate: Int { playlist.filter { $0.mia && $0.fissata }.count }

    /// Si può fissare se è mia e c'è ancora posto; una già fissata si può sempre togliere.
    func puoFissare(_ lista: Raccolta) -> Bool { lista.mia && (lista.fissata || quanteFissate < Self.massimoFissate) }

    /// Fissa o toglie una playlist mia dalla cima della libreria. Il server tiene la scelta (`pinned`): la vedono anche gli
    /// altri apparecchi. Oltre il massimo non fa niente: l'interfaccia non lo offre nemmeno.
    func fissa(_ lista: Raccolta, _ acceso: Bool, in app: AppModel) {
        guard lista.mia, lista.fissata != acceso, !acceso || puoFissare(lista) else { return }
        var nuova = lista
        nuova.fissata = acceso
        Task {
            try? await app.servizi.libreria.salva(nuova)
            // com'è davvero sul server, anche se non è andata
            await self.cambiata(app)
        }
    }

    // MARK: Azioni

    func alternaPreferito(_ brano: Track, in app: AppModel) {
        let piace = !app.lettore.preferiti.contains(brano.key)
        if piace { app.lettore.preferiti.insert(brano.key) } else { app.lettore.preferiti.remove(brano.key) }
        Task {
            try? await app.servizi.libreria.imposta(preferito: piace, brano)
            cuori += 1
        }
    }

    /// Il cuore nella barra del lettore cambia solo l'elenco del lettore: qui lo si porta anche nella libreria.
    func allineaPreferiti(_ app: AppModel) async {
        // prima che il lettore conosca i cuori della libreria non c'è niente da confrontare
        await prepara(app)
        guard let amati = try? await app.servizi.libreria.preferiti() else { return }
        let chiavi = app.lettore.preferiti
        var cambiato = false
        for brano in amati where !chiavi.contains(brano.key) {
            try? await app.servizi.libreria.imposta(preferito: false, brano)
            cambiato = true
        }
        if let corrente = app.lettore.corrente, chiavi.contains(corrente.key), !amati.contains(where: { $0.key == corrente.key }) {
            try? await app.servizi.libreria.imposta(preferito: true, corrente)
            cambiato = true
        }
        if cambiato { cuori += 1 }
    }

    func aggiungi(_ brani: [Track], a id: String, in app: AppModel) {
        Task { try? await aggiungiAdesso(brani, a: id, in: app) }
    }

    /// Come `aggiungi`, ma chi chiama sa se è andata: la conferma si mostra solo a brano aggiunto davvero. La rilettura
    /// delle playlist va avanti dopo, senza far aspettare la conferma.
    func aggiungiAdesso(_ brani: [Track], a id: String, in app: AppModel) async throws {
        defer { Task { await cambiata(app) } }
        try await app.servizi.libreria.aggiungi(brani, a: id)
    }

    /// Fa partire una lista: dal primo brano, o mescolata.
    func suona(_ brani: [Track], casuale: Bool = false, in app: AppModel) {
        let lista = casuale ? brani.shuffled() : brani
        guard let primo = lista.first else { return }
        app.lettore.casuale = casuale
        app.lettore.suona(primo, coda: lista)
    }

    /// Fa partire un album preso dal catalogo.
    func suona(album id: String, in app: AppModel) {
        Task {
            guard let disco = try? await app.servizi.catalogo.album(id) else { return }
            suona(disco.voci.map(\.brano), in: app)
        }
    }

    /// Fa partire una playlist della libreria.
    func suona(playlist id: String, in app: AppModel) {
        Task {
            guard let lista = try? await app.servizi.libreria.playlist(id) else { return }
            suona(lista.voci.map(\.brano), in: app)
        }
    }
}

extension Raccolta {
    /// La figura da mostrare: l'immagine scelta, se no la copertina del primo brano.
    var figura: URL? { copertina ?? voci.first?.brano.artwork }
}

extension Raccolta.Visibilita {
    var nome: String {
        switch self { case .privata: "Private"; case .link: "Link only"; case .pubblica: "Public" }
    }

    var icona: String {
        switch self { case .privata: "lock"; case .link: "link"; case .pubblica: "globe" }
    }

    var spiegazione: String {
        switch self {
        case .privata: "Only you can see it."
        case .link: "Anyone with the link can open it."
        case .pubblica: "Shows on your profile and in search."
        }
    }
}
