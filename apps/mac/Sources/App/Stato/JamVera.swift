import Foundation
import PlayerCloud
import PlayerCore
import PlayerModels

/// La jam vera: una stanza sul server, la sua coda e il suo tempo. Il lettore di questo Mac la segue.
///
/// Il server tiene il tempo: dice dove era la riproduzione a una certa ora sua, e il client, che conosce lo scarto fra
/// il suo orologio e quello del server, calcola dove dovrebbe essere adesso. Ogni secondo il lettore viene allineato
/// (`Lettore.allinea`): sotto il secondo e mezzo di scarto non si tocca niente, sopra si salta.
///
/// Finita la coda la musica non si ferma: il Mac di chi ospita chiede i consigliati (lo stesso motore della
/// riproduzione automatica da soli) e li mette in fondo alla coda della stanza, così tutti sentono la stessa cosa.
/// Vale sempre, anche con «Autoplay off»: quell'interruttore è per chi ascolta da solo, la stanza è di tutti.
@MainActor @Observable
final class JamVera: ServizioJam {
    private(set) var stato: StatoJam?

    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private weak var lettore: Lettore?
    @ObservationIgnored private var jam: JamClient?
    @ObservationIgnored private var ascolto: Task<Void, Never>?
    @ObservationIgnored private var orologio: Task<Void, Never>?
    @ObservationIgnored private var ultimo: JamState?
    @ObservationIgnored private var mioID: String?
    @ObservationIgnored private var codice = ""
    /// Chi ho invitato in questa stanza: tenuto qui perché subito dopo averla aperta lo stato non è ancora arrivato,
    /// e il segno «Invited» scritto solo su `stato` si perdeva.
    @ObservationIgnored private var invitatiQui: Set<String> = []
    /// Il titolo, la riga e se è pubblica: non passano dal WebSocket, si tengono qui e si rimettono in ogni stato.
    @ObservationIgnored private var annuncio = AnnuncioStanza()
    /// Un comando rifiutato dalla stanza (per esempio un ospite che non può comandare), o non mandato perché la stanza
    /// lo rifiuterebbe. La barra del lettore lo mostra al posto dell'artista per qualche secondo.
    private(set) var rifiuto: String?
    @ObservationIgnored private var tokenRifiuto = 0

    // La riproduzione automatica della stanza.

    /// Chi trova i consigliati per la stanza (lo imposta l'app): da dove si continua, le canzoni da non rimettere
    /// (`SongIdentity`), gli artisti appena sentiti, i gusti della stanza, quanti. Senza, la coda finisce com'è.
    @ObservationIgnored var trovaAltri: (@MainActor (_ dopo: Track, _ evitando: Set<String>, _ artistiRecenti: Set<String>,
                                                     _ gusti: [ArtistRef], _ quanti: Int) async -> [Track])?
    /// Le canzoni passate dalla coda della stanza da quando ci sono: anche quelle tolte a mano non tornano.
    @ObservationIgnored private var sentiteQui: Set<String> = []
    @ObservationIgnored private var rifornimento: Task<Void, Never>?
    /// L'ultimo elemento della coda da cui parte il rifornimento in corso: se la coda cambia in fondo non vale più.
    @ObservationIgnored private var rifornimentoDopo: String?
    /// Cresce a ogni rifornimento e a ogni annullamento: la risposta di uno vecchio non parte mai.
    @ObservationIgnored private var tokenRifornimento = 0
    /// Da quale fine della coda si è già provato a continuare, e quando: con la stessa fine si riprova solo dopo un po'
    /// (il catalogo non risponde, la rete è caduta, i consigliati erano tutti già sentiti).
    @ObservationIgnored private var ultimoTentativo: (dopo: String, quando: Date)?
    /// «Avanti» premuto sull'ultimo brano mentre tocca a me continuare: quale brano era, e quando. Appena la coda ha un
    /// brano dopo quello si passa al successivo.
    @ObservationIgnored private var avantiDa: (voce: String, quando: Date)?
    /// Il server non conosce ancora `queue.autoplay` (risponde `unknown_type`): in questa stanza non si riprova.
    @ObservationIgnored private var senzaAutoplay = false
    @ObservationIgnored private var inviatoAutoplay: Date?
    private static let consigliatiPerVolta = 5
    private static let attesaFraTentativi: TimeInterval = 20

