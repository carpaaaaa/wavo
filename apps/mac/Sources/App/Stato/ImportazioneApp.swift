import AppKit
import Foundation
import PlayerImport
import PlayerModels

/// Il collegamento fra l'importazione e l'app: quale libreria, quale catalogo, chi avvisare dopo.
extension Importazione {
    /// Una sola per tutta l'app. Le playlist create si ricordano in Application Support, accanto al resto.
    static let comune = Importazione(identita: identitaApp, archivio: Nucleo.cartella().appending(path: "Importazioni.json"))
    /// Per la libreria di prova, che vive solo in memoria: anche il ricordo delle playlist create resta in memoria.
    static let diProva = Importazione(identita: identitaApp, archivio: nil)

    static func motore(per app: AppModel) -> Importazione {
        app.servizi.libreria is ProvaLibreria ? diProva : comune
    }

    /// L'app in cui scrivere. La registra il foglio quando si apre: il servizio delle impostazioni nasce senza un
    /// riferimento all'app, e la libreria si legge al momento perché può cambiare (prova o server).
    static weak var app: AppModel?

    static var identitaApp: PlayerImport.ClientIdentity {
        PlayerImport.ClientIdentity(name: Marchio.nome, version: Marchio.versione, homepage: URL(string: Marchio.sito))
    }

    static func importaNellApp(file: [URL], link: String?, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        guard let app else { throw Avviso("The library isn't ready yet. Try again in a moment.") }
        return try await motore(per: app).importa(file: file, link: link, in: app, avanzamento: avanzamento)
    }

    static func anteprimaNellApp(file: [URL], link: String?) async throws -> AnteprimaImportazione {
        guard let app else { throw Avviso("The library isn't ready yet. Try again in a moment.") }
        let motore = motore(per: app)
        motore.chiaveYouTube = UserDefaults.standard.string(forKey: "chiaveYouTube")
        return try await motore.leggi(file: file, link: link)
    }

    static func importaNellApp(scelte: Set<String>, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        guard let app else { throw Avviso("The library isn't ready yet. Try again in a moment.") }
        return try await motore(per: app).importa(scelte: scelte, in: app, avanzamento: avanzamento)
    }

    /// L'account vale per le due librerie (prova e vera): è la stessa persona.
    static func collegaSpotifyNellApp(clientID: String) async throws {
        let api = try await AccessoSpotify.collega(clientID: clientID, identita: identitaApp)
        comune.spotify = api
        diProva.spotify = api
        UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "spotifyClientID")
    }

    static func collegaYouTubeNellApp(clientID: String, segreto: String) async throws {
        let libreria = try await AccessoYouTube.collega(clientID: clientID, segreto: segreto, identita: identitaApp)
        comune.youtube = libreria
        diProva.youtube = libreria
        UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "youtubeClientID")
        // il «segreto» di un client desktop non è segreto (Google lo dice): basta non scriverlo nei file del progetto
        UserDefaults.standard.set(segreto.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "youtubeClientSecret")
    }

    /// Falso se l'incerto non viene da un'importazione vera.
    static func risolviNellApp(incerto id: String, con brano: Track?) async -> Bool {
        guard let app else { return false }
        let motore = motore(per: app)
        motore.collega(app)
        guard await motore.risolvi(incerto: id, con: brano, libreria: app.servizi.libreria) else { return false }
        await motore.aggiorna(app)
        return true
    }

    func importa(file: [URL], link: String?, in app: AppModel, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        collega(app)
        do {
            let esito = try await importa(file: file, link: link, libreria: app.servizi.libreria, catalogo: catalogo(su: app.nucleo.catalogo),
                                          ambito: Self.ambito(app), avanzamento: avanzamento)
            await aggiorna(app)
            scriviResoconto(app)
            return esito
        } catch {
            // anche fermata a metà, quello che è già scritto deve vedersi
            await aggiorna(app)
            throw error
        }
    }

    func importa(scelte: Set<String>, in app: AppModel, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        collega(app)
        do {
            let esito = try await importa(scelte: scelte, libreria: app.servizi.libreria, catalogo: catalogo(su: app.nucleo.catalogo),
                                          ambito: Self.ambito(app), avanzamento: avanzamento)
            await aggiorna(app)
            scriviResoconto(app)
            return esito
        } catch {
            await aggiorna(app)
            throw error
        }
    }

    /// I cuori nuovi vanno detti al lettore prima di scriverli: la Libreria allinea la libreria ai cuori del lettore.
    private func collega(_ app: AppModel) {
        cuori = { [weak app] chiavi, accesi in
            guard let app else { return }
            if accesi { app.lettore.preferiti.formUnion(chiavi) } else { app.lettore.preferiti.subtract(chiavi) }
        }
    }

    /// Le pagine della libreria e la fila a sinistra rileggono.
    private func aggiorna(_ app: AppModel) async {
        guard haScritto else { return }
        await Scaffale.comune.cambiata(app)
    }

    /// Di chi è la libreria: le playlist create da un'importazione si riusano solo nella stessa.
    static func ambito(_ app: AppModel) -> String {
        "\(type(of: app.servizi.libreria))|\(app.servizi.account.account?.id ?? "local")"
    }

    /// Con `PROVA_IMPORTA_RESOCONTO=<percorso>` (solo build di sviluppo) l'ultima importazione si scrive in JSON, con
    /// la fila a sinistra e i cuori del lettore dopo l'aggiornamento: si vede che l'app ha riletto.
    private func scriviResoconto(_ app: AppModel) {
        guard let percorso = Prova.valore("PROVA_IMPORTA_RESOCONTO"), let resoconto = resoconto(),
              let dati = try? JSONEncoder().encode(resoconto), let voci = try? JSONSerialization.jsonObject(with: dati) else { return }
        let fatti: [String: Any] = ["resoconto": voci, "fila": app.playlist.map(\.nome), "cuoriNelLettore": app.lettore.preferiti.count]
        try? JSONSerialization.data(withJSONObject: fatti, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: percorso))
    }
}

