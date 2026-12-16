#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import PlayerCloud
import PlayerModels
import SwiftUI

/// Il server dell'app: un client solo, la sessione nel Portachiavi, il controllo all'avvio, l'ascolto raccontato
/// agli amici e al tempo della classifica, i ritorni dal browser. Le pagine non lo vedono: parlano coi servizi.
@MainActor @Observable
final class Server {
    static let comune = Server()

    enum Stato: Equatable {
        /// All'avvio, mentre si chiede al server se c'è.
        case controllo
        /// Il server non risponde: la pagina d'accesso lo dice e offre di riprovare.
        case irraggiungibile
        case pronto
    }

    /// Cosa sta suonando, da passare a chi lo dice al server.
    struct Ascolto: Sendable {
        var brano: Track?
        var posizione: Double
        var suona: Bool
    }

    /// Deciso una volta all'avvio: i servizi del server, tranne negli scatti senza `SCATTO_SERVER=1` e, nelle build
    /// di sviluppo, con `DATI_PROVA=1`.
    static let scelto: Bool = {
        let ambiente = ProcessInfo.processInfo.environment
        if ambiente["SCATTO"] != nil { return ambiente["SCATTO_SERVER"] == "1" }
        return Prova.valore("DATI_PROVA") != "1"
    }()

    /// Negli scatti fuori schermo: niente Portachiavi, niente browser, niente giri sullo sfondo.
    nonisolated static let fuoriSchermo = ProcessInfo.processInfo.environment["SCATTO"] != nil

    /// L'indirizzo del server: `SERVER` nell'ambiente (prove e scatti), se no quello delle Impostazioni.
    static var indirizzo: URL {
        let ambiente = ProcessInfo.processInfo.environment
        let salvato = UserDefaults.standard.string(forKey: "server") ?? ""
        let scritto = (ambiente["SERVER"] ?? (salvato.isEmpty ? Marchio.server : salvato)).trimmingCharacters(in: .whitespaces)
        return URL(string: scritto).flatMap { $0.scheme == nil ? nil : $0 } ?? URL(string: Marchio.server)!
    }

    private(set) var stato: Stato = .controllo
    /// Vero finché l'app usa i servizi del server; falso dopo «Use demo data».
    private(set) var inUso = Server.scelto
    /// Una riga per la pagina d'accesso: un ritorno da Discord andato male, una sessione scaduta.
    var avvisoAccesso: String?
    /// L'ultimo invito a una jam arrivato da un amico e non ancora usato: la Home lo mostra.
    var invitoJam: InvitoJam?
    @ObservationIgnored private var notificheViste: Set<String> = []

    @ObservationIgnored private(set) var account: ServerAccount!
    @ObservationIgnored private(set) var sociale: ServerSociale!
    @ObservationIgnored private(set) var libreria: ServerLibreria!
    @ObservationIgnored private(set) var rete: ServerRete!
    @ObservationIgnored weak var app: AppModel?

    /// Apre un indirizzo nel browser di sistema. Negli scatti lo si sostituisce: non si apre niente.
    @ObservationIgnored var apriNelBrowser: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Il giro con Discord partito e non ancora tornato: il segreto per scambiare il biglietto.
    @ObservationIgnored var discordInCorso: DiscordAttempt?

