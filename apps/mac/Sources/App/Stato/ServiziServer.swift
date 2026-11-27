import AppKit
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
        case .invalidResponse: return "The server sent something unexpected. Try again."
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
        case "invalid_ticket": return "The Discord sign-in expired. Try again."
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

    static func badge(_ b: PlayerCloud.Badge) -> Badge {
        Badge(id: b.id.rawValue, stagione: b.season, posto: b.rank, livello: b.tier, ottenuto: b.awardedAt.date)
    }

    static func effetto(_ e: NameEffect) -> Profilo.EffettoNome {
        switch e {
        case .glow: .alone
        case .gradient: .sfumato
        case .shimmer: .luccichio
        case .typewriter: .macchina
        default: .nessuno
        }
    }

    static func effetto(_ e: Profilo.EffettoNome) -> NameEffect {
        switch e {
        case .nessuno: .none
        case .alone: .glow
        case .sfumato: .gradient
        case .luccichio: .shimmer
        case .macchina: .typewriter
        }
    }

    // I legami: l'app ha tipi generici (sito, social, video, musica, codice, altro), il server tipi più precisi.
    // Verso il server si riconosce il sito dall'indirizzo; al ritorno il tipo preciso torna a quello generico.
    static func tipoServer(_ legame: Profilo.Legame) -> LinkKind {
        let host = (legame.url.host() ?? "").lowercased()
        func è(_ dominio: String) -> Bool { host == dominio || host.hasSuffix("." + dominio) }
        if è("instagram.com") { return .instagram }
        if è("tiktok.com") { return .tiktok }
        if è("youtube.com") || è("youtu.be") { return .youtube }
        if è("x.com") || è("twitter.com") { return .x }
        if è("twitch.tv") { return .twitch }
        if è("discord.gg") || è("discord.com") { return .discord }
        if è("github.com") { return .github }
        if è("soundcloud.com") { return .soundcloud }
        if è("spotify.com") { return .spotify }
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

    /// Apre Discord nel browser e torna subito: l'accesso finisce quando il browser riapre l'app (`Server.apri`).
    func entraConDiscord() async throws {
        let tentativo = client.startDiscordSignIn()
        let sondato: (stato: Int, codice: String?)
        do { sondato = try await Server.sonda(tentativo.url) } catch { throw Avviso("Can't reach the server. Check your connection.") }
        if sondato.codice == "not_configured" || sondato.stato == 404 { throw Avviso("Discord sign-in isn't set up yet.") }
        guard (300..<400).contains(sondato.stato) else { throw Avviso("Discord sign-in isn't available right now. Try again.") }
        server.discordInCorso = tentativo
        server.avvisoAccesso = nil
        server.apriNelBrowser(tentativo.url)
    }

    /// Collega Discord all'account aperto: il ritorno arriva da `<schema>://discord?ticket=…`. Nessuna pagina lo
    /// chiama ancora (le Impostazioni non hanno il pulsante).
    func collegaDiscord() async throws {
        let tentativo = try await alServer { try await client.startDiscordLink() }
        server.discordInCorso = tentativo
        server.apriNelBrowser(tentativo.url)
    }

    func esci() async { await server.esci() }

    /// Un account con la password la chiede ancora una volta; uno nato da Discord si conferma col proprio @nome,
    /// che la pagina ha già fatto scrivere.
    func elimina() async throws {
        let user = try await alServer { try await client.me().user }
        if user.hasPassword {
            guard !Server.fuoriSchermo, let password = Self.chiediPassword() else { return }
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
    private static func chiediPassword() -> String? {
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
    }
}
