import Foundation
import PlayerCloud
import PlayerModels

/// La jam vera: una stanza sul server, la sua coda e il suo tempo. Il lettore di questo Mac la segue.
///
/// Il server tiene il tempo: dice dove era la riproduzione a una certa ora sua, e il client, che conosce lo scarto fra
/// il suo orologio e quello del server, calcola dove dovrebbe essere adesso. Ogni secondo il lettore viene allineato
/// (`Lettore.allinea`): sotto il secondo e mezzo di scarto non si tocca niente, sopra si salta.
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
    /// Il titolo, la riga e se è pubblica: non passano dal WebSocket, si tengono qui e si rimettono in ogni stato.
    @ObservationIgnored private var annuncio = AnnuncioStanza()
    /// Un comando rifiutato dalla stanza (per esempio un ospite che non può comandare), da mostrare una volta.
    private(set) var rifiuto: String?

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
            // se ne ospito già una, ci rientro. Un titolo senza il diritto alle stanze pubbliche dice il suo perché
            // (`supporters_only`), non «You can't join this jam.»
            guard let codice = errore.hostedJamCode else {
                throw errore.isSupportersOnly || errore.isMembersOnly ? Testi.avviso(errore) : Avviso(TestiJam.frase(errore))
            }
            try await nuova.join(code: codice)
            rientrata = true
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
        smetti()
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

    func invita(_ persone: [String]) async throws {
        guard let codice = stato?.codice else { return }
        _ = try await client.inviteToJam(code: codice, userIDs: persone)
        stato?.invitati.formUnion(persone)
    }

    /// «Listen with me»: una sequenza sola e aspettata, perché ogni passo vuole che il precedente sia arrivato alla stanza.
    /// La stanza è la mia (la apro, o uso quella che ospito già), oppure una in cui posso comandare. Se sono ospite e non
    /// posso comandare non si cambia la musica di un altro: lo dice.
    /// Il brano entra subito dopo quello in corso, parte da zero e si porta dov'è arrivata l'altra persona; poi parte
    /// l'invito. Lei entra solo quando lo accetta: qui non si dice mai che c'è già.
    func ascolta(con persona: Persona, brano: Track, posizione: Double) async throws {
        let partenza = Date()
        if let attuale = stato, !attuale.sonoIlPadrone, !attuale.ospitiControllano {
            throw Avviso("You're in someone else's jam. Leave it first to listen with \(persona.nome).")
        }
        if stato == nil { try await apri() }
        guard let jam, !codice.isEmpty else { throw Avviso("Couldn't open a jam. Try again.") }
        do {
            let prima = Set(await jam.state?.queue.map(\.id) ?? [])
            try await jam.add(tracks: [brano], next: true)
            // il brano nuovo si riconosce dall'id: aspettato dal primo stato che lo contiene
            var nuovo: PlaylistItem?
            for _ in 0..<60 where nuovo == nil {
                nuovo = await jam.state?.queue.first { !prima.contains($0.id) && $0.track.key == brano.key }
                if nuovo == nil { try? await Task.sleep(for: .milliseconds(50)) }
            }
            guard let nuovo else { throw Avviso("The jam didn't take the song. Try again.") }
            try await jam.skip(.item(nuovo.id))
            // il tempo passato fra il tocco e adesso: lei è andata avanti
            let dove = posizione + Date().timeIntervalSince(partenza)
            try await jam.seek(to: brano.duration.map { min(dove, $0) } ?? dove)
            _ = try await client.inviteToJam(code: codice, userIDs: [persona.id])
            stato?.invitati.insert(persona.id)
        } catch let avviso as Avviso {
            throw avviso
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
                case .error(let codice): self.rifiuto = TestiJam.frase(codice)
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
        jam = nil
        ultimo = nil
        stato = nil
        codice = ""
        annuncio = AnnuncioStanza()
        if lettore?.stanza === self { lettore?.stanza = nil }
    }

    /// Lo stato della stanza nella forma delle pagine, e subito il lettore allineato.
    private func applica(_ nuovo: JamState) {
        // la stanza passa a me (chi ospitava è uscito): titolo, riga e pubblica possono essere cambiati da quando sono
        // entrato, e la matita e `imposta` (che manda solo quello che cambia) li vogliono come sono adesso
        if let prima = stato, !prima.sonoIlPadrone, nuovo.hostID == mioID { Task { [weak self] in await self?.leggiAnnuncio() } }
        ultimo = nuovo
        let persone = Dictionary(nuovo.people.map { ($0.userID, persona($0)) }, uniquingKeysWith: { a, _ in a })
        let coda = nuovo.queue.map { voce in
            VoceRaccolta(id: voce.id, brano: voce.track, aggiuntoDa: voce.addedBy.flatMap { persone[$0] }, aggiuntoIl: voce.addedAt.date)
        }
        let corrente = nuovo.current.flatMap { attuale in nuovo.queue.first { $0.id == attuale.itemID }?.track }
        let padrone = persone[nuovo.hostID] ?? Persona(id: nuovo.hostID, handle: "", nome: "")
        stato = StatoJam(codice: codice, padrone: padrone, persone: nuovo.people.compactMap { persone[$0.userID] },
                         coda: coda, corrente: corrente,
                         ospitiAggiungono: nuovo.settings.guestsCanAdd, ospitiControllano: nuovo.settings.guestsCanControl,
                         sonoIlPadrone: nuovo.hostID == mioID, invitati: stato?.invitati ?? [], annuncio: annuncio)
        Task { [weak self] in await self?.allinea() }
    }

    /// Il lettore suona quello che dice la stanza, dove dovrebbe essere adesso.
    private func allinea() async {
        guard let jam, let ultimo, let lettore else { return }
        let atteso = await jam.expectedPosition()
        let brano = atteso.flatMap { punto in ultimo.queue.first { $0.id == punto.itemID }?.track }
        lettore.allinea(brano: brano, coda: ultimo.queue.map(\.track),
                        posizione: Double(atteso?.positionMs ?? 0) / 1000, suona: atteso?.playing ?? false)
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
            do { try await lavoro(jam) } catch { self?.rifiuto = TestiJam.frase(error) }
        }
    }
}

// MARK: - I comandi del lettore vanno alla stanza

extension JamVera: Stanza {
    func suona(da posizione: Double) { comando { try await $0.play(position: posizione) } }
    func pausa() { comando { try await $0.pause() } }
    func vai(a posizione: Double) { comando { try await $0.seek(to: posizione) } }
    func avanti() { comando { try await $0.skip(.next) } }
    func indietro() { comando { try await $0.skip(.previous) } }

    func suonaSubito(_ brano: Track) {
        let qualcosaSuona = ultimo?.current != nil
        comando { jam in
            try await jam.add(tracks: [brano], next: true)
            if qualcosaSuona { try await jam.skip(.next) } else { try await jam.play() }
        }
    }

    func aggiungi(_ brano: Track, subito dopo: Bool) {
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
