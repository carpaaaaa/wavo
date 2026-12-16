import Foundation
import PlayerModels
import PlayerWeb
import OSLog
import PlayerCore
import PlayerAudio
import SwiftUI

/// Una parola del testo con il suo tempo.
struct ParolaATempo: Hashable {
    var testo: String
    var inizio: Double
    var fine: Double
}

/// Una riga del testo con le sue parole.
struct RigaATempo: Identifiable, Hashable {
    var id: Int
    var inizio: Double
    var fine: Double
    var parole: [ParolaATempo]
}

/// I comandi di una jam. Dentro una stanza la coda e il tempo sono della stanza: il lettore manda i comandi a lei
/// (che decide se la persona può darli) e suona quello che lei dice con `allinea`.
@MainActor protocol Stanza: AnyObject {
    func suona(da posizione: Double)
    func pausa()
    func vai(a posizione: Double)
    func avanti()
    func indietro()
    /// Un brano scelto adesso: in cima alla coda della stanza e subito.
    func suonaSubito(_ brano: Track)
    func aggiungi(_ brano: Track, subito dopo: Bool)
    /// La coda della stanza cambiata dal pannello della coda: `posto` conta dai prossimi, come nel lettore.
    func togliProssimo(_ posto: Int)
    func spostaProssimo(da: Int, a: Int)
    func svuotaProssimi()
    /// Un brano della coda scelto a mano: la stanza passa a quello.
    func salta(a brano: Track)
}

/// Quello che l'interfaccia sa del lettore: il brano, la coda, il tempo, il testo.
/// Le viste parlano solo con lui. Dietro ci sono due motori: il lettore web (il sito vero in una vista nascosta) e il
/// motore dei file (file locali e sorgenti aperte, con equalizzatore). Per ogni brano le sorgenti si chiedono in ordine
/// e suona il motore di chi ha risposto.
@MainActor @Observable
final class Lettore {
    enum Ripeti { case no, tutto, uno }

    private(set) var corrente: Track?
    private(set) var coda: [Track] = []
    /// Vero mentre si cerca e si carica il brano.
    private(set) var inCaricamento = false
    /// Una frase da mostrare quando un brano non si riesce a suonare.
    private(set) var avviso: String?
    /// Resta quello lasciato all'ultima uscita: prima ogni avvio ripartiva dal massimo. Solo sul Mac (sull'iPhone
    /// comanda il volume del telefono) e mai negli scatti, che partono sempre dal massimo.
    var volume: Double = Lettore.volumeRicordato {
        didSet {
            applicaVolume()
            #if os(macOS)
            if !Server.fuoriSchermo { UserDefaults.standard.set(volume, forKey: Self.chiaveVolume) }
            #endif
        }
    }
    nonisolated static let chiaveVolume = "volume"
    nonisolated static var volumeRicordato: Double {
        #if os(macOS)
        guard !Server.fuoriSchermo else { return 1 }
        return (UserDefaults.standard.object(forKey: chiaveVolume) as? Double).map { min(max($0, 0), 1) } ?? 1
        #else
        return 1
        #endif
    }
    /// Da dove arriva il brano in corso (il nome della sorgente), e se è solo un'anteprima di trenta secondi.
    private(set) var sorgenteCorrente: String?
    private(set) var soloAnteprima = false
    /// Vero se del brano in corso suona una versione scelta (da chi ascolta, o da sola perché la ricerca stretta non
    /// trovava la stessa registrazione): la barra offre di cambiarla con «Other versions».
    private(set) var versioneAlternativa = false
    /// Il video del sito che suona adesso, se il brano suona sul lettore web: il pannello delle versioni lo segna.
    private(set) var videoCorrente: String?
    var casuale = false { didSet { if casuale != oldValue { mescola(casuale) } } }
    var ripeti: Ripeti = .no {
        // con la ripetizione accesa si è scelto di ripetere: niente brani nuovi; spenta, la coda riprende a rifornirsi
        didSet { if ripeti != oldValue { if ripeti == .no { rifornisciSeServe() } else { annullaRifornimento() } } }
    }
    var preferiti: Set<String> = []

    // MARK: Brani che non finiscono mai

