import Foundation
import PlayerCloud
import PlayerModels

// Amici, profili, riservatezza e classifica sul server.

@MainActor
final class ServerSociale: ServizioSociale {
    /// Quanto dura una sessione privata accesa dalle pagine: il server vuole un'ora di fine, le pagine un interruttore.
    static let durataSessionePrivata: TimeInterval = 6 * 3600

    private unowned let server: Server
    private var client: APIClient { server.client }

    /// L'ultimo profilo privato letto: chi sono, la riservatezza com'è sul server, i legami com'erano.
    private var io: PrivateUser?
    /// I miei bonus come li ha detti il server l'ultima volta (nullo per un server di prima).
    private var perks: Perks?
    /// Vero se ho i bonus dei membri per scrivere sul server (temi, immagine dietro la scheda, stanze col titolo): solo se
    /// lo dice il server. Un server di prima (`perks` nullo) non conosce i bonus: per le scritture vale come non membro,
    /// anche con i badge giusti, se no rifiuterebbe o butterebbe quello che si sceglie.
    private var sonoMembro: Bool { perks?.member ?? false }
    /// L'ultimo quadro di amici e richieste: dice a ogni persona che amicizia c'è.
    private var quadro: FriendsOverview?
    /// Quando il quadro è arrivato dal server.
    private var quadroIl: Date?

    init(server: Server) { self.server = server }

    func ricorda(_ user: PrivateUser) { io = user }

    func dimentica() {
        io = nil
        quadro = nil
        quadroIl = nil
    }

    // MARK: Amicizie

    private func rileggiQuadro() async throws -> FriendsOverview {
        let letto = try await alServer { try await client.friends() }
        quadro = letto
        quadroIl = Date()
        return letto
    }

    private func amicizia(_ id: String) -> StatoAmicizia {
        if id == io?.id { return .io }
        guard let quadro else { return .nessuno }
        if quadro.friends.contains(where: { $0.id == id }) { return .amico }
        if quadro.incoming.contains(where: { $0.user.id == id }) { return .richiestaRicevuta }
        if quadro.outgoing.contains(where: { $0.user.id == id }) { return .richiestaInviata }
        return .nessuno
    }

    private func persona(_ utente: CompactUser) -> Persona {
        Converti.persona(utente, amicizia(utente.id), client)
    }

    func amiciInAscolto() async throws -> [AmicoInAscolto] {
        amiciInAscolto(da: try await alServer { try await client.friendsActivity() })
    }

    /// Gli amici in ascolto da voci già arrivate (per esempio col controllo periodico, `Server.controlloPeriodico`).
    func amiciInAscolto(da voci: [ActivityEntry]) -> [AmicoInAscolto] {
        // la mia reazione a quello che suona (src: ServiziServerRete) arriva con la stessa risposta
        server.rete.ricorda(attivita: voci)
        return voci.map { voce in
            let p = Converti.persona(voce.user, .amico, client)
            return AmicoInAscolto(id: p.id, nome: p.nome, handle: p.handle, foto: p.foto, colore: p.colore, brano: voce.track, suona: voce.playing,
                                  vivo: Converti.vivo(voce))
        }
    }

    func amici() async throws -> [Persona] {
        amici(da: try await rileggiQuadro())
    }

    /// Gli amici per le pagine che li usano solo per dare un nome a chi ha messo un brano (le playlist): quelli letti da
    /// meno di due minuti senza chiedere, se no si rileggono; senza rete gli ultimi che si sanno.
    func amiciRecenti() async -> [Persona] {
        if let quadro, let quadroIl, Date().timeIntervalSince(quadroIl) < 120 { return amici(da: quadro) }
        if let letto = try? await rileggiQuadro() { return amici(da: letto) }
        return amiciInMemoria
    }

    /// Gli ultimi amici letti, subito e senza rete (vuoto se non si sono mai letti).
    var amiciInMemoria: [Persona] { quadro.map(amici(da:)) ?? [] }

