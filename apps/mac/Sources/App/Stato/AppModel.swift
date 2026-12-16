import Foundation
import PlayerCore
import PlayerModels
import PlayerWeb
import PlayerAudio
import PlayerDSP
#if os(macOS)
import PlayerTap
#endif
#if os(macOS)
import AppKit
#else
import UIKit
#endif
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
    /// Stato scritto, nota veloce e l'ascolto con la posizione (per muovere la barra del profilo).
    var vivo = Vivo()
}

/// Lo stato dell'app: dove siamo, cosa c'è da mostrare, cosa suona.
@MainActor @Observable
final class AppModel {
    enum Pagina: Hashable {
        case home, cerca, libreria, amici, classifica, profilo, suono, impostazioni
        case playlist(String), album(String), artista(String)
        /// Il profilo di un'altra persona, per handle.
        case persona(String)
        /// Il riassunto «Year in music», fatto sul Mac.
        case annoInMusica
        /// Un genere musicale: i brani, i dischi e gli artisti del momento.
        case genere(Genre)
        /// Le stanze pubbliche aperte adesso, dalla musica più vicina ai miei gusti (`VistaStanze`).
        case stanze
        /// La radio di un brano: lui e poi canzoni simili (`VistaRadio`).
        case radio(Track)
        /// La pagina Radio: «Your station» e le stazioni a tema, prima quelle più vicine ai miei gusti (`VistaStazioni`).
        case stazioni
    }

    /// Quello che si apre sopra la finestra come foglio.
    enum Foglio: Identifiable, Hashable {
        case modificaProfilo, importa, nuovaPlaylist, modificaPlaylist(String)
        /// Una playlist nuova che nasce con dentro dei brani (dal selettore «Add to playlist», o dal menu di più brani).
        case nuovaPlaylistCon([Track])
        var id: Self { self }
    }

    /// Le lastre che si aprono dalla barra del lettore.
    enum Pannello: Hashable { case coda, jam, versioni }

    // Navigazione, con indietro e avanti come in un browser.
    private(set) var storia: [Pagina] = [.home]
    private(set) var indice = 0
    var pagina: Pagina { storia[indice] }
    var puoIndietro: Bool { navigatore != nil ? profonditaTelefono > 0 : indice > 0 }
    var puoAvanti: Bool { indice < storia.count - 1 }

    /// La vista del brano in corso, col testo: si apre dal lettore e copre i contenuti.
    var testoAperto = false
    /// La lastra degli amici sulla Home (e accanto alla classifica, se c'è posto).
    var amiciAperti = true
    /// Vero se la parte delle pagine (la finestra meno il binario) è larga abbastanza da tenere la lastra degli amici
    /// accanto alla classifica e lasciarle almeno 720 punti. Con la finestra stretta la lastra lì non c'è.
    var paginaLarga = false
    static let larghezzaPerLastra: CGFloat = 1032
    /// La lastra degli amici accanto alla classifica.
    var amiciInClassifica: Bool { amiciAperti && paginaLarga }
    var ricerca = ""

    var riprendi: [Album] = []
    var perTe: [Track] = []
    /// Cosa si è ascoltato su questo Mac, per i consigli e per non rimettere le stesse canzoni. Negli scatti fuori
    /// schermo sta solo in memoria.
    let cronologia = Cronologia(cartella: Server.fuoriSchermo ? nil : Nucleo.cartella())
    /// I giorni di ascolto di questo Mac, per «Year in music». Negli scatti fuori schermo sta solo in memoria.
    let diario = DiarioAscolti(cartella: Server.fuoriSchermo ? nil : Nucleo.cartella())
    /// I gusti per la compatibilità, e la sintesi condivisa se la si vuole.
    let gusti = GustiCondivisi()
    /// «Listen along»: la sessione di un'altra persona che sto seguendo, se ne seguo una.
    let insieme = AscoltaInsieme()
    /// Le sezioni della Home.
    let scoperta = Scoperta()
    /// Le stazioni della pagina Radio e della fila nella Home dell'iPhone.
    let stazioni = Stazioni()
    var playlist: [PlaylistBreve] = []
    var amici: [AmicoInAscolto] = []

    var profilo: Profilo?
    var foglio: Foglio?
    /// Sull'iPhone: il brano da mettere in una playlist col foglio «Add to playlist», aperto dal menu di un brano.
    var branoPerPlaylist: Track?
    /// L'importazione che sta andando (o è appena finita): continua anche a foglio chiuso.
    var importo: ImportoInCorso?
    var pannello: Pannello?

    /// Catalogo, libreria, amici, account, jam, impostazioni: si parte da quelli di prova, `init` mette i veri.
    var servizi = Servizi.diProva()

