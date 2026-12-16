#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import PlayerCloud
import PlayerCore
import PlayerModels

/// La prova del server, fuori schermo e senza nessuno davanti (`SCATTO_SERVER=1`, `SERVER=<indirizzo>`).
/// Passa dai servizi veri dell'app come farebbero le pagine: crea un account col codice del server locale, cambia il
/// profilo, fa una playlist, mette un cuore, diventa amico di un secondo account, racconta cosa ascolta, legge cosa
/// ascolta l'amico e la classifica. Accanto all'immagine scrive un .json con quello che è tornato a ogni passo.
/// Solo un server locale in modalità sviluppo (`DEV_RETURN_CODES=1`) rimanda i codici: altrove la prova si ferma.
@MainActor
enum ProvaServer {
    /// Quello che la prova ha creato, per gli scatti: `playlist:prova` e `persona:prova`.
    private static var creati: [String: String] = [:]

    static func creato(_ argomento: String) -> String { argomento == "prova" ? (creati["playlist"] ?? creati["persona"] ?? argomento) : argomento }
    static func esegui(_ app: AppModel, percorso: String, vista: String) async {
        let ambiente = ProcessInfo.processInfo.environment
        let fatti = Fatti(file: URL(fileURLWithPath: percorso + ".json"))
        let cartella = URL(fileURLWithPath: percorso).deletingLastPathComponent()
        // una prova bloccata non deve restare accesa: dopo la scadenza scrive quello che ha ed esce
        let scadenza = Double(ambiente["SCATTO_SCADENZA"] ?? "") ?? 240
        Task {
            try? await Task.sleep(for: .seconds(scadenza))
            fatti.passo("deadline", ok: false, ["after_seconds": scadenza])
            fatti.scrivi()
            exit(3)
        }
        // mai il server di base per sbaglio: l'indirizzo va dato
        guard let indirizzo = ambiente["SERVER"], !indirizzo.isEmpty else {
            fatti.passo("server", ok: false, ["error": "SERVER is not set: the proof refuses to use the default server"])
            fatti.scrivi()
            exit(2)
        }
        let server = Server.comune
        var aperti: [String] = []
        server.apriNelBrowser = { aperti.append($0.absoluteString) }

        // 0. il Portachiavi: salva, rilegge, toglie (un conto a parte, mai la sessione vera)
        let prova = Portachiavi(conto: "prova-" + UUID().uuidString)
        do {
            try prova.save("ses_prova_portachiavi")
            let letto = try prova.load()
            try prova.clear()
            let dopo = try prova.load()
            fatti.passo("keychain_round_trip", ok: letto == "ses_prova_portachiavi" && dopo == nil,
                        ["service": prova.servizio, "loaded": letto ?? "", "after_clear": dopo ?? "nil"])
        } catch {
            try? prova.clear()
            fatti.passo("keychain_round_trip", ok: false, ["error": String(describing: error)])
        }

        // 1. il server c'è
        await server.avvia(app)
        fatti.passo("health", ok: server.stato == .pronto, ["server": indirizzo, "state": "\(server.stato)"])
        if vista == "accesso" {
            // la pagina d'accesso fa da sola (con `PROVA_ACCESSO=server` registra davvero fino al codice)
            fatti.scrivi()
            return
        }
        guard server.stato == .pronto else {
            // come «Use demo data» nella pagina d'accesso: si passa al mondo di prova
            await server.usaDatiDiProva()
            fatti.passo("demo_fallback", ok: app.servizi.account.account != nil && !(app.servizi.account is ServerAccount),
                        ["account": app.servizi.account.account?.handle ?? "nil", "rail_playlists": app.playlist.count])
            fatti.scrivi()
            return
        }

        let account = server.account!
        let sociale = server.sociale!
        let libreria = server.libreria!
        let sigla = String(UInt64(Date().timeIntervalSince1970 * 1000) % 2_176_782_336, radix: 36)
        let emailA = "ada.\(sigla)@example.com", handleA = "ada_\(sigla)", passwordA = "listening-2026"
        let handleB = "ben_\(sigla)"

        // 2. un accesso sbagliato dice cosa non va
        do {
            try await account.entra(login: "nobody.\(sigla)@example.com", password: "wrong-password-1")
            fatti.passo("sign_in_wrong_password", ok: false, ["error": "signed in?"])
        } catch {
            fatti.passo("sign_in_wrong_password", ok: error.localizedDescription == "Wrong email, @name or password.",
                        ["message": error.localizedDescription])
        }

        // 2b. un account mai confermato: la password giusta porta al codice, con l'email dell'account
        let handleZ = "zoe_\(sigla)"
        do {
            try await account.registra(email: "zoe.\(sigla)@example.com", password: passwordA, handle: handleZ, nome: "")
            account.codiceDiProva = nil
            try await account.entra(login: "@" + handleZ, password: passwordA)
            fatti.passo("sign_in_unverified", ok: false, ["error": "signed in without a code"])
        } catch let daConfermare as EmailDaConfermare {
            fatti.passo("sign_in_unverified", ok: daConfermare.email == "zoe.\(sigla)@example.com",
                        ["error_type": "EmailDaConfermare", "email": daConfermare.email, "message": daConfermare.localizedDescription])
        } catch {
            fatti.passo("sign_in_unverified", ok: false, ["error": error.localizedDescription])
        }
        do {
            try await account.registra(email: "altra.\(sigla)@example.com", password: passwordA, handle: handleZ, nome: "")
            fatti.passo("sign_up_taken_handle", ok: false, ["error": "accepted a taken handle"])
        } catch {
            fatti.passo("sign_up_taken_handle", ok: error.localizedDescription == "@\(handleZ) is already taken.", ["message": error.localizedDescription])
        }

        // 3. registrazione e codice del server locale
        do {
            try await account.registra(email: emailA, password: passwordA, handle: handleA, nome: "Ada")
            fatti.passo("sign_up", ok: account.codiceDiProva?.count == 6, ["email": emailA, "handle": handleA, "dev_code": account.codiceDiProva ?? ""])
        } catch {
            fatti.passo("sign_up", ok: false, ["error": error.localizedDescription])
            fatti.scrivi()
            return
        }
        let codice = account.codiceDiProva ?? ""
        do {
            try await account.verifica(email: emailA, codice: codice == "000000" ? "111111" : "000000")
            fatti.passo("verify_wrong_code", ok: false, ["error": "accepted a wrong code"])
        } catch {
            fatti.passo("verify_wrong_code", ok: error.localizedDescription.hasPrefix("That code isn't right"), ["message": error.localizedDescription])
        }
        do {
            try await account.verifica(email: emailA, codice: codice)
            let a = account.account
            fatti.passo("verify", ok: a?.handle == handleA,
                        ["account": ["id": a?.id ?? "", "email": a?.email ?? "", "handle": a?.handle ?? "", "name": a?.nome ?? ""],
                         "app_profile_name": app.profilo?.nome ?? "", "app_playlists": app.playlist.count, "liked_keys": app.lettore.preferiti.count])
        } catch {
            fatti.passo("verify", ok: false, ["error": error.localizedDescription])
            fatti.scrivi()
            return
        }

        // 4. i controlli dell'handle, come mentre si scrive
        let esiti: [String: String] = [
            "admin": "\(await account.handleLibero("admin"))", "a.": "\(await account.handleLibero("a."))",
            handleA: "\(await account.handleLibero(handleA))", handleB: "\(await account.handleLibero(handleB))",
        ]
        fatti.passo("handle_checks", ok: esiti["admin"] == "riservato" && esiti[handleA] == "libero" && esiti[handleB] == "libero"
                    && esiti["a."]?.hasPrefix("nonValido") == true, esiti)

        // il materiale: le classifiche del catalogo (copertine vere), o brani inventati senza rete
        for _ in 0..<40 where app.perTe.count < 8 || app.riprendi.count < 6 { try? await Task.sleep(for: .milliseconds(250)) }
        let brani = app.perTe.count >= 8 ? app.perTe : (0..<8).map { n in
            Track(key: "isrc:TEST0000000\(n)", title: "Test song \(n + 1)", artists: [ArtistRef(name: "Test band")], durationMs: 180_000 + n * 7_000)
        }
        let dischi = app.riprendi.count >= 6 ? app.riprendi : (0..<6).map { Album(id: "h:album\($0)", title: "Test album \($0 + 1)", artists: [ArtistRef(name: "Test band")]) }
        fatti.passo("material", ok: true, ["tracks": brani.count, "albums": dischi.count, "from_catalog": app.perTe.count >= 8])
        let immagini = cartella.appendingPathComponent("immagini")
        let foto = await immagine(dischi[0].artwork, "ada-foto", in: immagini)
        let banner = await immagine(dischi[1].artwork, "ada-banner", in: immagini)
        let sfondo = await immagine(dischi[2].artwork, "ada-sfondo", in: immagini)
        let copertina = await immagine(dischi[3].artwork, "playlist", in: immagini)
        let fotoB = await immagine(dischi[5].artwork, "ben-foto", in: immagini)

        // 5. il profilo, ogni personalizzazione
        do {
            let prima = try await sociale.profilo(handle: nil)
            var modifica = ModificaProfilo(nome: "Ada Rossi", handle: handleA, bio: "Night listener. Whole records, no skipping.",
                                           accento: 0xF2C66D, sfumatura: [0xC9E4CA, 0x9FC2F5], verso: 150,
                                           badgeInVista: Array(prima.badgeOttenuti.prefix(2)))
            modifica.pronomi = "she/her"
            modifica.luogo = "Lugano"
            modifica.nuovaFoto = foto
            modifica.nuovoBanner = banner
            // L'immagine dietro tutta la scheda è dei membri (dal 30 novembre 2026): l'account di prova non lo è, quindi
            // qui non si carica; il passo «background_members_only» sotto controlla che il server la rifiuti.
            modifica.schedaOpacita = 0.82
            modifica.schedaSfocatura = 18
            modifica.effettoNome = .sfumato
            modifica.anello = Profilo.Anello(colore: 0xC9E4CA, alone: true)
            modifica.inno = brani[3]
            modifica.vetrina = Array(dischi.prefix(4))
            modifica.legami = [Profilo.Legame(tipo: "sito", url: URL(string: "https://ada.example.com")!, etichetta: nil),
                               Profilo.Legame(tipo: "codice", url: URL(string: "https://github.com/ada")!, etichetta: nil)]
            let salvato = try await sociale.salva(modifica)
            let me = try await server.client.me()
            let u = me.user
            var su: [String: Any] = [:]
            su["display_name"] = u.displayName
            su["accent"] = u.accent ?? ""
            if let tema = u.theme { su["theme"] = ["colors": tema.colors, "angle": tema.angle] as [String: Any] }
            if let scheda = u.card { su["card"] = ["opacity": scheda.opacity, "blur": scheda.blur] as [String: Any] }
            su["name_effect"] = u.nameEffect.rawValue
            su["avatar_ring"] = u.avatarRing.map { "\($0.color) \($0.style.rawValue)" } ?? ""
            su["links"] = u.links.map { "\($0.kind.rawValue) \($0.url)" }
            su["showcase"] = u.showcase.count
            su["anthem"] = u.anthem?.title ?? ""
            su["avatar"] = u.avatar?.url ?? ""
            su["banner"] = u.banner?.url ?? ""
            su["background"] = u.background?.url ?? ""
            su["featured_badges"] = u.featuredBadges.map(\.id.rawValue)
            su["badges"] = u.badges.map(\.id.rawValue)
            su["media_bytes"] = me.counts.mediaBytes
            let immaginiOk = salvato.foto != nil && salvato.banner != nil && salvato.sfondo == nil
            let restoOk = salvato.nome == "Ada Rossi" && salvato.vetrina.count == 4 && salvato.inno?.key == brani[3].key && salvato.legami.count == 2
            fatti.passo("profile_save", ok: immaginiOk && restoOk, ["app_profile": riassunto(salvato), "server_user": su])
        } catch {
            fatti.passo("profile_save", ok: false, ["error": error.localizedDescription])
        }
        // 5b. l'immagine dietro la scheda per chi non è membro: 403 members_only, e il profilo resta senza
        if let sfondo, let dati = try? Data(contentsOf: sfondo) {
            do {
                _ = try await server.client.uploadProfileImage(.background, data: dati, contentType: "image/jpeg")
                fatti.passo("background_members_only", ok: false, ["error": "uploaded without the member perk"])
            } catch let errore as APIError {
                let me = try? await server.client.me()
                fatti.passo("background_members_only", ok: errore.isMembersOnly && me?.user.background == nil && me?.perks?.member != true,
                            ["code": errore.code ?? "", "background": me?.user.background?.url ?? ""])
            } catch {
                fatti.passo("background_members_only", ok: false, ["error": error.localizedDescription])
            }
        }

        // 6. una playlist pubblica e a più mani, due brani, la copertina
        var listaID = ""
        do {
            var lista = try await libreria.crea(nome: "Late drive")
            listaID = lista.id
            if ambiente["SCATTO_VISTA"]?.hasPrefix("playlist") == true { creati["playlist"] = lista.id }
            lista.descrizione = "For the road home, windows down."
            lista.visibilita = .pubblica
            lista.collaborativa = true
            try await libreria.salva(lista)
            try await libreria.aggiungi([brani[0], brani[1]], a: lista.id)
            let figura = try await libreria.impostaCopertina(lista.id, file: copertina)
            let letta = try await libreria.playlist(lista.id)
            fatti.passo("playlist", ok: letta.voci.count == 2 && letta.visibilita == .pubblica && letta.collaborativa && letta.mia && figura != nil,
                        ["playlist": riassunto(letta), "cover": figura?.absoluteString ?? ""])
        } catch {
            fatti.passo("playlist", ok: false, ["error": error.localizedDescription])
        }

        // 7. un cuore, un album salvato, un artista seguito
        do {
            try await libreria.imposta(preferito: true, brani[2])
            try await libreria.imposta(preferito: true, brani[6])
            try await libreria.imposta(salvato: true, dischi[4])
            let artista = brani[0].artists.first.map { Artist(id: $0.id ?? "h:\($0.name)", name: $0.name) } ?? Artist(id: "h:artist", name: "Test band")
            try await libreria.imposta(seguito: true, artista)
            let amati = try await libreria.preferiti()
            let salvati = try await libreria.albumSalvati()
            let seguiti = try await libreria.artistiSeguiti()
            fatti.passo("library", ok: amati.contains { $0.key == brani[2].key } && salvati.first?.id == dischi[4].id && seguiti.first?.id == artista.id,
                        ["liked": amati.map(\.title), "saved_albums": salvati.map { "\($0.id) \($0.title)" },
                         "followed_artists": seguiti.map { "\($0.id) \($0.name)" }])
        } catch {
            fatti.passo("library", ok: false, ["error": error.localizedDescription])
        }

        // 8. il secondo account, da un client suo (sessione in memoria)
        let clientB = APIClient(baseURL: Server.indirizzo, identity: ClientIdentity(name: Marchio.nome, version: Marchio.versione, deviceName: "Proof B"),
                                store: InMemorySessionStore())
        var idB = ""
        do {
            let attesa = try await clientB.signUp(email: "ben.\(sigla)@example.com", password: "listening-2026", handle: handleB, displayName: "Ben")
            let ben = try await clientB.verify(email: attesa.email, code: attesa.devCode ?? "")
            idB = ben.id
            if ambiente["SCATTO_VISTA"]?.hasPrefix("persona") == true { creati["persona"] = ben.handle }
            _ = try await clientB.updateProfile(ProfilePatch(displayName: "Ben Bianchi", bio: "Bass first.", accent: .set("#A7C7FF")))
            if let fotoB { _ = try await clientB.uploadProfileImage(.avatar, data: try Data(contentsOf: fotoB), contentType: "image/jpeg") }
            fatti.passo("second_account", ok: !idB.isEmpty, ["handle": ben.handle, "id": idB, "dev_code_used": attesa.devCode ?? ""])
        } catch {
            fatti.passo("second_account", ok: false, ["error": error.localizedDescription])
        }

        // 9. la richiesta d'amicizia, accettata dall'altra parte
        do {
            try await sociale.chiediAmicizia(handle: "@" + handleB)
            let inviate = try await sociale.richieste()
            let arrivate = try await clientB.friends().incoming
            if let richiesta = arrivate.first { _ = try await clientB.acceptFriendRequest(id: richiesta.id) }
            let amici = try await sociale.amici()
            let dopo = try await sociale.richieste()
            fatti.passo("friendship", ok: amici.contains { $0.handle == handleB } && dopo.isEmpty,
                        ["sent": inviate.map { ["id": $0.id, "to": $0.persona.handle, "received": $0.ricevuta] as [String: Any] },
                         "b_incoming": arrivate.map { $0.user.handle }, "friends": amici.map { "\($0.nome) @\($0.handle)" }])
        } catch {
            fatti.passo("friendship", ok: false, ["error": error.localizedDescription])
        }
        do {
            try await sociale.chiediAmicizia(handle: "nobody_\(sigla)")
            fatti.passo("friend_request_unknown", ok: false, [:])
        } catch {
            fatti.passo("friend_request_unknown", ok: error.localizedDescription.hasPrefix("Can't find anyone"), ["message": error.localizedDescription])
        }

        // 10. l'amico collabora: chi ha messo ogni brano
        if !listaID.isEmpty, !idB.isEmpty {
            do {
                // dal foglio della playlist: si sceglie l'amico (aggiunge e toglie per differenza)
                try await libreria.imposta(collaboratori: [Persona(id: idB, handle: handleB, nome: handleB)], in: listaID)
                _ = try await clientB.addPlaylistItems(id: listaID, tracks: [brani[4]])
                let letta = try await libreria.playlist(listaID)
                fatti.passo("playlist_collaboration", ok: letta.voci.last?.aggiuntoDa?.handle == handleB && letta.collaboratori.contains { $0.handle == handleB },
                            ["playlist": riassunto(letta)])
                try await libreria.imposta(collaboratori: [], in: listaID)
                let tolto = try await libreria.playlist(listaID)
                try await libreria.imposta(collaboratori: [Persona(id: idB, handle: handleB, nome: handleB)], in: listaID)
                let rimesso = try await libreria.playlist(listaID)
                fatti.passo("playlist_collaborators_choice", ok: tolto.collaboratori.isEmpty && rimesso.collaboratori.map(\.handle) == [handleB],
                            ["removed": tolto.collaboratori.map(\.handle), "back": rimesso.collaboratori.map(\.handle)])
            } catch {
                fatti.passo("playlist_collaboration", ok: false, ["error": error.localizedDescription])
            }
        }

        // 11. l'ascolto: dal lettore al reporter, al server; l'amico lo vede; il tempo va in classifica
        let reporter = server.reporter
        let durata = Double(brani[5].durationMs ?? 200_000) / 1000
        app.raccontaAlServer?(brani[5], 12, durata, true)
        _ = try? await clientB.putPresence(track: brani[6], positionMs: 40_000, playing: true)
        _ = await aspetta(10) { await reporter.callCount >= 1 }
        let vistoDaB = (try? await clientB.friendsActivity()) ?? []
        let inAscoltoA = (try? await sociale.amiciInAscolto()) ?? []
        let chiamate = await reporter.callCount, condivisoOra = await reporter.isShared
        let bVedeA = vistoDaB.contains { $0.user.handle == handleA && $0.track.key == brani[5].key && $0.playing }
        let aVedeB = inAscoltoA.contains { $0.handle == handleB && $0.brano?.key == brani[6].key }
        var ascolto: [String: Any] = ["reporter_calls": chiamate, "shared": condivisoOra.map { "\($0)" } ?? "nil"]
        ascolto["b_sees"] = vistoDaB.map { ["user": $0.user.handle, "track": $0.track.title, "playing": $0.playing, "position_ms": $0.positionMs] as [String: Any] }
        ascolto["a_friends_listening"] = inAscoltoA.map { ["name": $0.nome, "handle": $0.handle, "track": $0.brano?.title ?? "", "playing": $0.suona] as [String: Any] }
        fatti.passo("presence_play", ok: bVedeA && aVedeB, ascolto)
        try? await Task.sleep(for: .seconds(6.5))
        _ = try? await clientB.putPresence(track: brani[6], positionMs: 46_500, playing: true)
        app.raccontaAlServer?(brani[5], 18.5, durata, false)
        _ = await aspetta(12) { await reporter.callCount >= 2 }
        // la chiamata si conta quando parte: si lascia arrivare la risposta
        try? await Task.sleep(for: .seconds(1))
        let chiamateDopo = await reporter.callCount
        do {
            let numeri = try await server.client.myStats()
            let tutti = try await sociale.classifica(stagione: nil, soloAmici: false)
            let amici = try await sociale.classifica(stagione: nil, soloAmici: true)
            func righe(_ s: Stagione) -> [[String: Any]] {
                s.voci.prefix(12).map { ["rank": $0.posto, "name": $0.persona.nome, "handle": $0.persona.handle, "seconds": $0.secondi, "relation": "\($0.persona.amicizia)"] }
            }
            var dati: [String: Any] = ["reporter_calls": chiamateDopo, "global": righe(tutti), "friends": righe(amici)]
            dati["my_stats"] = ["total_seconds": numeri.totalSeconds, "season": numeri.season.id, "season_seconds": numeri.season.seconds,
                                "rank": numeri.season.rank ?? -1] as [String: Any]
            dati["season"] = ["id": tutti.id, "final": tutti.definitiva, "ends": ISO8601DateFormatter().string(from: tutti.fine)] as [String: Any]
            if let io = tutti.io { dati["me"] = ["rank": io.posto, "seconds": io.secondi] }
            let inTutti = tutti.voci.contains { $0.persona.handle == handleA }
            let inAmici = amici.voci.contains { $0.persona.handle == handleB }
            fatti.passo("leaderboard", ok: numeri.totalSeconds > 0 && inTutti && inAmici, dati)
        } catch {
            fatti.passo("leaderboard", ok: false, ["error": error.localizedDescription])
        }
        do {
            let passate = try await sociale.stagioniPassate()
            fatti.passo("past_seasons", ok: true, ["seasons": passate])
        } catch {
            fatti.passo("past_seasons", ok: false, ["error": error.localizedDescription])
        }

        // 12. il profilo dell'amico com'è per me
        do {
            let ben = try await sociale.profilo(handle: handleB)
            fatti.passo("friend_profile", ok: ben.amicizia == .amico && ben.ascolta?.key == brani[6].key && ben.foto != nil, ["profile": riassunto(ben)])
        } catch {
            fatti.passo("friend_profile", ok: false, ["error": error.localizedDescription])
        }

        // 12b. Year in music condiviso: la scheda va sul profilo per tutti, l'amico la legge e riceve l'avviso, la pagina
        // pubblica c'è con l'anteprima; poi solo amici (pagina via), poi Remove (sparisce tutto)
        do {
            let riepilogo = app.servizi.riepilogo
            let scheda = ProvaRiepilogo.esempio
            let fatta = try await riepilogo.condividi(scheda, visibilita: .everyone, avvisaAmici: true)
            var immagineOk = false
            if let png = EsportaScheda.png(RiepilogoCondiviso.dati(fatta.recap), stile: .scuro, accento: app.aspetto.accentoHex) {
                do { try await riepilogo.caricaImmagine(png: png); immagineOk = true } catch {}
            }
            let mia = await SezioneAnnoCondiviso.leggi(try await sociale.profilo(handle: nil), app)
            let vistaDaB = try await clientB.recap(of: handleA)
            let avvisiB = try await clientB.notifications().items.filter { $0.kind == .recapShared }
            var pagina = (stato: 0, anteprima: false, tipo: false)
            // senza la cache dell'app: si vuole sapere cosa dice il server adesso
            func leggiPagina(_ url: URL) async throws -> (Data, URLResponse) {
                try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            }
            if let link = fatta.recap.publicURL, let url = URL(string: link) {
                let (dati, risposta) = try await leggiPagina(url)
                let html = String(decoding: dati, as: UTF8.self)
                pagina = ((risposta as? HTTPURLResponse)?.statusCode ?? 0, html.contains("og:image"), html.contains("Night owl"))
            }
            // solo amici: la pagina pubblica sparisce, l'amico la vede ancora
            let soloAmici = try await riepilogo.condividi(scheda, visibilita: .friends, avvisaAmici: true)
            var paginaDopo = 0
            if let link = fatta.recap.publicURL, let url = URL(string: link) {
                paginaDopo = ((try? await leggiPagina(url))?.1 as? HTTPURLResponse)?.statusCode ?? 0
            }
            let vistaDopo = try await clientB.recap(of: handleA)
            // la strada vera del foglio: dal riassunto di questo Mac (un libro di due giorni, come il primo di carpa) con le
            // classifiche spente; quello che torna non deve averle, e il «da quando» va in date gregoriane
            var libro = ListeningLedger()
            let ieri = Date().addingTimeInterval(-86_400)
            for (posto, brano) in brani.prefix(4).enumerated() { libro.record(brano, at: ieri.addingTimeInterval(Double(posto) * 300)) }
            libro.record(brani[4], at: Date())
            let riassunto = YearInMusic.summarize(period: .year, ledger: libro)
            let dalRiassunto = RiepilogoCondiviso.scheda(da: riassunto, parti: PartiScheda(ore: true, tipo: true, classifiche: false, generi: true, serieEGiorno: false))
            let vera = try await riepilogo.condividi(dalRiassunto, visibilita: .friends, avvisaAmici: false)
            let veraDaB = try await clientB.recap(of: handleA)
            let ieriGregoriano = ListeningLedger.dayKey(ieri, calendar: RiepilogoCondiviso.gregoriano)
            let stradaVera = veraDaB?.topArtists == nil && veraDaB?.topSongs == nil && veraDaB?.totalSeconds != nil
                && veraDaB?.listener == "starting" && veraDaB?.since == ieriGregoriano && vera.recap.year == RiepilogoCondiviso.gregoriano.component(.year, from: Date())
            // Remove: via la scheda e l'avviso
            try await riepilogo.togli()
            let vistaTolta = try await clientB.recap(of: handleA)
            let avvisiTolti = try await clientB.notifications().items.filter { $0.kind == .recapShared }
            let mioTolto = try await riepilogo.mio()
            fatti.passo("year_in_music_shared",
                        ok: fatta.toldFriends && fatta.recap.publicURL != nil && immagineOk && mia?.listener == "night-owl"
                            && vistaDaB?.topSongs?.first?.title == "Dracula" && vistaDaB?.publicURL == nil && avvisiB.first?.from?.handle == handleA
                            && pagina.stato == 200 && pagina.anteprima && pagina.tipo
                            && !soloAmici.toldFriends && soloAmici.recap.publicURL == nil && paginaDopo == 404 && vistaDopo != nil
                            && vistaTolta == nil && avvisiTolti.isEmpty && mioTolto == nil && stradaVera,
                        ["told_friends": fatta.toldFriends, "public_url": fatta.recap.publicURL ?? "", "image_uploaded": immagineOk,
                         "mine_on_profile": mia?.listener ?? "", "b_sees": vistaDaB?.topArtists ?? [], "b_notified": avvisiB.count,
                         "public_page": pagina.stato, "page_has_preview": pagina.anteprima, "page_has_type": pagina.tipo,
                         "friends_only_told_again": soloAmici.toldFriends, "public_page_after_friends_only": paginaDopo,
                         "b_sees_friends_only": vistaDopo != nil, "b_after_remove": vistaTolta != nil, "b_notifications_after_remove": avvisiTolti.count,
                         "from_summary_ok": stradaVera, "from_summary_sent": ["since": veraDaB?.since ?? "", "listener": veraDaB?.listener ?? "",
                                                                             "has_artists": veraDaB?.topArtists != nil, "seconds": veraDaB?.totalSeconds ?? -1]])
        } catch {
            fatti.passo("year_in_music_shared", ok: false, ["error": error.localizedDescription])
        }

        // 13. la riservatezza: sessione privata accesa (il server non condivide più), poi spenta
        do {
            var scelte = try await sociale.riservatezza()
            let prima = scelte
            scelte.sessionePrivata = true
            try await sociale.salva(scelte)
            let accesa = try await sociale.riservatezza()
            app.raccontaAlServer?(brani[7], 3, Double(brani[7].durationMs ?? 200_000) / 1000, true)
            _ = await aspetta(12) {
                let chiamate = await reporter.callCount, condiviso = await reporter.isShared
                return chiamate >= 3 && condiviso == false
            }
            let condiviso = await reporter.isShared
            let vistoDaBPrivato = (try? await clientB.friendsActivity()) ?? []
            scelte.sessionePrivata = false
            try await sociale.salva(scelte)
            let spenta = try await sociale.riservatezza()
            fatti.passo("privacy", ok: accesa.sessionePrivata && condiviso == false && !spenta.sessionePrivata && vistoDaBPrivato.isEmpty,
                        ["before": "\(prima)", "private_on": accesa.sessionePrivata, "presence_shared_while_private": condiviso.map { "\($0)" } ?? "nil",
                         "b_sees_while_private": vistoDaBPrivato.count, "private_off": spenta.sessionePrivata])
        } catch {
            fatti.passo("privacy", ok: false, ["error": error.localizedDescription])
        }

        // 13a. i gusti condivisi: accesi di base per un account nuovo (dal 30 novembre 2026); accesi dalla riservatezza
        // pubblicano la sintesi dell'app, l'amico la vede (nel profilo e nell'elenco), l'amico condivide i suoi e l'app
        // calcola la compatibilità, spegnendo la sintesi sparisce
        do {
            // qualcosa di ascoltato, così c'è una sintesi da pubblicare (la cronologia degli scatti sta in memoria)
            for (posto, brano) in brani.prefix(6).enumerated() { app.cronologia.registra(brano, quando: Date().addingTimeInterval(-Double(posto) * 4000)) }
            var scelte = try await sociale.riservatezza()
            let accesaDiBase = scelte.condividiGusti
            scelte.condividiGusti = true
            try await sociale.salva(scelte)
            await app.gusti.impostato(true, app)
            let daB = try await clientB.user(handle: handleA)
            let elencoB = try await clientB.allFriendsTaste()
            let artistiDiB = Array(brani.prefix(3).compactMap { $0.artists.first?.name })
            _ = try await clientB.setSharingTaste(true, publishing: TasteSummary(topArtists: artistiDiB.enumerated().map { .init(name: $1, weight: 1 - Double($0) * 0.2) },
                                                                              topGenres: [.init(name: "Pop", weight: 1)]))
            let ben = try await sociale.profilo(handle: handleB)
            await app.gusti.aggiorna(app, forza: true)
            let confronto = app.gusti.confronto(con: ben.gusti, brani: ben.inni)
            let nellaLista = app.gusti.percento(amico: ben.id)
            scelte.condividiGusti = false
            try await sociale.salva(scelte)
            await app.gusti.impostato(false, app)
            let dopo = try await clientB.user(handle: handleA).taste
            let ripresa = try await server.client.me().user
            fatti.passo("shared_taste", ok: accesaDiBase && daB.taste?.topArtists.isEmpty == false && elencoB.contains { $0.taste.topArtists.isEmpty == false }
                        && ben.gusti?.topArtists.count == artistiDiB.count && confronto != nil && nellaLista == confronto?.percento
                        && dopo == nil && ripresa.taste == nil && !ripresa.privacy.shareTaste,
                        ["on_by_default": accesaDiBase, "b_sees_artists": daB.taste?.topArtists.map(\.name) ?? [], "b_friends_list": elencoB.count,
                         "a_sees_b_artists": ben.gusti?.topArtists.map(\.name) ?? [], "percent": confronto?.percento ?? -1,
                         "common": confronto?.artisti ?? [], "sentence": confronto?.frase ?? "", "percent_in_list": nellaLista ?? -1,
                         "b_sees_after_off": dopo == nil ? "nil" : "still there", "server_taste_after_off": ripresa.taste == nil ? "nil" : "still there"])
        } catch {
            fatti.passo("shared_taste", ok: false, ["error": error.localizedDescription])
        }

        // 13b. cercare persone, seguire la playlist pubblica di un amico
        do {
            let trovati = try await sociale.cercaPersone(handleB)
            let suaLista = try await clientB.createPlaylist(name: "Bass lines", visibility: .public)
            _ = try await clientB.addPlaylistItems(id: suaLista.id, tracks: [brani[7]])
            var sua = try await libreria.playlist(suaLista.id)
            let primaDiSeguire = sua.seguita
            sua.seguita = true
            try await libreria.salva(sua)
            let mie = try await libreria.playlist()
            let seguita = mie.first { $0.id == suaLista.id }
            fatti.passo("search_and_follow", ok: trovati.first?.handle == handleB && trovati.first?.amicizia == .amico && !primaDiSeguire
                        && seguita?.seguita == true && seguita?.mia == false && seguita?.proprietario?.handle == handleB,
                        ["search": trovati.map { "\($0.nome) @\($0.handle) \($0.amicizia)" },
                         "followed": seguita.map { riassunto($0) } ?? [:], "library_playlists": mie.map { "\($0.titolo) mine=\($0.mia) followed=\($0.seguita)" }])
        } catch {
            fatti.passo("search_and_follow", ok: false, ["error": error.localizedDescription])
        }

        // 13c. le richieste dal profilo di una persona: la pagina passa l'id della persona, non quello della richiesta
        let clientC = APIClient(baseURL: Server.indirizzo, identity: ClientIdentity(name: Marchio.nome, version: Marchio.versione, deviceName: "Proof C"),
                                store: InMemorySessionStore())
        do {
            let handleC = "cara_\(sigla)"
            let attesa = try await clientC.signUp(email: "cara.\(sigla)@example.com", password: "listening-2026", handle: handleC, displayName: "Cara")
            let cara = try await clientC.verify(email: attesa.email, code: attesa.devCode ?? "")
            _ = try await clientC.requestFriend(handle: handleA)
            let vistaDaA = try await sociale.profilo(handle: handleC)
            try await sociale.rispondi(richiesta: vistaDaA.id, accetta: false)
            let dopoRifiuto = try await sociale.richieste()
            try await sociale.chiediAmicizia(handle: handleC)
            let inviata = try await sociale.profilo(handle: handleC)
            try await sociale.annulla(richiesta: inviata.id)
            let dopoRitiro = try await sociale.richieste()
            fatti.passo("requests_by_person_id", ok: vistaDaA.amicizia == .richiestaRicevuta && dopoRifiuto.isEmpty && inviata.amicizia == .richiestaInviata
                        && dopoRitiro.isEmpty && vistaDaA.id == cara.id,
                        ["seen_before": "\(vistaDaA.amicizia)", "after_decline": dopoRifiuto.count, "after_asking": "\(inviata.amicizia)",
                         "after_withdraw": dopoRitiro.count])
        } catch {
            fatti.passo("requests_by_person_id", ok: false, ["error": error.localizedDescription])
        }

        // 13d. la jam: l'app apre la stanza e invita l'amico, che entra da un client suo; la coda e il tempo della stanza
        // arrivano al lettore dell'app, e i comandi del lettore vanno alla stanza
        if !idB.isEmpty {
            var jamFatti: [String: Any] = [:]
            var tuttoBene = false
            do {
                let jam = JamVera(client: server.client, lettore: app.lettore)
                app.servizi.jam = jam
                try await jam.apri()
                let codice = jam.stato?.codice ?? ""
                jamFatti["code"] = codice
                try await jam.invita([idB])
                let notificheB = try await clientB.notifications(limit: 10)
                let invitato = notificheB.items.contains { notifica in
                    if case .jamInvite(let c) = notifica.payload { return c == codice } else { return false }
                }
                jamFatti["b_got_invite"] = invitato
                let ospite = JamClient(client: clientB)
                try await ospite.join(code: codice)
                try await ospite.add(tracks: [brani[1], brani[2]])
                let codaArrivata = await aspetta(6) { jam.stato?.coda.count == 2 }
                jamFatti["queue_reached_host"] = codaArrivata
                app.lettore.alterna()
                let suona = await aspetta(6) { app.lettore.corrente?.key == brani[1].key && app.lettore.suona }
                jamFatti["host_plays_room_track"] = suona
                app.lettore.cerca(a: 30)
                let ospiteA30 = await aspetta(6) {
                    let punto = await ospite.expectedPosition()
                    return abs(Double(punto?.positionMs ?? 0) / 1000 - 30) < 1.5
                }
                jamFatti["guest_follows_host_seek"] = ospiteA30
                try await jam.imposta(ospitiAggiungono: true, ospitiControllano: true)
                try await ospite.seek(to: 90)
                let hostA90 = await aspetta(6) { abs(app.lettore.posizioneOra() - 90) < 2 }
                jamFatti["host_follows_guest_seek"] = hostA90
                jamFatti["host_position_after_guest_seek"] = app.lettore.posizioneOra()
                try await ospite.pause()
                let fermo = await aspetta(6) { !app.lettore.suona }
                jamFatti["host_pauses_with_room"] = fermo
                // la coda della stanza si cambia dal pannello della coda: spostare, togliere, scegliere un brano. Prima
                // cambiava solo la coda del Mac e la stanza la rimetteva com'era al secondo dopo
                let chiavi = { (await ospite.state)?.queue.map(\.track.key) ?? [] }
                try await ospite.add(tracks: [brani[3]])
                _ = await aspetta(6) { app.lettore.prossimi.count == 2 }
                app.lettore.spostaNeiProssimi(da: 1, a: 0)
                // subito anche nel lettore, nello stesso giro: il trascinamento rilegge i prossimi appena dopo
                let subitoQui = app.lettore.prossimi.map(\.key) == [brani[3].key, brani[2].key]
                let spostato = await aspetta(6) { await chiavi() == [brani[1].key, brani[3].key, brani[2].key] }
                try? await Task.sleep(for: .seconds(2.5))
                let restaSpostato = app.lettore.prossimi.map(\.key) == [brani[3].key, brani[2].key]
                app.lettore.spostaNeiProssimi(da: 0, a: 1)
                let giu = await aspetta(6) { await chiavi() == [brani[1].key, brani[2].key, brani[3].key] }
                jamFatti["queue_move_reaches_room"] = subitoQui && spostato && restaSpostato && giu
                    ? "ok" : "FAILED subito \(subitoQui) su \(spostato) resta \(restaSpostato) giu \(giu)"
                app.lettore.togliDaiProssimi(0)
                let tolto = await aspetta(6) { await chiavi() == [brani[1].key, brani[3].key] }
                jamFatti["queue_remove_reaches_room"] = tolto
                app.lettore.salta(a: brani[3])
                let saltato = await aspetta(6) {
                    let s = await ospite.state
                    return s?.current.flatMap { c in s?.queue.first { $0.id == c.itemID } }?.track.key == brani[3].key
                }
                jamFatti["queue_pick_reaches_room"] = saltato
                await ospite.leave()
                await jam.esci()
                let uscito = app.lettore.stanza == nil && jam.stato == nil
                jamFatti["left"] = uscito
                // una jam nuova parte vuota: prima «Start a jam» rientrava nella stanza appena lasciata (vuota, il server la
                // tiene 5 minuti a nome di chi la ospitava), con la sua coda
                try await jam.apri()
                let sola = jam.stato?.codice ?? ""
                try await jam.aggiungi([brani[4]])
                _ = await aspetta(6) { jam.stato?.coda.count == 1 }
                await jam.esci()
                try await jam.apri()
                let nuova = jam.stato?.codice ?? ""
                let pulita = !nuova.isEmpty && nuova != sola && jam.stato?.coda.isEmpty == true
                jamFatti["new_jam_starts_empty"] = pulita ? "ok" : "FAILED \(nuova) \(jam.stato?.coda.count ?? -1)"
                await jam.esci()
                tuttoBene = invitato && codaArrivata && suona && ospiteA30 && hostA90 && fermo && uscito
                    && subitoQui && spostato && restaSpostato && giu && tolto && saltato && pulita
            } catch {
                jamFatti["error"] = error.localizedDescription
            }
            fatti.passo("jam", ok: tuttoBene, jamFatti)
        }

        // 13e. il profilo vivo: stato scritto e nota veloce (miei e dell'amico) nei profili e negli elenchi; cosa ascolta
        // l'amico e la stanza che ospita sul suo profilo; «Join their jam»; «Invite to jam» (stanza mia, nessun brano, invito);
        // «Listen along» (la sua sessione, lui mi vede fra chi lo ascolta, un comando a mano mi stacca); la privacy che toglie
        // ascolto e stanza
        if !idB.isEmpty {
            var vivi: [String: Any] = [:]
            var bene = true
            func controlla(_ nome: String, _ ok: Bool, _ dato: Any = "") { vivi[nome] = ok ? "ok" : "FAILED \(dato)"; if !ok { bene = false } }
            // come l'app: se si ospita già una stanza (rimasta vuota dal passo della jam) ci si rientra, invece di aprirne un'altra
            func ospita(_ stanza: JamClient) async throws -> String {
                do { return try await stanza.open().code } catch let errore as APIError {
                    guard let codice = errore.hostedJamCode else { throw errore }
                    try await stanza.join(code: codice)
                    return codice
                }
            }
            do {
                // lo stato scritto e la nota: salvati da soli, letti dagli altri
                try await sociale.imposta(nota: "slow records only today")
                try await sociale.imposta(stato: StatoScritto(emoji: "☕", testo: "coffee and headphones", scade: Date().addingTimeInterval(3600)))
                _ = try await clientB.setNote("new B-sides every Friday")
                _ = try await clientB.setStatus(ProfileStatus(emoji: "🎸", text: "rehearsal", expiresAt: ServerTime(Date().addingTimeInterval(7200))))
                let mio = try await sociale.profilo(handle: nil)
                controlla("my_note_and_status", mio.vivo.nota?.testo == "slow records only today" && mio.vivo.stato?.testo == "coffee and headphones"
                          && mio.vivo.stato?.scade != nil, mio.vivo)
                // salvare il resto del profilo (come il foglio) non rimette a correre né la nota né lo stato; cambiare la nota sì
                let prima = try await sociale.profilo(handle: nil)
                try? await Task.sleep(for: .seconds(1.2))
                var modifica = ModificaProfilo(nome: prima.nome, handle: prima.handle, bio: prima.bio, accento: prima.tinta,
                                               sfumatura: prima.tinteScheda, verso: prima.verso, badgeInVista: prima.badge)
                modifica.pronomi = prima.pronomi
                modifica.luogo = prima.luogo
                modifica.schedaOpacita = prima.schedaOpacita
                modifica.schedaSfocatura = prima.schedaSfocatura
                modifica.effettoNome = prima.effettoNome
                modifica.carattereNome = prima.carattereNome
                modifica.anello = prima.anello
                modifica.inni = prima.inni
                modifica.vetrina = prima.vetrina
                modifica.legami = prima.legami
                _ = try await sociale.salva(modifica)
                let nessunCambio = try await ModificaVivo.salva(da: prima.vivo, a: prima.vivo, servizio: sociale)
                let dopoIlSalvataggio = try await sociale.profilo(handle: nil)
                // Lo «status» non c'è più nell'app (30 novembre 2026, «lascia solo la nota»): il primo salvataggio lo
                // toglie dal server (`status: null`), la nota invece resta con la sua scadenza.
                controlla("profile_save_keeps_expiries", !nessunCambio && dopoIlSalvataggio.vivo.nota?.scade == prima.vivo.nota?.scade
                          && dopoIlSalvataggio.vivo.stato == nil && prima.vivo.nota?.scade != nil,
                          [prima.vivo.nota?.scade as Any, dopoIlSalvataggio.vivo.nota?.scade as Any, dopoIlSalvataggio.vivo.stato as Any])
                var cambiata = prima.vivo
                cambiata.nota = NotaVeloce(testo: "a different note", scade: nil)
                let scritta = try await ModificaVivo.salva(da: prima.vivo, a: cambiata, servizio: sociale)
                let ultima = try await sociale.profilo(handle: nil)
                controlla("changed_note_restarts_24h", scritta && ultima.vivo.nota?.testo == "a different note"
                          && (ultima.vivo.nota?.scade ?? .distantPast) > (prima.vivo.nota?.scade ?? .distantFuture)
                          && ultima.vivo.stato == nil)
                let ben = try await sociale.profilo(handle: handleB)
                controlla("friend_profile_live", ben.vivo.nota?.testo == "new B-sides every Friday" && ben.vivo.stato?.emoji == "🎸"
                          && ben.vivo.ascolto?.brano.key == brani[6].key && ben.vivo.stanza == nil, ben.vivo)
                let amici = try await sociale.amici()
                let bInLista = amici.first { $0.handle == handleB }
                controlla("friends_list_live", bInLista?.vivo.nota?.testo == "new B-sides every Friday" && bInLista?.vivo.stato?.testo == "rehearsal", bInLista?.vivo as Any)
                let ascoltano = try await sociale.amiciInAscolto()
                let bAscolta = ascoltano.first { $0.handle == handleB }
                controlla("activity_live", bAscolta?.vivo.stato?.testo == "rehearsal" && bAscolta?.vivo.ascolto?.posizione ?? 0 > 0, bAscolta?.vivo as Any)
                // il profilo aperto segue il controllo periodico: l'amico non c'è più fra chi ascolta, l'ascolto va via
                var copia = ben
                copia.aggiorna(da: [])
                controlla("open_profile_follows_pulse", copia.vivo.ascolto == nil && !copia.suona)

                // «Join their jam»: B ospita, il suo codice compare sul suo profilo, A entra
                let stanzaB = JamClient(client: clientB)
                let codiceB = try await ospita(stanzaB)
                _ = await aspetta(4) { ((try? await sociale.profilo(handle: handleB))?.vivo.stanza) == codiceB }
                let conStanza = try await sociale.profilo(handle: handleB)
                controlla("friend_hosting_shows_code", conStanza.vivo.stanza == codiceB, conStanza.vivo.stanza ?? "nil")
                let jamEntra = JamVera(client: server.client, lettore: app.lettore)
                app.servizi.jam = jamEntra
                try await jamEntra.entra(codice: codiceB)
                controlla("join_their_jam", jamEntra.stato?.codice == codiceB && jamEntra.stato?.sonoIlPadrone == false, jamEntra.stato?.codice ?? "nil")
                // da ospite che non comanda: un brano toccato non entra in coda (prima ci finiva in silenzio) e la barra
                // dice perché; «Add to queue» lo mette
                let chiaviB = { (await stanzaB.state)?.queue.map(\.track.key) ?? [] }
                // la stanza di B può essere quella rimasta dal passo della jam, dove gli ospiti comandavano: qui non devono
                try await stanzaB.settings(guestsCanAdd: true, guestsCanControl: false)
                _ = await aspetta(4) { jamEntra.stato?.ospitiControllano == false && jamEntra.stato?.ospitiAggiungono == true }
                app.lettore.suona(brani[5])
                try? await Task.sleep(for: .seconds(1.5))
                controlla("guest_tap_does_not_add", await !chiaviB().contains(brani[5].key) && jamEntra.rifiuto != nil, jamEntra.rifiuto ?? "nil")
                app.lettore.accoda(brani[5])
                let accodato = await aspetta(6) { await chiaviB().contains(brani[5].key) }
                controlla("guest_add_to_queue_adds", accodato)
                // «Invite to jam» da ospite di una stanza non sua: l'invito è per quella stanza, e la musica non cambia
                let codaPrima = jamEntra.stato?.coda.count ?? -1
                try await jamEntra.invitaInJam(Converti.persona(CompactUser(id: idB, handle: handleB, displayName: "Ben"), .amico, server.client))
                controlla("invite_to_jam_as_guest_keeps_music", jamEntra.stato?.codice == codiceB && jamEntra.stato?.coda.count == codaPrima,
                          [jamEntra.stato?.codice ?? "nil", "\(jamEntra.stato?.coda.count ?? -1)"])
                await jamEntra.esci()
                try await stanzaB.end()
                await stanzaB.leave()
                _ = await aspetta(4) { ((try? await sociale.profilo(handle: handleB))?.vivo.stanza) == nil }
                let chiusa = try await sociale.profilo(handle: handleB)
                controlla("closed_room_code_gone", chiusa.vivo.stanza == nil, chiusa.vivo.stanza ?? "nil")

                // «Invite to jam»: A apre la sua stanza e invita B, senza mettere brani e senza cambiare la musica
                let persona = Converti.persona(CompactUser(id: idB, handle: handleB, displayName: "Ben"), .amico, server.client)
                let jamInvita = JamVera(client: server.client, lettore: app.lettore)
                app.servizi.jam = jamInvita
                try await jamInvita.invitaInJam(persona)
                let codiceA = jamInvita.stato?.codice ?? ""
                controlla("invite_to_jam_opens_my_room", !codiceA.isEmpty && jamInvita.stato?.sonoIlPadrone == true
                          && jamInvita.stato?.invitati.contains(idB) == true && jamInvita.stato?.coda.isEmpty == true, codiceA)
                let notificheB = try await clientB.notifications(limit: 10)
                let invitoArrivato = notificheB.items.contains { notifica in
                    if case .jamInvite(let c) = notifica.payload { return c == codiceA } else { return false }
                }
                controlla("invite_to_jam_reached_friend", invitoArrivato)
                // «Only friends add songs»: l'impostazione va e torna dalla stanza
                try await jamInvita.imposta(soloAmiciAggiungono: true)
                let soloAmici = await aspetta(4) { jamInvita.stato?.soloAmiciAggiungono == true }
                controlla("jam_only_friends_add_setting", soloAmici)
                await jamInvita.esci()

                // «Listen along»: B suona brani[6] da 60 s; A segue la sua sessione, B lo vede fra chi lo ascolta, A smette
                _ = try? await clientB.putPresence(track: brani[6], positionMs: 60_000, playing: true)
                let vistoDaA = try await sociale.profilo(handle: handleB)
                controlla("listen_along_offered_to_friend", vistoDaA.vivo.puoiAscoltare, vistoDaA.vivo.puoiAscoltare)
                app.insieme.rete = { server.rete }
                app.insieme.lasciaLaJam = nil
                try await app.insieme.inizia(con: persona)
                controlla("listen_along_following", app.insieme.con?.id == idB && app.lettore.corrente?.key == brani[6].key,
                          app.lettore.corrente?.title ?? "nil")
                let ascoltatoriB = try await clientB.myListeners()
                controlla("listen_along_host_sees_listener", ascoltatoriB.count == 1 && ascoltatoriB.people.first?.user.handle == server.account.account?.handle,
                          ascoltatoriB.people.map(\.user.handle))
                let pulseConGente = try await clientB.pulse()
                controlla("listen_along_in_pulse", pulseConGente.listeners.count == 1, pulseConGente.listeners.count)
                // B passa a un altro brano e lo ferma: A lo segue al giro dopo (ogni 12 s) e continua a seguirlo
                _ = try? await clientB.putPresence(track: brani[7], positionMs: 5_000, playing: false)
                let cambiato = await aspetta(18) { app.lettore.corrente?.key == brani[7].key }
                controlla("listen_along_follows_track_change", cambiato && app.insieme.con?.id == idB,
                          app.lettore.corrente?.title ?? "nil")
                let fermo = await aspetta(5) { !app.lettore.suona }
                controlla("listen_along_follows_pause", fermo && app.insieme.con?.id == idB, app.lettore.suona)
                // un comando a mano vuol dire «ascolto per conto mio»: si smette di seguire, e B non mi vede più
                app.lettore.avanti()
                let uscito = await aspetta(4) { ((try? await clientB.myListeners())?.count ?? -1) == 0 }
                controlla("listen_along_manual_skip_stops", app.insieme.con == nil && uscito)
                // B chiude a tutti: niente tasto e niente sessione
                _ = try await clientB.updateProfile(ProfilePatch(privacy: PrivacyPatch(listenAlong: .off)))
                let chiuso = try await sociale.profilo(handle: handleB)
                let negato = (try? await server.rete.sessione(di: persona)) ?? nil
                controlla("listen_along_off_hides_it", !chiuso.vivo.puoiAscoltare && negato == nil)
                _ = try await clientB.updateProfile(ProfilePatch(privacy: PrivacyPatch(listenAlong: .friends)))

                // la privacy: B spegne la condivisione, e sul suo profilo non c'è né ascolto né stanza
                let stanzaB2 = JamClient(client: clientB)
                _ = try await ospita(stanzaB2)
                _ = await aspetta(4) { ((try? await sociale.profilo(handle: handleB))?.vivo.stanza) != nil }
                _ = try await clientB.updateProfile(ProfilePatch(privacy: PrivacyPatch(shareListening: .off)))
                let nascosto = try await sociale.profilo(handle: handleB)
                controlla("privacy_hides_listening_and_room", nascosto.vivo.ascolto == nil && nascosto.vivo.stanza == nil && !nascosto.suona,
                          [nascosto.vivo.ascolto == nil, nascosto.vivo.stanza ?? "nil"])
                _ = try await clientB.updateProfile(ProfilePatch(privacy: PrivacyPatch(shareListening: .friends)))
                // spegnere la condivisione cancella la riga dell'ascolto: i passi dopo (il controllo periodico) la ritrovano
                _ = try? await clientB.putPresence(track: brani[6], positionMs: 61_000, playing: true)
                try await stanzaB2.end()
                await stanzaB2.leave()

                // togliere: la nota e lo stato spariscono dal mio profilo
                try await sociale.imposta(nota: nil)
                try await sociale.imposta(stato: nil)
                let vuoto = try await sociale.profilo(handle: nil)
                controlla("clear_note_and_status", vuoto.vivo.nota == nil && vuoto.vivo.stato == nil)
                // un testo troppo lungo lo rifiuta il server, con parole semplici
                do {
                    _ = try await clientB.setNote(String(repeating: "x", count: 61))
                    controlla("note_too_long_rejected", false, "accepted")
                } catch {
                    controlla("note_too_long_rejected", true)
                }
            } catch {
                bene = false
                vivi["error"] = error.localizedDescription
            }
            fatti.passo("live_profile", ok: bene, vivi)
        }

        // 14. Discord: il server locale non lo ha, e il browser non si apre
        do {
            try await account.entraConDiscord()
            fatti.passo("discord_sign_in", ok: false, ["opened": aperti])
        } catch {
            fatti.passo("discord_sign_in", ok: error.localizedDescription == "Discord sign-in isn't set up yet." && aperti.isEmpty,
                        ["message": error.localizedDescription, "browser_opened": aperti])
        }
        server.apri(URL(string: "\(Marchio.schema)://accesso?ticket=atk_" + String(repeating: "a", count: 32))!)
        fatti.passo("discord_callback_without_attempt", ok: server.avvisoAccesso != nil, ["message": server.avvisoAccesso ?? ""])
        server.avvisoAccesso = nil

        // 15. quello che l'app tiene in memoria, come la trova chi apre le pagine
        await server.sincronizza()
        fatti.passo("app_state", ok: app.profilo?.nome == "Ada Rossi" && app.playlist.contains { $0.id == listaID } && app.lettore.preferiti.contains(brani[2].key),
                    ["profile": app.profilo?.nome ?? "", "rail_playlists": app.playlist.map(\.nome), "friends_listening": app.amici.map { "\($0.nome): \($0.brano?.title ?? "")" },
                     "liked_keys": Array(app.lettore.preferiti).sorted(), "shelf_playlists": Scaffale.comune.playlist.map(\.titolo)])

        // 15a. il controllo periodico (GET /v1/me/pulse): una richiesta, amici in ascolto e i tempi del server
        do {
            app.amici = []
            let attesa = await server.controlloPeriodico()
            let battito = await server.reporter.heartbeat
            fatti.passo("pulse", ok: attesa == 120 && battito == 300 && !app.amici.isEmpty,
                        ["next_seconds": attesa ?? -1, "presence_seconds": battito, "friends_listening": app.amici.map(\.nome)])
        }

        // 15a2. chi segue chi, le reazioni, le novità e il registro di una playlist, dai servizi di rete dell'app
        do {
            let rete = server.rete!
            let handleC = "cara_\(sigla)"
            var dati: [String: Any] = ["available_before": rete.disponibile]
            // Ada segue Cara, Ben segue Ada; i profili letti portano i numeri e cosa siamo l'uno per l'altro
            try await rete.segui(handleC)
            _ = try await sociale.profilo(handle: handleC)
            let cara = rete.rete(di: handleC)
            try await clientB.follow(handle: handleA)
            _ = try await sociale.profilo(handle: nil)
            let miei = rete.rete(di: handleA)
            dati["cara"] = ["followers": cara?.seguaci ?? -1, "i_follow": cara?.seguo ?? false] as [String: Any]
            dati["mine"] = ["followers": miei?.seguaci ?? -1, "following": miei?.seguiti ?? -1] as [String: Any]
            let seguaci = try await rete.persone(.seguaci, di: handleA, dopo: nil)
            dati["my_followers"] = seguaci.voci.map { $0.persona.handle }

            // il controllo periodico porta le novità e le reazioni; Ben suona il brano 6: Ada reagisce
            _ = await server.controlloPeriodico()
            let ben = try await sociale.profilo(handle: handleB)
            let persona = Persona(id: ben.id, handle: handleB, nome: ben.nome)
            let puo = rete.puoReagire(a: ben.id)
            try await rete.reagisci(a: persona, brano: brani[6], con: .fire)
            let riletta = try await sociale.amiciInAscolto()
            _ = riletta
            let miaReazione = rete.reazione(di: ben.id, brano: brani[6].key)
            let pulseB = try await clientB.pulse()
            dati["can_react"] = puo
            dati["my_reaction"] = miaReazione?.rawValue ?? ""
            dati["b_received"] = pulseB.reactions.map { ["track": $0.trackKey, "fire": $0.counts[.fire] ?? 0] as [String: Any] } ?? [:]
            dati["news"] = rete.novita.map { "\($0.testo)" }

            // il registro della playlist a più mani (Ben ci ha aggiunto un brano e Ada l'ha invitato)
            let registro = try await rete.attivita(playlist: listaID, dopo: nil)
            dati["activity"] = registro.voci.map { "\($0.frase)" }
            await rete.segnaLette()
            let ok = rete.disponibile && cara?.seguo == true && cara?.seguaci == 1 && miei?.seguaci == 1
                && seguaci.voci.map(\.persona.handle) == [handleB] && puo && miaReazione == .fire
                && pulseB.reactions?.trackKey == brani[6].key && pulseB.reactions?.counts[.fire] == 1
                && rete.novita.contains { if case .segue = $0.tipo { return true } else { return false } }
                && registro.voci.contains { $0.tipo == .entrato && $0.bersaglio?.handle == handleB }
                && registro.voci.contains { $0.tipo == .aggiunto && $0.persona?.handle == handleB }
                && rete.novitaDaLeggere == 0
            // Ben smette e rimette la reazione: la notifica sparisce
            try await rete.reagisci(a: persona, brano: brani[6], con: nil)
            dati["removed_reaction"] = rete.reazione(di: ben.id, brano: brani[6].key) == nil
            fatti.passo("social_graph", ok: ok, dati)
        } catch {
            fatti.passo("social_graph", ok: false, ["error": error.localizedDescription])
        }

        // 15b. un cuore messo da un altro dispositivo: aprire la Libreria non deve toglierlo
        do {
            _ = try await server.client.saveToLibrary(brani[1])
            await Scaffale.comune.allineaPreferiti(app)
            let amati = try await libreria.preferiti()
            fatti.passo("like_from_elsewhere", ok: amati.contains { $0.key == brani[1].key } && app.lettore.preferiti.contains(brani[1].key),
                        ["server_liked": amati.map(\.title), "player_has_it": app.lettore.preferiti.contains(brani[1].key)])
        } catch {
            fatti.passo("like_from_elsewhere", ok: false, ["error": error.localizedDescription])
        }

        // 15c. i campi del profilo arrivati con «Due tinte»: carattere del nome, effetti nuovi, anello doppio.
        // Ogni giro salva dall'app, poi legge sia quello che il server ha scritto sia il profilo come lo ricostruisce l'app.
        do {
            let giri: [(Profilo.EffettoNome, Profilo.CarattereNome, Bool, String)] = [
                (.tinta, .serif, true, "tint"), (.onda, .grotesk, false, "wave"), (.rilievo, .wide, true, "offset"), (.sfumato, .jakarta, false, "gradient"),
            ]
            var visti: [[String: Any]] = []
            var tuttiOk = true
            for (effetto, carattere, doppio, atteso) in giri {
                var modifica = ModificaProfilo(nome: "Ada Rossi", handle: handleA, bio: "Night listener. Whole records, no skipping.",
                                               accento: 0xF2C66D, sfumatura: [0xF71735, 0x9FC2F5], verso: 150, badgeInVista: [])
                modifica.effettoNome = effetto
                modifica.carattereNome = carattere
                modifica.anello = Profilo.Anello(colore: 0xF71735, doppio: doppio)
                let salvato = try await sociale.salva(modifica)
                let u = try await server.client.me().user
                let riletto = try await sociale.profilo(handle: nil)
                let fontAtteso: String? = carattere == .jakarta ? nil : carattere.rawValue
                let ok = u.nameEffect.rawValue == atteso && u.theme?.font == fontAtteso && u.avatarRing?.style.rawValue == (doppio ? "double" : "solid")
                    && salvato.effettoNome == effetto && riletto.effettoNome == effetto && riletto.carattereNome == carattere && riletto.anello?.doppio == doppio
                tuttiOk = tuttiOk && ok
                visti.append(["ok": ok, "name_effect": u.nameEffect.rawValue, "font": u.theme?.font ?? "nil",
                              "ring": u.avatarRing.map { "\($0.color) \($0.style.rawValue)" } ?? "nil",
                              "app_effect": riletto.effettoNome.rawValue, "app_font": riletto.carattereNome.rawValue, "app_double": riletto.anello?.doppio ?? false])
            }
            fatti.passo("profile_new_fields", ok: tuttiOk, ["rounds": visti])
        } catch {
            fatti.passo("profile_new_fields", ok: false, ["error": error.localizedDescription])
        }

        // 16. la sessione tolta da un altro dispositivo: si torna all'accesso
        if ambiente["PROVA_SCADENZA"] == "1" {
            let altro = APIClient(baseURL: Server.indirizzo, identity: ClientIdentity(name: Marchio.nome, version: Marchio.versione, deviceName: "Proof other device"))
            do {
                _ = try await altro.login(handleA, password: passwordA)
                for sessione in try await altro.sessions() where !sessione.current { try await altro.revokeSession(id: sessione.id) }
                _ = try? await sociale.profilo(handle: nil)
                _ = await aspetta(5) { account.account == nil }
                fatti.passo("session_expired", ok: account.account == nil && app.profilo == nil,
                            ["account_after": account.account?.handle ?? "nil", "message": server.avvisoAccesso ?? ""])
            } catch {
                fatti.passo("session_expired", ok: false, ["error": error.localizedDescription])
            }
        }
        fatti.scrivi()
    }

