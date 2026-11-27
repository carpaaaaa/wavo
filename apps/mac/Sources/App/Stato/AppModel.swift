import Foundation
import PlayerModels
import PlayerWeb
import PlayerAudio
import PlayerDSP
import SwiftUI

/// Una playlist come compare nella barra laterale.
struct PlaylistBreve: Identifiable, Hashable {
    var id: String
    var nome: String
    var copertina: URL?
}

/// Un amico e quello che sta ascoltando.
struct AmicoInAscolto: Identifiable, Hashable {
    var id: String
    var nome: String
    var handle: String
    var foto: URL?
    var colore: UInt32
    var brano: Track?
    var suona: Bool
}

/// Lo stato dell'app: dove siamo, cosa c'è da mostrare, cosa suona.
@MainActor @Observable
final class AppModel {
    enum Pagina: Hashable {
        case home, cerca, libreria, amici, classifica, profilo, suono, impostazioni
        case playlist(String), album(String), artista(String)
        /// Il profilo di un'altra persona, per handle.
        case persona(String)
    }

    /// Quello che si apre sopra la finestra come foglio.
    enum Foglio: Identifiable, Hashable {
        case modificaProfilo, importa, nuovaPlaylist, modificaPlaylist(String)
        var id: Self { self }
    }

    /// Le lastre che si aprono dalla barra del lettore.
    enum Pannello: Hashable { case coda, jam }

    // Navigazione, con indietro e avanti come in un browser.
    private(set) var storia: [Pagina] = [.home]
    private(set) var indice = 0
    var pagina: Pagina { storia[indice] }
    var puoIndietro: Bool { indice > 0 }
    var puoAvanti: Bool { indice < storia.count - 1 }

    /// La vista del brano in corso, col testo: si apre dal lettore e copre i contenuti.
    var testoAperto = false
    /// La lastra degli amici sulla Home.
    var amiciAperti = true
    var ricerca = ""

    var riprendi: [Album] = []
    var perTe: [Track] = []
    var playlist: [PlaylistBreve] = []
    var amici: [AmicoInAscolto] = []

    var profilo: Profilo?
    var foglio: Foglio?
    var pannello: Pannello?

    /// Catalogo, libreria, amici, account, jam, impostazioni: per ora i dati di prova.
    var servizi = Servizi.diProva()

    let lettore = Lettore()
    let aspetto = Aspetto()
    let suono = Suono()
    /// Catalogo, testi e sorgenti veri.
    let nucleo = Nucleo()
    /// Chi altro vuole sapere cosa suona, oltre a Discord: il server (amici e tempo d'ascolto per la classifica).
    @ObservationIgnored var raccontaAlServer: (@MainActor (Track?, Double, Double, Bool) -> Void)?

    init() {
        lettore.caricaTesto = { [nucleo] brano, durata in await nucleo.righe(per: brano, durata: durata) }
        // Il tempo del testo: la correzione fatta a mano per ogni brano e il ritardo dell'uscita audio.
        lettore.leggiScarto = { [nucleo] brano in await nucleo.scarti.userOffsetMs(for: brano.key) }
        lettore.salvaScarto = { [nucleo] brano, ms in await nucleo.scarti.setUserOffsetMs(ms, for: brano.key) }
        lettore.ritardoUscita = { OutputDeviceCatalog.latency(forUID: nil) }
        // Il catalogo è quello vero; le persone si cercano dove stanno gli account.
        let catalogo = CatalogoVero(nucleo.catalogo)
        catalogo.cercaPersone = { [weak self] testo in (try? await self?.servizi.sociale.cercaPersone(testo)) ?? [] }
        servizi.catalogo = catalogo
        // Le sorgenti vere stanno nel lettore; l'importazione è ancora quella di prova.
        servizi.impostazioni = ImpostazioniVere(lettore: lettore, importazione: servizi.impostazioni)
        lettore.cartella = Nucleo.cartella().appending(path: "Sorgenti")
        lettore.sorgentiAperte = nucleo.sorgentiAperte
        // Dissolvenza, album senza pause e volume uniforme passano dal pannello Suono al motore.
        lettore.regolazioni = { [suono] in
            let bersaglio: Double? = switch suono.volume { case .no: nil; case .basso: -19; case .normale: -14; case .alto: -11 }
            return WebEngine.Settings(crossfadeSeconds: suono.dissolvenza, smartCrossfade: suono.albumSenzaPause,
                                      loudnessTargetLUFS: bersaglio,
                                      blockAds: UserDefaults.standard.object(forKey: "bloccaPubblicita") as? Bool ?? true)
        }
        // Lo stesso pannello per il motore dei file, che ha anche l'equalizzatore.
        lettore.regolazioniFile = { [suono] in
            let livello: NormalizationTarget = switch suono.volume { case .no: .off; case .basso: .quiet; case .normale: .normal; case .alto: .loud }
            return AudioSettings(eq: EQSettings(enabled: suono.equalizzatore, gains: suono.guadagni.map { Float($0) }),
                                 normalization: livello, crossfadeSeconds: suono.dissolvenza, smartCrossfade: suono.albumSenzaPause,
                                 rememberEQPerDevice: suono.ricordaPerUscita)
        }
        lettore.racconta = { [weak self] brano, posizione, durata, suona in
            PresenzaDiscord.comune.aggiorna(brano: brano, posizione: posizione, durata: durata, suona: suona)
            self?.raccontaAlServer?(brano, posizione, durata, suona)
        }
    }

    func vai(_ nuova: Pagina) {
        testoAperto = false
        pannello = nil
        guard nuova != pagina else { return }
        storia = Array(storia.prefix(indice + 1)) + [nuova]
        indice += 1
    }

    func indietro() {
        if testoAperto { testoAperto = false; return }
        if puoIndietro { indice -= 1 }
    }

    func avanti() {
        if puoAvanti { indice += 1 }
    }
}