    private func amici(da quadro: FriendsOverview) -> [Persona] {
        quadro.friends.map { amico in
            var persona = Converti.persona(amico.user, .amico, client)
            persona.vivo = Converti.vivo(status: amico.status, note: amico.note)
            return persona
        }
    }

    func richieste() async throws -> [RichiestaAmicizia] {
        let letto = try await rileggiQuadro()
        return letto.incoming.map { RichiestaAmicizia(id: $0.id, persona: Converti.persona($0.user, .richiestaRicevuta, client), ricevuta: true) }
            + letto.outgoing.map { RichiestaAmicizia(id: $0.id, persona: Converti.persona($0.user, .richiestaInviata, client), ricevuta: false) }
    }

    func chiediAmicizia(handle scritto: String) async throws {
        let handle = HandleRules.normalize(scritto)
        guard !handle.isEmpty else { throw Avviso("Enter the name of the person you want to add.") }
        if handle == io?.handle { throw Avviso("That's you.") }
        _ = try await alServer(handle: handle) { try await client.requestFriend(handle: handle) }
        quadro = nil
    }

    /// `id` è quello della richiesta (dalla pagina Amici) o quello della persona (dal suo profilo).
    private func richiesta(_ id: String, ricevuta: Bool) async throws -> String {
        func cerca(_ q: FriendsOverview) -> String? {
            let elenco = ricevuta ? q.incoming : q.outgoing
            return elenco.first { $0.id == id || $0.user.id == id }?.id
        }
        if let quadro, let trovata = cerca(quadro) { return trovata }
        guard let trovata = cerca(try await rileggiQuadro()) else { throw Avviso("This request isn't there anymore.") }
        return trovata
    }

    func rispondi(richiesta id: String, accetta: Bool) async throws {
        let vera = try await richiesta(id, ricevuta: true)
        if accetta {
            _ = try await alServer { try await client.acceptFriendRequest(id: vera) }
        } else {
            try await alServer { try await client.declineFriendRequest(id: vera) }
        }
        quadro = nil
    }

    func annulla(richiesta id: String) async throws {
        let vera = try await richiesta(id, ricevuta: false)
        try await alServer { try await client.withdrawFriendRequest(id: vera) }
        quadro = nil
    }

    func rimuoviAmico(_ id: String) async throws {
        try await alServer { try await client.removeFriend(userID: id) }
        quadro = nil
    }

    func cercaPersone(_ testo: String) async throws -> [Persona] {
        let cercato = testo.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        guard cercato.count >= 2 else { return [] }
        if quadro == nil { _ = try? await rileggiQuadro() }
        return try await alServer { try await client.searchUsers(cercato) }.map(persona)
    }

    // MARK: Profili

    func profilo(handle: String?) async throws -> Profilo {
        if let handle, HandleRules.normalize(handle) != io?.handle {
            return try await altro(HandleRules.normalize(handle))
        }
        return try await mio()
    }

    func anteprimaLegame(handle: String, url: URL) async -> AnteprimaLegame? {
        // un errore (non è nel profilo, troppe richieste, rete giù) vale come «nessuna anteprima»: la pillola resta com'è
        guard let anteprima = try? await client.linkPreview(handle: handle, url: url.absoluteString) else { return nil }
        return AnteprimaLegame(anteprima)
    }

    /// Il mio diritto ai bonus com'è adesso sul server, con una richiesta sola (`GET /v1/me`): il controllo leggero di
    /// `Server.rileggiDiritto`. Nullo se la lettura non riesce (rete giù, server che non risponde). Non tocca `io` né
    /// `perks`: se il diritto è cambiato, chi chiama rilegge il profilo intero (`mio()`), che li aggiorna insieme. Così il
    /// foglio aperto confronta sempre il salvataggio con il profilo che ha visto. Tutti e due i diritti: i bonus dei membri
    /// e le stanze pubbliche (che vengono con qualsiasi sostegno, anche un caffè solo).
    func diritto() async -> Diritto? {
        guard let me = try? await client.me() else { return nil }
        return Diritto(membro: me.perks?.member ?? false, stanze: me.perks?.rooms ?? false)
    }

