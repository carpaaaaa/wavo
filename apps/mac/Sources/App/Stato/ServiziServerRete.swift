import Foundation
import PlayerCloud
import PlayerModels

// Chi segue chi, le reazioni, le novità e il registro delle playlist sul server.
//
// Niente richieste periodiche: quello che serve (le novità, le reazioni arrivate al brano in corso) viaggia dentro il
// controllo che l'app già fa (`GET /v1/me/pulse`, vedi `Server.controlloPeriodico`), i numeri e lo stato di chi si
// guarda stanno già nel suo profilo (`ricorda`), la mia reazione a un brano sta già nell'elenco degli amici in ascolto.
// Quello che si legge qui sotto viene da lì: le pagine non fanno richieste in più.

@MainActor @Observable
final class ServerRete: ServizioRete {
    private unowned let server: Server
    @ObservationIgnored private var client: APIClient { server.client }

    /// Il server conosce queste funzioni: lo dicono il pulse (campo `reactions`) e i profili (campo `follow`).
    /// Prima di saperlo (e con un server di prima) le pagine non mostrano niente di tutto questo.
    private(set) var disponibile = false

    private var reti: [String: ReteProfilo] = [:]
    private var io: String?
    /// La mia reazione per amico: il brano a cui l'ho data e il segno.
    private var date: [String: (brano: String, segno: Reazione)] = [:]
    private var chiuse: Set<String> = []
    private(set) var ricevute: ReazioniRicevute?
    private(set) var ascoltatori = Ascoltatori.nessuno
    private(set) var novita: [Novita] = []
    var novitaDaLeggere: Int { novita.filter { !$0.letta }.count }
    @ObservationIgnored private var impostazioniLette: ImpostazioniRete?

    init(server: Server) { self.server = server }

    func dimentica() {
        reti = [:]
        io = nil
        date = [:]
        chiuse = []
        ricevute = nil
        ascoltatori = .nessuno
        novita = []
        impostazioniLette = nil
        disponibile = false
    }

    // MARK: Quello che arriva da altre letture

    /// Un profilo appena letto (`GET /v1/users/:handle`): i numeri e cosa siamo l'uno per l'altro.
    func ricorda(_ utente: PlayerCloud.PublicUser) {
        guard let follow = utente.follow else { return }
        disponibile = true
        reti[utente.profile.handle] = ReteProfilo(seguaci: utente.followers, seguiti: utente.following, seguo: follow.following,
                                                  miSegue: follow.followsYou, puoSeguire: follow.canFollow)
    }

    /// Il mio profilo appena letto (`GET /v1/me`): i miei numeri e le impostazioni.
    func ricorda(me: Me) {
        io = me.user.profile.handle
        reti[me.user.profile.handle] = ReteProfilo(seguaci: me.counts.followers, seguiti: me.counts.following, puoSeguire: false)
        impostazioniLette = Self.impostazioni(me.user.privacy)
    }

    /// Gli amici in ascolto appena letti: la mia reazione a quello che suona e se la persona le accetta.
    func ricorda(attivita voci: [ActivityEntry]) {
        for voce in voci {
            let id = voce.user.id
            // quello che dice il server è la verità: se non ho reazioni a questo brano, non ne ho
            date[id] = voce.myReaction.flatMap { Reazione(rawValue: $0.rawValue) }.map { (voce.track.key, $0) }
            if voce.canReact { chiuse.remove(id) } else { chiuse.insert(id) }
        }
    }

    /// Il controllo periodico appena arrivato: le novità sociali e le reazioni sul brano di adesso.
    func leggi(_ pulse: Pulse) {
        if pulse.supportsSocial { disponibile = true }
        ricevute = pulse.reactions.flatMap { corrente -> ReazioniRicevute? in
            var conteggi: [Reazione: Int] = [:]
            for (segno, quante) in corrente.counts { if let r = Reazione(rawValue: segno.rawValue) { conteggi[r] = quante } }
            let ricevute = ReazioniRicevute(brano: corrente.trackKey, conteggi: conteggi)
            return ricevute.totale > 0 ? ricevute : nil
        }
        novita = pulse.notifications.items.compactMap(novita(da:))
        let gente = Ascoltatori(quanti: pulse.listeners.count,
                                persone: pulse.listeners.people.map { Converti.persona($0.user, .nessuno, client) })
        if gente != ascoltatori { ascoltatori = gente }
    }

    // MARK: Ascoltare insieme