    init(client: APIClient, lettore: Lettore) {
        self.client = client
        self.lettore = lettore
    }

    // MARK: ServizioJam

    func apri() async throws {
        try await apri(annuncio: AnnuncioStanza())
    }

    func apri(annuncio: AnnuncioStanza) async throws {
        let nuova = try await prepara()
        let voluto = Self.listing(annuncio)
        var rientrata = false
        do {
            let creata = try await nuova.open(listing: voluto.isEmpty ? nil : voluto)
            self.annuncio = Self.annuncio(creata.listing)
        } catch let errore as APIError {
            // Un titolo senza il diritto alle stanze pubbliche dice il suo perché (`supporters_only`), non «You can't
            // join this jam.»
            guard let codice = errore.hostedJamCode else {
                throw errore.isSupportersOnly || errore.isMembersOnly ? Testi.avviso(errore) : Avviso(TestiJam.frase(errore))
            }
            // Ne ospito già una. Con dentro qualcuno (un mio altro dispositivo, amici rimasti) ci si rientra. Vuota (il
            // server la tiene a mio nome 5 minuti dopo che l'ultimo è uscito) si chiude e se ne apre una nuova: prima ci
            // si rientrava, e la jam «nuova» partiva con la coda di quella di prima.
            if let info = try? await client.jam(code: codice), info.people.isEmpty {
                try await chiudi(codice: codice)
                let creata = try await apriDopoLaChiusura(nuova, listing: voluto.isEmpty ? nil : voluto)
                self.annuncio = Self.annuncio(creata.listing)
            } else {
                try await nuova.join(code: codice)
                rientrata = true
            }
        }
        await partito(nuova)
        // nella stanza di prima si mette il titolo appena scritto; senza titolo si tiene il suo
        if rientrata {
            // prima com'è adesso: si manda solo quello che cambia
            await leggiAnnuncio()
            if !voluto.isEmpty { try await imposta(annuncio: annuncio) }
        } else if voluto.title != nil, self.annuncio.titolo.isEmpty {
            // un server di prima apre la stanza e butta il titolo senza dirlo: la stanza c'è, ma senza titolo
            throw Avviso(TestiJam.senzaTitoli)
        }
    }

    /// Chiude per tutti una stanza mia in cui non sono: ci si entra, la si chiude, si esce.
    private func chiudi(codice: String) async throws {
        let vecchia = JamClient(client: client)
        do {
            try await vecchia.join(code: codice)
            try await vecchia.end()
        } catch JamError.closed(.notFound), JamError.closed(.ended) {
            // già finita da sola nel frattempo
        } catch let errore as APIError {
            if case .notFound = errore {} else { throw Avviso(TestiJam.frase(errore)) }
        }
        await vecchia.leave()
    }

    /// Apre la stanza nuova subito dopo aver chiuso la vecchia: il server la toglie dal registro appena riceve la
    /// chiusura, ma la risposta può arrivare un attimo prima. Si riprova qualche volta, poco dopo.
    private func apriDopoLaChiusura(_ nuova: JamClient, listing: JamListing?) async throws -> JamCreated {
        var tentativo = 0
        while true {
            do { return try await nuova.open(listing: listing) } catch let errore as APIError where errore.hostedJamCode != nil && tentativo < 5 {
                tentativo += 1
                try? await Task.sleep(for: .milliseconds(300 * tentativo))
            } catch let errore as APIError {
                throw errore.hostedJamCode != nil ? Avviso("Couldn't start a new jam. Try again.") : Avviso(TestiJam.frase(errore))
            }
        }
    }

