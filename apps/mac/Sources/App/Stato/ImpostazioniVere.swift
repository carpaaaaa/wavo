import AppKit
import Foundation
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
    private var finestraAccesso: NSWindow?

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

    func collegaSpotify(clientID: String) async throws {
        try await Importazione.collegaSpotifyNellApp(clientID: clientID)
    }

    var spotifyCollegato: Bool { Importazione.comune.spotify != nil }

    func collegaYouTube(clientID: String, segreto: String) async throws {
        try await Importazione.collegaYouTubeNellApp(clientID: clientID, segreto: segreto)
    }

    var youtubeCollegato: Bool { Importazione.comune.youtube != nil }

    func risolvi(incerto id: String, con brano: Track?) async {
        if await Importazione.risolviNellApp(incerto: id, con: brano) { return }
        await dentro.risolvi(incerto: id, con: brano)
    }

    private static var bloccaPubblicita: Bool {
        UserDefaults.standard.object(forKey: "bloccaPubblicita") as? Bool ?? true
    }

    private func apriAccesso(_ account: WebAccount) {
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
        // a accesso fatto la finestra si chiude da sola
        account.onChange = { [weak self] dentro in
            guard dentro else { return }
            Task { @MainActor in
                self?.finestraAccesso?.close()
                self?.finestraAccesso = nil
            }
        }
    }
}
