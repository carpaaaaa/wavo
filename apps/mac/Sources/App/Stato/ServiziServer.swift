#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Foundation
import PlayerCloud
import PlayerModels
import UniformTypeIdentifiers

// L'account sul server, e quello che serve a tutti i servizi del server: gli errori in parole semplici e il
// passaggio dai tipi del server a quelli delle pagine.

// MARK: - Errori

/// Password giusta, email mai confermata: la pagina d'accesso passa al codice (il server ne ha già mandato uno).
struct EmailDaConfermare: LocalizedError, Hashable {
    let email: String
    var errorDescription: String? { "Confirm your email first: enter the code we sent you." }
}

/// Gli errori del server detti come li legge una persona. Ci si regola sul codice, mai sul testo del server.
enum Testi {
    static func errore(_ errore: Error, handle: String? = nil) -> String {
        if let avviso = errore as? Avviso { return avviso.testo }
        if let locale = errore as? LocalizedError, !(errore is APIError), let testo = locale.errorDescription { return testo }
        guard let api = errore as? APIError else { return "Something went wrong. Try again." }
        let nome = handle.map { "@" + HandleRules.normalize($0) }
        switch api {
        case .networkDown: return "Can't reach the server. Check your connection."
        case .notSignedIn, .unauthorized: return "You were signed out. Sign in again."
        case .invalidResponse(let stato, _) where stato >= 500: return "The server is busy right now. Try again in a moment."
        case .invalidResponse: return "The server sent something unexpected. Try again."
        case .rateLimited(_, let f) where f.code == "rate_limited": return "Too many requests at once. Wait a few seconds and try again."
        case .rateLimited(let attesa, let f):
            if f.code == "too_many_attempts" { return "Too many tries. Wait 15 minutes and try again." }
            if f.code == "handle_change_limit" { return "You can change your @name twice every 14 days." }
            if let attesa, attesa > 90 { return "Too many tries. Wait \(Int((attesa / 60).rounded(.up))) minutes and try again." }
            if let attesa, attesa > 0 { return "Too many tries. Wait \(Int(attesa.rounded(.up))) seconds and try again." }
            return "Too many tries. Wait a minute and try again."
        default: break
        }
        switch api.code ?? "" {
        case "invalid_code": return "That code isn't right. Check the email and try again."
        case "invalid_credentials": return "Wrong email, @name or password."
        case "wrong_password": return "Wrong password."
        case "invalid_handle": return RegoleHandle.spiegazione
        case "handle_reserved": return "This name can't be used."
        case "handle_taken": return "\(nome ?? "This name") is already taken."
        case "email_taken": return "There's already an account with this email. Try signing in."
        case "invalid_email": return "This email doesn't look right."
        case "invalid_password", "weak_password": return "The password needs at least 8 characters."
        case "email_unavailable": return "The server can't send emails right now."
        case "email_failed": return "The email couldn't be sent. Try again."
        case "not_configured": return "Discord sign-in isn't set up yet."
        case "invalid_ticket": return "The sign-in expired. Try again."
        case "discord_taken": return "This Discord account belongs to someone else."
        case "last_sign_in_method": return "Set a password before disconnecting Discord."
        case "requests_closed": return "\(nome ?? "This person") isn't taking friend requests."
        case "self_request": return "That's you."
        case "already_friends": return "You're already friends."
        case "friends_full", "requests_full": return "You've reached the limit of friends and requests."
        case "too_large": return "This image is too big. Photos and covers up to 4 MB, banners and backgrounds up to 8 MB."
        case "invalid_image": return "This file isn't an image that works here. Use PNG, JPEG, WebP or GIF."
        case "media_full": return "Your images are using all the space. Remove one and try again."
        case "not_friends": return "You can only add friends."
        case "playlist_full": return "This playlist is full."
        case "playlists_full": return "You've reached the limit of playlists."
        case "library_full": return "Your library is full."
        case "not_public": return "Only public playlists can be followed."
        case "own_playlist": return "This playlist is yours."
        case "decoration_locked": return "That photo decoration isn't unlocked yet. Pick another one."
        case "members_only": return TestiMembri.soloMembri
        case "supporters_only": return TestiMembri.soloSostenitori
        case "not_host": return "Only the host can change the room."
        case "forbidden": return "You can't do that here."
        case "not_found": return nome.map { "Can't find anyone called \($0)." } ?? "This isn't here anymore."
        default:
            let testo = api.message.trimmingCharacters(in: .whitespacesAndNewlines)
            return testo.isEmpty ? "Something went wrong. Try again." : testo
        }
    }