    private func mio() async throws -> Profilo {
        let client = self.client
        let me = try await alServer { try await client.me() }
        io = me.user
        server.rete.ricorda(me: me)
        let handle = me.user.handle
        async let numeri = try? client.myStats()
        async let liste = try? Pagination.collect(maxItems: 30) { try await client.userPlaylists(handle: handle, cursor: $0) }
        var profilo = base(me.user.profile)
        profilo.amicizia = .io
        // il mio diritto ai bonus lo dice il server (`perks.member`). Un server di prima non lo manda e non conosce i bonus:
        // il mio profilo vale come non membro (foglio coi lucchetti, stanze senza titolo), qualunque badge abbia. Le stanze
        // pubbliche: `perks.rooms`; un server che manda solo `member` le dava ai membri (PlayerCloud lo legge così)
        profilo.membro = me.perks?.member ?? false
        profilo.stanzePubbliche = me.perks?.rooms ?? false
        perks = me.perks
        profilo.amici = me.counts.friends
        // con «Show profile views» spento il numero sparisce anche dal mio profilo (il server me lo manda comunque)
        profilo.visite = me.user.privacy.showViews ? me.user.views : nil
        profilo.discord = me.user.privacy.showDiscord ? me.user.discord?.username : nil
        profilo.vivo = Converti.vivo(status: me.user.status, note: me.user.note)
        // la scheda dell'ascolto sul mio profilo compare solo se gli amici lo vedrebbero: condivisione accesa e niente sessione privata
        profilo.vivo.condivide = me.user.privacy.shareListening != .off && (me.user.privacy.privateUntil?.date ?? .distantPast) <= Date()
        if let numeri = await numeri {
            profilo.oreStagione = numeri.season.seconds / 3600
            profilo.postoStagione = numeri.season.rank
            profilo.giorniDiFila = numeri.streakDays
            profilo.progressi = Profilo.Progressi(minuti: numeri.totalSeconds / 60, serie: numeri.streakDays,
                                                  follower: numeri.topPlaylistFollowers, stanze: numeri.roomsHosted)
        }
        profilo.playlist = schede(await liste ?? [])
        return profilo
    }

    private func altro(_ handle: String) async throws -> Profilo {
        let client = self.client
        let utente = try await alServer(handle: handle) { try await client.user(handle: handle) }
        server.rete.ricorda(utente)
        async let numeri = try? client.userStats(handle: handle)
        async let liste = try? Pagination.collect(maxItems: 30) { try await client.userPlaylists(handle: handle, cursor: $0) }
        async let tavola = try? client.leaderboard(limit: 100)
        var profilo = base(utente.profile)
        profilo.amicizia = switch utente.relation {
        case .me: .io
        case .friend: .amico
        case .requestSent: .richiestaInviata
        case .requestReceived: .richiestaRicevuta
        default: .nessuno
        }
        profilo.visite = utente.views
        profilo.discord = utente.discord?.username
        profilo.giorniNoti = false
        profilo.gusti = utente.taste
        if let numeri = await numeri { profilo.postoStagione = numeri.season.rank }
        // le ore del mese non sono nei numeri pubblici: si leggono dalla classifica, se ci sta
        if let voce = await tavola?.entries.first(where: { $0.user.id == utente.id }) { profilo.oreStagione = voce.seconds / 3600 }
        // cosa ascolta e la stanza che ospita arrivano col profilo stesso (solo per un amico che condivide): niente richieste in più
        profilo.vivo = Converti.vivo(status: utente.status, note: utente.note, ascolto: utente.nowPlaying, stanza: utente.jam)
        profilo.vivo.puoiAscoltare = utente.canListenAlong
        profilo.ascolta = utente.nowPlaying?.track
        profilo.suona = utente.nowPlaying?.playing ?? false
        // le mie reazioni e se la persona le accetta stanno nell'attività degli amici: una richiesta, solo per un amico
        if utente.relation == .friend { server.rete.ricorda(attivita: (try? await client.friendsActivity()) ?? []) }
        profilo.playlist = schede(await liste ?? [])
        return profilo
    }