    func sessione(di persona: Persona) async throws -> SessioneInsieme? {
        let client = self.client
        do {
            let s = try await client.listeningSession(handle: persona.handle)
            var chi = persona
            chi.nome = s.host.displayName
            return SessioneInsieme(persona: chi, brano: s.track, suona: s.playing, posizione: Double(s.positionMs) / 1000,
                                   letta: Date(), ascoltatori: s.listeners)
        } catch let api as APIError {
            if case .notFound = api { return nil }
            throw Avviso(Self.testo(api, handle: persona.handle))
        }
    }

    func lasciaSessione(di persona: Persona) async {
        try? await client.leaveListeningSession(handle: persona.handle)
    }

    private func novita(da notifica: AppNotification) -> Novita? {
        let persona = notifica.from.map { Converti.persona($0, .nessuno, client) }
        switch notifica.payload {
        case .follow(let quanti):
            return Novita(id: notifica.id, tipo: .segue(quanti: quanti), persona: persona, quando: notifica.createdAt.date, letta: notifica.read)
        case .songReaction(let chiave, let titolo, let artista, let quanti, let segni):
            var tutti: [Reazione: Int] = [:]
            for (segno, quante) in segni { if let r = Reazione(rawValue: segno.rawValue) { tutti[r] = quante } }
            return Novita(id: notifica.id, tipo: .reazione(brano: chiave, titolo: titolo, artista: artista, quanti: quanti, segni: tutti),
                          persona: persona, quando: notifica.createdAt.date, letta: notifica.read)
        case .recapShared:
            return Novita(id: notifica.id, tipo: .anno, persona: persona, quando: notifica.createdAt.date, letta: notifica.read)
        default:
            return nil
        }
    }

    // MARK: Seguire

    func rete(di handle: String) -> ReteProfilo? { reti[HandleRules.normalize(handle)] }

    func segui(_ handle: String) async throws {
        let handle = HandleRules.normalize(handle)
        do {
            try await client.follow(handle: handle)
        } catch {
            throw Avviso(Self.testo(error, handle: handle))
        }
        if var rete = reti[handle], !rete.seguo {
            rete.seguo = true
            rete.seguaci = rete.seguaci.map { $0 + 1 }
            reti[handle] = rete
        }
        if let io, var mia = reti[io] { mia.seguiti = mia.seguiti.map { $0 + 1 }; reti[io] = mia }
    }

    func smettiDiSeguire(_ handle: String) async throws {
        let handle = HandleRules.normalize(handle)
        try await alServer(handle: handle) { try await client.unfollow(handle: handle) }
        if var rete = reti[handle], rete.seguo {
            rete.seguo = false
            rete.seguaci = rete.seguaci.map { max(0, $0 - 1) }
            reti[handle] = rete
        }
        if let io, var mia = reti[io] { mia.seguiti = mia.seguiti.map { max(0, $0 - 1) }; reti[io] = mia }
    }

    func persone(_ elenco: ElencoRete, di handle: String, dopo: String?) async throws -> PaginaPersoneRete {
        let handle = HandleRules.normalize(handle)
        let pagina = try await alServer(handle: handle) {
            elenco == .seguaci
                ? try await client.followers(handle: handle, cursor: dopo, limit: 30)
                : try await client.following(handle: handle, cursor: dopo, limit: 30)
        }
        let voci = pagina.items.map { riga in
            PersonaRete(persona: Converti.persona(riga.user, riga.user.id == server.account.account?.id ? .io : .nessuno, client),
                        dal: riga.since.date, seguo: riga.following)
        }
        return PaginaPersoneRete(voci: voci, dopo: pagina.nextCursor)
    }

    func togliSeguace(_ id: String) async throws {
        try await alServer { try await client.removeFollower(userID: id) }
        if let io, var mia = reti[io] { mia.seguaci = mia.seguaci.map { max(0, $0 - 1) }; reti[io] = mia }
    }

    // MARK: Reazioni

    func reazione(di amico: String, brano: String) -> Reazione? {
        guard let voce = date[amico], voce.brano == brano else { return nil }
        return voce.segno
    }

    func puoReagire(a amico: String) -> Bool { disponibile && !chiuse.contains(amico) }

    func reagisci(a amico: Persona, brano: Track, con reazione: Reazione?) async throws {
        let prima = date[amico.id]
        // subito sulla pagina; se il server rifiuta si torna com'era
        date[amico.id] = reazione.map { (brano.key, $0) }
        do {
            if let reazione {
                try await client.react(handle: amico.handle, trackKey: brano.key, with: SongReaction(rawValue: reazione.rawValue))
            } else {
                try await client.removeReaction(handle: amico.handle, trackKey: brano.key)
            }
        } catch {
            date[amico.id] = prima
            // «non permesso» e «quel brano non c'è più» sono lo stesso 404: si dice la cosa che di solito è successa
            if let api = error as? APIError, case .notFound = api {
                throw Avviso("\(amico.nome) moved on to another song. Try again.")
            }
            throw Avviso(Self.testo(error, handle: amico.handle))
        }
    }