    /// Cambia titolo, riga e pubblica: parte solo quello che è diverso da com'è adesso. Così chi non ha (più) il diritto può
    /// togliere la stanza dai consigliati tenendo il titolo, o togliere il titolo: il server rifiuterebbe un titolo
    /// rimandato uguale (`supporters_only`), perché scegliere un titolo viene con un sostegno e toglierlo no.
    func imposta(annuncio nuovo: AnnuncioStanza) async throws {
        guard !codice.isEmpty else { return }
        let voluto = Self.listing(nuovo), adesso = Self.listing(annuncio)
        let titolo: Field<String> = voluto.title == adesso.title ? .unchanged : voluto.title.map { .set($0) } ?? .clear
        do {
            let aggiornata = try await client.updateJam(code: codice, title: titolo,
                                                        description: voluto.description == adesso.description ? nil : voluto.description,
                                                        isPublic: voluto.isPublic == adesso.isPublic ? nil : voluto.isPublic)
            annuncio = Self.annuncio(aggiornata.listing)
            stato?.annuncio = annuncio
        } catch {
            throw Testi.avviso(error)
        }
        if voluto.title != nil, annuncio.titolo.isEmpty { throw Avviso(TestiJam.senzaTitoli) }
    }

    func stanzePubbliche() async throws -> [StanzaPubblica] {
        let client = self.client
        return try await alServer { try await client.publicRooms() }.map { stanza in
            StanzaPubblica(codice: stanza.code, titolo: stanza.title, riga: stanza.description,
                           ospite: Converti.persona(stanza.host, .nessuno, client), ascoltano: stanza.listeners,
                           brano: stanza.nowPlaying?.title, artista: stanza.nowPlaying?.artist,
                           copertina: stanza.nowPlaying?.artwork.flatMap(URL.init(string:)),
                           artisti: stanza.music.artists.map { StanzaPubblica.Artista(nome: $0.name, brani: $0.tracks) },
                           album: stanza.music.albumIDs)
        }
    }

    /// Il titolo e la riga della stanza in cui sono: il WebSocket non li porta, si leggono una volta entrati.
    private func leggiAnnuncio() async {
        guard !codice.isEmpty, let info = try? await client.jam(code: codice) else { return }
        annuncio = Self.annuncio(info.listing)
        stato?.annuncio = annuncio
    }

    /// Titolo e riga come li vuole il server: senza spazi ai bordi e al massimo 40 e 80 code point (li conta così,
    /// `charLength` in server/src/http.js), tagliati fra un carattere e l'altro.
    private static func listing(_ a: AnnuncioStanza) -> JamListing {
        let titolo = AnnuncioStanza.taglia(a.titolo.trimmingCharacters(in: .whitespacesAndNewlines), AnnuncioStanza.massimoTitolo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let riga = AnnuncioStanza.taglia(a.riga.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces), AnnuncioStanza.massimoRiga)
        // una stanza pubblica senza titolo il server non la vuole: senza titolo non è pubblica
        return JamListing(title: titolo.isEmpty ? nil : titolo, description: riga, isPublic: a.pubblica && !titolo.isEmpty)
    }

    private static func annuncio(_ l: JamListing) -> AnnuncioStanza {
        AnnuncioStanza(titolo: l.title ?? "", riga: l.description, pubblica: l.isPublic)
    }

    func entra(codice: String) async throws {
        let nuova = try await prepara()
        do {
            try await nuova.join(code: codice)
        } catch let errore as APIError {
            // 404: la stanza non c'è più (o c'è un blocco con chi la ospita): chi l'ha in una fila la toglie
            if case .notFound = errore { throw StanzaChiusa() }
            throw Avviso(TestiJam.frase(errore))
        } catch JamError.closed(.notFound), JamError.closed(.ended) {
            // il biglietto è arrivato ma il socket ha trovato la stanza chiusa (una riga del registro senza stanza viva)
            throw StanzaChiusa()
        } catch let errore as JamError {
            throw Avviso(TestiJam.frase(errore))
        }
        await partito(nuova)
        await leggiAnnuncio()
    }

    func esci() async {
        let vecchia = jam
        // chi ospita ed è rimasto solo chiude la stanza: se no il server la tiene a suo nome per 5 minuti, e la prossima
        // «Start a jam» ci rientrava con la coda di prima
        let chiudere = stato.map { $0.sonoIlPadrone && $0.persone.count <= 1 } ?? false
        smetti()
        if chiudere { try? await vecchia?.end() }
        await vecchia?.leave()
    }

    func aggiungi(_ brani: [Track]) async throws {
        try await jam?.add(tracks: brani)
    }