    /// Quello che il profilo ha uguale per me e per gli altri.
    private func base(_ u: UserProfile) -> Profilo {
        let posseduti = u.badges.map(Converti.badge)
        // in vista quelli scelti, nell'ordine scelto; se non ne ha scelto nessuno, i primi del catalogo
        let scelti = u.featuredBadges.compactMap { voluto in
            posseduti.first { $0.id == voluto.id.rawValue && (voluto.season == nil || $0.stagione == voluto.season) }
        }
        var profilo = Profilo(nome: u.displayName, handle: u.handle, bio: u.bio, foto: Converti.media(u.avatar, client),
                              banner: Converti.media(u.banner, client), sfumatura: (u.theme?.colors ?? []).compactMap { Converti.colore($0) },
                              verso: Double(u.theme?.angle ?? 135), badge: Array((scelti.isEmpty ? posseduti : scelti).prefix(6)),
                              vetrina: u.showcase.compactMap(Converti.album), amici: 0, oreStagione: 0, postoStagione: nil, giorniDiFila: 0)
        profilo.id = u.id
        profilo.badgeOttenuti = posseduti
        profilo.accento = Converti.colore(u.accent)
        profilo.sfondo = Converti.media(u.background, client)
        // un velo mai scelto (card nullo: mai salvato, o il server non lo manda a chi non ha il diritto) parte da
        // `SfondoIntero.veloDiBase`, 0,9: scuro abbastanza perché il testo si legga anche su un'immagine chiara
        profilo.schedaOpacita = u.card?.opacity ?? SfondoIntero.veloDiBase
        profilo.schedaSfocatura = u.card?.blur ?? 0
        profilo.mix = u.theme?.effectiveMix ?? ProfileTheme.defaultMix
        profilo.bordo = u.plate.flatMap { TemaMembro(id: $0.style.rawValue) }
        // il diritto degli altri si legge dai badge (il mio lo rimette `mio()` con quello che dice il server)
        profilo.membro = u.hasMemberPerks
        profilo.stanzePubbliche = Perks.fromBadges(u.badges).rooms
        profilo.effettoNome = Converti.effetto(u.nameEffect)
        profilo.carattereNome = u.theme?.font.flatMap(Profilo.CarattereNome.init(rawValue:)) ?? .jakarta
        profilo.anello = Converti.anello(u.avatarRing, tinta: profilo.tinta)
        profilo.inni = Array(u.anthems.prefix(3))
        profilo.luogo = u.location
        profilo.pronomi = u.pronouns
        profilo.legami = u.links.compactMap { link in
            guard let url = URL(string: link.url) else { return nil }
            return Profilo.Legame(tipo: Converti.tipoApp(link.kind, url: url), url: url, etichetta: link.label?.isEmpty == false ? link.label : nil)
        }
        return profilo
    }

    private func schede(_ elenco: [Playlist]) -> [Profilo.Lista] {
        elenco.map { lista in
            Profilo.Lista(id: lista.id, nome: lista.name,
                          copertina: Converti.media(lista.cover, client) ?? server.libreria.figura(di: lista.id))
        }
    }