    // MARK: Pezzi

    /// Aspetta che una condizione diventi vera, al massimo `secondi`.
    private static func aspetta(_ secondi: Double, _ condizione: () async -> Bool) async -> Bool {
        let fine = Date().addingTimeInterval(secondi)
        while Date() < fine {
            if await condizione() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return await condizione()
    }

    /// Una copertina del catalogo salvata come file, da caricare come foto, banner o sfondo; senza rete una sfumatura.
    private static func immagine(_ indirizzo: URL?, _ nome: String, in cartella: URL) async -> URL? {
        try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)
        if let indirizzo, let (dati, risposta) = try? await URLSession.shared.data(from: indirizzo),
           (risposta as? HTTPURLResponse)?.statusCode == 200, !dati.isEmpty {
            let file = cartella.appendingPathComponent(nome + ".jpg")
            if (try? dati.write(to: file)) != nil { return Indirizzi.scelto(file) }
        }
        #if os(iOS)
        let disegno = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).pngData { contesto in
            let colori = [UIColor(red: 0.79, green: 0.89, blue: 0.79, alpha: 1).cgColor, UIColor(red: 0.62, green: 0.76, blue: 0.96, alpha: 1).cgColor]
            if let sfumatura = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colori as CFArray, locations: [0, 1]) {
                contesto.cgContext.drawLinearGradient(sfumatura, start: .zero, end: CGPoint(x: 600, y: 600), options: [])
            }
        }
        let file = cartella.appendingPathComponent(nome + ".png")
        guard (try? disegno.write(to: file)) != nil else { return nil }
        return Indirizzi.scelto(file)
        #else
        guard let tela = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: tela)
        NSGradient(starting: NSColor(red: 0.79, green: 0.89, blue: 0.79, alpha: 1), ending: NSColor(red: 0.62, green: 0.76, blue: 0.96, alpha: 1))?
            .draw(in: NSRect(x: 0, y: 0, width: 600, height: 600), angle: 135)
        NSGraphicsContext.restoreGraphicsState()
        let file = cartella.appendingPathComponent(nome + ".png")
        guard let dati = tela.representation(using: .png, properties: [:]), (try? dati.write(to: file)) != nil else { return nil }
        return Indirizzi.scelto(file)
        #endif
    }

    private static func riassunto(_ p: Profilo) -> [String: Any] {
        ["id": p.id, "name": p.nome, "handle": p.handle, "bio": p.bio, "pronouns": p.pronomi, "location": p.luogo,
         "photo": p.foto?.absoluteString ?? "", "banner": p.banner?.absoluteString ?? "", "background": p.sfondo?.absoluteString ?? "",
         "gradient": p.sfumatura.map { String(format: "#%06X", $0) }, "angle": p.verso, "accent": p.accento.map { String(format: "#%06X", $0) } ?? "",
         "card_opacity": p.schedaOpacita, "card_blur": p.schedaSfocatura, "name_effect": p.effettoNome.rawValue,
         "ring": p.anello.map { [String(format: "#%06X", $0.colore), $0.alone ? "glow" : "solid"] } ?? [],
         "anthem": p.inno?.title ?? "", "showcase": p.vetrina.map { "\($0.id) \($0.title)" },
         "links": p.legami.map { "\($0.tipo) \($0.url.absoluteString)" }, "badges_shown": p.badge.map { $0.id + ($0.stagione.map { " " + $0 } ?? "") },
         "badges_owned": p.badgeOttenuti.map(\.id), "friends": p.amici, "hours_this_season": p.oreStagione, "rank": p.postoStagione ?? -1,
         "streak_days": p.giorniDiFila, "views": p.visite ?? -1, "discord": p.discord ?? "", "relation": "\(p.amicizia)",
         "listening": p.ascolta?.title ?? "", "playing": p.suona, "public_playlists": p.playlist.map(\.nome)]
    }

    private static func riassunto(_ r: Raccolta) -> [String: Any] {
        ["id": r.id, "title": r.titolo, "subtitle": r.sottotitolo, "description": r.descrizione, "visibility": r.visibilita.rawValue,
         "collaborative": r.collaborativa, "mine": r.mia, "followed": r.seguita, "owner": r.proprietario?.handle ?? "",
         "collaborators": r.collaboratori.map(\.handle), "cover": r.copertina?.absoluteString ?? "",
         "items": r.voci.map { ["id": $0.id, "track": $0.brano.title, "added_by": $0.aggiuntoDa.map { "\($0.nome) @\($0.handle)" } ?? "",
                                "added_at": $0.aggiuntoIl.map { ISO8601DateFormatter().string(from: $0) } ?? ""] as [String: Any] }]
    }
}

/// I fatti della prova, passo per passo, riscritti sul file a ogni passo: se la prova si ferma resta quello che c'era.
@MainActor
private final class Fatti {
    let file: URL
    private var passi: [[String: Any]] = []
    private let inizio = Date()

    init(file: URL) { self.file = file }

    func passo(_ nome: String, ok: Bool, _ valori: [String: Any]) {
        var voce = valori
        voce["step"] = nome
        voce["ok"] = ok
        voce["at_seconds"] = (Date().timeIntervalSince(inizio) * 10).rounded() / 10
        passi.append(voce)
        scrivi()
    }

    func scrivi() {
        let tutto: [String: Any] = ["steps": passi, "all_ok": passi.allSatisfy { $0["ok"] as? Bool == true }, "server": Server.indirizzo.absoluteString]
        guard JSONSerialization.isValidJSONObject(tutto),
              let dati = try? JSONSerialization.data(withJSONObject: tutto, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? dati.write(to: file)
    }
}