    // MARK: Novità

    func segnaLette() async {
        guard novitaDaLeggere > 0, let ultima = novita.map(\.quando).max() else { return }
        // fino all'ultima novità sociale: gli inviti alle jam e le altre notifiche più recenti non si toccano
        try? await client.markNotificationsRead(upTo: ServerTime(ultima))
        novita = novita.map { var n = $0; n.letta = true; return n }
    }

    // MARK: Impostazioni

    static func impostazioni(_ p: PrivacySettings) -> ImpostazioniRete {
        let chiAscolta: ImpostazioniRete.ChiAscolta = switch p.listenAlong {
        case .everyone: .tutti
        case .friendsAndFollowers: .amiciESeguaci
        case .off: .nessuno
        default: .amici
        }
        return ImpostazioniRete(chiMiSegue: p.followPolicy == .nobody ? .nessuno : .tutti, mostraNumeri: p.showFollowCounts,
                                chiReagisce: p.songReactions == .off ? .nessuno : p.songReactions == .followers ? .amiciESeguaci : .amici,
                                chiAscolta: chiAscolta)
    }

    func impostazioni() async throws -> ImpostazioniRete {
        // già lette col profilo (`ricorda(me:)`) o con le scelte di riservatezza: nessuna richiesta in più
        if let impostazioniLette { return impostazioniLette }
        let client = self.client
        let me = try await alServer { try await client.me() }
        ricorda(me: me)
        return Self.impostazioni(me.user.privacy)
    }

    func salva(_ nuove: ImpostazioniRete) async throws {
        let client = self.client
        let prima = try await impostazioni()
        guard prima != nuove else { return }
        var patch = PrivacyPatch()
        if prima.chiMiSegue != nuove.chiMiSegue { patch.followPolicy = nuove.chiMiSegue == .nessuno ? .nobody : .everyone }
        if prima.mostraNumeri != nuove.mostraNumeri { patch.showFollowCounts = nuove.mostraNumeri }
        if prima.chiReagisce != nuove.chiReagisce {
            patch.songReactions = switch nuove.chiReagisce { case .amici: .friends; case .amiciESeguaci: .followers; case .nessuno: .off }
        }
        if prima.chiAscolta != nuove.chiAscolta {
            patch.listenAlong = switch nuove.chiAscolta {
            case .tutti: .everyone
            case .amiciESeguaci: .friendsAndFollowers
            case .amici: .friends
            case .nessuno: .off
            }
        }
        let salvato = try await alServer { try await client.updateProfile(ProfilePatch(privacy: patch)) }
        ricorda(me: salvato)
    }

    // MARK: Registro

    func attivita(playlist id: String, dopo: String?) async throws -> PaginaAttivita {
        let pagina = try await alServer { try await client.playlistActivity(id: id, cursor: dopo, limit: 30) }
        let voci = pagina.items.map { riga in
            VoceAttivita(id: riga.id, tipo: Self.tipo(riga.kind), persona: riga.user.map { Converti.persona($0, .nessuno, client) },
                         bersaglio: riga.target.map { Converti.persona($0, .nessuno, client) }, quanti: riga.count,
                         titoli: riga.tracks.map(\.title), quando: riga.updatedAt.date)
        }
        return PaginaAttivita(voci: voci, dopo: pagina.nextCursor)
    }

    private static func tipo(_ tipo: PlaylistActivityKind) -> VoceAttivita.Tipo {
        switch tipo {
        case .add: .aggiunto
        case .remove: .tolto
        case .move: .spostato
        case .join: .entrato
        default: .uscito
        }
    }

    /// Gli errori di questo servizio in parole semplici; il resto lo dice `Testi`.
    private static func testo(_ errore: Error, handle: String) -> String {
        if let api = errore as? APIError {
            switch api.code ?? "" {
            case "follows_closed": return "@\(handle) isn't taking new followers."
            case "following_full": return "You follow as many people as you can. Unfollow someone first."
            case "reactions_full": return "This song already has all the reactions it can hold."
            case "self_follow": return "That's you."
            default: break
            }
        }
        return Testi.errore(errore, handle: handle)
    }
}
