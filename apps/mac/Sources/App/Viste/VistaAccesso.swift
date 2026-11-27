import SwiftUI

/// La porta dell'app: entrare o creare un account. Una colonna sola, al centro, senza altro attorno.
struct VistaAccesso: View {
    enum Modo: Hashable { case entra, crea }

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var modo: Modo = .entra
    /// Vero dopo «Crea account»: si aspetta il codice arrivato per email.
    @State private var aspettaCodice = false
    @State private var login = ""
    @State private var email = ""
    @State private var password = ""
    @State private var handle = ""
    @State private var nome = ""
    @State private var codice = ""
    @State private var esitoHandle: EsitoHandle?
    @State private var errore: String?
    @State private var attesa = false
    /// I secondi che mancano prima di poter chiedere un altro codice.
    @State private var conto = 60
    /// Il browser con Discord si sta aprendo: non blocca gli altri pulsanti.
    @State private var attesaDiscord = false
    /// Google è aperto nel browser.
    @State private var attesaGoogle = false
    /// L'accesso nel browser in corso (Google o Discord): «Cancel» lo annulla.
    @State private var accessoNelBrowser: Task<Void, Never>?

    private var server: Server { .comune }
    /// Il servizio del server, quando c'è (con i dati di prova no).
    private var conServer: ServerAccount? { app.servizi.account as? ServerAccount }
    /// L'errore da mostrare: quello dell'ultima azione, se no quello arrivato dal server (Discord, sessione scaduta).
    private var avviso: String? { errore ?? (conServer != nil ? server.avvisoAccesso : nil) }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Text(Marchio.nome.lowercased())
                    .carattere(34, .extra, stretto: -0.04)
                    .foregroundStyle(Tema.inchiostro)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 28)
                if conServer != nil, server.stato == .irraggiungibile { rigaServer }
                if conServer != nil, server.stato == .controllo {
                    // all'avvio, mentre si chiede al server se c'è: solo il nome, niente modulo che poi sparisce
                    EmptyView()
                } else if aspettaCodice {
                    passoCodice
                } else {
                    SegmentiPiano(voci: [(Modo.entra, "Sign in"), (Modo.crea, "Create account")], scelta: $modo)
                        .padding(.bottom, 20)
                    if modo == .entra { moduloEntra } else { moduloCrea }
                }
            }
            .frame(width: 320)
            // la colonna parte sempre dalla stessa altezza: cambiando scheda il nome e la scelta non si spostano
            .padding(.top, max(72, geo.size.height * 0.19))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Tema.fondo)
        .onChange(of: modo) { errore = nil; server.avvisoAccesso = nil }
        .onChange(of: handle) { _, nuovo in
            // il nome è sempre minuscolo e senza spazi: lo si sistema mentre si scrive
            let pulito = nuovo.lowercased().filter { !$0.isWhitespace && $0 != "@" }
            if pulito != nuovo { handle = pulito }
        }
        .onAppear {
            // per provare la pagina in uno stato preciso
            switch Prova.valore("PROVA_ACCESSO") {
            case "crea":
                modo = .crea; email = "nuova@example.com"; password = "unaPasswordLunga7"; handle = "giuli"; nome = "Nuova"
            case "codice":
                email = "nuova@example.com"; aspettaCodice = true; codice = "1234"; errore = "That code isn't right. Check the email and try again."
            case "server":
                // una registrazione vera sul server locale, fino al passo del codice
                let numero = String(Int(Date().timeIntervalSince1970) % 1_000_000)
                modo = .crea; email = "nuova\(numero)@example.com"; password = "unaPasswordLunga7"; handle = "nuova\(numero)"; nome = "Nuova"
                crea()
            default: break
            }
        }
    }

    // MARK: Server

    /// Il server non risponde: una riga quieta, riprovare e, nelle build di sviluppo, i dati di prova.
    private var rigaServer: some View {
        VStack(spacing: 6) {
            Text("Can't reach the server").carattere(13, .semi).foregroundStyle(Tema.inchiostro2)
            HStack(spacing: 16) {
                PulsanteParole(titolo: "Try again", colore: aspetto.accentoTesto(schema)) { Task { await server.controlla() } }
                #if DEBUG
                PulsanteParole(titolo: "Use demo data") { Task { await server.usaDatiDiProva() } }
                #endif
            }
        }
        .padding(.bottom, 22)
    }

    // MARK: Entra

    private var moduloEntra: some View {
        VStack(spacing: 10) {
            Campo(titolo: "Email or @name", testo: $login, altezza: 40, invio: entra)
            Campo(titolo: "Password", testo: $password, sicuro: true, altezza: 40, invio: entra)
            if let avviso { RigaAvviso(avviso).padding(.horizontal, 14) }
            PillolaLarga(titolo: "Sign in", attesa: attesa, azione: entra)
                .padding(.top, 6)
            PillolaLarga(titolo: "Continue with Google", quieta: true, logo: "LogoGoogle", attesa: attesaGoogle, azione: conGoogle)
            PillolaLarga(titolo: "Continue with Discord", quieta: true, attesa: attesaDiscord, azione: conDiscord)
            if attesaGoogle || attesaDiscord {
                VStack(spacing: 4) {
                    Text("Finish signing in in your browser").carattere(12).foregroundStyle(Tema.inchiostro2)
                    PulsanteParole(titolo: "Cancel") { accessoNelBrowser?.cancel() }
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: Crea account

    private var moduloCrea: some View {
        VStack(spacing: 10) {
            Campo(titolo: "Email", testo: $email, altezza: 40, invio: crea)
            VStack(spacing: 6) {
                Campo(titolo: "Password", testo: $password, sicuro: true, altezza: 40, invio: crea)
                forza
            }
            VStack(spacing: 6) {
                Campo(titolo: "name", testo: $handle, prefisso: "@", altezza: 40, invio: crea)
                statoHandle
            }
            Campo(titolo: "Name others see", testo: $nome, altezza: 40, invio: crea)
            if let errore { RigaAvviso(errore).padding(.horizontal, 14) }
            PillolaLarga(titolo: "Create account", attesa: attesa, azione: crea)
                .padding(.top, 6)
        }
        .task(id: handle) { await controllaHandle() }
    }

    /// Quanto regge la password: tre tacche e una parola.
    private var forza: some View {
        let punti = Self.forza(password)
        let parola = password.isEmpty ? "At least 8 characters" : ["Too short", "Weak", "Good", "Strong"][punti]
        return HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(1...3, id: \.self) { tacca in
                    Capsule().fill(tacca <= punti ? aspetto.accentoTesto(schema) : Tema.filo).frame(width: 18, height: 3)
                }
            }
            Text(parola).carattere(12).foregroundStyle(Tema.inchiostro2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Password: \(parola)")
    }

    static func forza(_ password: String) -> Int {
        guard password.count >= 8 else { return 0 }
        var punti = 1
        let lettere = password.contains(where: \.isLetter), numeri = password.contains(where: \.isNumber)
        let misto = password.contains(where: \.isUppercase) && password.contains(where: \.isLowercase)
        let segni = password.contains { !$0.isLetter && !$0.isNumber }
        if lettere && numeri && (misto || segni) { punti += 1 }
        if password.count >= 12 && (misto || segni) && numeri { punti += 1 }
        return min(3, punti)
    }

    /// Sotto il nome: le regole finché è vuoto, poi se è libero o cosa non va.
    @ViewBuilder private var statoHandle: some View {
        Group {
            if handle.isEmpty {
                Text(RegoleHandle.spiegazione).carattere(12).foregroundStyle(Tema.inchiostro2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                switch esitoHandle {
                case .none: Text("Checking").carattere(12).foregroundStyle(Tema.inchiostro3).frame(maxWidth: .infinity, alignment: .leading)
                case .libero:
                    HStack(spacing: 6) {
                        Icona("checkmark", misura: 10.5, peso: .bold).foregroundStyle(aspetto.accentoTesto(schema))
                        Text("@\(handle) is available").carattere(12, .semi).foregroundStyle(Tema.inchiostro)
                        Spacer(minLength: 0)
                    }
                case .occupato: RigaAvviso("@\(handle) is already taken")
                case .riservato: RigaAvviso("This name can't be used")
                case .nonValido(let difetto): RigaAvviso(difetto)
                }
            }
        }
        .padding(.horizontal, 14)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Codice

    private var passoCodice: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text("Check your email").carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
                Text("We sent a six-digit code to \(email).").carattere(13).foregroundStyle(Tema.inchiostro2)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 22)
            CampoCodice(codice: $codice, invio: verifica)
            #if DEBUG
            // il server locale rimanda il codice al posto dell'email: un tocco lo scrive nelle caselle
            if let locale = conServer?.codiceDiProva {
                PulsanteParole(titolo: "Use the local code \(locale)", colore: aspetto.accentoTesto(schema)) { codice = locale }
                    .padding(.top, 10)
            }
            #endif
            if let errore { RigaAvviso(errore, centrato: true).padding(.top, 10) }
            PillolaLarga(titolo: "Confirm", attesa: attesa, azione: verifica)
                .padding(.top, 20)
            HStack(spacing: 5) {
                Text("Didn't get it?").carattere(12).foregroundStyle(Tema.inchiostro2)
                if conto > 0 {
                    Text("Resend in \(conto) s").carattere(12, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro3)
                } else {
                    PulsanteParole(titolo: "Resend", colore: aspetto.accentoTesto(schema), azione: rimanda)
                }
            }
            .padding(.top, 16)
            PulsanteParole(titolo: "Go back") {
                withAnimation(Tema.breve) { aspettaCodice = false; errore = nil; codice = "" }
            }
            .padding(.top, 10)
        }
        .task(id: aspettaCodice) {
            // un codice nuovo si può chiedere una volta al minuto
            conto = 60
            while conto > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                conto -= 1
            }
        }
    }

    // MARK: Azioni

    private func controllaHandle() async {
        esitoHandle = nil
        guard !handle.isEmpty else { return }
        // si aspetta che la scrittura si fermi
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        let esito = await app.servizi.account.handleLibero(handle)
        guard !Task.isCancelled else { return }
        esitoHandle = esito
    }

    private func entra() {
        esegui { try await app.servizi.account.entra(login: login, password: password) }
    }

    /// Apre Google nel browser e aspetta che l'accesso torni all'app: se la persona è entrata, la pagina cambia da sola.
    private func conGoogle() {
        guard !attesaGoogle, !attesaDiscord else { return }
        attesaGoogle = true
        errore = nil
        server.avvisoAccesso = nil
        accessoNelBrowser = Task {
            do { try await app.servizi.account.entraConGoogle() } catch { withAnimation(Tema.breve) { errore = error.localizedDescription } }
            attesaGoogle = false
        }
    }

    /// Lo stesso giro con Discord.
    private func conDiscord() {
        guard !attesaGoogle, !attesaDiscord else { return }
        attesaDiscord = true
        errore = nil
        server.avvisoAccesso = nil
        accessoNelBrowser = Task {
            do { try await app.servizi.account.entraConDiscord() } catch { withAnimation(Tema.breve) { errore = error.localizedDescription } }
            attesaDiscord = false
        }
    }

    private func crea() {
        esegui {
            try await app.servizi.account.registra(email: email, password: password, handle: handle, nome: nome)
            withAnimation(Tema.breve) { codice = ""; aspettaCodice = true }
        }
    }

    private func verifica() {
        guard codice.count == 6 else { errore = "The code has six digits."; return }
        esegui { try await app.servizi.account.verifica(email: email, codice: codice) }
    }

    private func rimanda() {
        conto = 60
        errore = nil
        Task {
            do { try await app.servizi.account.rimandaCodice(email: email) } catch { withAnimation(Tema.breve) { errore = error.localizedDescription } }
            while conto > 0 {
                try? await Task.sleep(for: .seconds(1))
                conto -= 1
            }
        }
    }

    /// Fa una richiesta al servizio: una alla volta, e se va male lo dice sotto il modulo.
    private func esegui(_ azione: @escaping @MainActor () async throws -> Void) {
        guard !attesa else { return }
        attesa = true
        errore = nil
        server.avvisoAccesso = nil
        Task {
            do {
                try await azione()
            } catch let daConfermare as EmailDaConfermare {
                // password giusta, email mai confermata: il server ha già mandato un codice, si va a scriverlo
                withAnimation(Tema.breve) { email = daConfermare.email; codice = ""; aspettaCodice = true }
            } catch {
                withAnimation(Tema.breve) { errore = error.localizedDescription }
            }
            attesa = false
        }
    }
}

/// Le sei caselle del codice. Dietro c'è un campo solo: così si avanza da soli, incollando si riempie tutto
/// e cancellando si torna indietro.
struct CampoCodice: View {
    @Binding var codice: String
    var invio: () -> Void = {}

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @FocusState private var fuoco: Bool

    var body: some View {
        let cifre = Array(codice)
        ZStack {
            // il campo vero: invisibile, prende tastiera e incolla
            TextField("Six-digit code", text: $codice)
                .textFieldStyle(.plain)
                .focused($fuoco)
                .onSubmit(invio)
                .frame(width: 2, height: 2)
                .opacity(0.02)
                .accessibilityLabel("Six-digit code")
            HStack(spacing: 8) {
                ForEach(0..<6, id: \.self) { posto in
                    let corrente = fuoco && posto == min(5, cifre.count)
                    Text(posto < cifre.count ? String(cifre[posto]) : " ")
                        .carattere(22, .grassetto).monospacedDigit()
                        .foregroundStyle(Tema.inchiostro)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(Tema.piano, in: .rect(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(aspetto.accentoTesto(schema), lineWidth: 1.5).opacity(corrente ? 1 : 0)
                        }
                }
            }
            .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .onTapGesture { fuoco = true }
        .onAppear { fuoco = true }
        .onChange(of: codice) { _, nuovo in
            // solo cifre, al massimo sei: vale anche per quello che si incolla
            let pulito = String(nuovo.filter(\.isNumber).prefix(6))
            if pulito != nuovo { codice = pulito; return }
            if pulito.count == 6 { invio() }
        }
        .animation(Tema.breve, value: codice.count)
    }
}