    /// Lo stesso errore, pronto da lanciare alle pagine (che mostrano `localizedDescription`).
    static func avviso(_ errore: Error, handle: String? = nil) -> Error {
        if errore is CancellationError || errore is EmailDaConfermare { return errore }
        return Avviso(Self.errore(errore, handle: handle))
    }
}

/// Fa una richiesta e, se va male, lancia l'errore già in parole semplici.
@MainActor
func alServer<T>(handle: String? = nil, _ lavoro: () async throws -> T) async throws -> T {
    do { return try await lavoro() } catch { throw Testi.avviso(error, handle: handle) }
}

// MARK: - Dai tipi del server a quelli delle pagine

@MainActor
enum Converti {
    /// Le tinte per chi non ha scelto un accento: sempre la stessa per la stessa persona.
    private static let tinte: [UInt32] = [0xFFB199, 0xB6D7A8, 0xA7C7FF, 0xE8C1FF, 0xF2C66D, 0xB7E0D2, 0xF4A9C0, 0xCDB8F0, 0xE6B58F, 0xBFD7EA]

    static func colore(_ hex: String?) -> UInt32? {
        guard var testo = hex?.trimmingCharacters(in: .whitespaces), !testo.isEmpty else { return nil }
        if testo.hasPrefix("#") { testo.removeFirst() }
        guard testo.count == 6 else { return nil }
        return UInt32(testo, radix: 16)
    }

    static func hex(_ valore: UInt32) -> String { String(format: "#%06X", valore & 0xFFFFFF) }

    static func tinta(_ id: String) -> UInt32 {
        // FNV-1a: uguale a ogni avvio, a differenza di hashValue
        var impronta: UInt32 = 2_166_136_261
        for byte in id.utf8 { impronta = (impronta ^ UInt32(byte)) &* 16_777_619 }
        return tinte[Int(impronta % UInt32(tinte.count))]
    }

    static func media(_ immagine: MediaImage?, _ client: APIClient) -> URL? {
        immagine.map { client.mediaURL($0) }
    }

    static func persona(_ utente: CompactUser, _ amicizia: StatoAmicizia, _ client: APIClient) -> Persona {
        Persona(id: utente.id, handle: utente.handle, nome: utente.displayName, foto: media(utente.avatar, client),
                colore: colore(utente.accent) ?? tinta(utente.id), amicizia: amicizia)
    }

    /// L'anello della foto dal server, nella forma dell'app: l'anello con l'alone di prima diventa una linea semplice;
    /// senza linea (stile none) può restare la decorazione; gli stili dei membri sono temi. Nullo senza niente da disegnare.
    /// `tinta`: il colore di riserva, se quello salvato non si legge.
    static func anello(_ anello: AvatarRing?, tinta: UInt32) -> Profilo.Anello? {
        guard let anello, anello.style != .none || anello.decoration != nil else { return nil }
        return Profilo.Anello(colore: colore(anello.color) ?? tinta, doppio: anello.style == .double, linea: anello.style != .none,
                              decorazione: anello.decoration?.rawValue, tema: TemaMembro(id: anello.style.rawValue))
    }

    static func badge(_ b: PlayerCloud.Badge) -> Badge {
        Badge(id: b.id.rawValue, stagione: b.season, posto: b.rank, livello: b.tier, ottenuto: b.awardedAt.date)
    }

    /// L'effetto del nome dal server. «glow» (l'alone di prima) non c'è più: diventa il nome semplice.
    static func effetto(_ e: NameEffect) -> Profilo.EffettoNome {
        switch e {
        case .tint: .tinta
        case .gradient: .sfumato
        case .wave: .onda
        case .shimmer: .luccichio
        case .typewriter: .macchina
        case .offset: .rilievo
        default: .nessuno
        }
    }

    static func effetto(_ e: Profilo.EffettoNome) -> NameEffect {
        switch e {
        case .nessuno: .none
        case .tinta: .tint
        case .sfumato: .gradient
        case .onda: .wave
        case .luccichio: .shimmer
        case .macchina: .typewriter
        case .rilievo: .offset
        }
    }