    @ObservationIgnored private var _client: APIClient?
    @ObservationIgnored private var _reporter: PresenceReporter?
    @ObservationIgnored private var eventi: Task<Void, Never>?
    @ObservationIgnored private var giroAmici: Task<Void, Never>?
    @ObservationIgnored private var giroRitorno: Task<Void, Never>?
    /// I tentativi da soli quando si è dentro con le copie e il server non risponde (`riprovaPiuTardi`).
    @ObservationIgnored private var riprova: Task<Void, Never>?
    @ObservationIgnored private var ultimoControllo = Date.distantPast
    @ObservationIgnored private var entrata: AsyncStream<Ascolto>.Continuation!
    /// Quando si è riletto il diritto ai bonus l'ultima volta: tornando all'app al massimo ogni 30 secondi.
    @ObservationIgnored private var ultimoDiritto = Date.distantPast
    /// La lettura del diritto in corso: chi la chiede mentre gira la aspetta, invece di farne un'altra.
    @ObservationIgnored private var letturaDiritto: Task<Diritto?, Never>?
    /// Dopo «Become a member» (o il cartellino delle stanze pubbliche): fino a quando si aspetta che il diritto arrivi
    /// (10 minuti), e quale: le stanze arrivano anche con un caffè solo, il profilo solo con la membership.
    @ObservationIgnored private var attesaMembroFino: Date?
    @ObservationIgnored private var attesaPerStanze = false
    /// Il giro dell'attesa, ogni 10 secondi, che c'è solo con l'app davanti.
    @ObservationIgnored private var giroAttesa: Task<Void, Never>?
    @ObservationIgnored private var osservatoriAttesa: [NSObjectProtocol] = []

    private init() {
        account = ServerAccount(server: self)
        sociale = ServerSociale(server: self)
        libreria = ServerLibreria(server: self)
        rete = ServerRete(server: self)
        // un compito solo che passa gli ascolti al reporter, uno dopo l'altro e nell'ordine in cui arrivano
        let (flusso, entrata) = AsyncStream.makeStream(of: Ascolto.self, bufferingPolicy: .bufferingNewest(64))
        self.entrata = entrata
        Task { [weak self] in
            for await ascolto in flusso {
                guard let reporter = self?._reporter else { continue }
                await reporter.update(track: ascolto.brano, position: ascolto.posizione, playing: ascolto.suona)
            }
        }
    }

    // MARK: Client

    var client: APIClient {
        if let _client { return _client }
        return costruisci()
    }

    var reporter: PresenceReporter {
        _ = client
        return _reporter!
    }

    @discardableResult
    private func costruisci() -> APIClient {
        #if os(macOS)
        let nome = Host.current().localizedName ?? "Mac"
        #else
        let nome = UIDevice.current.name
        #endif
        let identita = ClientIdentity(name: Marchio.nome, version: Marchio.versione, deviceName: nome)
        // negli scatti la sessione resta in memoria: il Portachiavi di chi lavora non si tocca
        let deposito: any SessionStore = Self.fuoriSchermo ? InMemorySessionStore() : Portachiavi()
        // solo nelle build di prova (`Prova.valore`), per il simulatore col server locale: una sessione già aperta
        if let sessione = Prova.valore("PROVA_SESSIONE") { try? deposito.save(sessione) }
        // troppe richieste in poco tempo (un import grande): si aspetta e si riprova da soli, senza errori a metà
        // nelle prove di velocità (`PROVA_RETE`) anche il server passa da `ReteDiProva`
        let vera = URLSessionTransport()
        let trasporto: any HTTPTransport = ReteDiProva.modo == nil ? vera : ReteDiProva(tipo: .server) { try await vera.send($0) }
        let nuovo = APIClient(baseURL: Self.indirizzo, identity: identita, transport: trasporto, store: deposito, retry: .standard)
        _client = nuovo
        // la presenza si ripete ogni 5 minuti mentre suona (i cambi partono subito); il server può chiedere altro
        _reporter = PresenceReporter(client: nuovo, configuration: .init(heartbeat: 300))
        eventi?.cancel()
        eventi = Task { [weak self] in
            let flusso = await nuovo.sessionEvents()
            for await evento in flusso {
                guard let self, self._client === nuovo else { return }
                switch evento {
                case .expired: self.staccato(scaduta: true)
                case .signedOut: self.staccato(scaduta: false)
                case .signedIn: break
                }
            }
        }
        return nuovo
    }

    // MARK: Avvio