    func togli(voce: String) async throws {
        try await jam?.remove(id: voce)
    }

    func imposta(ospitiAggiungono: Bool, ospitiControllano: Bool) async throws {
        try await jam?.settings(guestsCanAdd: ospitiAggiungono, guestsCanControl: ospitiControllano)
    }

    func imposta(soloAmiciAggiungono: Bool) async throws {
        try await jam?.settings(onlyFriendsAdd: soloAmiciAggiungono)
    }

    func invita(_ persone: [String]) async throws {
        guard !codice.isEmpty else { return }
        _ = try await client.inviteToJam(code: codice, userIDs: persone)
        invitatiQui.formUnion(persone)
        stato?.invitati.formUnion(persone)
    }

    /// «Invite to jam»: la jam in cui sono, o una mia che si apre adesso, e l'invito. Niente brani aggiunti, niente salti:
    /// la musica e chi aggiunge li decide chi ospita. Lei entra solo quando accetta: qui non si dice mai che c'è già.
    func invitaInJam(_ persona: Persona) async throws {
        if stato == nil { try await apri() }
        guard !codice.isEmpty else { throw Avviso("Couldn't open a jam. Try again.") }
        do {
            _ = try await client.inviteToJam(code: codice, userIDs: [persona.id])
            invitatiQui.insert(persona.id)
            stato?.invitati.insert(persona.id)
        } catch {
            throw Avviso(TestiJam.frase(error))
        }
    }

    // MARK: Dentro

    private func prepara() async throws -> JamClient {
        if jam != nil { await esci() }
        mioID = await client.currentUser?.id
        return JamClient(client: client)
    }

