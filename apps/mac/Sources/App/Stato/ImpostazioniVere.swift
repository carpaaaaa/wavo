#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import PlayerImport
import PlayerModels
import PlayerWeb
import WebKit

/// Le impostazioni vere delle sorgenti: quali chiedere e in che ordine, la pubblicità del lettore web, l'accesso a
/// YouTube, e l'importazione vera (`Importazione.swift`).
@MainActor
final class ImpostazioniVere: ServizioImpostazioni {
    private let lettore: Lettore
    private let dentro: any ServizioImpostazioni
    /// Vero quando l'ultima anteprima è quella finta dei fogli di prova: allora anche l'importazione resta lì.
    private var provaInCorso = false
    #if os(macOS)
    private var finestraAccesso: NSWindow?
    #else
    /// Su iPhone l'accesso a YouTube sta in un foglio (apps/ios, `FoglioWeb`).
    private var finestraAccesso: FoglioWeb?
    #endif
    private var attesaAccesso: CheckedContinuation<Void, Error>?
    private var chiusura: NSObjectProtocol?

    init(lettore: Lettore, importazione: any ServizioImpostazioni) {
        self.lettore = lettore
        self.dentro = importazione
    }

    /// Una riga di spiegazione per ogni sorgente conosciuta.
    private static let spiegazioni: [String: String] = [
        "youtube": "The official YouTube Music web player, controlled by the app.",
        "audius": "An open catalog of independent artists.",
        "archive": "Recorded concerts and public domain records.",
        "subsonic": "Your own OpenSubsonic-compatible server, like Navidrome.",
        "preview": "Thirty seconds from the catalog, when nothing else has the song.",
    ]

    func sorgenti() async -> [VoceSorgente] {
        let elenco = await lettore.elencoSorgenti()
        let account = lettore.accountWeb
        return elenco.map { info in
            let web = info.id == "youtube"
            return VoceSorgente(id: info.id, nome: web ? "Web player" : info.displayName,
                                spiegazione: Self.spiegazioni[info.id] ?? "",
                                accesa: info.isEnabled,
                                chiedeAccesso: web, accessoFatto: web && (account.isSignedIn ?? false),
                                bloccaPubblicita: web ? Self.bloccaPubblicita : nil)
        }
    }

    func imposta(sorgente id: String, accesa: Bool) async {
        await lettore.accendi(sorgente: id, accesa)
    }

    func ordina(sorgenti ids: [String]) async {
        await lettore.ordina(sorgenti: ids)
    }

    func imposta(sorgente id: String, bloccaPubblicita: Bool) async {
        UserDefaults.standard.set(bloccaPubblicita, forKey: "bloccaPubblicita")
        lettore.aggiornaRegolazioni()
    }

    /// Entrare apre la pagina del sito in una finestra: la persona scrive lei, l'app non vede mai le credenziali.
    func imposta(sorgente id: String, accessoFatto: Bool) async {
        let account = lettore.accountWeb
        if accessoFatto {
            apriAccesso(account)
        } else {
            await account.signOut()
        }
    }

    /// L'importazione vera (Importazione.swift). Solo il link finto dei fogli di prova (`PROVA_IMPORTA`) resta a quella di prova.
    func importa(file: [URL], link: String?, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        if file.isEmpty, link == Importazione.linkDiProva, Prova.valore("PROVA_IMPORTA") != nil {
            return try await dentro.importa(file: file, link: link, avanzamento: avanzamento)
        }
        return try await Importazione.importaNellApp(file: file, link: link, avanzamento: avanzamento)
    }

    /// L'anteprima vera. Solo il link finto dei fogli di prova resta alla prova.
    func anteprimaImportazione(file: [URL], link: String?) async throws -> AnteprimaImportazione {
        if file.isEmpty, link == Importazione.linkDiProva, Prova.valore("PROVA_IMPORTA") != nil {
            provaInCorso = true
            return try await dentro.anteprimaImportazione(file: file, link: link)
        }
        provaInCorso = false
        return try await Importazione.anteprimaNellApp(file: file, link: link)
    }

    func importa(scelte: Set<String>, avanzamento: @escaping @MainActor (Double, String) -> Void) async throws -> EsitoImportazione {
        if provaInCorso { return try await dentro.importa(scelte: scelte, avanzamento: avanzamento) }
        return try await Importazione.importaNellApp(scelte: scelte, avanzamento: avanzamento)
    }

    func collega(musica: ServizioMusica) async throws {
        switch musica {
        case .spotify:
            try await Importazione.collegaSpotifyNellApp()
        case .youtube:
            // lo stesso accesso del lettore: se c'è si legge subito, se no si entra nella pagina del sito
            let trasporto = TrasportoYouTube(motore: lettore.motoreWeb)
            RegistroImport.pulisci("youtube")
            if lettore.accountWeb.isSignedIn != true {
                let letta = (try? await trasporto.browseJSON(browseID: "FEmusic_liked_playlists", continuation: nil)) != nil
                try Task.checkCancellation()
                if !letta { try await entraSuYouTube() }
            }
            Importazione.imposta(youtube: YouTubeMusicWebLibrary(transport: trasporto))
        case .apple:
            Importazione.imposta(apple: try await LibreriaAppleMusic.collega())
        }
    }

