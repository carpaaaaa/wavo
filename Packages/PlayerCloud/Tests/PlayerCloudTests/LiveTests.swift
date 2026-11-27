import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

// Le prove contro il server vero, acceso in locale (Scripts/server-locale.sh test fa avvio, prove e stop).
// Una suite sola e in fila: le persone di prova sono condivise, e due prove insieme si cambierebbero le impostazioni
// sotto i piedi. Ogni prova crea da sé quello che le serve, così l'ordine non conta.
@Suite(.serialized, .enabled(if: Live.enabled, "serve LIVE_SERVER=1 e il server locale: Scripts/server-locale.sh test"))
struct LiveServerTests {
    let world = LiveWorld.shared

    /// Un brano di prova con una chiave che vale solo per questo giro.
    func song(_ n: Int, durationMs: Int? = 180_000) -> Track {
        Track(key: "isrc:LV\(world.suffix)\(String(format: "%03d", n))", title: "Brano dal vivo \(n)",
              artists: [ArtistRef(name: "Artista di prova")], album: AlbumRef(title: "Album di prova"), durationMs: durationMs)
    }

    // MARK: - Account

    @Test func accountRegistrazioneAccessoUscitaRecupero() async throws {
        let cara = try await world.person("cara")
        // La registrazione vera: in attesa, email minuscola, codice di 6 cifre (solo su un server di sviluppo).
        #expect(cara.signup.pending)
        #expect(cara.signup.email == cara.email)
        #expect(cara.signup.devCode?.count == 6)
        #expect(cara.signup.devCode?.allSatisfy(\.isNumber) == true)
        #expect(cara.user.emailVerified)
        #expect(cara.user.hasPassword)
        #expect(!cara.user.needsHandleReview)
        #expect(cara.user.handle == cara.handle)
        #expect(cara.user.email == cara.email)
        #expect(cara.user.language == .italian)
        #expect(cara.user.privacy == PrivacySettings())

        // Ogni rifiuto della registrazione col suo caso.
        let fresh = Live.client()
        let other = await world.email("altra")
        let emailTaken = await Live.apiError {
            _ = try await fresh.signUp(email: cara.email.uppercased(), password: Live.password, handle: "\(cara.handle)x")
        }
        #expect(Self.caseName(emailTaken) == "emailTaken")
        let handleTaken = await Live.apiError { _ = try await fresh.signUp(email: other, password: Live.password, handle: cara.handle) }
        #expect(Self.caseName(handleTaken) == "handleTaken")
        let reserved = await Live.apiError { _ = try await fresh.signUp(email: other, password: Live.password, handle: "admin") }
        #expect(Self.caseName(reserved) == "handleReserved")
        let invalid = await Live.apiError { _ = try await fresh.signUp(email: other, password: Live.password, handle: ".no") }
        #expect(Self.caseName(invalid) == "handleInvalid")
        let weak = await Live.apiError { _ = try await fresh.signUp(email: other, password: "corta", handle: "\(cara.handle)y") }
        #expect(weak?.code == "weak_password")

        // Un account mai verificato: codice sbagliato, accesso rifiutato con l'email, nessun codice nuovo prima di un minuto.
        let doraEmail = await world.email("dora")
        let doraHandle = await world.handle("dora")
        let pending = try await fresh.signUp(email: doraEmail, password: Live.password, handle: doraHandle)
        #expect(pending.pending)
        let wrongCode = pending.devCode == "000000" ? "111111" : "000000"
        let wrong = await Live.apiError { _ = try await fresh.verify(email: doraEmail, code: wrongCode) }
        #expect(Self.caseName(wrong) == "invalidCode")
        let unverified = await Live.apiError { _ = try await fresh.login("@" + doraHandle, password: Live.password) }
        #expect(Self.caseName(unverified) == "emailNotVerified")
        if case .emailNotVerified(let email, _)? = unverified { #expect(email == doraEmail) }
        #expect(try await fresh.resendCode(email: doraEmail) == nil)
        #expect(await fresh.isSignedIn == false)

        // Entrare con l'email (scritta in maiuscolo) e con l'handle (con la @ davanti).
        let password = await world.password("cara")
        let byEmail = Live.client()
        #expect(try await byEmail.login(cara.email.uppercased(), password: password).id == cara.id)
        let byHandle = Live.client()
        #expect(try await byHandle.login("@" + cara.handle.uppercased(), password: password).id == cara.id)
        let wrongPassword = await Live.apiError { _ = try await Live.client().login(cara.handle, password: "non-e-questa-9") }
        #expect(Self.caseName(wrongPassword) == "invalidCredentials")

        // Le sessioni: una per dispositivo, una sola è quella corrente.
        let sessions = try await cara.client.sessions()
        #expect(sessions.count >= 3)
        #expect(sessions.filter(\.current).count == 1)
        #expect(sessions.allSatisfy { $0.device == Live.identity.device })

        // Una sessione chiusa da un altro dispositivo: chi la usava lo scopre alla richiesta dopo, e lo dice.
        let events = LiveBox<SessionEvent>()
        let stream = await byHandle.sessionEvents()
        let reader = Task { for await event in stream { events.append(event) } }
        let revoked = try #require(try await byHandle.sessions().first(where: \.current))
        try await cara.client.revokeSession(id: revoked.id)
        let expired = await Live.apiError { _ = try await byHandle.me() }
        #expect(Self.caseName(expired) == "unauthorized")
        #expect(await byHandle.isSignedIn == false)
        try await Live.eventually("evento di sessione scaduta") { events.values.contains(.expired) }
        reader.cancel()

        // Uscire chiude solo quella sessione.
        let leaving = try #require(try await byEmail.sessions().first(where: \.current))
        await byEmail.logout()
        #expect(await byEmail.isSignedIn == false)
        #expect(try await cara.client.sessions().contains { $0.id == leaving.id } == false)

        // Il token salvato riapre la sessione all'avvio.
        let token = try #require(cara.store.load())
        let restored = try await Live.client(store: InMemorySessionStore(token: token)).restoreSession()
        #expect(restored?.id == cara.id)

        // Password dimenticata: codice, password nuova, tutte le sessioni chiuse.
        let resetter = Live.client()
        let code = try #require(try await resetter.forgotPassword(email: cara.email))
        let newPassword = "password-nuova-\(world.suffix)"
        try await resetter.resetPassword(email: cara.email, code: code, newPassword: newPassword)
        await world.setPassword(newPassword, for: "cara")
        let closed = await Live.apiError { _ = try await cara.client.me() }
        #expect(Self.caseName(closed) == "unauthorized")
        let old = await Live.apiError { _ = try await Live.client().login(cara.email, password: password) }
        #expect(Self.caseName(old) == "invalidCredentials")
        // Il client condiviso rientra con la password nuova: le altre prove lo trovano dentro.
        #expect(try await cara.client.login(cara.handle, password: newPassword).id == cara.id)
        #expect(try await cara.client.me().user.id == cara.id)
    }

    @Test func disponibilitaDegliHandle() async throws {
        let ada = try await world.person("ada")
        let client = Live.client()
        let free = try await client.checkHandle("libero_\(world.suffix)")
        #expect(free.available)
        #expect(free.reason == nil)
        let taken = try await client.checkHandle("@" + ada.handle.uppercased())
        #expect(!taken.available)
        #expect(taken.reason == .taken)
        let reserved = try await client.checkHandle("admin")
        #expect(!reserved.available)
        #expect(reserved.reason == .reserved)
        let invalid = try await client.checkHandle("fine.")
        #expect(!invalid.available)
        #expect(invalid.reason == .invalid)
        // Le regole di qui dicono lo stesso del server, senza una richiesta.
        #expect(!HandleRules.isWellFormed("fine."))
        #expect(HandleRules.isWellFormed(HandleRules.normalize("@" + ada.handle.uppercased())))
    }

    // MARK: - Amici e ascolto

    @Test func amiciAttivitaEPrivacy() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        // Il giro intero, a mano: se un'altra prova li ha già fatti amici, si ricomincia da capo.
        if try await ada.client.friends().friends.contains(where: { $0.id == ben.id }) {
            try await ada.client.removeFriend(userID: ben.id)
            await world.forgetFriends(ada, ben)
        }
        guard case .pending(let request) = try await ada.client.requestFriend(handle: "@" + ben.handle.uppercased()) else {
            Issue.record("la richiesta doveva restare in attesa")
            return
        }
        #expect(request.user.id == ben.id)
        // Chiedere due volte dà la stessa richiesta.
        if case .pending(let same) = try await ada.client.requestFriend(handle: ben.handle) {
            #expect(same.id == request.id)
        } else {
            Issue.record("la seconda richiesta doveva essere la stessa")
        }
        #expect(try await ben.client.friends().incoming.contains { $0.id == request.id && $0.user.id == ada.id })
        #expect(try await ada.client.friends().outgoing.contains { $0.id == request.id && $0.user.id == ben.id })
        let asked = try await ben.client.notifications().items.first { $0.kind == .friendRequest }
        #expect(asked?.payload == .friendRequest(requestID: request.id))
        #expect(asked?.from?.id == ada.id)
        let seenByBen = try await ben.client.user(handle: ada.handle)
        #expect(seenByBen.relation == .requestReceived)
        #expect(seenByBen.requestID == request.id)
        #expect(try await ada.client.user(handle: ben.handle).relation == .requestSent)

        let friend = try await ben.client.acceptFriendRequest(id: request.id)
        #expect(friend.id == ada.id)
        await world.noteFriends(ada, ben)
        // Accettata: la notifica della richiesta sparisce, a chi aveva chiesto arriva friend_accepted.
        #expect(try await ben.client.notifications().items.contains { $0.payload == .friendRequest(requestID: request.id) } == false)
        #expect(try await ada.client.notifications().items.contains { $0.kind == .friendAccepted && $0.from?.id == ben.id })
        #expect(try await ada.client.friends().friends.contains { $0.id == ben.id })
        #expect(try await ben.client.user(handle: ada.handle).relation == .friend)

        // Quello che ada ascolta lo vede ben, che è suo amico; cara no.
        let track = song(10)
        let context = PresenceContext(kind: .playlist, id: "pl-prova", name: "Mattina")
        #expect(try await ada.client.putPresence(track: track, positionMs: 42_000, playing: true, context: context).shared)
        let seen = try #require(try await ben.client.friendsActivity().first { $0.user.id == ada.id })
        #expect(seen.track.key == track.key)
        #expect(seen.track.title == track.title)
        #expect(seen.track.durationMs == track.durationMs)
        #expect(seen.playing)
        #expect(seen.positionMs == 42_000)
        #expect(seen.context == context)
        #expect(try await cara.client.friendsActivity().contains { $0.user.id == ada.id } == false)

        // share_listening off: non si salva niente, e quello che c'era sparisce subito.
        let off = try await ada.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(shareListening: .off)))
        #expect(off.user.privacy.shareListening == .off)
        #expect(try await ben.client.friendsActivity().contains { $0.user.id == ada.id } == false)
        #expect(try await ada.client.putPresence(track: track, positionMs: 50_000, playing: true).shared == false)
        #expect(try await ben.client.friendsActivity().contains { $0.user.id == ada.id } == false)

        // Di nuovo con gli amici, poi una sessione privata: nascosto finché dura.
        _ = try await ada.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(shareListening: .friends)))
        #expect(try await ada.client.putPresence(track: track, positionMs: 55_000, playing: true).shared)
        #expect(try await ben.client.friendsActivity().contains { $0.user.id == ada.id })
        let until = Date().addingTimeInterval(600)
        let hidden = try await ada.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(privateUntil: .set(until))))
        #expect(hidden.user.privacy.privateUntil == ServerTime(until))
        #expect(try await ben.client.friendsActivity().contains { $0.user.id == ada.id } == false)
        #expect(try await ada.client.putPresence(track: track, positionMs: 60_000, playing: true).shared == false)
        #expect(try await ben.client.friendsActivity().contains { $0.user.id == ada.id } == false)
        let open = try await ada.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(privateUntil: .clear)))
        #expect(open.user.privacy.privateUntil == nil)
        #expect(try await ada.client.putPresence(track: track, positionMs: 65_000, playing: true).shared)
        #expect(try await ben.client.friendsActivity().contains { $0.user.id == ada.id })

        // Smettere di condividere adesso: sparisce, e l'orologio dell'ascolto si ferma.
        try await ada.client.clearPresence()
        #expect(try await ben.client.friendsActivity().contains { $0.user.id == ada.id } == false)
    }

    @Test func ilReporterAccreditaIlTempoDiAscolto() async throws {
        let cara = try await world.person("cara")
        // Un client della stessa sessione con l'orologio delle prove: il server conta il tempo dalle sue ore.
        let token = try #require(cara.store.load())
        let clock = ManualClock(Date().timeIntervalSince1970.rounded(.down))
        let timed = Live.client(store: InMemorySessionStore(token: token), clock: clock)
        let before = try await timed.myStats()
        let reporter = PresenceReporter(client: timed, clock: clock)
        let track = song(1)
        let start = LiveRecorder.shared.completed("PUT", "/v1/me/presence")
        let calls = { @Sendable in LiveRecorder.shared.completed("PUT", "/v1/me/presence") - start }

        // Subito alla prima notizia, poi ogni 30 secondi finché suona.
        await reporter.update(track: track, positionMs: 0, playing: true, context: PresenceContext(kind: .library))
        try await Live.eventually("prima chiamata") { calls() == 1 && clock.sleeperCount == 1 }
        #expect(await reporter.isShared == true)
        for beat in 2...4 {
            #expect(clock.alarms == [30])
            clock.advance(by: 30)
            try await Live.eventually("battito \(beat)") { calls() == beat && clock.sleeperCount == 1 }
        }
        let middle = try await timed.myStats()
        try #require(middle.totalSeconds - before.totalSeconds == 90,
                     "il server non ha contato i 90 secondi: va acceso con TEST_CLOCK=1 (Scripts/server-locale.sh lo fa)")

        // In pausa: una chiamata sola, dopo i 5 secondi di distanza minima, poi silenzio.
        await reporter.update(track: track, positionMs: 90_000, playing: false, context: PresenceContext(kind: .library))
        try await Live.eventually("pausa in attesa") { clock.alarms == [5] }
        clock.advance(by: 5)
        try await Live.eventually("chiamata della pausa") { calls() == 5 && clock.sleeperCount == 0 }
        clock.advance(by: 120)
        await Live.sleep(0.3)
        #expect(calls() == 5)
        #expect(await reporter.callCount == 5)
        #expect(await reporter.lastError == nil)

        // 90 secondi dai battiti e 5 dalla pausa, in tutto, nella stagione e nel giorno.
        let after = try await timed.myStats()
        let today = Self.day(clock.now())
        #expect(after.totalSeconds - before.totalSeconds == 95)
        #expect(after.season.id == Self.season(clock.now()))
        #expect(after.season.seconds - before.season.seconds == 95)
        #expect(after.season.countedSeconds - before.season.countedSeconds == 95)
        #expect(after.season.rank != nil)
        #expect(after.days.count == 30)
        #expect(after.days.last?.day == today)
        let todayBefore = before.days.first { $0.day == today }?.seconds ?? 0
        #expect((after.days.last?.seconds ?? 0) - todayBefore == 95)

        // Smettere adesso: nessun altro secondo, la pausa aveva già fermato l'orologio.
        await reporter.clear()
        #expect(await reporter.lastError == nil)
        #expect(try await timed.myStats().totalSeconds == after.totalSeconds)
        await world.markListened()
    }

    // MARK: - Profilo

    @Test func profiloCampiRicchiImmaginiEVistaPubblica() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        try await world.befriend(ada, ben)
        let anthem = song(20)
        let patch = ProfilePatch(
            displayName: "Ada Prova", bio: "Ascolto di notte.\nSeconda riga.", pronouns: "lei/sua", location: "Lugano",
            accent: .set("#ff8800"), bannerColor: .set("#102030"), theme: .set(ProfileTheme(colors: ["#ff0066", "#3300ff"], angle: 120)),
            card: .set(ProfileCard(opacity: 0.8, blur: 12)), nameEffect: .glow, avatarRing: .set(AvatarRing(color: "#ff8800", style: .solid)),
            status: .set(ProfileStatus(emoji: "🎧", text: "cuffie su")),
            showcase: [ShowcaseEntry(track: anthem), ShowcaseEntry(playlistID: "pl-vetrina", name: "Mattina")],
            anthem: .set(anthem),
            links: [ProfileLink(kind: .website, url: "https://example.com", label: "Sito"), ProfileLink(kind: .github, url: "https://github.com/ada")],
            language: .italian)
        let user = try await ada.client.updateProfile(patch).user
        #expect(user.displayName == "Ada Prova")
        #expect(user.bio == "Ascolto di notte.\nSeconda riga.")
        #expect(user.pronouns == "lei/sua")
        #expect(user.location == "Lugano")
        // Il server scrive i colori in maiuscolo e gli indirizzi nella forma piena.
        #expect(user.accent == "#FF8800")
        #expect(user.bannerColor == "#102030")
        #expect(user.theme == ProfileTheme(colors: ["#FF0066", "#3300FF"], angle: 120))
        #expect(user.card == ProfileCard(opacity: 0.8, blur: 12))
        #expect(user.nameEffect == .glow)
        #expect(user.avatarRing == AvatarRing(color: "#FF8800", style: .solid))
        #expect(user.status == ProfileStatus(emoji: "🎧", text: "cuffie su"))
        #expect(user.showcase.count == 2)
        #expect(user.showcase.first?.track?.key == anthem.key)
        #expect(user.showcase.last?.kind == .playlist)
        #expect(user.showcase.last?.title == "Mattina")
        #expect(user.anthem?.key == anthem.key)
        #expect(user.anthem?.title == anthem.title)
        #expect(user.anthem?.durationMs == anthem.durationMs)
        #expect(user.links == [ProfileLink(kind: .website, url: "https://example.com/", label: "Sito"),
                               ProfileLink(kind: .github, url: "https://github.com/ada")])
        #expect(user.language == .italian)
        #expect(await ada.client.currentUser == user)

        let featured = try await ada.client.updateProfile(ProfilePatch(featuredBadges: [FeaturedBadge(id: .earlySupporter)]))
        #expect(featured.user.featuredBadges == [FeaturedBadge(id: .earlySupporter)])
        // Tutto o niente: un campo che non va e non cambia nessuno.
        let bad = await Live.apiError {
            _ = try await ada.client.updateProfile(ProfilePatch(location: "Altrove", card: .set(ProfileCard(opacity: 0.1, blur: 0))))
        }
        #expect(bad?.code == "invalid_card")
        #expect(bad?.status == 400)
        #expect(try await ada.client.me().user.location == "Lugano")

        // Immagini: il tipo viene dai primi byte, non da quello dichiarato.
        let png = TinyImage.png()
        let first = try await ada.client.uploadProfileImage(.avatar, data: png, contentType: "image/png")
        #expect(first.type == "image/png")
        #expect(!first.animated)
        #expect(first.url.hasPrefix("/v1/media/"))
        let gifData = TinyImage.gif(frames: 2)
        let gif = try await ada.client.uploadProfileImage(.avatar, data: gifData, contentType: "application/octet-stream")
        #expect(gif.type == "image/gif")
        #expect(gif.animated)
        #expect(gif.key != first.key)
        let backgroundData = TinyImage.png(red: 16, green: 32, blue: 48)
        let background = try await ada.client.uploadProfileImage(.background, data: backgroundData, contentType: "image/png")
        let stillData = TinyImage.gif(frames: 1)
        let banner = try await ada.client.uploadProfileImage(.banner, data: stillData, contentType: "image/gif")
        #expect(banner.type == "image/gif")
        #expect(!banner.animated)
        let notImage = await Live.apiError { _ = try await ada.client.uploadProfileImage(.banner, data: Data("ciao".utf8), contentType: "image/png") }
        #expect(notImage?.code == "invalid_image")

        // Le immagini si scaricano senza sessione; quella sostituita non c'è più.
        let download = try await ada.client.media(gif)
        #expect(download.data == gifData)
        #expect(download.contentType == "image/gif")
        let (bytes, response) = try await URLSession.shared.data(from: ada.client.mediaURL(background))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(bytes == backgroundData)
        let replaced = await Live.apiError { _ = try await ada.client.media(first) }
        #expect(Self.caseName(replaced) == "notFound")

        let me = try await ada.client.me()
        #expect(me.user.avatar == gif)
        #expect(me.user.background == background)
        #expect(me.user.banner == banner)
        #expect(me.counts.mediaBytes == gifData.count + backgroundData.count + stillData.count)
        #expect(me.counts.mediaAllowanceBytes == 64 * 1024 * 1024)
        try await ada.client.deleteProfileImage(.banner)
        #expect(try await ada.client.me().user.banner == nil)

        // Visto da un amico: la vista pubblica, con la visita contata.
        let seen = try await ben.client.user(handle: ada.handle.uppercased())
        #expect(seen.id == ada.id)
        #expect(seen.relation == .friend)
        #expect(seen.theme == user.theme)
        #expect(seen.card == user.card)
        #expect(seen.avatarRing == user.avatarRing)
        #expect(seen.nameEffect == .glow)
        #expect(seen.avatar == gif)
        #expect(seen.background == background)
        #expect(seen.links == user.links)
        #expect(seen.anthem?.key == anthem.key)
        #expect(seen.location == "Lugano")
        #expect((seen.views ?? 0) >= 1)
        #expect(seen.badges.contains { $0.id == .earlySupporter })
        #expect(seen.featuredBadges == [FeaturedBadge(id: .earlySupporter)])
        #expect(try await ada.client.me().counts.viewsToday >= 1)
        #expect(try await ada.client.user(handle: ada.handle).relation == .me)

        // Ricerca per inizio dell'handle; con meno di 2 caratteri niente.
        let found = try await ben.client.searchUsers(String(ada.handle.prefix(6)))
        #expect(found.contains { $0.id == ada.id && $0.avatar == gif })
        #expect(try await ben.client.searchUsers("a").isEmpty)
    }

    // MARK: - Playlist

    @Test func playlistVisibilitaCollaboratoriCopie() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        try await world.befriend(ada, ben)
        let t = (30..<35).map { song($0) }

        let created = try await ada.client.createPlaylist(name: "Mattina", description: "Per svegliarsi", accent: "#00aa55")
        #expect(created.visibility == .private)
        #expect(!created.collaborative)
        #expect(created.role == .owner)
        #expect(created.owner.id == ada.id)
        #expect(created.accent == "#00AA55")
        #expect(created.collaborators == [])
        #expect(created.itemCount == 0)
        #expect(created.description == "Per svegliarsi")
        let id = created.id

        // In fondo, in cima, dopo un brano.
        let tail = try await ada.client.addPlaylistItems(id: id, tracks: [t[0], t[1]])
        #expect(tail.map(\.track.key) == [t[0].key, t[1].key])
        #expect(tail.allSatisfy { $0.addedBy == ada.id })
        let top = try await ada.client.addPlaylistItems(id: id, tracks: [t[2]], at: .start)
        let middle = try await ada.client.addPlaylistItems(id: id, tracks: [t[3]], at: .after(tail[0].id))
        var page = try await ada.client.playlist(id: id)
        #expect(page.items.map(\.track.key) == [t[2], t[0], t[3], t[1]].map(\.key))
        #expect(page.playlist.itemCount == 4)
        // Spostare: l'ultimo in cima, poi il primo dopo un altro.
        try await ada.client.movePlaylistItem(id: id, itemID: tail[1].id)
        try await ada.client.movePlaylistItem(id: id, itemID: top[0].id, after: middle[0].id)
        page = try await ada.client.fullPlaylist(id: id)
        #expect(page.items.map(\.track.key) == [t[1], t[0], t[3], t[2]].map(\.key))
        let firstPage = try await ada.client.playlist(id: id, limit: 3)
        #expect(firstPage.items.count == 3)
        #expect(firstPage.nextCursor != nil)
        let secondPage = try await ada.client.playlist(id: id, cursor: firstPage.nextCursor, limit: 3)
        #expect(secondPage.items.map(\.id) == [page.items[3].id])
        #expect(secondPage.nextCursor == nil)

        // Privata: per chi non è dentro non esiste.
        #expect(Self.caseName(await Live.apiError { _ = try await ben.client.playlist(id: id) }) == "notFound")
        #expect(Self.caseName(await Live.apiError { _ = try await cara.client.playlist(id: id) }) == "notFound")

        // Collaboratori solo fra gli amici; l'invito arriva come notifica.
        let notFriends = await Live.apiError { try await ada.client.addPlaylistCollaborator(id: id, userID: cara.id) }
        #expect(Self.caseName(notFriends) == "forbidden")
        #expect(notFriends?.code == "not_friends")
        try await ada.client.addPlaylistCollaborator(id: id, userID: ben.id)
        let invite = try await ben.client.notifications().items.first { $0.kind == .playlistInvite }
        #expect(invite?.payload == .playlistInvite(playlistID: id, name: "Mattina"))
        #expect(invite?.from?.id == ada.id)
        let asBen = try await ben.client.playlist(id: id)
        #expect(asBen.playlist.role == .collaborator)
        #expect(!asBen.playlist.canEditItems)
        #expect(try await ada.client.playlist(id: id).playlist.collaborators?.map(\.id) == [ben.id])
        #expect(try await ben.client.playlists().items.contains { $0.id == id && $0.role == .collaborator && $0.collaborators == nil })

        // Finché non è a più mani il collaboratore guarda e basta; poi aggiunge anche lui.
        let extra = song(35)
        let readOnly = await Live.apiError { _ = try await ben.client.addPlaylistItems(id: id, tracks: [extra]) }
        #expect(Self.caseName(readOnly) == "forbidden")
        let shared = try await ada.client.updatePlaylist(id: id, PlaylistPatch(collaborative: true, pinned: true))
        #expect(shared.collaborative)
        #expect(shared.pinned)
        let byBen = try await ben.client.addPlaylistItems(id: id, tracks: [extra])
        #expect(byBen.first?.addedBy == ben.id)
        #expect(try await ben.client.playlist(id: id).playlist.pinned == false)
        let rename = await Live.apiError { _ = try await ben.client.updatePlaylist(id: id, PlaylistPatch(name: "Mia")) }
        #expect(Self.caseName(rename) == "forbidden")

        // Pubblica: chiunque la vede, la segue e la trova sul profilo.
        _ = try await ada.client.updatePlaylist(id: id, PlaylistPatch(visibility: .public))
        #expect(try await cara.client.playlist(id: id).playlist.role == .viewer)
        try await cara.client.followPlaylist(id: id)
        #expect(try await cara.client.playlist(id: id).playlist.role == .follower)
        #expect(try await ada.client.playlist(id: id).playlist.followers == 1)
        #expect(try await cara.client.playlists().items.contains { $0.id == id && $0.role == .follower })
        #expect(try await cara.client.userPlaylists(handle: ada.handle).items.contains { $0.id == id })
        let own = await Live.apiError { try await ada.client.followPlaylist(id: id) }
        #expect(own?.code == "own_playlist")

        // Copia: privata, di cara, stessi brani nello stesso ordine, aggiunti da lei adesso.
        let copy = try await cara.client.copyPlaylist(id: id, name: "Mattina di Cara")
        #expect(copy.owner.id == cara.id)
        #expect(copy.name == "Mattina di Cara")
        #expect(copy.visibility == .private)
        #expect(copy.role == .owner)
        #expect(copy.itemCount == 5)
        let original = try await ada.client.fullPlaylist(id: id)
        let copied = try await cara.client.fullPlaylist(id: copy.id)
        #expect(copied.items.map(\.track.key) == original.items.map(\.track.key))
        #expect(copied.items.allSatisfy { $0.addedBy == cara.id })

        let cover = try await ada.client.uploadPlaylistCover(id: id, data: TinyImage.png(red: 0, green: 170, blue: 85), contentType: "image/png")
        #expect(cover.type == "image/png")
        #expect(try await cara.client.playlist(id: id).playlist.cover == cover)

        // Col link: si legge con l'id ma non sta in nessun elenco, e chi la seguiva non la segue più.
        _ = try await ada.client.updatePlaylist(id: id, PlaylistPatch(visibility: .link))
        let byLink = try await cara.client.playlist(id: id)
        #expect(byLink.playlist.role == .viewer)
        #expect(byLink.playlist.followers == 0)
        #expect(try await cara.client.userPlaylists(handle: ada.handle).items.contains { $0.id == id } == false)
        #expect(try await cara.client.playlists().items.contains { $0.id == id } == false)
        let notPublic = await Live.apiError { try await cara.client.followPlaylist(id: id) }
        #expect(notPublic?.code == "not_public")

        // Di nuovo privata: 404 su ogni rotta per chi non è dentro; la copia resta di cara.
        _ = try await ada.client.updatePlaylist(id: id, PlaylistPatch(visibility: .private))
        #expect(Self.caseName(await Live.apiError { _ = try await cara.client.playlist(id: id) }) == "notFound")
        #expect(Self.caseName(await Live.apiError { _ = try await cara.client.copyPlaylist(id: id) }) == "notFound")
        #expect(Self.caseName(await Live.apiError { try await cara.client.followPlaylist(id: id) }) == "notFound")
        #expect(try await cara.client.playlist(id: copy.id).items.count == 5)
        #expect(try await ben.client.playlist(id: id).playlist.role == .collaborator)

        // Togliere un brano, il collaboratore che si toglie da sé, la copertina, la playlist.
        try await ada.client.removePlaylistItems(id: id, itemIDs: [byBen[0].id])
        #expect(try await ada.client.playlist(id: id).playlist.itemCount == 4)
        try await ben.client.removePlaylistCollaborator(id: id, userID: ben.id)
        #expect(Self.caseName(await Live.apiError { _ = try await ben.client.playlist(id: id) }) == "notFound")
        try await ada.client.deletePlaylistCover(id: id)
        #expect(try await ada.client.playlist(id: id).playlist.cover == nil)
        try await ada.client.deletePlaylist(id: id)
        #expect(Self.caseName(await Live.apiError { _ = try await ada.client.playlist(id: id) }) == "notFound")
    }

    // MARK: - Libreria

    @Test func libreriaMettiTogliImporta() async throws {
        let ben = try await world.person("ben")
        let liked = song(40)
        // Una chiave con una barra e uno spazio: deve restare un pezzo solo del percorso.
        let odd = Track(key: "h:vivo \(world.suffix)/a b", title: "Chiave strana", artists: [ArtistRef(name: "Qualcuno")], durationMs: 1_000)
        let album = AlbumSnapshot(key: "mb:album-\(world.suffix)", title: "Album vivo", artists: [ArtistRef(name: "Qualcuno")], year: 2024)
        let artist = ArtistSnapshot(key: "mb:artist-\(world.suffix)", name: "Artista vivo")

        let entry = try await ben.client.saveToLibrary(liked)
        #expect(entry.kind == .track)
        #expect(entry.key == liked.key)
        #expect(entry.track?.title == liked.title)
        #expect(!entry.removed)
        #expect(entry.addedAt != nil)
        #expect(try await ben.client.saveToLibrary(odd).key == odd.key)
        #expect(try await ben.client.saveToLibrary(album).album?.title == "Album vivo")
        #expect(try await ben.client.saveToLibrary(artist).artist?.name == "Artista vivo")

        let all = try await ben.client.libraryChanges()
        #expect(Set(all.entries.map(\.key)).isSuperset(of: [liked.key, odd.key, album.key, artist.key]))
        #expect(all.entries.first { $0.key == odd.key }?.track?.title == "Chiave strana")
        #expect(all.entries.first { $0.key == album.key }?.album?.year == 2024)
        #expect(try await ben.client.library(kind: .album).items.allSatisfy { $0.kind == .album })

        // Rimettere una cosa che c'è già aggiorna l'istantanea e tiene la data in cui era entrata.
        var richer = liked
        richer.isrc = "GBUM71029604"
        let updated = try await ben.client.saveToLibrary(richer)
        #expect(updated.addedAt == entry.addedAt)
        #expect(updated.track?.isrc == "GBUM71029604")

        // Tolta: con `since` arriva come rimozione, senza `since` non c'è più.
        let mark = try await ben.client.libraryChanges()
        try await ben.client.removeFromLibrary(kind: .track, key: odd.key)
        let changes = try await ben.client.libraryChanges(since: mark.since)
        #expect(changes.entries.contains { $0.key == odd.key && $0.removed && $0.snapshot == nil })
        #expect(changes.since != nil)
        #expect((changes.since ?? ServerTime(milliseconds: 0)) > (mark.since ?? ServerTime(milliseconds: 0)))
        #expect(try await ben.client.libraryChanges().entries.contains { $0.key == odd.key } == false)

        // Importare: quello che c'è già resta com'è e non conta; arriva il badge mover.
        let added = try await ben.client.importLibrary(tracks: [liked, song(41), song(42)], albums: [album])
        #expect(added == 2)
        let me = try await ben.client.me()
        #expect(me.user.badges.contains { $0.id == .mover })
        #expect(try await ben.client.notifications().items.contains { $0.payload == .badge(id: .mover, season: nil, rank: nil, tier: nil) })
    }

    // MARK: - Notifiche

    @Test func notificheLettureEPoller() async throws {
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        let page = try await ben.client.notifications()
        #expect(page.items.contains { $0.payload == .badge(id: .earlySupporter, season: nil, rank: nil, tier: nil) && $0.from == nil })
        #expect(page.unread == page.items.filter { !$0.read }.count)
        let newest = try #require(page.items.first?.createdAt)
        #expect(try await ben.client.notifications(since: newest).items.isEmpty)

        try await ben.client.markNotificationsRead()
        let read = try await ben.client.notifications()
        #expect(read.unread == 0)
        #expect(read.items.allSatisfy { $0.read })
        #expect(try await ben.client.me().counts.unreadNotifications == 0)

        // Il poller: il primo giro segna dove si è, poi dà solo quello che nasce dopo.
        let poller = NotificationsPoller(client: ben.client, configuration: NotificationsPoller.Configuration(interval: 0.3))
        let arrived = LiveBox<AppNotification>()
        let stream = await poller.notifications()
        let reader = Task { for await item in stream { arrived.append(item) } }
        await poller.start()
        try await Live.eventually("primo giro del poller") { await poller.since != nil }
        guard case .pending(let request) = try await cara.client.requestFriend(handle: ben.handle) else {
            Issue.record("la richiesta di cara doveva restare in attesa")
            await poller.stop()
            reader.cancel()
            return
        }
        try await Live.eventually("notifica nuova dal poller") { arrived.values.contains { $0.payload == .friendRequest(requestID: request.id) } }
        try await Live.eventually("da leggere: una") { await poller.unread == 1 }
        await poller.stop()
        reader.cancel()
        #expect(arrived.values.count == 1)
        #expect(arrived.values.first?.from?.id == cara.id)

        // Rifiutata: sparisce con la sua notifica, nessuno viene avvisato.
        try await ben.client.declineFriendRequest(id: request.id)
        #expect(try await ben.client.notifications().items.contains { $0.payload == .friendRequest(requestID: request.id) } == false)
        #expect(try await cara.client.friends().outgoing.isEmpty)
        // Ritirata da chi l'aveva mandata: lo stesso.
        guard case .pending(let second) = try await cara.client.requestFriend(handle: ben.handle) else {
            Issue.record("la seconda richiesta doveva restare in attesa")
            return
        }
        try await cara.client.withdrawFriendRequest(id: second.id)
        #expect(try await ben.client.friends().incoming.contains { $0.id == second.id } == false)
        #expect(try await ben.client.notifications().items.contains { $0.payload == .friendRequest(requestID: second.id) } == false)
    }

    // MARK: - Classifica e badge

    @Test func classificaBadgeEStagioni() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        try await world.befriend(ada, ben)
        try await ensureListening(cara)
        let season = Self.season(Date())

        let board = try await ben.client.leaderboard()
        #expect(board.season.id == season)
        #expect(!board.season.final)
        #expect(board.season.startsAt == Self.seasonStart(Date(), months: 0))
        #expect(board.season.endsAt == Self.seasonStart(Date(), months: 1))
        #expect(board.entries.contains { $0.user.id == cara.id })
        #expect(board.entries.map(\.rank) == board.entries.indices.map { $0 + 1 })
        #expect(zip(board.entries, board.entries.dropFirst()).allSatisfy { $0.seconds >= $1.seconds })
        let caraBoard = try await cara.client.leaderboard()
        let mine = try #require(caraBoard.me)
        #expect(caraBoard.entries.first { $0.user.id == cara.id }?.rank == mine.rank)
        #expect(caraBoard.entries.first { $0.user.id == cara.id }?.seconds == mine.seconds)
        let limited = try await ben.client.leaderboard(season: season, limit: 1)
        #expect(limited.season.id == season)
        #expect(limited.entries.count == 1)
        // Fra amici: ben e ada soltanto.
        let friends = try await ben.client.leaderboard(scope: .friends)
        #expect(friends.entries.allSatisfy { [ada.id, ben.id].contains($0.user.id) })
        let future = await Live.apiError { _ = try await ben.client.leaderboard(season: "2999-01") }
        #expect(future?.code == "invalid_season")

        // I numeri pubblici, e la classifica spenta che li nasconde.
        let stats = try await ben.client.userStats(handle: cara.handle)
        #expect(stats.totalHours == 0)
        #expect(stats.season.id == season)
        #expect(stats.season.rank == mine.rank)
        _ = try await cara.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(leaderboard: false)))
        let hidden = try await ben.client.userStats(handle: cara.handle)
        #expect(hidden.totalHours == nil)
        #expect(hidden.season.rank == nil)
        #expect(try await ben.client.leaderboard().entries.contains { $0.user.id == cara.id } == false)
        #expect(try await cara.client.myStats().season.rank == nil)
        _ = try await cara.client.updateProfile(ProfilePatch(privacy: PrivacyPatch(leaderboard: true)))
        #expect(try await ben.client.leaderboard().entries.contains { $0.user.id == cara.id })

        // Su un server nuovo nessuna stagione è ancora chiusa.
        let seasons = try await ben.client.seasons()
        #expect(seasons.items.isEmpty)
        #expect(seasons.nextCursor == nil)

        // early_supporter ai primi account verificati, e i badge nell'ordine del catalogo.
        for person in [ada, ben, cara] {
            let badges = try await person.client.me().user.badges
            let early = badges.first { $0.id == .earlySupporter }
            #expect(early != nil, "\(person.name) senza early_supporter")
            #expect((early?.awardedAt.milliseconds ?? 0) > 0)
            #expect(early?.season == nil)
            let order = badges.map { BadgeID.catalogue.firstIndex(of: $0.id) ?? Int.max }
            #expect(order == order.sorted())
        }
        let admin = await Live.apiError { _ = try await ben.client.grantBadge(handle: ben.handle, badge: .founder) }
        #expect(Self.caseName(admin) == "forbidden")
    }

    // MARK: - Ascoltare insieme

    @Test func stanzaConDueClientVeri() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        try await world.befriend(ada, ben)
        let host = JamClient(client: ada.client, socket: LiveSocketTransport(who: "ada"))
        // L'orologio dell'ospite è avanti di 4,5 secondi: sulla stessa macchina lo scarto vero sarebbe zero, e un
        // errore di segno nel calcolo non si vedrebbe.
        let guest = JamClient(client: ben.client, socket: LiveSocketTransport(who: "ben"), clock: SkewedClock(skew: Self.guestSkew))
        let guestEvents = LiveBox<JamClient.Event>()
        let stream = await guest.events()
        let collector = Task { for await event in stream { guestEvents.append(event) } }
        do {
            try await jamRound(host: host, guest: guest, events: guestEvents, ada: ada, ben: ben, cara: cara)
        } catch {
            await host.leave()
            await guest.leave()
            collector.cancel()
            throw error
        }
        await host.leave()
        await guest.leave()
        collector.cancel()
    }

    private func jamRound(host: JamClient, guest: JamClient, events: LiveBox<JamClient.Event>,
                          ada: LivePerson, ben: LivePerson, cara: LivePerson) async throws {
        let created = try await Live.within(15, "apertura della stanza", onTimeout: { await host.leave() }) { try await host.open() }
        let code = created.code
        #expect(code.count == 6)
        #expect(created.host.id == ada.id)
        #expect(created.settings == JamSettings())
        let again = await Live.apiError { _ = try await ada.client.createJam() }
        #expect(again?.status == 409)
        #expect(again?.hostedJamCode == code)
        // Un biglietto falso non apre il socket.
        do {
            let fake = ada.client.jamSocketURL(code: code, ticket: "tkt_" + String(repeating: "a", count: 32))
            let socket = try await LiveSocketTransport(who: "falso").connect(to: fake, userAgent: Live.identity.userAgent)
            await socket.close(code: 1000, reason: nil)
            Issue.record("il server ha aperto un socket con un biglietto falso")
        } catch let refused as SocketRefused {
            #expect(refused.status == 401)
        }

        // L'ospite entra col codice scritto in minuscolo.
        try await Live.within(15, "ingresso dell'ospite", onTimeout: { await guest.leave() }) { try await guest.join(code: code.lowercased()) }
        #expect(await guest.status == .connected)
        #expect(await guest.code == code)
        try await Live.eventually("due persone per tutti e due") {
            let a = await host.state?.people.count
            let b = await guest.state?.people.count
            return a == 2 && b == 2
        }
        let state = try #require(await guest.state)
        #expect(state.hostID == ada.id)
        #expect(state.people.map(\.userID) == [ada.id, ben.id])
        #expect(state.current == nil)
        #expect(state.queue.isEmpty)

        // Gli inviti arrivano solo agli amici.
        let invited = try await ada.client.inviteToJam(code: code, userIDs: [ben.id, cara.id])
        #expect(invited == [ben.id])
        let invite = try await ben.client.notifications().items.first { $0.kind == .jamInvite }
        #expect(invite?.payload == .jamInvite(code: code))
        #expect(invite?.from?.id == ada.id)

        // Lo scarto dell'orologio dai giri di ping: stessa macchina, quindi quasi zero.
        try await Live.eventually("giri di ping") {
            let a = await host.clockSync.samples.count
            let b = await guest.clockSync.samples.count
            return a >= 3 && b >= 3
        }
        let offset = try #require(await guest.clockOffset)
        #expect(abs(offset + Self.guestSkew) < 0.1, "scarto stimato \(offset) s, l'orologio dell'ospite è avanti di \(Self.guestSkew) s")
        #expect(abs(try #require(await host.clockOffset)) < 0.1)

        // L'ospite propone due brani; comandare la riproduzione invece non può.
        let first = song(50, durationMs: 180_000)
        let second = song(51, durationMs: 200_000)
        try await guest.add(tracks: [first, second])
        try await Live.eventually("coda con i brani dell'ospite") {
            let a = await host.state?.queue.count
            let b = await guest.state?.queue.count
            return a == 2 && b == 2
        }
        let queue = try #require(await host.state?.queue)
        #expect(queue.map(\.track.key) == [first.key, second.key])
        #expect(queue.allSatisfy { $0.addedBy == ben.id })
        try await guest.pause()
        try await Live.eventually("rifiuto all'ospite") { events.values.contains(.error(.forbidden)) }

        // Play, salto, pausa e ripresa dall'host: l'ospite deve stare entro 150 ms da dove la stanza è davvero.
        let playSent = try await command("play", host: host, guest: guest) { try await host.play() }
        try await expectFollows(guest, host, item: queue[0].id, playing: true) { now in Self.ms(now.timeIntervalSince(playSent)) }

        let seekSent = try await command("seek", host: host, guest: guest) { try await host.seek(to: 60) }
        try await expectFollows(guest, host, item: queue[0].id, playing: true) { now in 60_000 + Self.ms(now.timeIntervalSince(seekSent)) }

        let pauseSent = try await command("pause", host: host, guest: guest) { try await host.pause() }
        let pausedAt = 60_000 + Self.ms(pauseSent.timeIntervalSince(seekSent))
        try await expectFollows(guest, host, item: queue[0].id, playing: false) { _ in pausedAt }
        await Live.sleep(0.3)
        try await expectFollows(guest, host, item: queue[0].id, playing: false) { _ in pausedAt }
        let paused = try #require(await guest.state?.current?.positionMs)

        let resumeSent = try await command("ripresa", host: host, guest: guest) { try await host.play() }
        try await expectFollows(guest, host, item: queue[0].id, playing: true) { now in paused + Self.ms(now.timeIntervalSince(resumeSent)) }

        let skipSent = try await command("skip", host: host, guest: guest) { try await host.skip(.next) }
        try await expectFollows(guest, host, item: queue[1].id, playing: true) { now in Self.ms(now.timeIntervalSince(skipSent)) }
        let info = try await ben.client.jam(code: code)
        #expect(info.code == code)
        #expect(info.host?.id == ada.id)
        #expect(info.people.count == 2)
        #expect(info.track?.key == second.key)
        #expect(info.playing)

        // L'host esce: la stanza passa all'ospite, che ora comanda.
        await host.leave()
        #expect(await host.status == .closed(.left))
        try await Live.eventually("l'ospite diventa padrone di casa") {
            let state = await guest.state
            return state?.hostID == ben.id && state?.people.map(\.userID) == [ben.id]
        }
        _ = try await command("pausa del nuovo host", host: nil, guest: guest) { try await guest.pause() }
        #expect(await guest.state?.current?.playing == false)

        // Fine per tutti: la stanza e il suo invito spariscono.
        try await guest.end()
        try await Live.eventually("stanza finita") { await guest.status == .closed(.ended) }
        #expect(await guest.state == nil)
        #expect(Self.caseName(await Live.apiError { _ = try await ben.client.jam(code: code) }) == "notFound")
        #expect(try await ben.client.notifications().items.contains { $0.payload == .jamInvite(code: code) } == false)
    }

    /// Manda un comando e aspetta che lo stato nuovo arrivi all'ospite (e all'host, se c'è). Restituisce quando è partito.
    private func command(_ what: String, host: JamClient?, guest: JamClient, _ action: @Sendable () async throws -> Void) async throws -> Date {
        let guestBefore = await guest.state?.rev ?? 0
        let hostBefore = await host?.state?.rev ?? 0
        let sent = Date()
        try await action()
        try await Live.eventually("stato dopo \(what)", timeout: 5) {
            let g = await guest.state?.rev ?? 0
            let h = await host?.state?.rev ?? Int.max
            return g > guestBefore && (host == nil || h > hostBefore)
        }
        return sent
    }

    /// Quanto è avanti l'orologio dell'ospite nella prima prova della stanza.
    static let guestSkew: TimeInterval = 4.5

    /// Dove l'ospite crede che sia la riproduzione, confrontato con la verità calcolata qui dall'ora del comando.
    /// L'ospite legge l'ora dal suo orologio, avanti di `guestSkew`.
    private func expectFollows(_ guest: JamClient, _ host: JamClient, item: String, playing: Bool, truth: (Date) -> Int,
                               sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let now = Date()
        let guestNow = now.addingTimeInterval(Self.guestSkew)
        let seen = try #require(await guest.expectedPosition(now: guestNow), sourceLocation: sourceLocation)
        let hostView = try #require(await host.expectedPosition(now: now), sourceLocation: sourceLocation)
        let want = truth(now)
        #expect(seen.itemID == item, sourceLocation: sourceLocation)
        #expect(seen.playing == playing, sourceLocation: sourceLocation)
        #expect(abs(seen.positionMs - want) <= 150, "ospite a \(seen.positionMs) ms, la stanza a \(want) ms", sourceLocation: sourceLocation)
        #expect(abs(hostView.positionMs - seen.positionMs) <= 150, "host a \(hostView.positionMs) ms, ospite a \(seen.positionMs) ms",
                sourceLocation: sourceLocation)
        #expect(await guest.advice(localPosition: seen.position, now: guestNow) == .inSync, sourceLocation: sourceLocation)
        Live.note("ospite \(seen.positionMs) ms, atteso \(want) ms, scarto \(seen.positionMs - want) ms")
    }

    // MARK: - Discord

    @Test func discordSenzaConfigurazione() async throws {
        let ben = try await world.person("ben")
        let link = await Live.apiError { _ = try await ben.client.startDiscordLink() }
        #expect(Self.caseName(link) == "notConfigured")
        let ticket = "atk_" + String(repeating: "a", count: 32)
        let finish = await Live.apiError { _ = try await ben.client.finishDiscordLink(ticket: ticket, verifier: PKCE().verifier) }
        #expect(Self.caseName(finish) == "notConfigured")
        let exchange = await Live.apiError { _ = try await Live.client().exchangeDiscordTicket(ticket, verifier: PKCE().verifier) }
        #expect(Self.caseName(exchange) == "invalidTicket")
        // Scollegare quando non c'è niente di collegato non fa niente, e la sessione resta.
        try await ben.client.unlinkDiscord()
        #expect(try await ben.client.me().user.discord == nil)
        // L'indirizzo di partenza è quello giusto: il server risponde, ma senza configurazione.
        let attempt = ben.client.startDiscordSignIn()
        let (data, response) = try await URLSession.shared.data(from: attempt.url)
        #expect((response as? HTTPURLResponse)?.statusCode == 404)
        #expect((try? JSONDecoder().decode(JSONValue.self, from: data))?["error"]?.stringValue == "not_configured")
    }

    // MARK: - Altro sul profilo e sugli amici

    @Test func handleCambiatoDueVoltePoiBasta() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let original = ben.handle
        let renamed = "\(original)_n"
        #expect(try await ben.client.me().handleChangesLeft == 2)
        #expect(Self.caseName(await Live.apiError { _ = try await ben.client.updateProfile(ProfilePatch(handle: ada.handle)) }) == "handleTaken")
        #expect(Self.caseName(await Live.apiError { _ = try await ben.client.updateProfile(ProfilePatch(handle: "admin")) }) == "handleReserved")
        #expect(Self.caseName(await Live.apiError { _ = try await ben.client.updateProfile(ProfilePatch(handle: "x")) }) == "handleInvalid")

        let first = try await ben.client.updateProfile(ProfilePatch(handle: "@" + renamed.uppercased()))
        #expect(first.user.handle == renamed)
        #expect(first.handleChangesLeft == 1)
        // L'handle vecchio non porta più a nessuno, e resta tenuto per chi lo aveva.
        #expect(Self.caseName(await Live.apiError { _ = try await ada.client.user(handle: original) }) == "notFound")
        #expect(try await ada.client.user(handle: renamed).id == ben.id)
        #expect(try await Live.client().checkHandle(original).reason == .taken)

        let back = try await ben.client.updateProfile(ProfilePatch(handle: original))
        #expect(back.user.handle == original)
        #expect(back.handleChangesLeft == 0)
        // Due cambi ogni 14 giorni: il terzo no.
        let limit = await Live.apiError { _ = try await ben.client.updateProfile(ProfilePatch(handle: renamed)) }
        #expect(Self.caseName(limit) == "rateLimited")
        #expect(limit?.code == "handle_change_limit")
        #expect(limit?.status == 429)
        #expect(try await ben.client.me().user.handle == original)
    }

    @Test func privacyRicercaRichiesteVisitePlaylist() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        let prefix = String(ben.handle.prefix(6))
        let privacy = { @Sendable (patch: PrivacyPatch) async throws -> PrivacySettings in
            try await ben.client.updateProfile(ProfilePatch(privacy: patch)).user.privacy
        }

        // Chi non vuole farsi trovare non esce nella ricerca.
        #expect(try await ada.client.searchUsers(prefix).contains { $0.id == ben.id })
        #expect(try await privacy(PrivacyPatch(discoverable: false)).discoverable == false)
        #expect(try await ada.client.searchUsers(prefix).contains { $0.id == ben.id } == false)
        _ = try await privacy(PrivacyPatch(discoverable: true))

        // Richieste chiuse a tutti, poi solo agli amici degli amici (cara non ne ha in comune con ben).
        #expect(try await privacy(PrivacyPatch(friendRequests: .nobody)).friendRequests == .nobody)
        let nobody = await Live.apiError { _ = try await cara.client.requestFriend(handle: ben.handle) }
        #expect(Self.caseName(nobody) == "forbidden")
        #expect(nobody?.code == "requests_closed")
        _ = try await privacy(PrivacyPatch(friendRequests: .friendsOfFriends))
        #expect(await Live.apiError { _ = try await cara.client.requestFriend(handle: ben.handle) }?.code == "requests_closed")
        _ = try await privacy(PrivacyPatch(friendRequests: .everyone))

        // Le visite nascoste agli altri; chi ha il profilo le vede sempre.
        _ = try await privacy(PrivacyPatch(showViews: false))
        #expect(try await ada.client.user(handle: ben.handle).views == nil)
        #expect(try await ben.client.me().user.views >= 1)
        _ = try await privacy(PrivacyPatch(showViews: true))
        #expect(try await ada.client.user(handle: ben.handle).views != nil)

        // Le playlist pubbliche nascoste dal profilo; le proprie si vedono sempre.
        let shown = try await ben.client.createPlaylist(name: "Pubblica di Ben", visibility: .public)
        #expect(try await ada.client.userPlaylists(handle: ben.handle).items.contains { $0.id == shown.id })
        _ = try await privacy(PrivacyPatch(showPlaylists: false))
        #expect(try await ada.client.userPlaylists(handle: ben.handle).items.isEmpty)
        #expect(try await ben.client.userPlaylists(handle: ben.handle).items.contains { $0.id == shown.id })
        _ = try await privacy(PrivacyPatch(showPlaylists: true))
        try await ben.client.deletePlaylist(id: shown.id)
        #expect(try await ben.client.me().user.privacy == PrivacySettings())
    }

    @Test func amiciziaAutomaticaEBlocchi() async throws {
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        // Chi chiede a chi gli aveva già chiesto diventa subito amico.
        guard case .pending(let request) = try await cara.client.requestFriend(handle: ben.handle) else {
            Issue.record("la richiesta di cara doveva restare in attesa")
            return
        }
        guard case .friends(let friend) = try await ben.client.requestFriend(handle: cara.handle) else {
            Issue.record("ben doveva diventare amico di cara subito")
            return
        }
        #expect(friend.id == cara.id)
        #expect(friend.since.milliseconds > 0)
        #expect(try await cara.client.friends().friends.contains { $0.id == ben.id })
        #expect(try await ben.client.friends().incoming.contains { $0.id == request.id } == false)
        #expect(try await cara.client.notifications().items.contains { $0.kind == .friendAccepted && $0.from?.id == ben.id })
        let twice = await Live.apiError { _ = try await ben.client.requestFriend(handle: cara.handle) }
        #expect(twice?.code == "already_friends")

        // Un blocco toglie l'amicizia e nasconde tutto nei due versi.
        try await ben.client.block(userID: cara.id)
        #expect(try await ben.client.blocks().contains { $0.user.id == cara.id && $0.createdAt.milliseconds > 0 })
        #expect(try await ben.client.friends().friends.contains { $0.id == cara.id } == false)
        #expect(Self.caseName(await Live.apiError { _ = try await cara.client.user(handle: ben.handle) }) == "notFound")
        #expect(Self.caseName(await Live.apiError { _ = try await ben.client.user(handle: cara.handle) }) == "notFound")
        #expect(Self.caseName(await Live.apiError { _ = try await cara.client.userStats(handle: ben.handle) }) == "notFound")
        #expect(Self.caseName(await Live.apiError { _ = try await cara.client.requestFriend(handle: ben.handle) }) == "notFound")
        #expect(try await cara.client.searchUsers(String(ben.handle.prefix(6))).contains { $0.id == ben.id } == false)

        // Tolto il blocco ci si rivede, ma l'amicizia non torna da sola.
        try await ben.client.unblock(userID: cara.id)
        #expect(try await ben.client.blocks().isEmpty)
        #expect(try await cara.client.user(handle: ben.handle).relation == .none)
    }

    @Test func pagineConCursori() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        try await world.befriend(ada, ben)
        // Due inviti a collaborare: ben ha almeno due notifiche e due playlist nell'elenco.
        let first = try await ada.client.createPlaylist(name: "Pagine uno")
        let second = try await ada.client.createPlaylist(name: "Pagine due")
        try await ada.client.addPlaylistCollaborator(id: first.id, userID: ben.id)
        try await ada.client.addPlaylistCollaborator(id: second.id, userID: ben.id)

        let page1 = try await ben.client.notifications(limit: 1)
        #expect(page1.items.count == 1)
        let cursor = try #require(page1.nextCursor)
        let page2 = try await ben.client.notifications(cursor: cursor, limit: 1)
        #expect(page2.items.count == 1)
        #expect(page2.items.first?.id != page1.items.first?.id)
        #expect((page2.items.first?.createdAt ?? ServerTime(milliseconds: .max)) <= (page1.items.first?.createdAt ?? ServerTime(milliseconds: 0)))

        let one = try await Pagination.collect { cursor in try await ben.client.playlists(cursor: cursor, limit: 1) }
        let whole = try await ben.client.playlists(limit: 200)
        #expect(one.count >= 2)
        #expect(one.map(\.id) == whole.items.map(\.id))
        var pages = 0
        for try await _ in Pagination.pages({ cursor in try await ben.client.playlists(cursor: cursor, limit: 1) }) { pages += 1 }
        #expect(pages == whole.items.count)

        for n in 70..<73 { try await ben.client.saveToLibrary(song(n)) }
        let library = try await Pagination.collect { cursor in try await ben.client.library(cursor: cursor, limit: 2) }
        let all = try await ben.client.library(limit: 1000)
        #expect(library.count >= 3)
        #expect(library.map(\.id) == all.items.map(\.id))

        try await ada.client.deletePlaylist(id: first.id)
        try await ada.client.deletePlaylist(id: second.id)
    }

    // MARK: - Limiti

    @Test func limitiDiPesoEGrandiQuantita() async throws {
        let ben = try await world.person("ben")
        // Il peso di un'istantanea contato qui deve essere quello del server: 2048 byte passano, 2049 no.
        // Con le lettere accentate (due byte l'una) si vede se tutti e due contano byte e non caratteri.
        var exact = Track(key: "h:peso-\(world.suffix)", title: "", artists: [ArtistRef(name: "Qualcuno")], durationMs: 1_000)
        while Snapshot.byteCount(exact) < Snapshot.maxBytes - 1 { exact.title += "è" }
        if Snapshot.byteCount(exact) < Snapshot.maxBytes { exact.title += "a" }
        try #require(Snapshot.byteCount(exact) == Snapshot.maxBytes)
        #expect(try await ben.client.saveToLibrary(exact).track?.title == exact.title)
        var heavier = exact
        heavier.title += "a"
        let over = heavier
        let tooBig = await Live.apiError { _ = try await ben.client.saveToLibrary(over) }
        #expect(Self.caseName(tooBig) == "payloadTooLarge")
        #expect(tooBig?.code == "snapshot_too_large")
        // Le parti che si possono perdere vanno via, e l'istantanea passa.
        var rich = exact
        rich.title = "Ricco"
        rich.refs = Dictionary(uniqueKeysWithValues: (0..<40).map { ("catalogo\($0)", String(repeating: "x", count: 60)) })
        #expect(Snapshot.byteCount(rich) > Snapshot.maxBytes)
        #expect(try await ben.client.saveToLibrary(rich).track?.refs.isEmpty == true)

        // Un'immagine oltre il limite della foto: il client lo deve dire come troppo grande, non come rete giù.
        var padded = TinyImage.png()
        padded.append(Data(count: ProfileImageSlot.avatar.maxBytes + 1 - padded.count))
        let huge = padded
        let large = await Live.apiError { _ = try await ben.client.uploadProfileImage(.avatar, data: huge, contentType: "image/png") }
        #expect(Self.caseName(large) == "payloadTooLarge")

        // Oltre i 500 per chiamata il client divide da solo.
        let many = (0..<501).map { song(1_000 + $0) }
        #expect(try await ben.client.importLibrary(allTracks: many) == 501)
        let tooMany = await Live.apiError { _ = try await ben.client.importLibrary(tracks: many) }
        #expect(tooMany?.code == "too_many")
        let list = try await ben.client.createPlaylist(name: "Lunga")
        let items = try await ben.client.addPlaylistItems(id: list.id, allTracks: many)
        #expect(items.count == 501)
        let full = try await ben.client.fullPlaylist(id: list.id)
        #expect(full.items.map(\.track.key) == many.map(\.key))
        #expect(full.playlist.itemCount == 501)
        try await ben.client.deletePlaylist(id: list.id)

        // Una stanza che non c'è.
        let ghost = JamClient(client: ben.client, socket: LiveSocketTransport(who: "ben"))
        let missing = await Live.apiError {
            try await Live.within(15, "stanza che non c'è", onTimeout: { await ghost.leave() }) { try await ghost.join(code: "ZZZZZZ") }
        }
        #expect(Self.caseName(missing) == "notFound")
        #expect(await ghost.status == .closed(.notFound))
    }

    // MARK: - Stanza: gli altri comandi, l'espulsione, la caduta della rete

    @Test func stanzaComandiEspulsioneRiconnessione() async throws {
        let ada = try await world.person("ada")
        let ben = try await world.person("ben")
        let cara = try await world.person("cara")
        let sockets = LiveBox<LiveSocket>()
        let host = JamClient(client: ada.client, socket: LiveSocketTransport(who: "ada"))
        // Attese brevi fra un tentativo e l'altro: la prova fa cadere il socket e aspetta che torni.
        let guest = JamClient(client: ben.client, socket: LiveSocketTransport(who: "ben", opened: sockets),
                              configuration: JamClient.Configuration(backoff: Backoff(base: 0.2, maximum: 1)))
        let third = JamClient(client: cara.client, socket: LiveSocketTransport(who: "cara"))
        let boxes = (LiveBox<JamClient.Event>(), LiveBox<JamClient.Event>(), LiveBox<JamClient.Event>())
        var readers: [Task<Void, Never>] = []
        for (jam, box) in [(host, boxes.0), (guest, boxes.1), (third, boxes.2)] {
            let stream = await jam.events()
            readers.append(Task { for await event in stream { box.append(event) } })
        }
        do {
            try await jamCommands(host: host, guest: guest, third: third, events: boxes, sockets: sockets, ada: ada, ben: ben, cara: cara)
        } catch {
            for jam in [host, guest, third] { await jam.leave() }
            readers.forEach { $0.cancel() }
            throw error
        }
        for jam in [host, guest, third] { await jam.leave() }
        readers.forEach { $0.cancel() }
    }

    private func jamCommands(host: JamClient, guest: JamClient, third: JamClient,
                             events: (host: LiveBox<JamClient.Event>, guest: LiveBox<JamClient.Event>, third: LiveBox<JamClient.Event>),
                             sockets: LiveBox<LiveSocket>, ada: LivePerson, ben: LivePerson, cara: LivePerson) async throws {
        let code = try await Live.within(15, "apertura", onTimeout: { await host.leave() }) { try await host.open() }.code
        try await Live.within(15, "ingresso di ben", onTimeout: { await guest.leave() }) { try await guest.join(code: code) }
        try await Live.within(15, "ingresso di cara", onTimeout: { await third.leave() }) { try await third.join(code: code) }
        try await Live.eventually("tre persone") { await host.state?.people.count == 3 }

        // La coda: l'host in fondo, l'ospite con `next` (niente in corso: va in cima).
        let a = song(60), b = song(61), c = song(62), d = song(63)
        _ = try await command("coda dell'host", host: host, guest: guest) { try await host.add(tracks: [a, b, c]) }
        _ = try await command("brano dopo quello in corso", host: host, guest: guest) { try await guest.add(tracks: [d], next: true) }
        var queue = try #require(await host.state?.queue)
        #expect(queue.map(\.track.key) == [d, a, b, c].map(\.key))
        let id = Dictionary(uniqueKeysWithValues: queue.map { ($0.track.key, $0.id) })
        _ = try await command("spostamento", host: host, guest: guest) { try await host.move(id: id[c.key]!, after: id[d.key]!) }
        _ = try await command("in cima", host: host, guest: guest) { try await host.move(id: id[b.key]!) }
        queue = try #require(await guest.state?.queue)
        #expect(queue.map(\.track.key) == [b, d, c, a].map(\.key))
        // L'ospite toglie solo quello che ha messo lui.
        let refusals = events.guest.values.count
        try await guest.remove(id: id[a.key]!)
        try await Live.eventually("rifiuto di togliere un brano altrui") { events.guest.values.dropFirst(refusals).contains(.error(.forbidden)) }
        _ = try await command("ben toglie il suo", host: host, guest: guest) { try await guest.remove(id: id[d.key]!) }
        #expect(await host.state?.queue.map(\.track.key) == [b, c, a].map(\.key))

        // Con guests_can_control l'ospite comanda.
        _ = try await command("impostazioni", host: host, guest: guest) { try await host.settings(guestsCanControl: true) }
        #expect(await guest.state?.settings == JamSettings(guestsCanAdd: true, guestsCanControl: true))
        _ = try await command("play dall'ospite", host: host, guest: guest) { try await guest.play() }
        #expect(await host.state?.current?.itemID == id[b.key])
        #expect(await host.state?.current?.playing == true)
        _ = try await command("salto a un brano", host: host, guest: guest) { try await guest.skip(.item(id[a.key]!)) }
        #expect(await host.state?.current?.itemID == id[a.key])
        try await host.skip(.next)
        try await Live.eventually("fine della coda") { events.host.values.contains(.error(.endOfQueue)) }
        _ = try await command("indietro", host: host, guest: guest) { try await host.skip(.previous) }
        #expect(await guest.state?.current?.itemID == id[c.key])
        _ = try await command("impostazioni di prima", host: host, guest: guest) { try await host.settings(guestsCanControl: false) }

        // Più di 50 brani dopo quello in corso: due messaggi, e alla fine restano nell'ordine dato.
        let batch = (0..<51).map { song(200 + $0) }
        try await guest.add(tracks: batch, next: true)
        try await Live.eventually("51 brani in coda") { await host.state?.queue.count == 54 }
        let long = try #require(await host.state?.queue.map(\.track.key))
        #expect(long == [b.key, c.key] + batch.map(\.key) + [a.key])

        // Le reazioni arrivano a tutti, anche a chi le manda.
        try await guest.react("🔥")
        let reaction = JamClient.Event.reaction(userID: ben.id, emoji: "🔥")
        try await Live.eventually("reazione per tutti") {
            events.host.values.contains(reaction) && events.guest.values.contains(reaction) && events.third.values.contains(reaction)
        }

        // La stanza passa a ben e torna ad ada.
        _ = try await command("passaggio a ben", host: host, guest: guest) { try await host.transferHost(to: ben.id) }
        #expect(await guest.state?.hostID == ben.id)
        _ = try await command("ritorno ad ada", host: host, guest: guest) { try await guest.transferHost(to: ada.id) }
        #expect(await host.state?.hostID == ada.id)

        // Espulsa: cara esce e non rientra, nemmeno con un biglietto nuovo.
        _ = try await command("espulsione", host: host, guest: guest) { try await host.kick(userID: cara.id) }
        try await Live.eventually("cara fuori") { await third.status == .closed(.kicked) }
        #expect(events.third.values.contains(.error(.kicked)))
        #expect(await host.state?.people.map(\.userID) == [ada.id, ben.id])
        do {
            try await Live.within(15, "rientro di cara", onTimeout: { await third.leave() }) { try await third.join(code: code) }
            Issue.record("cara è rientrata dopo l'espulsione")
        } catch let error as JamError {
            #expect(error == .closed(.kicked))
        }
        #expect(await third.status == .closed(.kicked))

        // La rete cade sotto i piedi di ben: si riconnette da solo con un biglietto nuovo.
        let before = sockets.values.count
        await sockets.values.last?.inner.close(code: 1001, reason: "prova")
        try await Live.eventually("riconnessione", timeout: 10) {
            let status = await guest.status
            return sockets.values.count == before + 1 && status == .connected
        }
        #expect(events.guest.values.contains(.status(.reconnecting(attempt: 1))))
        try await Live.eventually("ben di nuovo nella stanza") { await host.state?.people.map(\.userID) == [ada.id, ben.id] }

        // Un secondo dispositivo di ben, a mano: conta una volta sola, e alla fine vede il codice di chiusura 4000.
        let ticket = try await ben.client.jamTicket(code: code)
        let raw = try await LiveSocketTransport(who: "ben-secondo").connect(to: ben.client.jamSocketURL(code: code, ticket: ticket.ticket),
                                                                           userAgent: Live.identity.userAgent)
        guard case .state(let joined) = try JamMessage(text: try await raw.receive()) else {
            Issue.record("il primo messaggio doveva essere uno stato")
            await raw.close(code: 1000, reason: nil)
            return
        }
        #expect(joined.people.map(\.userID) == [ada.id, ben.id])

        try await host.end()
        try await Live.eventually("stanza finita per tutti") {
            let h = await host.status
            let g = await guest.status
            return h == .closed(.ended) && g == .closed(.ended)
        }
        let ending = try await Live.within(10, "chiusura del secondo dispositivo", onTimeout: { await raw.close(code: 1000, reason: nil) }) {
            var sawEnded = false
            while true {
                do {
                    if case .ended = try JamMessage(text: try await raw.receive()) { sawEnded = true }
                } catch let close as SocketClose {
                    return (sawEnded, close.code)
                }
            }
        }
        #expect(ending.0)
        #expect(ending.1 == JamCloseCode.ended)
    }

    // MARK: - Aiuti

    /// Un po' di tempo contato per cara in questa stagione, se nessuna prova l'ha già fatto: due chiamate a 60
    /// secondi di distanza sull'orologio delle prove, poi l'orologio fermo.
    private func ensureListening(_ person: LivePerson) async throws {
        guard await !world.listened else { return }
        let token = try #require(person.store.load())
        let clock = ManualClock(Date().timeIntervalSince1970.rounded(.down))
        let timed = Live.client(store: InMemorySessionStore(token: token), clock: clock)
        let track = song(2)
        _ = try await timed.putPresence(track: track, positionMs: 0, playing: true)
        clock.advance(by: 60)
        _ = try await timed.putPresence(track: track, positionMs: 60_000, playing: true)
        try await timed.clearPresence()
        try #require(try await timed.myStats().season.countedSeconds >= 60, "il server deve girare con TEST_CLOCK=1")
        await world.markListened()
    }

    static func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1000).rounded()) }

    private static func utc(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter
    }

    /// Il giorno UTC, come lo scrive il server.
    static func day(_ date: Date) -> String { utc("yyyy-MM-dd").string(from: date) }
    /// La stagione: il mese UTC.
    static func season(_ date: Date) -> String { utc("yyyy-MM").string(from: date) }

    /// L'inizio del mese UTC di `date`, spostato di `months`.
    static func seasonStart(_ date: Date, months: Int) -> ServerTime {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month], from: date)
        let start = calendar.date(from: parts)!
        return ServerTime(calendar.date(byAdding: .month, value: months, to: start)!)
    }

    /// Il nome del caso di un errore del client, per confronti che dicono bene cosa è arrivato.
    static func caseName(_ error: APIError?) -> String {
        guard let error else { return "nessun errore" }
        switch error {
        case .emailNotVerified: return "emailNotVerified"
        case .invalidCode: return "invalidCode"
        case .invalidCredentials: return "invalidCredentials"
        case .handleInvalid: return "handleInvalid"
        case .handleReserved: return "handleReserved"
        case .handleTaken: return "handleTaken"
        case .emailTaken: return "emailTaken"
        case .rateLimited: return "rateLimited"
        case .unauthorized: return "unauthorized"
        case .invalidTicket: return "invalidTicket"
        case .forbidden: return "forbidden"
        case .notFound: return "notFound"
        case .notConfigured: return "notConfigured"
        case .payloadTooLarge: return "payloadTooLarge"
        case .server(let failure): return "server(\(failure.code))"
        case .networkDown(let code): return "networkDown(\(code.rawValue))"
        case .invalidResponse(let status, let reason): return "invalidResponse(\(status): \(reason))"
        case .notSignedIn: return "notSignedIn"
        }
    }
}