    /// Entrati: si ascolta la stanza, il lettore le passa i comandi, e ogni secondo si allinea il tempo.
    private func partito(_ nuova: JamClient) async {
        jam = nuova
        codice = await nuova.code ?? ""
        lettore?.stanza = self
        if let primo = await nuova.state { applica(primo) }
        let stati = await nuova.events()
        ascolto = Task { [weak self] in
            for await evento in stati {
                guard let self else { return }
                switch evento {
                case .state(let stato): self.applica(stato)
                case .error(let codice): self.rifiutato(codice)
                case .status(.closed): self.smetti()
                default: break
                }
            }
        }
        orologio = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await self?.allinea()
            }
        }
    }

    private func smetti() {
        ascolto?.cancel()
        orologio?.cancel()
        ascolto = nil
        orologio = nil
        // finita la stanza (o uscito io) non parte più niente: nemmeno un rifornimento già chiesto al catalogo
        annullaRifornimento()
        sentiteQui = []
        ultimoTentativo = nil
        avantiDa = nil
        senzaAutoplay = false
        inviatoAutoplay = nil
        jam = nil
        ultimo = nil
        stato = nil
        codice = ""
        invitatiQui = []
        annuncio = AnnuncioStanza()
        if lettore?.stanza === self { lettore?.stanza = nil }
    }

    /// Se sono amico di chi ospita, per «Only friends add songs». Si chiede una volta per ospite (l'elenco degli amici) e
    /// si ricorda; finché non si sa vale falso: il tasto per aggiungere resta spento, mai acceso per poi essere rifiutato.
    @ObservationIgnored private var amiciziaPadrone: [String: Bool] = [:]
    @ObservationIgnored private var chiedendoAmicizia: String?

    private func amicoDelPadrone(_ nuovo: JamState) -> Bool {
        let ospite = nuovo.hostID
        if let saputo = amiciziaPadrone[ospite] { return saputo }
        guard nuovo.settings.onlyFriendsAdd, ospite != mioID, chiedendoAmicizia != ospite else { return false }
        chiedendoAmicizia = ospite
        Task { [weak self, client] in
            let amici = try? await client.friends().friends.map(\.user.id)
            guard let self else { return }
            self.chiedendoAmicizia = nil
            // senza risposta non si ricorda niente: al prossimo stato si richiede
            guard let amici else { return }
            self.amiciziaPadrone[ospite] = amici.contains(ospite)
            if self.ultimo?.hostID == ospite { self.stato?.amicoDelPadrone = amici.contains(ospite) }
        }
        return false
    }

    /// Lo stato della stanza nella forma delle pagine, e subito il lettore allineato.
    private func applica(_ nuovo: JamState) {
        // la stanza passa a me (chi ospitava è uscito): titolo, riga e pubblica possono essere cambiati da quando sono
        // entrato, e la matita e `imposta` (che manda solo quello che cambia) li vogliono come sono adesso
        if let prima = stato, !prima.sonoIlPadrone, nuovo.hostID == mioID { Task { [weak self] in await self?.leggiAnnuncio() } }
        ultimo = nuovo
        sentiteQui.formUnion(nuovo.queue.map { SongIdentity.key($0.track) })
        let persone = Dictionary(nuovo.people.map { ($0.userID, persona($0)) }, uniquingKeysWith: { a, _ in a })
        let coda = nuovo.queue.map { voce in
            VoceRaccolta(id: voce.id, brano: voce.track, aggiuntoDa: voce.addedBy.flatMap { persone[$0] }, aggiuntoIl: voce.addedAt.date,
                         automatico: voce.autoplay)
        }
        let corrente = nuovo.current.flatMap { attuale in nuovo.queue.first { $0.id == attuale.itemID }?.track }
        let padrone = persone[nuovo.hostID] ?? Persona(id: nuovo.hostID, handle: "", nome: "")
        stato = StatoJam(codice: codice, padrone: padrone, persone: nuovo.people.compactMap { persone[$0.userID] },
                         coda: coda, corrente: corrente,
                         ospitiAggiungono: nuovo.settings.guestsCanAdd, ospitiControllano: nuovo.settings.guestsCanControl,
                         soloAmiciAggiungono: nuovo.settings.onlyFriendsAdd, amicoDelPadrone: amicoDelPadrone(nuovo),
                         sonoIlPadrone: nuovo.hostID == mioID, invitati: (stato?.invitati ?? []).union(invitatiQui), annuncio: annuncio)
        seguiAutoplay(nuovo)
        Task { [weak self] in await self?.allinea() }
    }

    /// Il lettore suona quello che dice la stanza, dove dovrebbe essere adesso. Ogni secondo, anche: si guarda se la
    /// coda sta finendo (un tentativo andato male si riprova da qui).
    private func allinea() async {
        guard let jam, let ultimo, let lettore else { return }
        let atteso = await jam.expectedPosition()
        let brano = atteso.flatMap { punto in ultimo.queue.first { $0.id == punto.itemID }?.track }
        lettore.allinea(brano: brano, coda: ultimo.queue.map(\.track), automatici: Set(ultimo.queue.filter(\.autoplay).map(\.track.key)),
                        posizione: Double(atteso?.positionMs ?? 0) / 1000, suona: atteso?.playing ?? false)
        rifornisciSeServe()
    }

    // MARK: Riproduzione automatica

    /// Un rifiuto della stanza: si mostra, salvo quelli della riproduzione automatica, che non ha fatto una persona.
    private func rifiutato(_ codice: JamErrorCode) {
        if codice.isAutoplay { return }
        // un server di prima non conosce `queue.autoplay`: la coda finirà com'era, senza un avviso a ogni tentativo
        if codice == .unknownType, let inviato = inviatoAutoplay, Date().timeIntervalSince(inviato) < 10 {
            senzaAutoplay = true
            return
        }
        // un ospite che non è amico di chi ospita, con «Only friends add songs»: si dice quello, non «solo chi ospita»
        // la coda cambiata subito qui (`togliProssimo`, `spostaProssimo`) torna com'è nella stanza
        Task { [weak self] in if let vero = await self?.jam?.state { self?.applica(vero) } }
        if codice == .forbidden, let stato, !stato.sonoIlPadrone, stato.ospitiAggiungono, stato.soloAmiciAggiungono, !stato.amicoDelPadrone {
            dici("Only the host's friends add songs.")
            return
        }
        dici(TestiJam.frase(codice))
    }

    private func dici(_ testo: String) {
        rifiuto = testo
        tokenRifiuto += 1
        let mio = tokenRifiuto
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.tokenRifiuto == mio else { return }
            self.rifiuto = nil
        }
    }

    /// Ogni stato nuovo: un rifornimento partito da una fine della coda che non c'è più (o quando ospitavo io) si
    /// lascia; un «avanti» in attesa passa al brano dopo appena c'è; poi si guarda se serve continuare.
    private func seguiAutoplay(_ nuovo: JamState) {
        if rifornimento != nil, rifornimentoDopo != nuovo.queue.last?.id || !(mioID.map(nuovo.isHost) ?? false) { annullaRifornimento() }
        if let attesa = avantiDa {
            if nuovo.current?.itemID != attesa.voce || Date().timeIntervalSince(attesa.quando) > 15 {
                // la stanza è già andata avanti da sola (ripartita coi consigliati, o qualcuno ha scelto un brano)
                avantiDa = nil
            } else if (nuovo.upcomingCount ?? 0) > 0 {
                avantiDa = nil
                comando { try await $0.skip(.next) }
            }
        }
        rifornisciSeServe()
    }

    /// Se la coda della stanza sta finendo e tocca a me (ospito io), chiedo i consigliati e li mando alla stanza con la
    /// fine della coda che vedevo. La stanza li prende solo da chi ospita, e solo se la sua coda finisce ancora lì: due
    /// Mac (o due dispositivi miei) non aggiungono mai insieme. `subito`: senza aspettare dopo un tentativo vuoto.
    private func rifornisciSeServe(subito: Bool = false) {
        guard !senzaAutoplay, rifornimento == nil, let jam, let mioID, let ultimo, let trovaAltri,
              let fine = ultimo.autoplayAnchor(for: mioID) else { return }
        if !subito, let prima = ultimoTentativo, prima.dopo == fine.id, Date().timeIntervalSince(prima.quando) < Self.attesaFraTentativi { return }
        ultimoTentativo = (fine.id, Date())
        // si continua da quello che la stanza ha suonato: dall'ultimo brano, coi suoi artisti, mai una canzone già passata
        let recenti = ultimo.queue.suffix(30).map(\.track)
        let evitare = sentiteQui.union(ultimo.queue.map { SongIdentity.key($0.track) })
        let artistiRecenti = Set(recenti.suffix(6).map(SongIdentity.artistKey))
        let gusti = Self.gusti(di: recenti)
        tokenRifornimento += 1
        let mio = tokenRifornimento
        rifornimentoDopo = fine.id
        rifornimento = Task { [weak self] in
            let trovati = await trovaAltri(fine.track, evitare, artistiRecenti, gusti, Self.consigliatiPerVolta)
            guard let self, !Task.isCancelled, mio == self.tokenRifornimento else { return }
            self.rifornimento = nil
            self.rifornimentoDopo = nil
            // niente brani senza durata (non passerebbero da soli al successivo e la stanza si fermerebbe) né doppioni
            var viste = evitare
            let buoni = trovati.filter { ($0.duration ?? 0) > 0 && viste.insert(SongIdentity.key($0)).inserted }
            guard !buoni.isEmpty, self.jam === jam else { return }
            self.inviatoAutoplay = Date()
            // se nel frattempo la coda è cambiata in fondo, o la stanza è passata a un altro, la stanza non li prende
            try? await jam.autoplay(tracks: buoni, after: fine.id)
        }
        // un catalogo che non risponde non blocca per sempre: dopo 25 secondi si lascia, e si riprova più tardi
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard let self, mio == self.tokenRifornimento, self.rifornimento != nil else { return }
            self.annullaRifornimento()
        }
    }

    private func annullaRifornimento() {
        tokenRifornimento += 1
        rifornimento?.cancel()
        rifornimento = nil
        rifornimentoDopo = nil
    }

    /// Gli artisti che la stanza ha suonato di più: i consigliati seguono i gusti della stanza, non solo quelli di chi ospita.
    private static func gusti(di brani: [Track]) -> [ArtistRef] {
        var conti: [String: (artista: ArtistRef, volte: Int)] = [:]
        for brano in brani {
            guard let artista = brano.artists.first else { continue }
            let chiave = SongIdentity.artistKey(brano)
            conti[chiave] = (artista, (conti[chiave]?.volte ?? 0) + 1)
        }
        return conti.values.sorted { $0.volte > $1.volte }.prefix(6).map(\.artista)
    }

    private func persona(_ p: JamPerson) -> Persona {
        let colore = Converti.colore(p.accent) ?? Converti.tinta(p.userID)
        // l'anello della foto arriva già con le regole del server: si disegna com'è (PannelloJam, `FotoPersona`)
        return Persona(id: p.userID, handle: p.handle, nome: p.displayName, foto: Converti.media(p.avatar, client),
                       colore: colore, amicizia: p.userID == mioID ? .io : .nessuno, anello: Converti.anello(p.avatarRing, tinta: colore))
    }

    private func comando(_ lavoro: @escaping @Sendable (JamClient) async throws -> Void) {
        guard let jam else { return }
        Task { [weak self] in
            do { try await lavoro(jam) } catch { self?.dici(TestiJam.frase(error)) }
        }
    }
}