    func salva(_ modifica: ModificaProfilo, passo: (PassoSalvataggio) -> Void) async throws -> Profilo {
        let client = self.client
        if io == nil {
            // anche il diritto: senza `perks` letto, per le scritture si vale come non membro
            let me = try await alServer { try await client.me() }
            io = me.user
            perks = me.perks
        }
        guard let io else { throw Avviso("You were signed out. Sign in again.") }
        let nome = modifica.nome.trimmingCharacters(in: .whitespaces)
        guard (1...32).contains(nome.count) else { throw Avviso("The name must be 1 to 32 characters.") }
        guard modifica.bio.count <= 190 else { throw Avviso("The bio can be up to 190 characters.") }
        guard modifica.legami.count <= 6, modifica.legami.allSatisfy({ $0.url.scheme == "https" && $0.url.absoluteString.count <= 200 }) else {
            throw Avviso("Up to six links, each starting with https.")
        }
        let discord = modifica.discord.trimmingCharacters(in: .whitespaces)
        if !discord.isEmpty, io.discord == nil { throw Avviso("Your Discord name comes from your Discord account, which isn't connected yet.") }

        var patch = ProfilePatch()
        patch.displayName = nome
        patch.bio = modifica.bio
        patch.pronouns = String(modifica.pronomi.prefix(40))
        patch.location = String(modifica.luogo.prefix(40))
        if modifica.handle != io.handle { patch.handle = modifica.handle }
        patch.accent = .set(Converti.hex(modifica.accento))
        // `mix` a 50 non parte (lo fa ProfileTheme): un server che non lo conosce accetta il tema come prima
        patch.theme = modifica.sfumatura.isEmpty ? .clear
            : .set(ProfileTheme(colors: modifica.sfumatura.prefix(3).map(Converti.hex), angle: min(360, max(0, Int(modifica.verso.rounded()))),
                                font: modifica.carattereNome == .jakarta ? nil : modifica.carattereNome.rawValue, mix: modifica.mix))
        // Velo, sfocatura e anello si confrontano con quello che il foglio ha visto all'apertura (`base` sullo stesso
        // profilo): a chi non ha il diritto il server manda `card` nullo e gli anelli dei temi come `solid`, e rimandarli
        // così a ogni salvataggio cancellerebbe sul server quello che deve tornare com'era quando il diritto torna.
        let prima = base(io.profile)
        // velo e sfocatura dell'immagine dietro la scheda: solo se li ha toccati e sono diversi da quelli salvati
        if modifica.schedaOpacita != prima.schedaOpacita || modifica.schedaSfocatura != prima.schedaSfocatura {
            let scheda = ProfileCard(opacity: min(1, max(0.2, modifica.schedaOpacita)), blur: min(40, max(0, modifica.schedaSfocatura.rounded())))
            if scheda != io.card { patch.card = .set(scheda) }
        }
        patch.nameEffect = Converti.effetto(modifica.effettoNome)
        // l'anello: solo se è cambiato. Un tema dei membri senza più il diritto torna una linea semplice: il server
        // rifiuterebbe tutto il salvataggio
        if modifica.anello != prima.anello {
            let membro = sonoMembro
            patch.avatarRing = modifica.anello.map {
                let stile: RingStyle = if let tema = $0.tema, membro { RingStyle(rawValue: tema.rawValue) }
                    else if !$0.linea { .none } else if $0.doppio { .double } else { .solid }
                return .set(AvatarRing(color: Converti.hex($0.colore), style: stile, decoration: $0.decorazione.map(AvatarDecoration.init(rawValue:))))
            } ?? .clear
        }
        // lo stato con l'emoji non si mostra e non si scrive più, ma il server lo conserva e altri client (Windows) lo
        // mostrano: chi ne aveva uno non potrebbe più toglierlo. Il primo salvataggio lo toglie.
        if io.status != nil { patch.status = .clear }
        // il bordo: solo se cambia (toglierlo si può sempre, sceglierlo è dei membri)
        let bordo = modifica.bordo.map { ProfilePlate(style: PlateStyle(rawValue: $0.rawValue)) }
        if bordo != io.plate { patch.plate = bordo.map { .set($0) } ?? .clear }
        // le canzoni vanno tutte insieme: l'elenco sostituisce quello di prima, vuoto le toglie
        patch.anthems = Array(modifica.inni.prefix(3))
        patch.showcase = modifica.vetrina.prefix(6).map(Converti.vetrina)
        // un legame che non è cambiato tiene il tipo preciso che aveva sul server
        patch.links = modifica.legami.map { legame in
            let prima = io.links.first { $0.url == legame.url.absoluteString }
            return ProfileLink(kind: prima?.kind ?? Converti.tipoServer(legame), url: legame.url.absoluteString, label: legame.etichetta ?? prima?.label)
        }
        patch.featuredBadges = modifica.badgeInVista.prefix(6).map { FeaturedBadge(id: BadgeID(rawValue: $0.id), season: $0.stagione) }
        if io.discord != nil, io.privacy.showDiscord != !discord.isEmpty {
            patch.privacy = PrivacyPatch(showDiscord: !discord.isEmpty)
        }
        let salvato = try await alServer(handle: modifica.handle) { try await client.updateProfile(patch) }
        self.io = salvato.user
        // l'account (nome, @nome) segue subito: se un'immagine dopo non passa, il resto è già salvato
        if let account = server.account.account {
            var nuovo = Account(salvato.user)
            if nuovo.email.isEmpty { nuovo.email = account.email }
            server.account.account = nuovo
        }
        passo(.profilo)

        // le immagini dopo il resto: il server lo accetta tutto o niente, le immagini una alla volta (e ognuna si dice)
        if try await immagine(.avatar, nuova: modifica.nuovaFoto, togli: modifica.togliFoto) { passo(.foto) }
        if try await immagine(.banner, nuova: modifica.nuovoBanner, togli: modifica.togliBanner) { passo(.banner) }
        if try await immagine(.background, nuova: modifica.nuovoSfondo, togli: modifica.togliSfondo) { passo(.sfondo) }
        return try await mio()
    }