    /// L'aspetto di una voce della classifica (`look`) come un profilo ridotto: foto, tinte, anello, nome, e per chi ha i
    /// bonus il bordo e il banner. Nullo da un server di prima, che non lo manda.
    static func aspetto(_ look: LeaderboardLook?, _ utente: CompactUser, _ client: APIClient) -> Profilo? {
        guard let look else { return nil }
        var profilo = Profilo(nome: utente.displayName, handle: utente.handle, bio: "", foto: media(utente.avatar, client),
                              banner: look.member ? media(look.banner, client) : nil,
                              sfumatura: (look.theme?.colors ?? []).compactMap { colore($0) }, verso: Double(look.theme?.angle ?? 135),
                              badge: [], vetrina: [], amici: 0, oreStagione: 0, postoStagione: nil, giorniDiFila: 0)
        profilo.id = utente.id
        profilo.accento = colore(utente.accent) ?? tinta(utente.id)
        profilo.mix = look.theme?.effectiveMix ?? ProfileTheme.defaultMix
        profilo.membro = look.member
        profilo.bordo = look.plate.flatMap { TemaMembro(id: $0.style.rawValue) }
        profilo.effettoNome = effetto(look.nameEffect)
        profilo.carattereNome = look.theme?.font.flatMap(Profilo.CarattereNome.init(rawValue:)) ?? .jakarta
        profilo.anello = anello(look.avatarRing, tinta: profilo.tinta)
        return profilo
    }

    // I legami: l'app ha tipi generici (sito, social, video, musica, codice, altro), il server tipi più precisi.
    // Verso il server si riconosce il sito dall'indirizzo; al ritorno il tipo preciso torna a quello generico.
    static func tipoServer(_ legame: Profilo.Legame) -> LinkKind {
        // la piattaforma si legge dall'indirizzo (PlayerCloud `LinkInfo`): un sito che somiglia a un altro non vale
        let piattaforma = LinkInfo.platform(of: legame.url)
        if piattaforma != .website { return piattaforma.linkKind }
        return legame.tipo == "sito" ? .website : .other
    }

    static func tipoApp(_ tipo: LinkKind, url: URL) -> String {
        switch tipo {
        case .website: return "sito"
        case .instagram, .x, .tiktok, .discord: return "social"
        case .youtube, .twitch: return "video"
        case .soundcloud, .spotify: return "musica"
        case .github: return "codice"
        default:
            let host = (url.host() ?? "").lowercased()
            if host.contains("gitlab") || host.contains("codeberg") { return "codice" }
            if host.contains("bandcamp") || host.contains("mixcloud") { return "musica" }
            if host.contains("vimeo") { return "video" }
            return "altro"
        }
    }

    /// Un disco in vetrina: l'istantanea porta anche l'id del catalogo, così si riapre la sua pagina.
    static func vetrina(_ album: Album) -> ShowcaseEntry {
        var campi: [String: JSONValue] = ["key": .string(album.id), "id": .string(album.id), "title": .string(album.title)]
        campi["artists"] = .array(album.artists.map { artista in
            var voce: [String: JSONValue] = ["name": .string(artista.name)]
            if let id = artista.id { voce["id"] = .string(id) }
            return .object(voce)
        })
        if let copertina = album.artwork { campi["artwork"] = .string(copertina.absoluteString) }
        if let anno = album.year { campi["year"] = .number(Double(anno)) }
        return ShowcaseEntry(kind: .album, fields: campi)
    }

    static func album(_ voce: ShowcaseEntry) -> Album? {
        guard voce.kind == .album, let chiave = voce.key ?? voce.fields["id"]?.stringValue else { return nil }
        let artisti = (voce.fields["artists"]?.arrayValue ?? []).compactMap { a -> ArtistRef? in
            guard let nome = a["name"]?.stringValue else { return nil }
            return ArtistRef(name: nome, id: a["id"]?.stringValue)
        }
        return Album(id: voce.fields["id"]?.stringValue ?? chiave, title: voce.title ?? "", artists: artisti,
                     artwork: voce.fields["artwork"]?.stringValue.flatMap(URL.init(string:)),
                     year: voce.fields["year"]?.doubleValue.map { Int($0) })
    }

    /// Un file scelto dal disco, coi suoi byte e il tipo da dichiarare.
    static func immagine(_ file: URL) throws -> (dati: Data, tipo: String) {
        let dati: Data
        do { dati = try Data(contentsOf: file) } catch { throw Avviso("Can't read this image.") }
        let tipo = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return (dati, tipo)
    }
}

// MARK: - Account

@MainActor @Observable
final class ServerAccount: ServizioAccount {
    var account: Account?
    /// Solo nelle build di sviluppo, quando il server locale lo rimanda (`DEV_RETURN_CODES`): il codice da scrivere.
    var codiceDiProva: String?