// MARK: - I comandi del lettore vanno alla stanza

extension JamVera: Stanza {
    func suona(da posizione: Double) { comando { try await $0.play(position: posizione) } }
    func pausa() { comando { try await $0.pause() } }
    func vai(a posizione: Double) { comando { try await $0.seek(to: posizione) } }
    func avanti() {
        // sull'ultimo brano «avanti» non ha dove andare: se tocca a me continuare la musica, i consigliati si chiedono
        // subito e si passa al primo appena entra in coda (`seguiAutoplay`)
        if let ultimo, let mioID, let corrente = ultimo.current, ultimo.upcomingCount == 0, ultimo.isHost(mioID),
           !senzaAutoplay, trovaAltri != nil {
            avantiDa = (corrente.itemID, Date())
            rifornisciSeServe(subito: true)
            return
        }
        comando { try await $0.skip(.next) }
    }
    func indietro() { comando { try await $0.skip(.previous) } }

    /// Se posso comandare la musica: chi ospita sempre, gli altri se chi ospita lo permette.
    private var comandoIo: Bool {
        guard let ultimo, let mioID else { return false }
        return ultimo.isHost(mioID) || ultimo.settings.guestsCanControl
    }

    /// Dove cominciano i prossimi nella coda della stanza: dopo il brano in corso, o dall'inizio se non suona niente.
    /// Lo stesso conto del lettore (`Lettore.prossimi`), che ha la stessa coda.
    private static func inizioProssimi(_ s: JamState) -> Int {
        s.current.flatMap { c in s.queue.firstIndex { $0.id == c.itemID } }.map { $0 + 1 } ?? 0
    }

