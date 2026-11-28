import Foundation
import PlayerCore
import PlayerModels

/// Il libro dei giorni di ascolto di questo Mac: per ogni giorno quante canzoni, per quali artisti e album, in che
/// parte della giornata. Serve al riassunto «Year in music» (`ListeningLedger` nel pacchetto PlayerCore).
///
/// Resta sul Mac: un file per account nella cartella dell'app, e niente va al server. Comincia dal giorno in cui è
/// stato acceso (non recupera il passato). Negli scatti fuori schermo e nelle prove sta solo in memoria.
@MainActor @Observable
final class DiarioAscolti {
    private(set) var libro = ListeningLedger()
    /// Cresce a ogni brano registrato: chi mostra il riassunto sa quando rileggere.
    private(set) var versione = 0

    @ObservationIgnored private var cartella: URL?
    @ObservationIgnored private var chiave: String?
    @ObservationIgnored private var salvataggio: Task<Void, Never>?

    /// `cartella` nulla: solo in memoria.
    init(cartella: URL?) {
        self.cartella = cartella
    }

    /// Cambia chi ascolta: si legge il libro di quell'account (o quello «locale», senza account).
    func usa(account id: String?) {
        // il libro di prova (`riempi`) non si sostituisce con quello di un file
        guard chiave != "prova" else { return }
        let nuova = id.map { "account-" + $0.filter { $0.isLetter || $0.isNumber || $0 == "-" } } ?? "locale"
        guard nuova != chiave else { return }
        scriviSubito()
        chiave = nuova
        libro = leggi() ?? ListeningLedger()
        libro.compact()
        versione += 1
    }

    /// Un brano è partito (dopo i trenta secondi che lo fanno contare).
    func registra(_ brano: Track, quando: Date = Date()) {
        if chiave == nil { usa(account: nil) }
        guard libro.record(brano, at: quando) else { return }
        versione += 1
        salva()
    }

    /// Per le prove e le catture: un libro già pieno. Non finisce mai su disco.
    func riempi(con nuovo: ListeningLedger) {
        cartella = nil
        chiave = "prova"
        libro = nuovo
        versione += 1
    }

    // MARK: Disco

    private var file: URL? {
        guard let cartella, let chiave else { return nil }
        return cartella.appending(path: "Giorni-\(chiave).json")
    }

    private func leggi() -> ListeningLedger? {
        guard let file, let dati = try? Data(contentsOf: file) else { return nil }
        do { return try JSONDecoder().decode(ListeningLedger.self, from: dati) } catch {
            // un file che non si legge non si butta: si mette da parte, e il prossimo salvataggio non lo cancella
            let daParte = file.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: daParte)
            try? FileManager.default.moveItem(at: file, to: daParte)
            return nil
        }
    }

    /// Dopo qualche secondo dall'ultimo brano: più brani di fila fanno una scrittura sola, fuori dal thread principale.
    private func salva() {
        guard cartella != nil else { return }
        salvataggio?.cancel()
        salvataggio = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.scriviSubito()
        }
    }

    private func scriviSubito() {
        salvataggio?.cancel()
        salvataggio = nil
        guard let file else { return }
        let copia = libro
        Task.detached(priority: .utility) {
            guard let dati = try? JSONEncoder().encode(copia) else { return }
            try? dati.write(to: file, options: .atomic)
        }
    }
}