    let lettore = Lettore()
    let aspetto = Aspetto()
    let suono = Suono()
    /// Catalogo, testi e sorgenti veri.
    let nucleo = Nucleo()
    /// L'equalizzatore sull'audio del lettore web, che ascolta l'audio dell'app stessa. Spento di serie.
    let tap = TapController()
    /// Chi altro vuole sapere cosa suona, oltre a Discord: il server (amici e tempo d'ascolto per la classifica).
    @ObservationIgnored var raccontaAlServer: (@MainActor (Track?, Double, Double, Bool) -> Void)?

    init() {
        Tempi.avvia()
        insieme.lettore = lettore
        insieme.rete = { [weak self] in self?.servizi.rete ?? ProvaRete() }
        insieme.lasciaLaJam = { [weak self] in
            guard let self, self.servizi.jam.stato != nil else { return }
            await self.servizi.jam.esci()
        }
        lettore.caricaTesto = { [nucleo] brano, durata in await nucleo.righe(per: brano, durata: durata) }
        // Il tempo del testo: la correzione fatta a mano per ogni brano e il ritardo dell'uscita audio.
        lettore.leggiScarto = { [nucleo] brano in await nucleo.scarti.userOffsetMs(for: brano.key) }
        lettore.salvaScarto = { [nucleo] brano, ms in await nucleo.scarti.setUserOffsetMs(ms, for: brano.key) }
        // con l'equalizzatore sul lettore web acceso l'audio passa da un giro in più, e il testo lo aspetta
        lettore.ritardoUscita = { [tap] in OutputDeviceCatalog.latency(forUID: nil) + (tap.state == .active ? tap.latency : 0) }
        // Il catalogo è quello vero; le persone si cercano dove stanno gli account.
        let catalogo = CatalogoVero(nucleo.catalogo)
        catalogo.cercaPersone = { [weak self] testo in (try? await self?.servizi.sociale.cercaPersone(testo)) ?? [] }
        servizi.catalogo = catalogo
        // La riproduzione automatica: quando la coda sta finendo il lettore chiede altri brani, scelti sui gusti e su quello
        // che suona, mai una canzone già sentita. La cronologia resta sul Mac.
        cronologia.trovaGeneri = { [nucleo] album in await nucleo.consigli.genres(ofAlbum: album) }
        lettore.haSuonato = { [weak self] brano in
            guard let self else { return }
            // di chi è la cronologia lo decide l'account di adesso, non l'ultima volta che si è aperta la Home
            self.cronologia.usa(account: self.servizi.account.account?.id)
            self.cronologia.registra(brano)
            self.diario.usa(account: self.servizi.account.account?.id)
            self.diario.registra(brano)
        }
        lettore.giaAscoltate = { [weak self] in self?.cronologia.recenti() ?? [] }
        // una radio della pagina Radio non si ferma su un brano che non si trova: passa al prossimo
        lettore.saltaSeIntrovabile = { [weak self] brano in self?.stazioni.daSaltare(brano) ?? false }
        lettore.trovaAltri = { [weak self, nucleo] dopo, evitando, recenti, quanti in
            // una stazione della pagina Radio continua coi suoi brani, poi con gli artisti suoi: resta nel suo genere
            if let altri = await self?.stazioni.altri(dopo: dopo, evitando: evitando, quanti: quanti), !altri.isEmpty {
                return altri
            }
            let gusti = await MainActor.run { Taste.topArtists(plays: self?.cronologia.ascolti ?? [], limit: 6).map(\.artist) }
            return await nucleo.consigli.more(after: dopo, taste: gusti, recentArtists: recenti, avoiding: evitando, count: quanti)
        }
        // Le sorgenti vere stanno nel lettore; l'importazione è quella vera (resta di prova solo il link finto dei fogli di prova).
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
        let sistema = RiproduzioneDiSistema(lettore: lettore)
        lettore.racconta = { [weak self] brano, posizione, durata, suona in
            sistema.racconta(brano, posizione: posizione, durata: durata, suona: suona)
            if let self { self.tap.audioIsPlaying(self.lettore.suonaSulWeb) }
            PresenzaDiscord.comune.aggiorna(brano: brano, posizione: posizione, durata: durata, suona: suona)
            self?.raccontaAlServer?(brano, posizione, durata, suona)
        }
        // Account, amici e libreria dal server (catalogo, impostazioni e jam restano quelli scelti sopra),
        // salvo negli scatti senza `SCATTO_SERVER=1` o con `DATI_PROVA=1`: lì restano i dati di prova.
        if Server.scelto { Server.comune.collega(self) }
        // l'importazione scrive nella libreria di questa app anche prima che il foglio si apra
        Importazione.app = self
        // mai negli scatti e nelle prove senza finestre: chiederebbe il permesso a nome di chi le fa girare
        if !Server.fuoriSchermo, ProcessInfo.processInfo.environment["PROVA_IMPORTA_FILE"] == nil {
            aggiornaSuono()
            tap.isEnabled = suono.equalizzatoreWeb
            // il lettore web si scalda poco dopo l'avvio, quando la finestra c'è già
            Task { [lettore] in
                try? await Task.sleep(for: .seconds(2))
                lettore.preparaMotore()
            }
            #if os(macOS)
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [tap] _ in
                MainActor.assumeIsolated { tap.stop() }
            }
            #endif
        }
        raccontaAlServer = { brano, posizione, durata, suona in Server.comune.racconta(brano, posizione, durata, suona) }
    }

    /// Porta le regolazioni del pannello Suono ai due motori e all'equalizzatore del lettore web.
    func aggiornaSuono() {
        lettore.aggiornaRegolazioni()
        tap.settings = EQSettings(enabled: suono.equalizzatore, gains: suono.guadagni.map { Float($0) })
        if !Server.fuoriSchermo, tap.isEnabled != suono.equalizzatoreWeb { tap.isEnabled = suono.equalizzatoreWeb }
    }

    /// Apre la pagina della membership (Buy Me a Coffee). Col server, nei 10 minuti dopo si ricontrolla il diritto ai
    /// bonus (`Server.aspettaMembro`): chi si abbona nel browser li trova aperti tornando all'app, senza riavviarla.
    /// `stanze`: si è partiti dalle stanze pubbliche, che arrivano anche con un caffè solo: l'attesa finisce lì.
    func apriPaginaMembri(stanze: Bool = false) {
        NSWorkspace.shared.open(TestiMembri.pagina)
        if Server.scelto { Server.comune.aspettaMembro(stanze: stanze) }
    }

    /// Su iPhone la navigazione la fanno le schede e le loro pile di pagine (apps/ios): ogni `vai` arriva lì, e la
    /// cornice dice qui quale pagina si vede (`segnaVisibile`). Sul Mac è vuoto e vale la storia come in un browser.
    @ObservationIgnored var navigatore: ((Pagina) -> Void)?
    /// Il passo indietro su iPhone: toglie l'ultima pagina dalla pila della scheda in vista.
    @ObservationIgnored var indietroTelefono: (() -> Void)?
    /// Quante pagine stanno sopra la prima nella pila della scheda in vista, su iPhone.
    @ObservationIgnored private(set) var profonditaTelefono = 0

    /// La pagina che si vede su iPhone, dopo un tocco su una scheda o un passo indietro col dito: `pagina` resta vera.
    func segnaVisibile(_ visibile: Pagina, profondita: Int) {
        profonditaTelefono = profondita
        guard visibile != pagina || indice != 0 else { return }
        storia = [visibile]
        indice = 0
    }

    func vai(_ nuova: Pagina) {
        testoAperto = false
        pannello = nil
        if let navigatore { navigatore(nuova); return }
        guard nuova != pagina else { return }
        storia = Array(storia.prefix(indice + 1)) + [nuova]
        indice += 1
    }

    func indietro() {
        if testoAperto { testoAperto = false; return }
        if let indietroTelefono {
            if puoIndietro { indietroTelefono() }
            return
        }
        if puoIndietro { indice -= 1 }
    }

    func avanti() {
        if puoAvanti { indice += 1 }
    }

    // MARK: Radio

    /// Quanti brani simili ha una radio, oltre al brano da cui parte. Sul catalogo vero (8 dic) cinquanta arrivano in
    /// 1-3 secondi e restano vicini al brano.
    static let braniRadio = 50
    /// Le radio già trovate: la pagina riaperta (indietro, avanti) non le richiede.
    @ObservationIgnored private var radioPronte: [String: [Track]] = [:]
    @ObservationIgnored private var radioInArrivo: [String: Task<[Track], Never>] = [:]

    /// La radio di un brano: il brano e poi canzoni simili, scelte dal catalogo solo su di lui (non sui gusti). Vuota se
    /// il catalogo non risponde. Una domanda già partita per lo stesso brano non ne fa partire un'altra.
    func radio(di seme: Track) async -> [Track] {
        if let pronta = radioPronte[seme.key] { return pronta }
        if let inArrivo = radioInArrivo[seme.key] { return await inArrivo.value }
        let compito = Task { [nucleo] in
            await nucleo.consigli.more(after: seme, avoiding: [SongIdentity.key(seme)], count: Self.braniRadio)
        }
        radioInArrivo[seme.key] = compito
        let simili = await compito.value
        radioInArrivo[seme.key] = nil
        guard !simili.isEmpty else { return [] }
        let lista = [seme] + simili
        radioPronte[seme.key] = lista
        return lista
    }

    /// «Play radio»: apre la radio del brano e la fa partire subito dal brano stesso; i simili entrano in coda appena
    /// arrivano (se nel frattempo non è partito altro).
    func suonaRadio(_ seme: Track) {
        vai(.radio(seme))
        if let pronta = radioPronte[seme.key] {
            lettore.suona(seme, coda: pronta)
            return
        }
        lettore.suona(seme)
        Task { [weak self] in
            guard let self else { return }
            let lista = await self.radio(di: seme)
            self.lettore.continuaCon(Array(lista.dropFirst()), dopo: seme)
        }
    }
}