    /// Con la riproduzione automatica, finiti i brani della coda ne arrivano sempre di nuovi: simili a quelli che suonano,
    /// mai una canzone già sentita. Si spegne dalle impostazioni; con la ripetizione accesa (di un brano o di tutto) non
    /// parte, perché lì si è scelto di ripetere.
    var continua: Bool = UserDefaults.standard.object(forKey: "continuaConSimili") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(continua, forKey: "continuaConSimili")
            if continua { rifornisciSeServe() } else { annullaRifornimento() }
        }
    }
    /// I brani della coda arrivati da soli: il pannello li mette sotto un titolo a parte.
    private(set) var automatici: Set<String> = []
    /// Chi trova altri brani quando la coda sta finendo (lo imposta l'app): da dove si continua, le canzoni da non
    /// rimettere (`SongIdentity`), gli artisti appena sentiti, quanti ne servono. Senza, la coda finisce com'era.
    /// Chi dice se un brano che non si trova va saltato da solo (lo imposta l'app: i brani di una radio della pagina
    /// Radio). Quelli arrivati col rifornimento si saltano sempre.
    @ObservationIgnored var saltaSeIntrovabile: (@MainActor (Track) -> Bool)?
    @ObservationIgnored var trovaAltri: (@MainActor (_ dopo: Track, _ evitando: Set<String>, _ artistiRecenti: Set<String>, _ quanti: Int) async -> [Track])?
    /// Chi vuole sapere di ogni brano ascoltato davvero (almeno una trentina di secondi): la cronologia.
    @ObservationIgnored var haSuonato: (@MainActor (Track) -> Void)?
    /// Le canzoni sentite negli ultimi avvii, da non rimettere neanche adesso (le dà la cronologia).
    @ObservationIgnored var giaAscoltate: (@MainActor () -> Set<String>)?
    /// Le canzoni partite in questa sessione, per `SongIdentity`: crescono e non si svuotano mai.
    @ObservationIgnored private var suonati: Set<String> = []
    @ObservationIgnored private var artistiRecenti: [String] = []
    @ObservationIgnored private var rifornimento: Task<Void, Never>?
    /// Dice quale rifornimento è quello in corso: cresce a ogni coda nuova e a ogni annullamento, e la risposta di uno
    /// vecchio non si usa mai.
    @ObservationIgnored private var tokenRifornimento = 0
    /// Le canzoni tolte a mano dalla coda: non si riconsigliano.
    @ObservationIgnored private var scartati: Set<String> = []
    /// I brani messi in coda a mano e non ancora partiti: i prossimi aggiunti così vanno dietro a loro.
    @ObservationIgnored private var accodati: Set<String> = []
    /// Vero quando il brano è finito e si aspettano i nuovi per andare avanti.
    @ObservationIgnored private var aspettaAltri = false
    @ObservationIgnored private var ascolto: Task<Void, Never>?

    // Il testo del brano in corso.
    var righe: [RigaATempo] = []
    /// Il testo senza tempi, quando è l'unico che c'è.
    var testoSemplice: String?
    /// Vero quando la ricerca è finita e di questo brano non c'è nessun testo: la pagina mette la copertina al centro.
    /// Cambia solo a ricerca finita (non mentre si cerca), così la pagina non salta a ogni brano.
    private(set) var senzaTesto = false
    /// Vero se i tempi delle parole vengono dalla fonte, falso se sono stimati dalla riga.
    var paroleVere = false
    /// Chi va a prendere il testo di un brano (lo imposta l'app).
    /// Il secondo valore è la durata dell'audio che suona, quando si sa: serve a scegliere la versione giusta del testo.
    @ObservationIgnored var caricaTesto: (@MainActor (Track, Double?) async -> (righe: [RigaATempo], semplice: String?, paroleVere: Bool))?
    /// La correzione del testo fatta a mano per un brano, in millisecondi: leggerla e salvarla (le imposta l'app).
    @ObservationIgnored var leggiScarto: (@MainActor (Track) async -> Int)?
    @ObservationIgnored var salvaScarto: (@MainActor (Track, Int) async -> Void)?
    /// Il ritardo con cui l'audio arriva alle orecchie (cuffie senza filo), in secondi.
    @ObservationIgnored var ritardoUscita: (@MainActor () -> Double)?
    /// La correzione del brano in corso: positiva fa arrivare il testo prima.
    private(set) var scartoUtenteMs = 0
    /// Il ritardo dell'uscita letto all'inizio del brano.
    private var ritardo: Double = 0
    /// Per quale durata è stato scelto il testo in vista (nil: quella del catalogo).
    @ObservationIgnored private var durataTesto: Double?
    @ObservationIgnored private var richiestaTesto: Task<Void, Never>?

    /// Le regolazioni del suono da dare ai due motori (le imposta l'app).
    @ObservationIgnored var regolazioni: (@MainActor () -> WebEngine.Settings)?
    @ObservationIgnored var regolazioniFile: (@MainActor () -> AudioSettings)?
    /// Chi vuole sapere cosa sta suonando (amici, classifica, Discord): brano, posizione, durata, se suona.
    @ObservationIgnored var racconta: (@MainActor (Track?, Double, Double, Bool) -> Void)?
    /// Le altre sorgenti, dopo il lettore web (le imposta l'app).
    @ObservationIgnored var sorgentiAperte: [any PlaybackSource] = []
    /// Dove tenere la memoria dei brani già trovati.
    @ObservationIgnored var cartella: URL = URL(fileURLWithPath: NSTemporaryDirectory())
    /// Senza motore: il tempo scorre per finta. Serve a disegnare l'app fuori dallo schermo senza suonare niente.
    @ObservationIgnored var perFinta = false
    /// Per le prove col motore vero: suona davvero ma a un livello che non si sente.
    @ObservationIgnored var inSilenzio = false

    enum Quale { case web, file }
    /// Il motore che suona adesso.
    private var attivo: Quale = .web
    /// Il lettore ufficiale del sito dentro una vista nascosta. Nasce al primo brano.
    private var motore: WebEngine?
    /// Il motore dei file. Nasce al primo brano che arriva da una sorgente aperta.
    private var motoreFile: AudioEngine?
    /// Chi chiede alle sorgenti, in ordine, e ricorda chi ha risposto.
    @ObservationIgnored private var risolutore: SourceResolver?
    /// Le scelte delle impostazioni (sorgenti spente, ordine) messe nel risolutore appena nato: chi chiede un brano le
    /// aspetta, se no il primo brano dopo l'avvio passava da tutte le sorgenti, anteprime comprese.
    @ObservationIgnored private var sorgentiPronte: Task<Void, Never>?
    @ObservationIgnored private var sorgenteWeb: YouTubeMusicSource?
    @ObservationIgnored private var richiesta: Task<Void, Never>?
    @ObservationIgnored private var ordineOriginale: [Track]?

    // Il tempo per finta.
    private var fintoSuona = false
    private var fintoBase = 0.0
    private var fintoPartenza = Date()
    private var fintoDurata = 0.0
    @ObservationIgnored private var orologio: Task<Void, Never>?

    var haBrano: Bool { corrente != nil }
    /// Vero se il suono esce adesso dal lettore web (per l'equalizzatore su quell'audio).
    var suonaSulWeb: Bool { !perFinta && !inSilenzio && attivo == .web && suona && !inCaricamento && volume > 0 }
    var correntePreferito: Bool { corrente.map { preferiti.contains($0.key) } ?? false }

    var suona: Bool {
        if perFinta { return fintoSuona }
        if inCaricamento { return true }
        switch attivo {
        case .web:
            guard let motore else { return false }
            return motore.state == .playing || motore.state == .buffering || motore.state == .adPlaying
        case .file:
            guard let motoreFile else { return false }
            return motoreFile.state == .playing || motoreFile.state == .buffering
        }
    }

    var durata: Double {
        if perFinta { return fintoDurata }
        let vera = durataDelMotore
        return vera > 0 ? vera : (corrente?.duration ?? 0)
    }

    private var durataDelMotore: Double {
        switch attivo {
        case .web: motore?.duration ?? 0
        case .file: motoreFile?.duration ?? 0
        }
    }

    var posizione: Double {
        if perFinta { return posizioneOra() }
        guard !inCaricamento else { return 0 }
        // letta da quello che il motore aggiorna qualche volta al secondo: così la barra si ridisegna
        switch attivo {
        case .web: return motore?.anchor.position ?? 0
        case .file: return motoreFile?.position ?? 0
        }
    }

    /// La posizione in questo istante, calcolata fra un aggiornamento e l'altro: serve al testo, che deve
    /// muoversi a ogni fotogramma e non quattro volte al secondo.
    func posizioneOra(_ adesso: Date = Date()) -> Double {
        if perFinta {
            guard fintoSuona else { return fintoBase }
            return min(fintoDurata, fintoBase + adesso.timeIntervalSince(fintoPartenza))
        }
        guard !inCaricamento else { return 0 }
        switch attivo {
        case .web: return motore?.position ?? 0
        case .file: return motoreFile?.livePosition ?? 0
        }
    }

    /// Il tempo del testo in questo istante: la posizione, più la correzione del brano, meno il ritardo dell'uscita
    /// (quello che si sente è indietro rispetto alla posizione, e il testo deve stare con quello che si sente).
    func posizioneTesto(_ adesso: Date = Date()) -> Double {
        posizioneOra(adesso) + Double(scartoUtenteMs) / 1000 - ritardo
    }

    /// Dove portare la riproduzione perché si senta l'inizio di una riga del testo.
    func cerca(rigaChe inizia: Double) {
        cerca(a: inizia - Double(scartoUtenteMs) / 1000 + ritardo)
    }

    /// Sposta il testo del brano in corso di `ms` millisecondi (positivo: arriva prima) e lo ricorda per la prossima volta.
    func spostaTesto(di ms: Int) {
        guard let brano = corrente else { return }
        scartoUtenteMs = ms == 0 ? 0 : max(-10_000, min(10_000, scartoUtenteMs + ms))
        let valore = scartoUtenteMs
        Task { await salvaScarto?(brano, valore) }
    }

    // MARK: Comandi

    /// La jam in cui si è, se si è in una.
    @ObservationIgnored weak var stanza: (any Stanza)? {
        // in una jam la coda la decide la stanza: i brani in arrivo per questa non servono più
        didSet { if stanza != nil { annullaRifornimento() } else { rifornisciSeServe() } }
    }
    /// Dove portare il brano appena caricato (in una jam si entra a brano già iniziato).
    @ObservationIgnored private var posizioneIniziale: Double?

    func suona(_ brano: Track, coda nuova: [Track] = []) {
        if let stanza { stanza.suonaSubito(brano); return }
        corrente = brano
        coda = nuova.isEmpty ? [brano] : nuova
        posto = nil
        ordineOriginale = nil
        accodati = []
        // una coda nuova: quelli in arrivo per la vecchia non servono più
        annullaRifornimento()
        automatici = []
        if casuale { mescola(true) }
        avvia(brano)
    }

    func alterna() {
        // in una jam si può far partire la coda della stanza anche senza un brano qui
        if let stanza {
            if suona { stanza.pausa() } else { stanza.suona(da: haBrano ? posizioneOra() : 0) }
            return
        }
        guard haBrano else { return }
        alternaQui()
    }

    /// Suona o ferma il motore di questo Mac, senza passare dalla stanza.
    private func alternaQui() {
        if perFinta {
            if fintoSuona { fintoBase = posizioneOra(); fintoSuona = false; orologio?.cancel() } else { ripartiPerFinta() }
            return
        }
        switch attivo {
        case .web:
            guard let motore else { if let corrente { avvia(corrente) }; return }
            switch motore.state {
            case .playing, .buffering, .adPlaying: motore.pause()
            case .ended, .idle, .failed, .blocked: if let corrente { avvia(corrente) }
            default: motore.play()
            }
        case .file:
            guard let motoreFile else { if let corrente { avvia(corrente) }; return }
            switch motoreFile.state {
            case .playing, .buffering: motoreFile.pause()
            case .ended, .idle, .failed: if let corrente { avvia(corrente) }
            default: motoreFile.play()
            }
        }
        raccontaOra()
    }

    func cerca(a secondi: Double) {
        if let stanza { stanza.vai(a: max(0, min(durata, secondi))); return }
        cercaQui(a: secondi)
    }

    private func cercaQui(a secondi: Double) {
        let dove = max(0, min(durata, secondi))
        if perFinta { fintoBase = dove; fintoPartenza = Date(); return }
        switch attivo {
        case .web: motore?.seek(to: dove)
        case .file: motoreFile?.seek(to: dove)
        }
        raccontaOra()
    }

    func avanti() {
        if let stanza { stanza.avanti(); return }
        guard let prossimo = vaiAlSuccessivo(daSolo: false) else {
            // in fondo alla coda con la riproduzione automatica: non si ricomincia da capo, se ne cercano di nuovi
            if riproduzioneAutomatica { aspettaAltri = true; rifornisciSubito() }
            return
        }
        corrente = prossimo
        avvia(prossimo)
    }

    func indietro() {
        if let stanza {
            if posizioneOra() > 3 { stanza.vai(a: 0) } else { stanza.indietro() }
            return
        }
        if posizioneOra() > 3 { cerca(a: 0); return }
        guard let corrente, let qui = posizione(di: corrente), !coda.isEmpty else { return }
        // al primo brano con la riproduzione automatica non si salta in fondo: si ricomincia questo
        if qui == 0, riproduzioneAutomatica { cerca(a: 0); return }
        let dove = (qui - 1 + coda.count) % coda.count
        posto = dove
        let prima = coda[dove]
        self.corrente = prima
        avvia(prima)
    }

    /// Un comando del sistema: tasti multimediali, Centro di Controllo, app del notch come Charland. Arriva dalla pagina
    /// del lettore web (il Mac vede suonare lei) o dal ponte dell'app (`RiproduzioneDiSistema`); se lo stesso comando
    /// arriva da tutte e due le strade insieme, conta una volta sola.
    func comandoDiSistema(_ comando: WebRemoteCommand, dallaPagina: Bool) {
        let adesso = Date()
        if let ultimo = ultimoComandoDiSistema, ultimo.comando == comando, ultimo.dallaPagina != dallaPagina,
           adesso.timeIntervalSince(ultimo.quando) < 0.5 { return }
        ultimoComandoDiSistema = (comando, dallaPagina, adesso)
        WebDeck.registro.notice("comando \(String(describing: comando), privacy: .public) \(dallaPagina ? "dalla pagina" : "dal ponte", privacy: .public), suona \(self.suona, privacy: .public)")
        switch comando {
        case .play: if !suona { alterna() }
        case .pause: if suona { alterna() }
        case .next: avanti()
        case .previous: indietro()
        case .seek(let secondi): cerca(a: secondi)
        case .skip(let secondi): cerca(a: posizioneOra() + secondi)
        }
    }

    @ObservationIgnored private var ultimoComandoDiSistema: (comando: WebRemoteCommand, dallaPagina: Bool, quando: Date)?

    func alternaPreferito() {
        guard let chiave = corrente?.key else { return }
        if preferiti.contains(chiave) { preferiti.remove(chiave) } else { preferiti.insert(chiave) }
    }

    /// Porta al motore le regolazioni del suono cambiate adesso.
    func aggiornaRegolazioni() {
        if let regolazioni { motore?.settings = regolazioni() }
        if let regolazioniFile { motoreFile?.settings = regolazioniFile() }
    }

    private func applicaVolume() {
        motore?.volume = volume
        // nelle prove col motore vero non deve uscire niente
        motoreFile?.volume = inSilenzio ? 0 : Float(volume)
    }

    // MARK: Jam

    /// Suona quello che dice la stanza: il brano, la sua coda, dove dovrebbe essere adesso e se suona.
    /// Sotto il secondo e mezzo di scarto non si tocca niente (un salto si sente più dello scarto); sopra si salta.
    /// `automatici`: i brani della coda messi dalla riproduzione automatica della stanza (il pannello li titola a parte).
    func allinea(brano: Track?, coda nuova: [Track], automatici nuoviAutomatici: Set<String> = [], posizione attesa: Double, suona deve: Bool) {
        coda = nuova
        posto = nil
        if automatici != nuoviAutomatici { automatici = nuoviAutomatici }
        guard let brano else {
            if suona { alternaQui() }
            return
        }
        if brano.key != corrente?.key {
            corrente = brano
            posizioneIniziale = attesa > 1 ? attesa : nil
            avvia(brano)
            if !deve { Task { [weak self] in try? await Task.sleep(for: .seconds(2)); self?.fermaSeSuona() } }
            return
        }
        guard !inCaricamento else { return }
        if deve, abs(posizioneOra() - attesa) > 1.5 { cercaQui(a: attesa) }
        if deve != suona { alternaQui() }
    }

    /// Solo la coda della stanza, cambiata da qui (togliere, spostare): niente tocca il brano in corso né il tempo. Serve
    /// subito, nello stesso giro: chi trascina una riga rilegge `prossimi` appena dopo averla spostata.
    func cambiaCodaDellaStanza(_ nuova: [Track], automatici nuoviAutomatici: Set<String>) {
        coda = nuova
        posto = nil
        if automatici != nuoviAutomatici { automatici = nuoviAutomatici }
    }

    private func fermaSeSuona() {
        if suona, !inCaricamento { alternaQui() }
    }

    /// Appena un motore ha caricato il brano: se c'era un punto da cui partire (una jam), ci si va.
    private func applicaPosizioneIniziale() {
        guard let dove = posizioneIniziale else { return }
        posizioneIniziale = nil
        cercaQui(a: dove)
    }

    // MARK: Coda

    /// Dove sta nella coda il brano in corso. La stessa canzone può esserci due volte (capita nelle playlist importate):
    /// cercandola, si trovava sempre la prima, e arrivati alla seconda il lettore ripeteva il pezzo di mezzo all'infinito.
    @ObservationIgnored private var posto: Int?

    private func posizione(di brano: Track) -> Int? {
        if let posto, coda.indices.contains(posto), coda[posto] == brano { return posto }
        return coda.firstIndex(of: brano)
    }

    /// I brani che vengono dopo quello in corso.
    var prossimi: [Track] {
        guard let corrente, let qui = posizione(di: corrente) else { return coda }
        return Array(coda.dropFirst(qui + 1))
    }

    /// Mette un brano subito dopo quello in corso.
    func riproduciDopo(_ brano: Track) {
        if let stanza { stanza.aggiungi(brano, subito: true); return }
        guard let corrente, let qui = posizione(di: corrente) else { suona(brano); return }
        coda.insert(brano, at: qui + 1)
        preparaSuccessivo()
    }

    /// Mette un brano in coda: subito dopo quello in corso, ma dietro a quelli già messi in coda così, che quindi escono
    /// nell'ordine in cui li si è aggiunti (prima andava in fondo, dopo tutta la lista e i brani arrivati da soli).
    func accoda(_ brano: Track) {
        if let stanza { stanza.aggiungi(brano, subito: false); return }
        guard let corrente else { suona(brano); return }
        guard let qui = posizione(di: corrente) else { coda.append(brano); return }
        var posto = qui + 1
        while posto < coda.count, accodati.contains(coda[posto].key) { posto += 1 }
        coda.insert(brano, at: posto)
        accodati.insert(brano.key)
        // è il prossimo: il motore non deve tenersi pronto quello di prima
        if posto == qui + 1 { preparaSuccessivo() }
    }

    /// La radio di un brano è arrivata mentre il brano suona già: quello che viene dopo diventa la radio, al posto dei
    /// brani arrivati da soli. Restano davanti quelli messi in coda a mano. Se nel frattempo è partito altro, o si è in
    /// una jam, non si tocca niente.
    func continuaCon(_ brani: [Track], dopo seme: Track) {
        guard !brani.isEmpty, stanza == nil, let corrente, corrente.key == seme.key, let qui = posizione(di: corrente) else { return }
        // il rifornimento partito col brano arriverebbe dopo e si metterebbe in mezzo alla radio
        annullaRifornimento()
        let fatti = Array(coda.prefix(qui + 1)) + coda.dropFirst(qui + 1).filter { accodati.contains($0.key) }
        automatici = []
        if casuale {
            ordineOriginale = fatti + brani
            coda = fatti + brani.shuffled()
        } else {
            coda = fatti + brani
        }
        preparaSuccessivo()
    }

    /// Toglie dalla coda un brano che deve ancora suonare (`posto` conta dai prossimi).
    func togliDaiProssimi(_ posto: Int) {
        // in una jam la coda è della stanza: cambiata qui, al secondo dopo la stanza la rimetterebbe com'era
        if let stanza { stanza.togliProssimo(posto); return }
        guard let corrente, let qui = posizione(di: corrente), coda.indices.contains(qui + 1 + posto) else { return }
        let tolto = coda.remove(at: qui + 1 + posto)
        scartati.insert(SongIdentity.key(tolto))
        if posto == 0 {
            // il motore non deve tenersi pronto il brano appena tolto, nemmeno per il tempo di cercare quello nuovo
            motore?.prepareNext(nil)
            motoreFile?.prepareNext(nil)
            preparaSuccessivo()
        }
    }

    /// Sposta un brano fra i prossimi.
    func spostaNeiProssimi(da: Int, a: Int) {
        if let stanza { stanza.spostaProssimo(da: da, a: a); return }
        guard let corrente, let qui = posizione(di: corrente) else { return }
        let inizio = qui + 1
        guard coda.indices.contains(inizio + da), inizio + a <= coda.count else { return }
        let brano = coda.remove(at: inizio + da)
        coda.insert(brano, at: min(coda.count, inizio + a))
        if da == 0 || a == 0 { preparaSuccessivo() }
    }

    /// Toglie tutto quello che deve ancora suonare.
    func svuotaProssimi() {
        if let stanza { stanza.svuotaProssimi(); return }
        guard let corrente, let qui = posizione(di: corrente) else { return }
        scartati.formUnion(coda.dropFirst(qui + 1).map(SongIdentity.key))
        coda = Array(coda.prefix(qui + 1))
        motore?.prepareNext(nil)
        motoreFile?.prepareNext(nil)
    }

    /// Salta a un brano che è già in coda.
    func salta(a brano: Track) {
        if let stanza { stanza.salta(a: brano); return }
        // con la stessa canzone due volte, quella scelta fra i prossimi è la copia dopo il brano in corso
        let qui = corrente.flatMap { posizione(di: $0) }
        guard let dove = qui.flatMap({ q in coda.indices.dropFirst(q + 1).first { coda[$0] == brano } }) ?? coda.firstIndex(of: brano) else { return }
        posto = dove
        corrente = brano
        avvia(brano)
    }

    // MARK: Dentro

    /// Il brano che viene dopo, secondo ripetizione e coda. `daSolo` è vero quando il brano è finito per conto suo.
    private func successivo(daSolo: Bool) -> Track? {
        postoSuccessivo(daSolo: daSolo).map { coda[$0] }
    }

    /// Dove sta nella coda il brano che viene dopo (vedi `successivo`).
    private func postoSuccessivo(daSolo: Bool) -> Int? {
        guard let corrente, let qui = posizione(di: corrente) else { return nil }
        if daSolo, ripeti == .uno { return qui }
        if qui + 1 < coda.count { return qui + 1 }
        if ripeti == .tutto { return coda.isEmpty ? nil : 0 }
        // in fondo con la riproduzione automatica non si ricomincia mai: si cercano brani nuovi (`rifornisciSeServe`)
        if riproduzioneAutomatica { return nil }
        // senza: da capo solo se l'ha chiesto la persona premendo avanti
        return !daSolo && !coda.isEmpty ? 0 : nil
    }

    /// Passa al brano dopo nella coda, segnando dove sta: torna il brano, o nil se non ce n'è.
    private func vaiAlSuccessivo(daSolo: Bool) -> Track? {
        guard let dopo = postoSuccessivo(daSolo: daSolo) else { return nil }
        posto = dopo
        return coda[dopo]
    }

    /// Vero se in fondo alla coda si va avanti con brani nuovi: acceso, non in una jam (la stanza decide), senza
    /// ripetizione, e con chi li trova.
    private var riproduzioneAutomatica: Bool { continua && stanza == nil && ripeti == .no && trovaAltri != nil }

    /// Un brano è partito: si segna come sentito, lo si dice alla cronologia e si guarda se la coda sta finendo.
    private func inizia(_ brano: Track) {
        // partito: non è più fra quelli in attesa davanti agli altri
        accodati.remove(brano.key)
        suonati.insert(SongIdentity.key(brano))
        artistiRecenti.append(SongIdentity.artistKey(brano))
        if artistiRecenti.count > 12 { artistiRecenti.removeFirst(artistiRecenti.count - 12) }
        // conta come ascoltato solo dopo una trentina di secondi: i brani saltati non entrano nella cronologia
        ascolto?.cancel()
        ascolto = Task { [weak self] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.corrente?.key == brano.key else { return }
                if self.posizioneOra() >= min(30, max(10, self.durata * 0.5)) {
                    self.haSuonato?(brano)
                    return
                }
            }
        }
        rifornisciSeServe()
    }

    /// Quanti brani restano dopo quello in corso.
    private var restanti: Int {
        guard let corrente, let qui = posizione(di: corrente) else { return 0 }
        return coda.count - qui - 1
    }

    /// Con meno di quattro brani davanti si chiedono i prossimi, così sono già lì (e preparati) prima che serva.
    private func rifornisciSeServe() {
        guard riproduzioneAutomatica, rifornimento == nil, restanti < 4 else { return }
        rifornisciSubito()
    }

    private func rifornisciSubito() {
        guard rifornimento == nil, riproduzioneAutomatica, let trovaAltri, let corrente else { return }
        // si continua da dove finisce la coda, così la radio si sposta piano piano invece di restare vicina al primo brano
        let seme = coda.last ?? corrente
        let evitare = suonati.union(coda.map(SongIdentity.key)).union(scartati).union(giaAscoltate?() ?? [])
        // gli artisti appena sentiti e quelli già in coda in fondo: non si ricomincia con lo stesso
        let recenti = Set(artistiRecenti.suffix(6)).union(coda.suffix(2).map(SongIdentity.artistKey))
        tokenRifornimento += 1
        let mio = tokenRifornimento
        rifornimento = Task { [weak self] in
            let nuovi = await trovaAltri(seme, evitare, recenti, 10)
            guard let self, !Task.isCancelled, mio == self.tokenRifornimento else { return }
            self.rifornimento = nil
            self.aggiungiAutomatici(nuovi)
        }
        // se il catalogo non risponde non si aspetta per sempre: dopo 25 secondi quel rifornimento si lascia, e al brano
        // dopo (o a un nuovo «avanti») si riprova
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard let self, mio == self.tokenRifornimento, self.rifornimento != nil else { return }
            self.annullaRifornimento(rimettiInAttesa: true)
        }
    }

    /// Lascia il rifornimento in corso: la risposta che arrivasse dopo non si usa. Se si aspettava per andare avanti,
    /// ci si ferma com'è a fine coda.
    private func annullaRifornimento(rimettiInAttesa: Bool = false) {
        tokenRifornimento += 1
        rifornimento?.cancel()
        rifornimento = nil
        let aspettava = aspettaAltri
        aspettaAltri = false
        if rimettiInAttesa, aspettava { raccontaOra() }
    }

    /// I brani nuovi arrivati: in coda, senza mai una canzone già sentita, già in coda o tolta a mano. Se il brano era
    /// finito mentre si aspettava, si passa al primo.
    private func aggiungiAutomatici(_ nuovi: [Track]) {
        // nel frattempo può essere cambiato tutto (jam, ripetizione, interruttore): allora non si aggiunge niente
        guard riproduzioneAutomatica else { aspettaAltri = false; return }
        var viste = suonati.union(coda.map(SongIdentity.key)).union(scartati)
        let veri = nuovi.filter { viste.insert(SongIdentity.key($0)).inserted }
        let aspettava = aspettaAltri
        aspettaAltri = false
        guard !veri.isEmpty else {
            if aspettava { raccontaOra() }
            return
        }
        coda.append(contentsOf: veri)
        ordineOriginale?.append(contentsOf: veri)
        automatici.formUnion(veri.map(\.key))
        preparaSuccessivo()
        if aspettava, let prossimo = vaiAlSuccessivo(daSolo: true) {
            corrente = prossimo
            avvia(prossimo)
        }
    }

    /// Un brano consigliato che non si riesce a suonare non ferma la musica: si toglie e si passa al prossimo.
    private func scartaAutomatico(_ brano: Track) {
        let prossimo = successivo(daSolo: true)
        coda.removeAll { $0 == brano }
        ordineOriginale?.removeAll { $0 == brano }
        automatici.remove(brano.key)
        if let prossimo, prossimo != brano {
            corrente = prossimo
            avvia(prossimo)
        } else if let ultimo = coda.last {
            // era l'ultimo: se ne chiedono altri, e si riparte dal primo che arriva
            corrente = ultimo
            aspettaAltri = true
            rifornisciSubito()
        }
    }

    /// Mescola quello che deve ancora suonare; tornando indietro rimette l'ordine di prima.
    private func mescola(_ acceso: Bool) {
        guard let corrente, let qui = posizione(di: corrente) else { return }
        if acceso {
            ordineOriginale = coda
            coda = Array(coda.prefix(qui + 1)) + coda.dropFirst(qui + 1).shuffled()
        } else if let originale = ordineOriginale {
            coda = originale
            ordineOriginale = nil
        }
        preparaSuccessivo()
    }

    private func avvia(_ brano: Track) {
        // chi ha scelto un brano con le sue mani non deve vedersi passare avanti dai brani che arrivano dopo
        aspettaAltri = false
        inizia(brano)
        avviso = nil
        soloAnteprima = false
        versioneAlternativa = false
        videoCorrente = nil
        sorgenteCorrente = nil
        cercaTesto(brano)
        if perFinta {
            fintoDurata = brano.duration ?? 0
            fintoBase = 0
            ripartiPerFinta()
            return
        }
        richiesta?.cancel()
        inCaricamento = true
        richiesta = Task { [weak self] in
            guard let self else { return }
            let risolutore = self.accendi()
            await self.sorgentiPronte?.value
            let risposta = await risolutore.resolve(brano)
            guard !Task.isCancelled, self.corrente?.key == brano.key else { return }
            guard let trovato = risposta.playable else {
                self.inCaricamento = false
                if self.automatici.contains(brano.key) || self.saltaSeIntrovabile?(brano) == true, self.stanza == nil {
                    self.scartaAutomatico(brano)
                    return
                }
                self.avviso = Self.nonTrovato
                self.raccontaOra()
                return
            }
            // la sorgente dice già quanto dura il suo audio: se è un'altra edizione, il testo si cambia subito
            if let ms = trovato.durationMs { self.controllaDurataTesto(brano, vera: Double(ms) / 1000) }
            self.sorgenteCorrente = risposta.sourceName
            self.soloAnteprima = risposta.isPreview
            self.testoSenzaTempiSeAnteprima()
            // sul sito: quale video suona, e se è una versione scelta (allora la barra offre di cambiarla)
            if trovato.sourceID == YouTubeMusicSource.sourceID, let web = self.sorgenteWeb {
                self.videoCorrente = web.reference(for: trovato)
                let scelta = await web.isAlternate(brano)
                guard !Task.isCancelled, self.corrente?.key == brano.key else { return }
                self.versioneAlternativa = scelta
            }
            if trovato.sourceID == YouTubeMusicSource.sourceID {
                await self.suonaSulWeb(brano, trovato)
            } else {
                self.suonaFile(brano, trovato)
            }
        }
    }

    /// Cosa il sistema deve leggere di cosa suona, scritto anche nelle pagine del lettore web (`WebNowPlaying`).
    func raccontaAlWeb(_ meta: WebNowPlaying?) {
        motore?.setNowPlaying(meta)
    }

    /// Il brano va sul lettore web: si ferma il motore dei file, se suonava.
    private func suonaSulWeb(_ brano: Track, _ trovato: Playable) async {
        guard let motore, let voce = WebItem(id: brano.key, playable: trovato, albumID: Self.album(brano)) else {
            inCaricamento = false
            avviso = "Can't find this song"
            return
        }
        if attivo == .file { motoreFile?.stop() }
        attivo = .web
        await motore.load(voce, autoplay: true)
        guard corrente?.key == brano.key else { return }
        inCaricamento = false
        applicaPosizioneIniziale()
        controllaDurataTesto(brano)
        if case .blocked(let motivo) = motore.state {
            avviso = motivo.needsSignIn ? "This song needs a YouTube sign-in" : "This song can't be played here"
        } else if case .failed = motore.state {
            avviso = "Can't start this song"
        } else if soloAnteprima {
            avviso = "Preview only"
        }
        raccontaOra()
    }

    /// Il brano va sul motore dei file: si ferma il lettore web, se suonava.
    private func suonaFile(_ brano: Track, _ trovato: Playable) {
        let motoreFile = accendiFile()
        if attivo == .web { motore?.stop() }
        attivo = .file
        motoreFile.load(Self.voceFile(brano, trovato), autoplay: true)
        inCaricamento = false
        if soloAnteprima { avviso = "Preview only" }
        raccontaOra()
        Task { [weak self] in
            // il motore dei file dice la durata vera quando ha aperto il file
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, self.corrente?.key == brano.key else { return }
            self.applicaPosizioneIniziale()
            if case .failed = motoreFile.state { self.avviso = "Can't start this song" }
            self.controllaDurataTesto(brano)
        }
    }

    private static func album(_ brano: Track) -> String? { brano.album?.id ?? brano.album?.title }

    private static func voceFile(_ brano: Track, _ trovato: Playable) -> EngineItem {
        EngineItem(id: brano.key, url: trovato.url, headers: trovato.headers,
                   durationHint: trovato.durationMs.map { Double($0) / 1000 } ?? brano.duration,
                   loudnessLUFS: trovato.loudnessLUFS, albumID: album(brano), isPreview: trovato.isPreview)
    }

    /// Accende la prima volta il lettore web e chi chiede alle sorgenti: il lettore web è la prima sorgente, perché ha
    /// il catalogo più largo; poi quelle aperte, per ultima l'anteprima.
    private func accendi() -> SourceResolver {
        if let risolutore { return risolutore }
        let nuovo = WebEngine(settings: regolazioni?() ?? WebEngine.Settings(), deck: WebDeck.Configuration(silent: inSilenzio))
        nuovo.volume = volume
        nuovo.onNeedsNext = { [weak self] in self?.preparaSuccessivo() }
        nuovo.onRemoteCommand = { [weak self] comando in self?.comandoDiSistema(comando, dallaPagina: true) }
        nuovo.onTransition = { [weak self] _, nuova in self?.segui(nuova.id) }
        nuovo.onItemEnded = { [weak self] finito in self?.finito(finito.id) }
        nuovo.onStateChange = { [weak self] stato in self?.statoWebCambiato(stato) }
        nuovo.onPrepareFailed = { [weak self] rifiutato, _ in
            // il brano dopo non si può suonare: lo si toglie e si prepara quello dopo ancora
            guard let self else { return }
            self.coda.removeAll { $0.key == rifiutato.id && $0 != self.corrente }
            self.preparaSuccessivo()
        }
        let web = YouTubeMusicSource(transport: nuovo, cacheDirectory: cartella)
        sorgenteWeb = web
        // i brani caricati su Wavo (`wv:`): li suona solo questa, dal server dell'app, qualunque sia l'ordine scelto
        let wavo = HostedSource(server: Server.indirizzo, displayName: Marchio.nome)
        var sorgenti: [any PlaybackSource] = [wavo, web] + sorgentiAperte
        #if DEBUG
        // per provare il motore dei file: senza il lettore web rispondono solo le sorgenti aperte
        if ProcessInfo.processInfo.environment["SENZA_WEB"] == "1" { sorgenti = [wavo] + sorgentiAperte }
        #endif
        // il lettore web la prima volta deve aprire il sito: ha più tempo delle altre prima che si passi oltre
        let creato = SourceResolver(sources: sorgenti, cacheDirectory: cartella, timeouts: [YouTubeMusicSource.sourceID: 15])
        // l'ordine e le sorgenti spente scelti nelle impostazioni. Le anteprime di trenta secondi sono spente di serie
        // (carpa, 28 nov): chi le vuole le riaccende. Chi aveva già delle scelte salvate le trova spente una volta sola.
        var scelte = UserDefaults.standard.data(forKey: Self.chiaveSorgenti)
            .flatMap { try? JSONDecoder().decode(SourceResolver.Settings.self, from: $0) } ?? SourceResolver.Settings()
        if !UserDefaults.standard.bool(forKey: Self.chiaveAnteprimeSpente) {
            scelte.disabled.insert("preview")  // l'id di PreviewSource
            UserDefaults.standard.set(true, forKey: Self.chiaveAnteprimeSpente)
            if let dati = try? JSONEncoder().encode(scelte) { UserDefaults.standard.set(dati, forKey: Self.chiaveSorgenti) }
        }
        let applicate = scelte
        sorgentiPronte = Task { await creato.apply(applicate) }
        motore = nuovo
        risolutore = creato
        // il sito si apre subito, così il primo brano non aspetta
        if !perFinta { Task { await nuovo.warmUp() } }
        return creato
    }

    #if DEBUG
    /// Per le prove: come sta ogni piastra del lettore web e su che pagina è.
    var statoWeb: String {
        guard let motore else { return "lettore web spento" }
        return motore.decks.map { "\($0.state) @ \($0.webView.url?.host ?? "-")\($0.webView.isLoading ? " (carica)" : "")" }
            .joined(separator: " | ")
    }

    /// Per le prove: cosa risponde il sito per un brano, riga per riga, e cosa ne dice il confronto.
    func diagnosi(_ brano: Track) async -> [String] {
        _ = accendi()
        // il sito si apre prima di chiedergli qualcosa, come fa l'app all'avvio
        await motore?.warmUp()
        guard let web = sorgenteWeb else { return ["nessuna sorgente web"] }
        let domanda = YouTubeMusicSource.query(for: brano)
        var fuori = ["domanda: \(domanda)", "cercato: \(brano.title) | \(brano.artistLine) | \(brano.album?.title ?? "") | \(brano.durationMs ?? 0) ms"]
        do {
            let righe = try await web.search(domanda, limit: 10)
            if righe.isEmpty { fuori.append("il sito non ha dato nessuna riga") }
            let voluto = TrackMatcher.Candidate(brano)
            for riga in righe {
                let candidato = TrackMatcher.Candidate(riga)
                fuori.append("\(TrackMatcher.verdict(voluto, candidato)) \(String(format: "%.2f", TrackMatcher.score(voluto, candidato))) | \(riga.title) | \(riga.artistLine) | \(riga.album?.title ?? "") | \(riga.durationMs ?? 0) ms")
            }
        } catch {
            fuori.append("errore: \(error)")
        }
        // la stessa ricerca senza filtro e con ogni tipo di video, per vedere dove sta quello che manca
        if let motore {
            for testo in [brano.title, domanda] {
                for filtro in [nil, YouTubeMusicSource.songsParamsForProofs] as [String?] {
                    fuori.append("-- \(testo) | filtro \(filtro == nil ? "nessuno" : "brani")")
                    guard let dati = try? await motore.searchJSON(query: testo, params: filtro) else { fuori.append("nessuna risposta"); continue }
                    for riga in WebSearchParser.songs(from: dati, keeping: nil) {
                        fuori.append("\(riga.kind ?? "?") | \(riga.title) | \(riga.artistLine) | \(riga.album?.title ?? "") | \(riga.durationMs ?? 0) ms")
                    }
                }
            }
        }
        return fuori
    }
    #endif

    /// Accende il lettore web prima che serva (all'avvio dell'app): il primo brano parte prima.
    func preparaMotore() {
        guard !perFinta else { return }
        _ = accendi()
    }

    // MARK: Altre versioni

    /// Vero se del brano in corso suona solo l'anteprima, e quindi si può cercare un'altra versione sul sito (non in una
    /// jam: lì suona quello che decide la stanza).
    /// Suona solo l'anteprima, o (con le anteprime spente) il brano non si trova: si può cercare un'altra versione.
    /// Anche quando suona una versione scelta: la scelta si può sempre cambiare.
    var puoCercareVersioni: Bool { (soloAnteprima || avviso == Self.nonTrovato || versioneAlternativa) && corrente != nil && stanza == nil }
    static let nonTrovato = "Can't find this song"

    /// Le altre versioni del brano in corso che ha il sito, anche caricate da altri; nullo se il sito non risponde.
    func cercaVersioni() async -> [WebVersion]? {
        guard let brano = corrente else { return nil }
        #if DEBUG
        if Prova.valore("PROVA_VERSIONI") != nil { return Self.versioniDiProva }
        #endif
        _ = accendi()
        guard let web = sorgenteWeb else { return nil }
        return try? await web.versions(of: brano)
    }

    /// Suona quella versione al posto dell'anteprima e la ricorda per questo brano: le volte dopo parte da sola.
    func suonaVersione(_ versione: WebVersion) {
        guard let brano = corrente, let web = sorgenteWeb else { return }
        Task { [weak self] in
            await web.choose(versione, for: brano)
            // quello che le sorgenti avevano risposto per questo brano non vale più
            await self?.risolutore?.forget(brano)
            guard let self, self.corrente?.key == brano.key else { return }
            self.avvia(brano)
            // se quel video non parte (bloccato, tolto) la scelta non resta per mesi: dopo un po' si dimentica, e la volta
            // dopo il brano si cerca come prima
            try? await Task.sleep(for: .seconds(15))
            guard self.corrente?.key == brano.key, let perche = self.avviso, perche != "Preview only" else { return }
            await web.forget(brano)
            await self.risolutore?.forget(brano)
        }
    }

    #if DEBUG
    /// Per le catture: il brano in corso suona solo l'anteprima.
    func provaAnteprima() {
        soloAnteprima = true
        avviso = "Preview only"
    }

    private static let versioniDiProva = [
        WebVersion(videoID: "AAAAAAAAAAA", title: "Gxldchainnn", artistLine: "Radical", durationMs: 132_000, isOfficial: false),
        WebVersion(videoID: "BBBBBBBBBBB", title: "YOUNG RADICAL - GXLDCHAINNN [INSTRUMENTAL]", artistLine: "prometazina", isOfficial: false),
        WebVersion(videoID: "CCCCCCCCCCC", title: "Radical - Gxldchainnn {slowed + reverb}", artistLine: "Frank", isOfficial: false),
    ]
    #endif

    // MARK: Sorgenti, per le impostazioni

    private static let chiaveSorgenti = "sorgenti"
    private static let chiaveAnteprimeSpente = "anteprimeSpenteDiSerie"

    /// Le sorgenti nell'ordine in cui si chiedono, con quelle spente.
    func elencoSorgenti() async -> [SourceResolver.SourceInfo] {
        let risolutore = accendi()
        await sorgentiPronte?.value
        return await risolutore.list()
    }

    // prima le scelte salvate, poi il cambio: se no si salverebbe sopra di loro l'elenco di serie
    func accendi(sorgente id: String, _ accesa: Bool) async {
        let risolutore = accendi()
        await sorgentiPronte?.value
        await risolutore.setEnabled(accesa, id: id)
        await ricordaSorgenti(risolutore)
    }

    func ordina(sorgenti ids: [String]) async {
        let risolutore = accendi()
        await sorgentiPronte?.value
        await risolutore.setOrder(ids)
        await ricordaSorgenti(risolutore)
    }

    private func ricordaSorgenti(_ risolutore: SourceResolver) async {
        if let dati = try? JSONEncoder().encode(await risolutore.settings) {
            UserDefaults.standard.set(dati, forKey: Self.chiaveSorgenti)
        }
    }

    /// L'account del lettore web (per entrare e uscire da YouTube).
    var accountWeb: WebAccount {
        _ = accendi()
        return motore!.account
    }

    /// Il motore web, per chiedere al sito la libreria di chi ha fatto l'accesso (importazione).
    var motoreWeb: WebEngine {
        _ = accendi()
        return motore!
    }

    private func accendiFile() -> AudioEngine {
        if let motoreFile { return motoreFile }
        let nuovo = AudioEngine(settings: regolazioniFile?() ?? AudioSettings())
        nuovo.volume = inSilenzio ? 0 : Float(volume)
        nuovo.onNeedsNext = { [weak self] _ in self?.preparaSuccessivo() }
        nuovo.onTransition = { [weak self] _, nuova in self?.segui(nuova.id) }
        nuovo.onItemEnded = { [weak self] finito in self?.finito(finito.id) }
        nuovo.onStateChange = { [weak self] stato in
            #if os(iOS)
            // su iPhone la sessione audio è una sola, quella del lettore web: senza, i file (Audius, Archive, anteprime)
            // tacciono in secondo piano e con il tasto del silenzio
            switch stato {
            case .loading, .playing, .buffering: WebKeepAlive.shared.start(.file)
            default: WebKeepAlive.shared.stopSoon(.file)
            }
            #endif
            self?.motoreCambiato(.file)
        }
        // un brano che non parte o si rompe a metà: si dice perché, la sorgente lo riprova la prossima volta, e la
        // musica va avanti col brano dopo
        nuovo.onFailed = { [weak self] voce, _ in
            guard let self, let voce, let brano = self.corrente, brano.key == voce.id else { return }
            self.avviso = "Can't play this song"
            if let risolutore = self.risolutore { Task { await risolutore.forget(brano) } }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, self.corrente?.key == brano.key, self.stanza == nil else { return }
                self.finito(brano.key)
            }
        }
        motoreFile = nuovo
        return nuovo
    }

    /// Un motore è passato da solo al brano preparato: l'interfaccia lo segue.
    private func segui(_ chiave: String) {
        // il motore è passato al brano preparato, cioè a quello dopo: con la stessa canzone due volte in coda è quella
        // giusta, non la prima che si trova
        let dopo = postoSuccessivo(daSolo: true).flatMap { coda[$0].key == chiave ? $0 : nil }
            ?? coda.firstIndex(where: { $0.key == chiave })
        guard let dopo, coda[dopo] != corrente else { return }
        let brano = coda[dopo]
        posto = dopo
        corrente = brano
        avviso = nil
        aspettaAltri = false
        inizia(brano)
        cercaTesto(brano)
        raccontaOra()
        // la durata del brano nuovo arriva poco dopo il passaggio
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.controllaDurataTesto(brano)
        }
    }

    /// Un brano è finito e il motore non aveva niente di pronto: si va avanti a mano, o ci si ferma in fondo alla coda.
    private func finito(_ chiave: String) {
        // in una jam il brano dopo lo decide la stanza: arriva con `allinea`
        guard corrente?.key == chiave, stanza == nil else { return }
        if let prossimo = vaiAlSuccessivo(daSolo: true) {
            corrente = prossimo
            avvia(prossimo)
        } else if riproduzioneAutomatica {
            // fine della coda: ne arrivano di nuovi, e si riparte da quelli
            aspettaAltri = true
            rifornisciSubito()
        } else {
            raccontaOra()
        }
    }

    /// Cerca in anticipo il brano dopo e lo passa al motore che suona, così il cambio è senza attese (o in dissolvenza).
    /// Se il brano dopo sta sull'altro motore non si prepara niente: si passa di motore quando questo finisce.
    private func preparaSuccessivo() {
        // in una jam niente brano preparato: il motore non deve passare avanti prima della stanza
        guard !perFinta, stanza == nil, let risolutore else { return }
        guard let prossimo = successivo(daSolo: true), prossimo != corrente else {
            motore?.prepareNext(nil)
            motoreFile?.prepareNext(nil)
            return
        }
        let pronte = sorgentiPronte
        Task { [weak self] in
            await pronte?.value
            let risposta = await risolutore.resolve(prossimo)
            guard let self, self.successivo(daSolo: true) == prossimo else { return }
            let trovato = risposta.playable
            let sulWeb = trovato?.sourceID == YouTubeMusicSource.sourceID
            switch self.attivo {
            case .web:
                self.motore?.prepareNext(sulWeb ? trovato.flatMap { WebItem(id: prossimo.key, playable: $0, albumID: Self.album(prossimo)) } : nil)
            case .file:
                self.motoreFile?.prepareNext(!sulWeb ? trovato.map { Self.voceFile(prossimo, $0) } : nil)
            }
        }
    }

    private func raccontaOra() {
        let ora = suona && !inCaricamento
        ultimoRaccontato = ora
        racconta?(corrente, posizioneOra(), durata, ora)
    }

    /// L'ultimo «suona» detto a chi ascolta (sistema, Charland, Discord, amici, equalizzatore del lettore web).
    @ObservationIgnored private var ultimoRaccontato = false

    /// Un motore che parte, si ferma o finisce da solo: lo sa anche il sistema, ma solo se è cambiato davvero (come
    /// `MotoreCambiato` su Windows). Prima, dopo «riprendi» col lettore web, il Mac e Charland restavano a «in pausa»,
    /// Discord e gli amici pure, e l'equalizzatore del lettore web dopo una pausa lunga non si riaccendeva.
    private func motoreCambiato(_ quale: Quale) {
        guard !perFinta, attivo == quale, !inCaricamento else { return }
        if (suona && !inCaricamento) != ultimoRaccontato { raccontaOra() }
    }

    private func statoWebCambiato(_ stato: WebDeckState) {
        motoreCambiato(.web)
        // il lettore web che si rompe a metà brano (la pagina va in errore, chiede l'accesso o il controllo anti-robot):
        // prima la musica si fermava senza un avviso e senza andare avanti. Il caricamento lo controlla `avvia` da sé
        guard !perFinta, attivo == .web, !inCaricamento, stanza == nil, let brano = corrente else { return }
        switch stato {
        case .failed:
            // come il motore dei file: si dice perché, la sorgente lo riprova la prossima volta, e si va avanti
            avviso = "Can't play this song"
            if let risolutore { Task { await risolutore.forget(brano) } }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, self.corrente?.key == brano.key, self.stanza == nil, case .failed = self.motore?.state else { return }
                self.finito(brano.key)
            }
        case .blocked(let motivo) where motivo.kind != .idleCheck:
            // un muro che vale per tutti i brani (accesso, anti-robot): andare avanti li salterebbe tutti
            avviso = motivo.needsSignIn ? "This song needs a YouTube sign-in" : "This song can't be played here"
        default:
            break
        }
    }

    /// Il testo arriva dopo: intanto la vista è vuota, e se nel frattempo il brano è cambiato la risposta si butta.
    /// `durata` è quella dell'audio vero; senza, vale quella del catalogo.
    private func cercaTesto(_ brano: Track, durata: Double? = nil) {
        richiestaTesto?.cancel()
        durataTesto = durata
        if durata == nil {
            righe = []
            testoSemplice = nil
            paroleVere = false
            scartoUtenteMs = 0
            ritardo = ritardoUscita?() ?? 0
        }
        guard let caricaTesto else { return }
        richiestaTesto = Task { [weak self] in
            if durata == nil, let leggi = self?.leggiScarto {
                let ms = await leggi(brano)
                if self?.corrente?.key == brano.key { self?.scartoUtenteMs = ms }
            }
            let esito = await caricaTesto(brano, durata)
            guard let self, !Task.isCancelled, self.corrente?.key == brano.key else { return }
            // con la durata vera si cambia testo solo se ne arriva uno: meglio quello di prima che niente
            if durata != nil, esito.righe.isEmpty, !self.righe.isEmpty { return }
            self.righe = esito.righe
            self.testoSemplice = esito.semplice
            self.paroleVere = esito.paroleVere
            self.testoSenzaTempiSeAnteprima()
            self.senzaTesto = self.righe.isEmpty && self.testoSemplice == nil
        }
    }

    /// Un'anteprima è un pezzo di trenta secondi preso chissà dove nel brano: i tempi del testo non valgono.
    /// Il testo resta, da leggere, senza righe che si accendono.
    private func testoSenzaTempiSeAnteprima() {
        guard soloAnteprima, !righe.isEmpty else { return }
        testoSemplice = righe.map { $0.parole.map(\.testo).joined(separator: " ") }.joined(separator: "\n")
        righe = []
    }

    /// Quando l'audio che suona è una versione più lunga o più corta di quella del catalogo, il testo scelto può avere
    /// i tempi di un'altra edizione: lo si richiede con la durata vera. Sotto il secondo e mezzo è la stessa versione.
    /// `vera` è la durata detta dalla sorgente (appena trovato il brano); senza, quella del motore (a brano caricato).
    private func controllaDurataTesto(_ brano: Track, vera detta: Double? = nil) {
        // un'anteprima dura sempre trenta secondi: non dice niente sull'edizione del brano
        guard corrente?.key == brano.key, !soloAnteprima else { return }
        let vera = detta ?? durataDelMotore
        let attuale = durataTesto ?? brano.duration
        guard vera > 0, let attuale, abs(vera - attuale) > 1.5 else { return }
        cercaTesto(brano, durata: vera)
    }

    private func ripartiPerFinta() {
        fintoSuona = true
        fintoPartenza = Date()
        orologio?.cancel()
        orologio = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.fintoSuona else { return }
                if self.fintoDurata > 0, self.posizioneOra() >= self.fintoDurata { self.avanti(); return }
            }
        }
    }
}