    @ObservationIgnored private unowned let server: Server
    private var client: APIClient { server.client }

    init(server: Server) { self.server = server }

    func registra(email: String, password: String, handle: String, nome: String) async throws {
        let pulita = email.trimmingCharacters(in: .whitespaces)
        guard ProvaAccount.sembraEmail(pulita) else { throw Avviso("This email doesn't look right.") }
        guard password.count >= 8 else { throw Avviso("The password needs at least 8 characters.") }
        if let difetto = RegoleHandle.difetto(handle) { throw Avviso(difetto + ".") }
        let mostrato = nome.trimmingCharacters(in: .whitespaces)
        let attesa = try await alServer(handle: handle) {
            try await client.signUp(email: pulita, password: password, handle: handle, displayName: mostrato.isEmpty ? nil : mostrato)
        }
        tieni(attesa.devCode)
    }

    func verifica(email: String, codice: String) async throws {
        let user = try await alServer { try await client.verify(email: email.trimmingCharacters(in: .whitespaces), code: codice) }
        await server.entrato(user)
    }

    func rimandaCodice(email: String) async throws {
        let codice = try await alServer { try await client.resendCode(email: email.trimmingCharacters(in: .whitespaces)) }
        tieni(codice)
    }

    func entra(login: String, password: String) async throws {
        let chi = login.trimmingCharacters(in: .whitespaces)
        guard !chi.isEmpty, !password.isEmpty else { throw Avviso("Enter your email or @name and your password.") }
        do {
            let user = try await client.login(chi.hasPrefix("@") ? String(chi.dropFirst()) : chi, password: password)
            await server.entrato(user)
        } catch APIError.emailNotVerified(let email, _) {
            throw EmailDaConfermare(email: email.isEmpty ? chi : email)
        } catch {
            throw Testi.avviso(error)
        }
    }

    /// Entra con Discord nel browser predefinito; torna quando l'accesso è finito (o non è andato).
    func entraConDiscord() async throws { try await entraNelBrowser(.discord) }

    /// Entra con Google nel browser predefinito; torna quando l'accesso è finito (o non è andato).
    func entraConGoogle() async throws { try await entraNelBrowser(.google) }

    private enum Fornitore { case google, discord }

    /// L'accesso fatto nel browser, uguale per Google e Discord. L'app ascolta su 127.0.0.1 (`LoopbackReceiver`) e
    /// passa la porta al server, che alla fine riporta lì il browser col biglietto: niente «Aprire Wavo?», con
    /// qualunque browser. Il biglietto si scambia con la sessione come sempre (`Server.apri`). Si aspetta al massimo
    /// cinque minuti; annullare il compito che chiama (il tasto «Cancel» della pagina d'accesso) chiude tutto.
    /// Su iPhone niente ricevitore (l'app sospesa non risponde): il foglio d'accesso del sistema, `AccessoDiSistema`.
    private func entraNelBrowser(_ fornitore: Fornitore) async throws {
        let nome = fornitore == .google ? "Google" : "Discord"
        #if os(iOS)
        let tentativo = fornitore == .google ? client.startGoogleSignIn() : client.startDiscordSignIn()
        try await Self.controllaInizio(tentativo.url, nome: nome)
        server.discordInCorso = tentativo
        server.avvisoAccesso = nil
        do {
            server.apri(try await AccessoDiSistema.apri(tentativo.url, schema: Marchio.schema))
        } catch is AccessoDiSistema.Annullato {
            server.discordInCorso = nil
        } catch {
            server.discordInCorso = nil
            throw error
        }
        #else
        let ricevitore = try LoopbackReceiver(appName: Marchio.nome)
        defer { ricevitore.cancel() }
        let porta = try await ricevitore.start()
        let tentativo = fornitore == .google ? client.startGoogleSignIn(returnPort: porta) : client.startDiscordSignIn(returnPort: porta)
        try await Self.controllaInizio(tentativo.url, nome: nome)
        server.discordInCorso = tentativo
        server.avvisoAccesso = nil
        server.apriNelBrowser(tentativo.url)
        let esito: LoopbackReceiver.Outcome
        do {
            esito = try await ricevitore.wait(timeout: 300)
        } catch LoopbackReceiver.Failure.cancelled {
            server.discordInCorso = nil
            return
        } catch LoopbackReceiver.Failure.timedOut {
            server.discordInCorso = nil
            throw Avviso("The \(nome) sign-in took too long. Try again.")
        }
        if !Server.fuoriSchermo { NSApp.activate() }
        if let biglietto = esito.ticket, let ritorno = URL(string: "\(Marchio.schema)://accesso?ticket=\(biglietto)") {
            server.apri(ritorno)
        } else {
            server.discordInCorso = nil
            throw Avviso(Self.motivo(esito.error, nome: nome))
        }
        #endif
    }

