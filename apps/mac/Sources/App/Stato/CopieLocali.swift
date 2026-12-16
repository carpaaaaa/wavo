import Foundation
import PlayerCloud

/// Le copie sull'apparecchio di quello che arriva dal server per un account (libreria, playlist, Home) e l'ultimo
/// utente entrato: servono a riaprire l'app subito, anche senza rete, mentre il server risponde dietro.
///
/// Stanno in `Copie/<account>/` della cartella dell'app, un file JSON per cosa. Si leggono e si scrivono fuori dal filo
/// principale (una libreria importata pesa megabyte), e una scrittura vecchia non passa mai sopra una più nuova.
/// Uscendo dall'account si cancellano.
///
/// Solo per mostrare: chi scrive sul server (i cuori, `Scaffale.allineaPreferiti`) usa sempre la risposta del server.
enum CopieLocali {
    static func cartella(_ account: String) -> URL {
        let pulito = String(account.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" })
        return Nucleo.cartella().appending(path: "Copie").appending(path: pulito.isEmpty ? "_" : pulito)
    }

    /// La copia `nome` dell'account, se c'è e si legge.
    static func leggi<T: Decodable & Sendable>(_ tipo: T.Type, _ nome: String, account: String) async -> T? {
        let file = cartella(account).appending(path: nome + ".json")
        return await Task.detached(priority: .userInitiated) {
            guard let dati = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(T.self, from: dati)
        }.value
    }

    /// Scrive la copia `nome` dell'account, dietro: chi chiama non aspetta.
    @MainActor static func scrivi<T: Encodable & Sendable>(_ valore: T, _ nome: String, account: String) {
        numero += 1
        let mio = numero
        let file = cartella(account).appending(path: nome + ".json")
        Task.detached(priority: .utility) { await scrittore.scrivi(valore, in: file, numero: mio) }
    }

    /// Via tutte le copie dell'account (uscendo).
    @MainActor static func cancella(account: String) {
        numero += 1
        let mio = numero
        let cartella = cartella(account)
        Task.detached(priority: .utility) { await scrittore.cancella(cartella, numero: mio) }
    }

    // MARK: L'ultimo utente

    /// Chi è entrato l'ultima volta su questo apparecchio: con la sua sessione ancora salvata, l'app si riapre su di lui
    /// senza aspettare il server. Un file piccolo, letto all'avvio.
    static func ultimoUtente() -> PrivateUser? {
        guard let dati = try? Data(contentsOf: fileUltimo) else { return nil }
        return try? JSONDecoder().decode(PrivateUser.self, from: dati)
    }

    @MainActor static func ricorda(_ utente: PrivateUser) {
        numero += 1
        let mio = numero
        Task.detached(priority: .utility) { await scrittore.scrivi(utente, in: fileUltimo, numero: mio) }
    }

    @MainActor static func dimenticaUltimo() {
        numero += 1
        let mio = numero
        Task.detached(priority: .utility) { await scrittore.cancella(fileUltimo, numero: mio) }
    }

    private static var fileUltimo: URL { Nucleo.cartella().appending(path: "Copie").appending(path: "ultimo.json") }

    @MainActor private static var numero = 0
    private static let scrittore = Scrittore()

    /// Uno solo scrive su disco, e ogni file ricorda il numero dell'ultima scrittura: una arrivata in ritardo si lascia.
    /// Una cancellazione ferma le scritture partite prima di lei, non quelle dopo (rientrando, le copie tornano).
    private actor Scrittore {
        private var ultimi: [URL: Int] = [:]
        private var tagli: [(percorso: String, numero: Int)] = []

        func scrivi<T: Encodable & Sendable>(_ valore: T, in file: URL, numero: Int) {
            guard numero > ultimi[file, default: 0],
                  !tagli.contains(where: { (file.path == $0.percorso || file.path.hasPrefix($0.percorso + "/")) && $0.numero > numero }) else { return }
            ultimi[file] = numero
            guard let dati = try? JSONEncoder().encode(valore) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? dati.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }

        func cancella(_ cosa: URL, numero: Int) {
            try? FileManager.default.removeItem(at: cosa)
            // le scritture partite prima e ancora in viaggio non lo devono rifare
            tagli.append((cosa.path, numero))
        }
    }
}