    func scollega(musica: ServizioMusica) async {
        switch musica {
        case .spotify:
            await AccessoSpotify.comune.scollega()
            Importazione.comune.spotify = nil
            Importazione.diProva.spotify = nil
        // l'accesso a YouTube resta al lettore (serve per Premium): qui si smette solo di leggere la libreria
        case .youtube: Importazione.imposta(youtube: nil)
        case .apple: Importazione.imposta(apple: nil)
        }
    }

    func collegato(_ musica: ServizioMusica) -> Bool {
        switch musica {
        case .spotify: Importazione.comune.spotify != nil
        case .youtube: Importazione.comune.youtube != nil
        case .apple: Importazione.comune.appleMusic != nil
        }
    }

    func risolvi(incerto id: String, con brano: Track?) async {
        if await Importazione.risolviNellApp(incerto: id, con: brano) { return }
        await dentro.risolvi(incerto: id, con: brano)
    }

    private static var bloccaPubblicita: Bool {
        UserDefaults.standard.object(forKey: "bloccaPubblicita") as? Bool ?? true
    }

    /// Apre la pagina d'accesso di YouTube e aspetta che la persona entri; chiudere la finestra ferma l'attesa.
    private func entraSuYouTube() async throws {
        let account = lettore.accountWeb
        // «Cancel» nel foglio (o il foglio chiuso) chiude la finestra, e la chiusura ferma l'attesa
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (attesa: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { attesa.resume(throwing: CancellationError()); return }
                attesaAccesso?.resume(throwing: CancellationError())
                attesaAccesso = attesa
                apriAccesso(account)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let finestra = self.finestraAccesso { finestra.close() } else {
                    self.attesaAccesso?.resume(throwing: CancellationError())
                    self.attesaAccesso = nil
                }
            }
        }
    }

    private func apriAccesso(_ account: WebAccount) {
        #if os(macOS)
        if let finestraAccesso { finestraAccesso.makeKeyAndOrderFront(nil); return }
        let pagina = account.makeSignInView()
        let finestra = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        finestra.title = "Sign in to YouTube"
        finestra.contentView = pagina
        finestra.isReleasedWhenClosed = false
        finestra.center()
        finestra.makeKeyAndOrderFront(nil)
        finestraAccesso = finestra
        // chi chiude la finestra senza entrare ferma l'attesa dell'importazione
        chiusura = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: finestra, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.finestraAccesso = nil
                if let chiusura = self.chiusura { NotificationCenter.default.removeObserver(chiusura) }
                self.chiusura = nil
                self.attesaAccesso?.resume(throwing: CancellationError())
                self.attesaAccesso = nil
            }
        }
        #else
        guard finestraAccesso == nil else { return }
        // chi chiude il foglio senza entrare ferma l'attesa dell'importazione
        finestraAccesso = FoglioWeb(vista: account.makeSignInView(), titolo: "Sign in to YouTube") { [weak self] in
            guard let self else { return }
            self.finestraAccesso = nil
            self.attesaAccesso?.resume(throwing: CancellationError())
            self.attesaAccesso = nil
        }
        #endif
        // a accesso fatto la finestra si chiude da sola
        account.onChange = { [weak self] dentro in
            guard dentro else { return }
            Task { @MainActor in
                guard let self else { return }
                let attesa = self.attesaAccesso
                self.attesaAccesso = nil
                self.finestraAccesso?.close()
                self.finestraAccesso = nil
                attesa?.resume()
            }
        }
    }
}

/// Le pagine della libreria chieste dentro la pagina di YouTube Music del lettore. Subito dopo l'accesso le piastre
/// si ricaricano: un rifiuto in quel momento si riprova due volte prima di dire che l'accesso manca.
struct TrasportoYouTube: YouTubeMusicBrowsing {
    let motore: WebEngine

    func browseJSON(browseID: String?, continuation: String?) async throws -> Data {
        var giri = 0
        while true {
            do {
                let dati = try await motore.browseJSON(browseID: browseID, continuation: continuation)
                await RegistroImport.salva("youtube", browseID ?? "seguito", dati)
                return dati
            } catch WebSearchError.http(let stato) where stato == 401 || stato == 403 {
                giri += 1
                if giri > 2 { throw ImportError.unauthorized }
                try await Task.sleep(for: .seconds(1.5))
            } catch WebSearchError.http(404) {
                throw ImportError.notFound
            } catch WebSearchError.blocked {
                throw Avviso("YouTube Music refused the request. Open the web player once, then try again.")
            }
        }
    }
}