    /// Mette i servizi del server al posto di account, amici e libreria. Catalogo, impostazioni e jam restano
    /// quelli che l'AppModel ha già scelto.
    func collega(_ app: AppModel) {
        self.app = app
        app.servizi.account = account
        app.servizi.sociale = sociale
        app.servizi.libreria = libreria
        app.servizi.gusti = ServerGusti(server: self)
        app.servizi.riepilogo = ServerRiepilogo(server: self)
        app.servizi.rete = rete
        let jam = JamVera(client: client, lettore: app.lettore)
        // finita la coda di una jam si continua coi consigliati: lo stesso motore della riproduzione automatica da soli,
        // coi gusti della stanza
        jam.trovaAltri = { [nucleo = app.nucleo] dopo, evitando, recenti, gusti, quanti in
            await nucleo.consigli.more(after: dopo, taste: gusti, recentArtists: recenti, avoiding: evitando, count: quanti)
        }
        app.servizi.jam = jam
    }

    /// All'avvio: le classifiche del catalogo per la Home e, intanto, il controllo del server e della sessione.
    func avvia(_ app: AppModel) async {
        self.app = app
        Task {
            guard app.perTe.isEmpty, let classifiche = try? await app.nucleo.catalogo.charts() else { return }
            app.perTe = classifiche.tracks
            app.riprendi = Array(classifiche.albums.prefix(6))
        }
        await controlla()
    }

    /// Il server c'è? E la sessione salvata vale ancora? «Try again» passa di qui.
    ///
    /// Con una sessione salvata e l'ultimo account entrato su questo apparecchio non si aspetta il server: si entra
    /// subito con le copie di ieri (`entratoDaCopia`) e il server conferma dietro. Se dice che la sessione non vale più
    /// si esce come sempre; se non risponde si resta dentro con le copie e si riprova da soli.
    func controlla() async {
        guard inUso else { return }
        stato = .controllo
        // l'indirizzo può essere cambiato nelle Impostazioni: senza una sessione aperta si riparte da quello nuovo
        if let _client, _client.baseURL != Self.indirizzo, account.account == nil { costruisci() }
        let conSessione = await client.hasStoredSession
        if conSessione, account.account == nil, let ricordato = CopieLocali.ultimoUtente() { await entratoDaCopia(ricordato) }
        // con una sessione salvata si chiede subito chi sono: una domanda invece di due
        if !conSessione {
            do {
                guard try await client.health() else { stato = .irraggiungibile; return }
            } catch {
                stato = .irraggiungibile
                return
            }
        }
        do {
            if let user = try await client.restoreSession() {
                await entrato(user)
            } else if account.account != nil {
                // entrati con la copia, ma il server non riconosce più la sessione
                staccato(scaduta: true)
            }
            stato = .pronto
        } catch {
            // la rete è caduta proprio adesso: il token resta dov'è, si riprova
            stato = .irraggiungibile
            riprovaPiuTardi()
        }
    }