    /// Carica o toglie un'immagine; vero se ha fatto qualcosa. Il file del ritaglio, caricato, non serve più: si cancella
    /// (solo quello della cartella dei ritagli, mai un file scelto da chi usa l'app).
    private func immagine(_ posto: ProfileImageSlot, nuova: URL?, togli: Bool) async throws -> Bool {
        let client = self.client
        if let nuova {
            let file = try Converti.immagine(nuova)
            guard file.dati.count <= posto.maxBytes else {
                throw Avviso(posto == .avatar ? "The photo can be up to 4 MB." : "This image can be up to 8 MB.")
            }
            _ = try await alServer { try await client.uploadProfileImage(posto, data: file.dati, contentType: file.tipo) }
            CartellaRitagli.cancella(nuova)
            return true
        } else if togli {
            try await alServer { try await client.deleteProfileImage(posto) }
            return true
        }
        return false
    }

    // MARK: Stato scritto e nota veloce

    func imposta(stato: StatoScritto?) async throws {
        let client = self.client
        let scritto = stato.flatMap { $0.vuoto ? nil : $0 }.map {
            ProfileStatus(emoji: $0.emoji.isEmpty ? nil : $0.emoji, text: String($0.testo.trimmingCharacters(in: .whitespaces).prefix(StatoScritto.massimo)),
                          expiresAt: $0.scade.map(ServerTime.init))
        }
        io = try await alServer { try await client.setStatus(scritto) }.user
    }

    func imposta(nota: String?) async throws {
        let client = self.client
        io = try await alServer { try await client.setNote(nota.map { String($0.prefix(NotaVeloce.massimo)) }) }.user
    }

    // MARK: Riservatezza

    func riservatezza() async throws -> Riservatezza {
        let client = self.client
        let me = try await alServer { try await client.me() }
        let user = me.user
        io = user
        server.rete.ricorda(me: me)
        return Self.riservatezza(user.privacy)
    }