    /// Prima di aprire il browser: l'inizio dell'accesso risponde con un rinvio se il server ha quel fornitore.
    private static func controllaInizio(_ url: URL, nome: String) async throws {
        let sondato: (stato: Int, codice: String?)
        do { sondato = try await Server.sonda(url) } catch { throw Avviso("Can't reach the server. Check your connection.") }
        if sondato.codice == "not_configured" || sondato.stato == 404 { throw Avviso("\(nome) sign-in isn't set up yet.") }
        guard (300..<400).contains(sondato.stato) else { throw Avviso("\(nome) sign-in isn't available right now. Try again.") }
    }

    /// Comincia il collegamento sul server; `porta` è quella del ricevitore del Mac, nil su iPhone.
    private func iniziaCollegamento(_ esterno: AccountEsterno, porta: UInt16?) async throws -> DiscordAttempt {
        do {
            return esterno == .google ? try await client.startGoogleLink(returnPort: porta) : try await client.startDiscordLink(returnPort: porta)
        } catch let errore as APIError where errore.code == "not_configured" {
            throw Avviso("\(esterno.nome) isn't set up yet.")
        } catch {
            throw Avviso(Testi.errore(error))
        }
    }

    /// Collega Google o Discord all'account aperto, con lo stesso giro dell'accesso: il browser predefinito, il ritorno
    /// su 127.0.0.1 (su iPhone il foglio d'accesso del sistema), poi l'app chiude il collegamento con la sua sessione
    /// e il suo segreto.
    func collega(_ esterno: AccountEsterno) async throws {
        #if os(iOS)
        let tentativo = try await iniziaCollegamento(esterno, porta: nil)
        let biglietto: String?
        let codiceErrore: String? = nil
        do {
            biglietto = AccessoDiSistema.biglietto(in: try await AccessoDiSistema.apri(tentativo.url, schema: Marchio.schema))
        } catch is AccessoDiSistema.Annullato {
            return
        }
        #else
        let ricevitore = try LoopbackReceiver(appName: Marchio.nome)
        defer { ricevitore.cancel() }
        let porta = try await ricevitore.start()
        let tentativo = try await iniziaCollegamento(esterno, porta: porta)
        server.apriNelBrowser(tentativo.url)
        let esito: LoopbackReceiver.Outcome
        do {
            esito = try await ricevitore.wait(timeout: 300)
        } catch LoopbackReceiver.Failure.cancelled {
            return
        } catch LoopbackReceiver.Failure.timedOut {
            throw Avviso("Connecting \(esterno.nome) took too long. Try again.")
        }
        if !Server.fuoriSchermo { NSApp.activate() }
        let biglietto = esito.ticket
        let codiceErrore = esito.error
        #endif
        guard let biglietto else {
            if codiceErrore == "google_taken" || codiceErrore == "discord_taken" {
                throw Avviso("This \(esterno.nome) account is already connected to another Wavo account.")
            }
            throw Avviso(Self.motivo(codiceErrore, nome: esterno.nome))
        }
        do {
            if esterno == .google {
                try await client.finishGoogleLink(ticket: biglietto, verifier: tentativo.verifier)
            } else {
                _ = try await client.finishDiscordLink(ticket: biglietto, verifier: tentativo.verifier)
            }
        } catch let errore as APIError where errore.code == "google_taken" || errore.code == "discord_taken" {
            throw Avviso("This \(esterno.nome) account is already connected to another Wavo account.")
        } catch {
            throw Avviso(Testi.errore(error))
        }
        await rileggiAccount()
    }

    func scollega(_ esterno: AccountEsterno) async throws {
        do {
            if esterno == .google { try await client.unlinkGoogle() } else { try await client.unlinkDiscord() }
        } catch let errore as APIError where errore.code == "last_sign_in_method" {
            throw Avviso("\(esterno.nome) is the only way into this account. Connect another one or set a password first.")
        } catch {
            throw Avviso(Testi.errore(error))
        }
        await rileggiAccount()
    }

    /// L'account com'è adesso sul server: dopo un collegamento cambiano i modi per entrare.
    private func rileggiAccount() async {
        guard let me = try? await client.me() else { return }
        account = Account(me.user)
    }