    /// Dentro con le copie e il server che non risponde: si riprova da soli, sempre più di rado (fino a cinque minuti).
    private func riprovaPiuTardi() {
        guard account.account != nil, riprova == nil else { return }
        riprova = Task { [weak self] in
            var attesa: Double = 15
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(attesa))
                guard let self, !Task.isCancelled, self.account.account != nil, self.stato == .irraggiungibile else { break }
                await self.controlla()
                if self.stato != .irraggiungibile { break }
                attesa = min(attesa * 2, 300)
            }
            self?.riprova = nil
        }
    }

    /// L'ultimo account entrato qui, dalla copia: le pagine si aprono subito con la libreria e la Home di ieri.
    private func entratoDaCopia(_ user: PrivateUser) async {
        sociale.ricorda(user)
        // la Home di ieri si legge già adesso, mentre la pagina compare
        if let app { Task { await app.scoperta.apri(account: user.id) } }
        account.account = Account(user)
        Tempi.segna("avvio: dentro dalla copia")
        await libreria.apriCopie(user.id)
        libreria.seminaCuori()
        if let app, let liste = libreria.copiaPlaylist() {
            app.playlist = liste.map { PlaylistBreve(id: $0.id, nome: $0.titolo, copertina: $0.figura) }
        }
    }

    /// Solo nelle build di sviluppo: lascia il server e passa ai dati di prova.
    func usaDatiDiProva() async {
        guard let app else { return }
        inUso = false
        giroAmici?.cancel()
        giroRitorno?.cancel()
        app.servizi.account = ProvaAccount()
        app.servizi.sociale = ProvaSociale()
        app.servizi.libreria = ProvaLibreria()
        app.servizi.gusti = ProvaGusti()
        app.servizi.riepilogo = ProvaRiepilogo()
        app.servizi.rete = ProvaRete()
        app.servizi.jam = ProvaJam()
        invitoJam = nil
        await Dimostrazione.carica(in: app)
    }

    // MARK: Sessione

    /// Una sessione appena aperta (o ritrovata): prima si legge quello che serve, poi si apre la finestra.
    /// I cuori arrivano nel lettore prima che le pagine li possano confrontare.
    /// Le pagine si aprono subito: i cuori del lettore e le playlist vengono dalle copie sull'apparecchio (se ci sono) e
    /// la lettura dal server (`sincronizza`) li aggiorna dopo. Il confronto dei cuori (`Scaffale.allineaPreferiti`)
    /// rilegge comunque il server prima di scrivere.
    func entrato(_ user: PrivateUser) async {
        sociale.ricorda(user)
        CopieLocali.ricorda(user)
        await libreria.apriCopie(user.id)
        libreria.seminaCuori()
        if let app, app.playlist.isEmpty, let liste = libreria.copiaPlaylist() {
            app.playlist = liste.map { PlaylistBreve(id: $0.id, nome: $0.titolo, copertina: $0.figura) }
        }
        account.account = Account(user)
        account.codiceDiProva = nil
        avvisoAccesso = nil
        stato = .pronto
        riprova?.cancel()
        riprova = nil
        Tempi.segna("avvio: dentro, il server ha risposto")
        avviaGiroAmici()
        // i gusti condivisi: se sono accesi e l'ultima sintesi ha più di un giorno, parte la nuova (niente altro)
        if let app { app.gusti.accesso(acceso: user.privacy.shareTaste, pubblicatoIl: user.taste?.updated, app) }
        await sincronizza()
    }

    /// Profilo, playlist, cuori e amici in ascolto, nei posti dove l'app li cerca.
    func sincronizza() async {
        guard let app else { return }
        async let cuori: Void = libreria.caricaCuori()
        async let liste = try? libreria.playlist()
        async let amici = try? sociale.amiciInAscolto()
        async let profilo = try? sociale.profilo(handle: nil)
        await cuori
        if let liste = await liste {
            app.playlist = liste.map { PlaylistBreve(id: $0.id, nome: $0.titolo, copertina: $0.figura) }
        }
        app.amici = await amici ?? []
        if let profilo = await profilo { app.profilo = profilo }
        await Scaffale.comune.cambiata(app)
    }

    /// Uscita, per scelta o perché il server non riconosce più la sessione: si torna all'accesso pulito.
    func staccato(scaduta: Bool) {
        let cera = account.account != nil
        account.account = nil
        account.codiceDiProva = nil
        riprova?.cancel()
        riprova = nil
        // le copie sull'apparecchio erano di quell'account: via (la libreria cancella le sue in `dimentica`)
        CopieLocali.dimenticaUltimo()
        if let app { Task { await app.nucleo.catalogoSuDisco.clear() } }
        sociale.dimentica()
        libreria.dimentica()
        rete.dimentica()
        discordInCorso = nil
        giroAmici?.cancel()
        giroAmici = nil
        giroRitorno?.cancel()
        giroRitorno = nil
        fineAttesaMembro()
        if let _reporter { Task { await _reporter.reset() } }
        // l'invito, la jam e i gusti erano dell'account di prima: restavano lì per chi entrava dopo
        invitoJam = nil
        if let app {
            if app.servizi.jam.stato != nil { Task { await app.servizi.jam.esci() } }
            // e la sessione che stavo seguendo: si smette, la musica resta
            app.insieme.smetti()
            app.gusti.dimentica()
            app.profilo = nil
            app.amici = []
            app.playlist = []
            app.lettore.preferiti = []
            app.foglio = nil
            app.pannello = nil
        }
        if scaduta && cera { avvisoAccesso = "You were signed out. Sign in again." }
    }

    func esci() async {
        // prima si ferma l'orologio dell'ascolto e si toglie il brano agli amici, poi si chiude la sessione
        if let _reporter { await _reporter.clear() }
        // dalla jam si esce finché la sessione vale ancora, così la stanza lo sa
        if let app, app.servizi.jam.stato != nil { await app.servizi.jam.esci() }
        // anche dalla sessione che seguo, così chi ascoltavo non mi vede più fra i suoi
        if let app, let persona = app.insieme.con {
            await rete.lasciaSessione(di: persona)
            app.insieme.smetti()
        }
        await client.logout()
        staccato(scaduta: false)
    }

    /// Il controllo periodico: inviti alle jam e amici in ascolto, in una richiesta sola (`GET /v1/me/pulse`).
    ///
    /// È la voce che costa di più al server quando le persone sono tante, quindi: il primo subito dopo l'accesso, poi
    /// ogni `pulse_seconds` (li decide il server, di base due minuti), e solo con l'app davanti e qualcuno al Mac.
    /// In sottofondo, o dopo 10 minuti senza toccare tastiera e mouse (schermo bloccato o spento compresi), non si
    /// chiede niente. Tornando all'app si controlla subito, ma non più di una volta al minuto; e si rilegge il diritto ai
    /// bonus (`rileggiDiritto`), non più di una volta ogni 30 secondi.
    private func avviaGiroAmici() {
        giroAmici?.cancel()
        giroRitorno?.cancel()
        guard !Self.fuoriSchermo else { return }
        giroAmici = Task { [weak self] in
            var attesa: Double = 0
            while !Task.isCancelled {
                if attesa > 0 { try? await Task.sleep(for: .seconds(attesa)) }
                guard !Task.isCancelled, let self, self.account.account != nil else { return }
                attesa = 120
                guard NSApp.isActive, Self.qualcunoAlMac else { continue }
                attesa = await self.controlloPeriodico() ?? attesa
            }
        }
        giroRitorno = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                guard let self, self.account.account != nil else { return }
                // chi si è appena abbonato nel browser trova i bonus aperti al ritorno; la lettura va per conto suo,
                // accanto al controllo periodico
                if Date().timeIntervalSince(self.ultimoDiritto) >= 30 { Task { await self.rileggiDiritto() } }
                if Date().timeIntervalSince(self.ultimoControllo) >= 60 { await self.controlloPeriodico() }
            }
        }
    }

    /// Vero se tastiera, mouse o trackpad sono stati usati negli ultimi 10 minuti.
    private static var qualcunoAlMac: Bool {
        #if os(macOS)
        let fermo = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        return fermo < 600
        #else
        // su iPhone l'app davanti vuol dire che qualcuno la sta guardando
        return true
        #endif
    }

    /// Una richiesta: inviti, amici in ascolto e i tempi del server. Restituisce fra quanti secondi rifarla.
    /// L'ora del tentativo si segna prima: se il server non risponde, tornare all'app non lo richiama a raffica.
    @discardableResult
    func controlloPeriodico() async -> Double? {
        ultimoControllo = Date()
        guard let pulse = try? await client.pulse() else { return nil }
        leggiInviti(pulse.notifications)
        // follower e reazioni viaggiano nello stesso controllo: nessuna richiesta in più
        rete.leggi(pulse)
        app?.amici = sociale.amiciInAscolto(da: pulse.activity)
        await reporter.setHeartbeat(Double(pulse.presenceSeconds))
        return Double(pulse.pulseSeconds)
    }

    /// Cerca fra le notifiche l'ultimo invito a una jam non ancora visto. Il badge `member` appena arrivato (la membership
    /// presa su Buy Me a Coffee) o `supporter` (un caffè: apre le stanze pubbliche) fa rileggere subito il diritto ai bonus.
    func leggiInviti(_ pagina: NotificationsPage) {
        for notifica in pagina.items where !notifica.read && !notificheViste.contains(notifica.id) {
            notificheViste.insert(notifica.id)
            if case .badge(let badge, _, _, _) = notifica.payload,
               (badge == .member && app?.profilo?.membro != true) || (badge == .supporter && app?.profilo?.stanzePubbliche != true) {
                Task { await rileggiDiritto() }
            }
            guard case .jamInvite(let codice) = notifica.payload, let da = notifica.from else { continue }
            if invitoJam == nil || invitoJam!.quando < notifica.createdAt.date {
                invitoJam = InvitoJam(codice: codice, da: Converti.persona(da, .amico, client), quando: notifica.createdAt.date)
            }
        }
    }

    // MARK: Bonus dei membri

    /// Rilegge i miei diritti ai bonus con una richiesta sola (`GET /v1/me`): quello dei membri e quello delle stanze
    /// pubbliche. Se uno dei due è diverso da quello del profilo che l'app mostra, rilegge il profilo intero e lo mette al
    /// suo posto: la pagina del profilo, il foglio aperto e il pannello della jam si aggiornano da soli. Restituisce il
    /// diritto letto; nullo se la lettura non è riuscita, e allora non cambia niente. Due richieste che arrivano insieme
    /// (ritorno all'app, attesa, notifica) diventano una.
    @discardableResult
    func rileggiDiritto() async -> Diritto? {
        if let letturaDiritto { return await letturaDiritto.value }
        guard inUso, let app, let chi = account.account?.id else { return nil }
        ultimoDiritto = Date()
        let lettura = Task<Diritto?, Never> { [weak self] in
            guard let self, let diritto = await self.sociale.diritto() else { return nil }
            // nel frattempo si è usciti, o è entrato un altro account: quello che è tornato non vale più
            guard self.account.account?.id == chi else { return nil }
            if diritto.membro != app.profilo?.membro || diritto.stanze != app.profilo?.stanzePubbliche {
                // il profilo intero non è arrivato: per l'app non è cambiato niente, e l'attesa continua (si riprova)
                guard let nuovo = try? await self.sociale.profilo(handle: nil), self.account.account?.id == chi else { return nil }
                app.profilo = nuovo
            }
            if diritto.membro || (self.attesaPerStanze && diritto.stanze) { self.fineAttesaMembro() }
            return diritto
        }
        letturaDiritto = lettura
        let diritto = await lettura.value
        letturaDiritto = nil
        return diritto
    }

    /// Dopo «Become a member» (`AppModel.apriPaginaMembri`): per 10 minuti, finché il diritto non arriva, lo si rilegge
    /// ogni 10 secondi, ma solo con l'app davanti. In sottofondo (si sta pagando nel browser) nessun timer: il giro si
    /// ferma e riparte al ritorno all'app, con una lettura subito, senza il limite dei 30 secondi. `stanze`: si aspetta
    /// il diritto alle stanze pubbliche (basta un caffè), non per forza la membership.
    func aspettaMembro(stanze: Bool = false) {
        guard inUso, !Self.fuoriSchermo, account.account != nil else { return }
        attesaMembroFino = Date().addingTimeInterval(600)
        attesaPerStanze = stanze
        if osservatoriAttesa.isEmpty {
            let centro = NotificationCenter.default
            osservatoriAttesa = [
                centro.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.giroAttesaMembro(subito: true) }
                },
                centro.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.giroAttesa?.cancel()
                        self?.giroAttesa = nil
                    }
                },
            ]
        }
        if NSApp.isActive { giroAttesaMembro(subito: false) }
    }

    /// Il giro dell'attesa con l'app davanti: una lettura subito se `subito` (il ritorno dal browser), poi ogni 10 secondi.
    private func giroAttesaMembro(subito: Bool) {
        giroAttesa?.cancel()
        guard let fino = attesaMembroFino, Date() < fino, account.account != nil else { fineAttesaMembro(); return }
        giroAttesa = Task { [weak self] in
            var attesa = !subito
            while !Task.isCancelled {
                if attesa { try? await Task.sleep(for: .seconds(10)) }
                attesa = true
                guard !Task.isCancelled, let self else { return }
                guard let fino = self.attesaMembroFino, Date() < fino, self.account.account != nil else { self.fineAttesaMembro(); return }
                if let diritto = await self.rileggiDiritto(), diritto.membro || (self.attesaPerStanze && diritto.stanze) { return }
            }
        }
    }

    /// Fine dell'attesa: il diritto è arrivato, i 10 minuti sono passati o si è usciti.
    private func fineAttesaMembro() {
        attesaMembroFino = nil
        giroAttesa?.cancel()
        giroAttesa = nil
        osservatoriAttesa.forEach(NotificationCenter.default.removeObserver)
        osservatoriAttesa = []
    }

    // MARK: Ascolto

    /// Dal lettore: cosa suona. Il reporter decide quando chiamare il server (ai cambi, e ogni `presence_seconds`).
    /// La riservatezza la fa rispettare il server: con la condivisione spenta tiene solo il tempo, mai il brano.
    func racconta(_ brano: Track?, _ posizione: Double, _ durata: Double, _ suona: Bool) {
        guard inUso, account.account != nil else { return }
        entrata.yield(Ascolto(brano: brano, posizione: posizione, suona: suona))
    }

    // MARK: Ritorni dal browser

    /// `<schema>://accesso?ticket=…` dopo l'accesso con Discord o con Google, `<schema>://discord?ticket=…` dopo il
    /// collegamento di Discord.
    func apri(_ url: URL) {
        let ritorno: DiscordCallback
        do {
            ritorno = try DiscordCallback.parse(url, scheme: Marchio.schema)
        } catch DiscordCallback.ParseError.notACallback {
            return
        } catch {
            avvisoAccesso = "The sign-in didn't come back right. Try again."
            return
        }
        guard inUso else { return }
        switch ritorno {
        case .signIn(let biglietto):
            guard let tentativo = discordInCorso, tentativo.kind == .signIn else {
                avvisoAccesso = "This sign-in has expired. Try again."
                return
            }
            discordInCorso = nil
            Task {
                do {
                    let esito = try await client.exchangeDiscordTicket(biglietto, verifier: tentativo.verifier)
                    await entrato(esito.user)
                } catch {
                    avvisoAccesso = Testi.errore(error)
                }
            }
        case .link(let biglietto):
            guard let tentativo = discordInCorso, tentativo.kind == .link else { return }
            discordInCorso = nil
            Task {
                do {
                    _ = try await client.finishDiscordLink(ticket: biglietto, verifier: tentativo.verifier)
                    if let app, let profilo = try? await sociale.profilo(handle: nil) { app.profilo = profilo }
                } catch {
                    avvisoAccesso = Testi.errore(error)
                }
            }
        }
        if !Self.fuoriSchermo { NSApp.activate() }
    }

    /// Lo stato di un indirizzo senza seguire i rinvii: l'inizio dell'accesso con Discord risponde 302 se è
    /// configurato, 404 `not_configured` se no. Così il browser si apre solo quando serve.
    nonisolated static func sonda(_ url: URL) async throws -> (stato: Int, codice: String?) {
        let configurazione = URLSessionConfiguration.ephemeral
        configurazione.httpCookieStorage = nil
        let sessione = URLSession(configuration: configurazione)
        defer { sessione.finishTasksAndInvalidate() }
        var richiesta = URLRequest(url: url)
        richiesta.timeoutInterval = 15
        let (dati, risposta) = try await sessione.data(for: richiesta, delegate: SenzaRinvii())
        let stato = (risposta as? HTTPURLResponse)?.statusCode ?? 0
        let codice = (try? JSONSerialization.jsonObject(with: dati) as? [String: Any])?["error"] as? String
        return (stato, codice)
    }
}

/// Ferma i rinvii: della risposta interessa il 302, non la pagina di Discord.
private final class SenzaRinvii: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// Un invito a una jam: il codice della stanza e chi l'ha mandato.
struct InvitoJam: Hashable {
    var codice: String
    var da: Persona
    var quando: Date
}

extension Account {
    /// L'account come lo vede l'app, da quello che manda il server.
    init(_ user: PrivateUser) {
        self.init(id: user.id, email: user.email ?? "", handle: user.handle, nome: user.displayName, scegliHandle: user.needsHandleReview,
                  google: user.googleConnected, discord: user.discord?.username, password: user.hasPassword)
    }
}
