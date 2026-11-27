import Foundation
import PlayerModels
import PlayerWeb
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
    var volume: Double = 1 { didSet { applicaVolume() } }
    /// Da dove arriva il brano in corso (il nome della sorgente), e se è solo un'anteprima di trenta secondi.
    private(set) var sorgenteCorrente: String?
    private(set) var soloAnteprima = false
    var casuale = false { didSet { if casuale != oldValue { mescola(casuale) } } }
    var ripeti: Ripeti = .no
    var preferiti: Set<String> = []

    // Il testo del brano in corso.
    var righe: [RigaATempo] = []
    /// Il testo senza tempi, quando è l'unico che c'è.
    var testoSemplice: String?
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
    @ObservationIgnored weak var stanza: (any Stanza)?
    /// Dove portare il brano appena caricato (in una jam si entra a brano già iniziato).
    @ObservationIgnored private var posizioneIniziale: Double?

    func suona(_ brano: Track, coda nuova: [Track] = []) {
        if let stanza { stanza.suonaSubito(brano); return }
        corrente = brano
        coda = nuova.isEmpty ? [brano] : nuova
        ordineOriginale = nil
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
        guard let prossimo = successivo(daSolo: false) else { return }
        corrente = prossimo
        avvia(prossimo)
    }

    func indietro() {
        if let stanza {
            if posizioneOra() > 3 { stanza.vai(a: 0) } else { stanza.indietro() }
            return
        }
        if posizioneOra() > 3 { cerca(a: 0); return }
        guard let corrente, let qui = coda.firstIndex(of: corrente), !coda.isEmpty else { return }
        let prima = coda[(qui - 1 + coda.count) % coda.count]
        self.corrente = prima
        avvia(prima)
    }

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
    func allinea(brano: Track?, coda nuova: [Track], posizione attesa: Double, suona deve: Bool) {
        coda = nuova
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

    /// I brani che vengono dopo quello in corso.
    var prossimi: [Track] {
        guard let corrente, let qui = coda.firstIndex(of: corrente) else { return coda }
        return Array(coda.dropFirst(qui + 1))
    }

    /// Mette un brano subito dopo quello in corso.
    func riproduciDopo(_ brano: Track) {
        if let stanza { stanza.aggiungi(brano, subito: true); return }
        guard let corrente, let qui = coda.firstIndex(of: corrente) else { suona(brano); return }
        coda.insert(brano, at: qui + 1)
        preparaSuccessivo()
    }

    /// Mette un brano in fondo alla coda.
    func accoda(_ brano: Track) {
        if let stanza { stanza.aggiungi(brano, subito: false); return }
        if corrente == nil { suona(brano) } else { coda.append(brano) }
    }

    /// Toglie dalla coda un brano che deve ancora suonare (`posto` conta dai prossimi).
    func togliDaiProssimi(_ posto: Int) {
        guard let corrente, let qui = coda.firstIndex(of: corrente), coda.indices.contains(qui + 1 + posto) else { return }
        coda.remove(at: qui + 1 + posto)
        if posto == 0 { preparaSuccessivo() }
    }

    /// Sposta un brano fra i prossimi.
    func spostaNeiProssimi(da: Int, a: Int) {
        guard let corrente, let qui = coda.firstIndex(of: corrente) else { return }
        let inizio = qui + 1
        guard coda.indices.contains(inizio + da), inizio + a <= coda.count else { return }
        let brano = coda.remove(at: inizio + da)
        coda.insert(brano, at: min(coda.count, inizio + a))
        if da == 0 || a == 0 { preparaSuccessivo() }
    }

    /// Toglie tutto quello che deve ancora suonare.
    func svuotaProssimi() {
        guard let corrente, let qui = coda.firstIndex(of: corrente) else { return }
        coda = Array(coda.prefix(qui + 1))
        motore?.prepareNext(nil)
        motoreFile?.prepareNext(nil)
    }

    /// Salta a un brano che è già in coda.
    func salta(a brano: Track) {
        guard coda.contains(brano) else { return }
        corrente = brano
        avvia(brano)
    }

    // MARK: Dentro

    /// Il brano che viene dopo, secondo ripetizione e coda. `daSolo` è vero quando il brano è finito per conto suo.
    private func successivo(daSolo: Bool) -> Track? {
        guard let corrente, let qui = coda.firstIndex(of: corrente) else { return nil }
        if daSolo, ripeti == .uno { return corrente }
        if qui + 1 < coda.count { return coda[qui + 1] }
        // in fondo: da capo se si ripete tutto (o se l'ha chiesto la persona premendo avanti)
        return ripeti == .tutto || !daSolo ? coda.first : nil
    }

    /// Mescola quello che deve ancora suonare; tornando indietro rimette l'ordine di prima.
    private func mescola(_ acceso: Bool) {
        guard let corrente, let qui = coda.firstIndex(of: corrente) else { return }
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
        avviso = nil
        soloAnteprima = false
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
            let risposta = await risolutore.resolve(brano)
            guard !Task.isCancelled, self.corrente?.key == brano.key else { return }
            guard let trovato = risposta.playable else {
                self.inCaricamento = false
                self.avviso = "Can't find this song"
                self.raccontaOra()
                return
            }
            // la sorgente dice già quanto dura il suo audio: se è un'altra edizione, il testo si cambia subito
            if let ms = trovato.durationMs { self.controllaDurataTesto(brano, vera: Double(ms) / 1000) }
            self.sorgenteCorrente = risposta.sourceName
            self.soloAnteprima = risposta.isPreview
            self.testoSenzaTempiSeAnteprima()
            if trovato.sourceID == YouTubeMusicSource.sourceID {
                await self.suonaSulWeb(brano, trovato)
            } else {
                self.suonaFile(brano, trovato)
            }
        }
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
        nuovo.onTransition = { [weak self] _, nuova in self?.segui(nuova.id) }
        nuovo.onItemEnded = { [weak self] finito in self?.finito(finito.id) }
        nuovo.onPrepareFailed = { [weak self] rifiutato, _ in
            // il brano dopo non si può suonare: lo si toglie e si prepara quello dopo ancora
            guard let self else { return }
            self.coda.removeAll { $0.key == rifiutato.id && $0 != self.corrente }
            self.preparaSuccessivo()
        }
        let web = YouTubeMusicSource(transport: nuovo, cacheDirectory: cartella)
        var sorgenti: [any PlaybackSource] = [web] + sorgentiAperte
        #if DEBUG
        // per provare il motore dei file: senza il lettore web rispondono solo le sorgenti aperte
        if ProcessInfo.processInfo.environment["SENZA_WEB"] == "1" { sorgenti = sorgentiAperte }
        #endif
        // il lettore web la prima volta deve aprire il sito: ha più tempo delle altre prima che si passi oltre
        let creato = SourceResolver(sources: sorgenti, cacheDirectory: cartella, timeouts: [YouTubeMusicSource.sourceID: 15])
        // l'ordine e le sorgenti spente scelti nelle impostazioni
        if let dati = UserDefaults.standard.data(forKey: Self.chiaveSorgenti),
           let scelte = try? JSONDecoder().decode(SourceResolver.Settings.self, from: dati) {
            Task { await creato.apply(scelte) }
        }
        motore = nuovo
        risolutore = creato
        // il sito si apre subito, così il primo brano non aspetta
        if !perFinta { Task { await nuovo.warmUp() } }
        return creato
    }

    /// Accende il lettore web prima che serva (all'avvio dell'app): il primo brano parte prima.
    func preparaMotore() {
        guard !perFinta else { return }
        _ = accendi()
    }

    // MARK: Sorgenti, per le impostazioni

    private static let chiaveSorgenti = "sorgenti"

    /// Le sorgenti nell'ordine in cui si chiedono, con quelle spente.
    func elencoSorgenti() async -> [SourceResolver.SourceInfo] {
        await accendi().list()
    }

    func accendi(sorgente id: String, _ accesa: Bool) async {
        let risolutore = accendi()
        await risolutore.setEnabled(accesa, id: id)
        await ricordaSorgenti(risolutore)
    }

    func ordina(sorgenti ids: [String]) async {
        let risolutore = accendi()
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

    private func accendiFile() -> AudioEngine {
        if let motoreFile { return motoreFile }
        let nuovo = AudioEngine(settings: regolazioniFile?() ?? AudioSettings())
        nuovo.volume = inSilenzio ? 0 : Float(volume)
        nuovo.onNeedsNext = { [weak self] _ in self?.preparaSuccessivo() }
        nuovo.onTransition = { [weak self] _, nuova in self?.segui(nuova.id) }
        nuovo.onItemEnded = { [weak self] finito in self?.finito(finito.id) }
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
        guard let brano = coda.first(where: { $0.key == chiave }), brano != corrente else { return }
        corrente = brano
        avviso = nil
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
        if let prossimo = successivo(daSolo: true) {
            corrente = prossimo
            avvia(prossimo)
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
        Task { [weak self] in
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
        racconta?(corrente, posizioneOra(), durata, suona && !inCaricamento)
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