    /// Il motivo, in parole semplici, per cui l'accesso nel browser non è andato.
    private static func motivo(_ codice: String?, nome: String) -> String {
        switch codice {
        case "google_denied", "discord_denied": return "\(nome) didn't confirm the sign-in. Try again."
        case "google_unavailable", "discord_unavailable": return "\(nome) isn't answering. Try again in a moment."
        case "google_conflict": return "An account with this email is connected to a different Google account. Sign in with your password."
        case "discord_conflict": return "An account with this email is connected to a different Discord account. Sign in with your password."
        case "google_taken", "discord_taken": return "This \(nome) account is already connected to another Wavo account."
        default: return "Something went wrong with the sign-in. Try again."
        }
    }

    /// Collega Discord all'account aperto: il ritorno arriva da `<schema>://discord?ticket=…`. Nessuna pagina lo
    /// chiama ancora (le Impostazioni non hanno il pulsante).
    func collegaDiscord() async throws {
        let tentativo = try await alServer { try await client.startDiscordLink() }
        server.discordInCorso = tentativo
        server.apriNelBrowser(tentativo.url)
    }

    func esci() async { await server.esci() }

    func scegliHandle(_ scritto: String) async throws {
        let handle = HandleRules.normalize(scritto)
        if let difetto = RegoleHandle.difetto(handle) { throw Avviso(difetto) }
        let salvato = try await alServer(handle: handle) { try await client.updateProfile(ProfilePatch(handle: handle)) }
        server.sociale.ricorda(salvato.user)
        if account != nil { account = Account(salvato.user) }
        if let app = server.app, let profilo = try? await server.sociale.profilo(handle: nil) { app.profilo = profilo }
    }

    /// Un account con la password la chiede ancora una volta; uno nato da Discord si conferma col proprio @nome,
    /// che la pagina ha già fatto scrivere.
    func elimina() async throws {
        let user = try await alServer { try await client.me().user }
        if user.hasPassword {
            guard !Server.fuoriSchermo, let password = await Self.chiediPassword() else { return }
            try await alServer { try await client.deleteAccount(password: password) }
        } else {
            try await alServer { try await client.deleteAccount(confirmingHandle: user.handle) }
        }
        server.staccato(scaduta: false)
    }

    func handleLibero(_ handle: String) async -> EsitoHandle {
        if let difetto = RegoleHandle.difetto(handle) { return .nonValido(difetto) }
        if handle == account?.handle { return .libero }
        do {
            let esito = try await client.checkHandle(handle)
            if esito.available { return .libero }
            switch esito.reason {
            case .some(.reserved): return .riservato
            case .some(.invalid): return .nonValido(RegoleHandle.spiegazione)
            default: return .occupato
            }
        } catch {
            return .nonValido("Can't check right now")
        }
    }

    private func tieni(_ codice: String?) {
        #if DEBUG
        if let codice { codiceDiProva = codice }
        #endif
    }

    /// La password, chiesta con un avviso del sistema: la pagina chiede solo di scrivere il proprio @nome.
    private static func chiediPassword() async -> String? {
        #if os(iOS)
        return await withCheckedContinuation { (attesa: CheckedContinuation<String?, Never>) in
            let avviso = UIAlertController(title: "Delete your account?", message: "Enter your password to delete everything for good.", preferredStyle: .alert)
            avviso.addTextField { campo in
                campo.placeholder = "Password"
                campo.isSecureTextEntry = true
                campo.textContentType = .password
            }
            avviso.addAction(UIAlertAction(title: "Delete forever", style: .destructive) { _ in
                let testo = avviso.textFields?.first?.text ?? ""
                attesa.resume(returning: testo.isEmpty ? nil : testo)
            })
            avviso.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in attesa.resume(returning: nil) })
            guard let cima = SceltaFoto.cima() else { attesa.resume(returning: nil); return }
            cima.present(avviso, animated: true)
        }
        #else
        let avviso = NSAlert()
        avviso.messageText = "Delete your account?"
        avviso.informativeText = "Enter your password to delete everything for good."
        avviso.alertStyle = .warning
        avviso.addButton(withTitle: "Delete forever")
        avviso.addButton(withTitle: "Cancel")
        let campo = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        campo.placeholderString = "Password"
        avviso.accessoryView = campo
        avviso.window.initialFirstResponder = campo
        guard avviso.runModal() == .alertFirstButtonReturn, !campo.stringValue.isEmpty else { return nil }
        return campo.stringValue
        #endif
    }
}