#if DEBUG
extension Importazione {
    /// L'importazione vera senza finestre, contro il catalogo vero e la libreria di prova: due giri sugli stessi file
    /// (il secondo non deve aggiungere niente), un incerto chiuso col primo candidato, un giro fermato a metà.
    /// Scrive tutto in `<primo file>.prova.json` ed esce. Si avvia con `PROVA_IMPORTA_FILE=<percorso>[:<percorso>…]`.
    static func provaSenzaFinestre(file: String) -> Never {
        // sempre e solo la libreria di prova: senza questo l'app prende il server salvato con la sessione vera
        setenv("DATI_PROVA", "1", 1)
        let applicazione = NSApplication.shared
        applicazione.setActivationPolicy(.prohibited)
        let percorsi = file.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        Task { @MainActor in
            let modello = AppModel()
            guard modello.servizi.libreria is ProvaLibreria else {
                FileHandle.standardError.write(Data("PROVA_IMPORTA_FILE: not the demo library, stopped before writing anything\n".utf8))
                exit(2)
            }
            modello.lettore.perFinta = true
            app = modello
            // un registro solo in memoria: la libreria di prova sparisce col processo
            let motore = Importazione(identita: identitaApp, archivio: nil)
            var fatti: [String: Any] = ["file": percorsi.map(\.path)]
            do {
                let primo = try await motore.importa(file: percorsi, link: nil, in: modello) { _, _ in }
                fatti["primoGiro"] = descrivi(primo)
                fatti["libreriaDopoIlPrimo"] = try await conta(modello)
                if let resoconto = motore.resoconto(), let dati = try? JSONEncoder().encode(resoconto) {
                    fatti["resoconto"] = try? JSONSerialization.jsonObject(with: dati)
                }
                if let incerto = primo.incerti.first, let scelto = incerto.candidati.first {
                    let chiuso = await motore.risolvi(incerto: incerto.id, con: scelto, libreria: modello.servizi.libreria)
                    fatti["incertoChiuso"] = ["cercato": incerto.cercato, "scelto": "\(scelto.title), \(scelto.artistLine)", "fatto": chiuso]
                    fatti["libreriaDopoLaScelta"] = try await conta(modello)
                }
                let secondo = try await motore.importa(file: percorsi, link: nil, in: modello) { _, _ in }
                fatti["secondoGiro"] = descrivi(secondo)
                fatti["libreriaDopoIlSecondo"] = try await conta(modello)

                // un giro nuovo (registro vuoto, quindi creerebbe playlist nuove) fermato appena parte il confronto
                let prima = try await conta(modello)
                let altro = Importazione(identita: identitaApp, archivio: nil)
                let partito = Bandiera()
                let lavoro = Task { @MainActor in
                    try await altro.importa(file: percorsi, link: nil, in: modello) { quota, _ in if quota > 0.02 { partito.su = true } }
                }
                while !partito.su { try await Task.sleep(for: .milliseconds(10)) }
                lavoro.cancel()
                let fine = await lavoro.result
                var fermato = false
                if case .failure(let errore) = fine, errore is CancellationError { fermato = true }
                let dopo = try await conta(modello)
                fatti["fermata"] = ["fermato": fermato, "libreriaUguale": prima == dopo]
            } catch {
                fatti["errore"] = error.localizedDescription
            }
            let uscita = URL(fileURLWithPath: (percorsi.first?.path ?? NSTemporaryDirectory() + "importa") + ".prova.json")
            if let dati = try? JSONSerialization.data(withJSONObject: fatti, options: [.prettyPrinted, .sortedKeys]) {
                try? dati.write(to: uscita)
                FileHandle.standardOutput.write(dati)
            }
            exit(0)
        }
        applicazione.run()
        exit(0)
    }

    @MainActor private final class Bandiera { var su = false }

    private static func descrivi(_ esito: EsitoImportazione) -> [String: Any] {
        ["liste": esito.liste.map { ["nome": $0.nome, "trovati": $0.trovati, "incerti": $0.incerti, "mancanti": $0.mancanti] },
         "incerti": esito.incerti.map { ["cercato": $0.cercato, "lista": $0.lista, "candidati": $0.candidati.map { "\($0.title), \($0.artistLine)" }] },
         "avvisi": esito.avvisi]
    }

    /// Quante voci ha ogni playlist mia, quanti cuori, album e artisti.
    private static func conta(_ app: AppModel) async throws -> [String: Int] {
        let libreria = app.servizi.libreria
        var conto: [String: Int] = [:]
        for lista in try await libreria.playlist() where lista.mia {
            conto["playlist: \(lista.titolo) (\(lista.id))"] = try await libreria.playlist(lista.id).voci.count
        }
        conto["liked"] = try await libreria.preferiti().count
        conto["albums"] = try await libreria.albumSalvati().count
        conto["artists"] = try await libreria.artistiSeguiti().count
        return conto
    }
}
#endif