    /// La coda cambiata subito anche qui, prima che la stanza risponda: se no il lettore, allineato ogni secondo, la
    /// rimetterebbe com'era per un attimo. Il prossimo stato della stanza la sostituisce comunque.
    private func cambiaSubito(_ nuovo: JamState) {
        ultimo = nuovo
        lettore?.cambiaCodaDellaStanza(nuovo.queue.map(\.track), automatici: Set(nuovo.queue.filter(\.autoplay).map(\.track.key)))
        Task { [weak self] in await self?.allinea() }
    }

    func togliProssimo(_ posto: Int) {
        guard var nuovo = ultimo else { return }
        let dove = Self.inizioProssimi(nuovo) + posto
        guard nuovo.queue.indices.contains(dove) else { return }
        let voce = nuovo.queue[dove]
        // chi non comanda toglie solo i brani messi da lui (le stesse regole della stanza)
        guard comandoIo || (voce.addedBy != nil && voce.addedBy == mioID) else {
            dici("Only the host changes the queue.")
            return
        }
        nuovo.queue.remove(at: dove)
        cambiaSubito(nuovo)
        comando { try await $0.remove(id: voce.id) }
    }

    func spostaProssimo(da: Int, a: Int) {
        guard comandoIo else { dici("Only the host changes the queue."); return }
        guard var nuovo = ultimo else { return }
        let inizio = Self.inizioProssimi(nuovo)
        var voci = Array(nuovo.queue.dropFirst(inizio))
        guard voci.indices.contains(da), da != a else { return }
        let voce = voci.remove(at: da)
        let posto = min(voci.count, max(0, a))
        voci.insert(voce, at: posto)
        // la stanza vuole l'elemento dopo cui metterlo: quello prima nei prossimi, o il brano in corso, o niente (in cima)
        let dopo = posto > 0 ? voci[posto - 1].id : (inizio > 0 ? nuovo.queue[inizio - 1].id : nil)
        nuovo.queue = Array(nuovo.queue.prefix(inizio)) + voci
        cambiaSubito(nuovo)
        comando { try await $0.move(id: voce.id, after: dopo) }
    }