    static func riservatezza(_ p: PrivacySettings) -> Riservatezza {
        var r = Riservatezza()
        r.condividiAscolto = p.shareListening != .off
        r.sessionePrivata = (p.privateUntil?.date ?? .distantPast) > Date()
        r.inClassifica = p.leaderboard
        r.mostraVisite = p.showViews
        r.trovabile = p.discoverable
        r.condividiGusti = p.shareTaste
        r.gustiATutti = p.tasteAudience == .everyone
        r.richieste = switch p.friendRequests {
        case .nobody: .nessuno
        case .friendsOfFriends: .amiciDiAmici
        default: .tutti
        }
        return r
    }

    func salva(_ riservatezza: Riservatezza) async throws {
        let client = self.client
        if io == nil { io = try await alServer { try await client.me().user } }
        guard let io else { return }
        let ora = Self.riservatezza(io.privacy)
        guard ora != riservatezza else { return }
        var patch = PrivacyPatch()
        if ora.condividiAscolto != riservatezza.condividiAscolto { patch.shareListening = riservatezza.condividiAscolto ? .friends : .off }
        // si manda solo quando l'interruttore cambia: un salvataggio qualunque non deve allungarla
        if ora.sessionePrivata != riservatezza.sessionePrivata {
            patch.privateUntil = riservatezza.sessionePrivata ? .set(Date().addingTimeInterval(Self.durataSessionePrivata)) : .clear
        }
        if ora.inClassifica != riservatezza.inClassifica { patch.leaderboard = riservatezza.inClassifica }
        if ora.mostraVisite != riservatezza.mostraVisite { patch.showViews = riservatezza.mostraVisite }
        if ora.trovabile != riservatezza.trovabile { patch.discoverable = riservatezza.trovabile }
        if ora.condividiGusti != riservatezza.condividiGusti { patch.shareTaste = riservatezza.condividiGusti }
        if ora.gustiATutti != riservatezza.gustiATutti { patch.tasteAudience = riservatezza.gustiATutti ? .everyone : .friends }
        if ora.richieste != riservatezza.richieste {
            patch.friendRequests = switch riservatezza.richieste {
            case .tutti: .everyone
            case .amiciDiAmici: .friendsOfFriends
            case .nessuno: .nobody
            }
        }
        self.io = try await alServer { try await client.updateProfile(ProfilePatch(privacy: patch)) }.user
    }

    // MARK: Classifica

    func classifica(stagione: String?, soloAmici: Bool) async throws -> Stagione {
        let client = self.client
        let tavola = try await alServer { try await client.leaderboard(season: stagione, scope: soloAmici ? .friends : .global, limit: 100) }
        if quadro == nil { _ = try? await rileggiQuadro() }
        if io == nil { io = try? await client.me().user }
        let voci = tavola.entries.map {
            VoceClassifica(posto: $0.rank, persona: persona($0.user), secondi: $0.seconds, aspetto: Converti.aspetto($0.look, $0.user, client))
        }
        var mia: VoceClassifica?
        if let me = tavola.me {
            // fuori dai primi cento la mia voce non c'è: l'aspetto viene dal mio profilo, con le stesse regole (il banner
            // solo coi bonus, che per me dice il server)
            mia = voci.first { $0.persona.amicizia == .io }
                ?? io.map { utente in
                    var aspetto = base(utente.profile)
                    aspetto.membro = perks?.member ?? utente.profile.hasMemberPerks
                    if !aspetto.membro { aspetto.banner = nil }
                    return VoceClassifica(posto: me.rank, persona: Converti.persona(utente.profile.compact, .io, client), secondi: me.seconds,
                                          aspetto: aspetto)
                }
        }
        return Stagione(id: tavola.season.id, fine: tavola.season.endsAt.date, definitiva: tavola.season.final, voci: voci, io: mia)
    }

    func stagioniPassate() async throws -> [String] {
        let client = self.client
        return try await alServer { try await Pagination.collect(maxItems: 24) { try await client.seasons(cursor: $0) } }.map(\.id)
    }
}