    func svuotaProssimi() {
        guard var nuovo = ultimo else { return }
        let inizio = Self.inizioProssimi(nuovo)
        let via = nuovo.queue.dropFirst(inizio).filter { comandoIo || ($0.addedBy != nil && $0.addedBy == mioID) }
        guard !via.isEmpty else { dici("Only the host changes the queue."); return }
        let ids = Set(via.map(\.id))
        nuovo.queue.removeAll { ids.contains($0.id) }
        cambiaSubito(nuovo)
        comando { jam in for voce in via { try await jam.remove(id: voce.id) } }
    }

    func salta(a brano: Track) {
        guard comandoIo else { dici("Only the host picks what plays."); return }
        guard let ultimo else { return }
        let inizio = Self.inizioProssimi(ultimo)
        let voci = ultimo.queue
        guard let voce = voci.dropFirst(inizio).first(where: { $0.track.key == brano.key }) ?? voci.first(where: { $0.track.key == brano.key }) else { return }
        comando { try await $0.skip(.item(voce.id)) }
    }

    func suonaSubito(_ brano: Track) {
        // chi non comanda la musica non la cambia: prima il brano toccato finiva in coda in silenzio e il salto veniva
        // rifiutato. Per proporlo c'è «Add to queue»
        guard comandoIo else {
            dici("The host picks. Use Add to queue.")
            return
        }
        let qualcosaSuona = ultimo?.current != nil
        comando { jam in
            try await jam.add(tracks: [brano], next: true)
            if qualcosaSuona { try await jam.skip(.next) } else { try await jam.play() }
        }
    }

    func aggiungi(_ brano: Track, subito dopo: Bool) {
        if let stato, !stato.possoAggiungere {
            dici(stato.ospitiAggiungono ? "Only the host's friends add songs." : "Only the host adds songs.")
            return
        }
        comando { try await $0.add(tracks: [brano], next: dopo) }
    }
}

extension AnnuncioStanza {
    /// `testo` tagliato a `massimo` code point, come li conta il server (`JamListing.clipped`), fra un carattere e
    /// l'altro: un'emoji fatta di più pezzi non resta a metà. Per il campo che si scrive e per quello che parte.
    static func taglia(_ testo: String, _ massimo: Int) -> String { JamListing.clipped(testo, to: massimo) }
}

/// Le frasi della jam, in parole semplici.
enum TestiJam {
    /// Una stanza aperta col titolo su un server che non conosce ancora i titoli: si apre, il titolo no.
    static let senzaTitoli = "This server doesn't support room titles yet"

    static func frase(_ codice: JamErrorCode) -> String {
        switch codice {
        case .forbidden: "Only the host can do that in this jam."
        case .queueFull: "The queue is full."
        case .emptyQueue, .nothingPlaying: "Add a song to the jam first."
        case .endOfQueue: "That's the last song in the queue."
        case .notFound: "That song isn't in the queue anymore."
        default: "The jam didn't accept that. Try again."
        }
    }

    static func frase(_ errore: Error) -> String {
        if let api = errore as? APIError {
            switch api {
            case .notFound: return "There's no jam with that code."
            case .forbidden: return "You can't join this jam."
            case .networkDown: return "Can't reach the server."
            case .unauthorized: return "Sign in again to join a jam."
            default: break
            }
            if api.hostedJamCode != nil { return "You're already hosting a jam." }
        }
        if case JamError.closed(let perche) = errore {
            switch perche {
            case .notFound, .ended: return "There's no jam with that code."
            case .kicked: return "You can't join this jam."
            case .roomFull: return "This jam is full."
            case .sessionExpired: return "Sign in again to join a jam."
            default: break
            }
        }
        return "Something went wrong with the jam. Try again."
    }
}
