import SwiftUI
import UniformTypeIdentifiers

/// Le impostazioni: aspetto, sorgenti, Discord, importazione, account e, in fondo, l'indirizzo del server.
struct VistaImpostazioni: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @AppStorage("riduciEffettiProfili") private var riduciEffetti = false
    /// Sul mio profilo, senza nota, niente fumetto «Add a note» (solo su questo Mac).
    @AppStorage(NotaVuota.chiave) private var nascondiAggiungiNota = false
    @AppStorage("server") private var server = Marchio.server
    @State private var sorgenti: [VoceSorgente] = []
    /// La sorgente che si sta trascinando.
    @State private var presa: String?
    @State private var chiedeElimina = false
    /// Il collegamento di Google o Discord in corso (si aspetta il browser) e l'ultimo avviso.
    @State private var collegando: AccountEsterno?
    @State private var collegamento: Task<Void, Never>?
    @State private var avvisoCollega: String?
    @State private var conferma = ""
    @State private var avviso: String?

    private var discord: PresenzaDiscord { .comune }

    var body: some View {
        ScrollView {
            Colonne(spazio: 20) {
                VStack(spacing: 20) {
                    sezioneAspetto
                    sezioneSorgenti
                }
            } seconda: {
                VStack(spacing: 20) {
                    sezioneDiscord
                    sezioneImporta
                    sezioneAccount
                    sezioneAvanzate
                }
            }
            .frame(maxWidth: 1160, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .task { sorgenti = await app.servizi.impostazioni.sorgenti() }
    }

    // MARK: Aspetto

    private var sezioneAspetto: some View {
        @Bindable var aspetto = aspetto
        return Tessera(spazio: 16) {
            TitoloTessera("Appearance")
            riga("Theme") {
                Segmenti(voci: [(Aspetto.Modo.sistema, "System"), (.chiaro, "Light"), (.scuro, "Dark")], scelta: $aspetto.modo)
                    .frame(width: 250)
            }
            riga("Accent") {
                SceltaColore(hex: $aspetto.accentoHex, etichetta: "Accent")
            }
            RigaInterruttore(titolo: "Reduce profile effects",
                             sotto: "Backgrounds, animated names and moving images stay still", valore: $riduciEffetti)
            RigaInterruttore(titolo: "Hide \u{201C}Add a note\u{201D} on my profile",
                             sotto: "Your note still shows when you write one", valore: $nascondiAggiungiNota)
        }
    }

    private func riga(_ titolo: String, @ViewBuilder _ controllo: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            Spacer(minLength: 0)
            controllo()
        }
    }

    // MARK: Sorgenti

    private var sezioneSorgenti: some View {
        Tessera(spazio: 12) {
            VStack(alignment: .leading, spacing: 3) {
                TitoloTessera("Sources")
                Text("Where the music comes from. For each song the enabled sources are asked, from the first down: drag to change the order.")
                    .carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(Array(sorgenti.enumerated()), id: \.element.id) { posto, voce in
                    if posto > 0 { Rectangle().fill(Tema.filo).frame(height: 1).padding(.leading, 30) }
                    rigaSorgente(voce, posto: posto)
                        .onDrop(of: [.text], delegate: Posa(bersaglio: voce.id, sorgenti: $sorgenti, presa: $presa) { salvaOrdine() })
                }
            }
        }
    }

    private func rigaSorgente(_ voce: VoceSorgente, posto: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Icona("line.3.horizontal", misura: 12)
                    .foregroundStyle(Tema.inchiostro3)
                    .frame(width: 18, height: 28)
                    .contentShape(.rect)
                    .onDrag {
                        presa = voce.id
                        return NSItemProvider(object: voce.id as NSString)
                    }
                    .help("Drag to change the order")
                    .accessibilityLabel("Move \(voce.nome)")
                    .accessibilityAction(named: "Move up") { sposta(posto, di: -1) }
                    .accessibilityAction(named: "Move down") { sposta(posto, di: 1) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(voce.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    Text(voce.spiegazione).carattere(12).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle(voce.nome, isOn: Binding(get: { voce.accesa }, set: { accesa in
                    cambia(voce.id) { $0.accesa = accesa }
                    Task { await app.servizi.impostazioni.imposta(sorgente: voce.id, accesa: accesa) }
                }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(aspetto.accentoTesto(schema))
            }
            // il lettore web ha due scelte in più: l'accesso e le pubblicità
            if let blocca = voce.bloccaPubblicita, voce.accesa {
                HStack(spacing: 12) {
                    Text("Block ads").carattere(12.5, .semi).foregroundStyle(Tema.inchiostro)
                    Toggle("Block ads", isOn: Binding(get: { blocca }, set: { nuovo in
                        cambia(voce.id) { $0.bloccaPubblicita = nuovo }
                        Task { await app.servizi.impostazioni.imposta(sorgente: voce.id, bloccaPubblicita: nuovo) }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(aspetto.accentoTesto(schema))
                    Spacer(minLength: 0)
                    Button {
                        let fatto = !voce.accessoFatto
                        cambia(voce.id) { $0.accessoFatto = fatto }
                        Task { await app.servizi.impostazioni.imposta(sorgente: voce.id, accessoFatto: fatto) }
                    } label: {
                        Text(voce.accessoFatto ? "Sign out" : "Sign in").carattere(12, .grassetto)
                            .foregroundStyle(Tema.inchiostro)
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(Tema.fondo, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(Premuto())
                }
                .padding(.leading, 30)
            }
        }
        .padding(.vertical, 11)
        .contentShape(.rect)
    }

    private func cambia(_ id: String, _ modifica: (inout VoceSorgente) -> Void) {
        guard let posto = sorgenti.firstIndex(where: { $0.id == id }) else { return }
        modifica(&sorgenti[posto])
    }

    private func sposta(_ posto: Int, di passo: Int) {
        let arrivo = posto + passo
        guard sorgenti.indices.contains(posto), sorgenti.indices.contains(arrivo) else { return }
        withAnimation(Tema.molla) { sorgenti.swapAt(posto, arrivo) }
        salvaOrdine()
    }

    private func salvaOrdine() {
        let ordine = sorgenti.map(\.id)
        Task { await app.servizi.impostazioni.ordina(sorgenti: ordine) }
    }

    /// Mentre si trascina una sorgente sopra un'altra, le due si scambiano di posto.
    private struct Posa: DropDelegate {
        let bersaglio: String
        @Binding var sorgenti: [VoceSorgente]
        @Binding var presa: String?
        let fatto: () -> Void

        func dropEntered(info: DropInfo) {
            guard let presa, presa != bersaglio, let da = sorgenti.firstIndex(where: { $0.id == presa }),
                  let a = sorgenti.firstIndex(where: { $0.id == bersaglio }) else { return }
            withAnimation(Tema.molla) { sorgenti.move(fromOffsets: IndexSet(integer: da), toOffset: a > da ? a + 1 : a) }
        }

        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

        func performDrop(info: DropInfo) -> Bool {
            presa = nil
            fatto()
            return true
        }
    }

    // MARK: Discord

    private var sezioneDiscord: some View {
        Tessera(spazio: 10) {
            TitoloTessera("Discord")
            RigaInterruttore(titolo: "Show what you listen to on Discord", sotto: statoDiscord,
                             valore: Binding(get: { discord.attiva }, set: { discord.attiva = $0 }))
        }
    }

    private var statoDiscord: String {
        switch discord.stato {
        case .spenta: "Title, artist and cover in your status, while the music plays"
        case .collegata: "Connected to Discord"
        case .discordChiuso: "Discord isn't open: it connects on its own as soon as you open it"
        case .nonConfigurata: "Not available yet: the \(Marchio.nome) application on Discord is missing"
        }
    }

    // MARK: Importa

    private var sezioneImporta: some View {
        Tessera(spazio: 10) {
            TitoloTessera("Import")
            HStack(spacing: 12) {
                Text("Bring your playlists and liked songs here from another service.").carattere(13).foregroundStyle(Tema.inchiostro2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Pillola(titolo: "Import") { app.foglio = .importa }
            }
        }
    }

    // MARK: Account

    private var sezioneAccount: some View {
        Tessera(spazio: 14) {
            TitoloTessera("Account")
            if let account = app.servizi.account.account {
                VStack(spacing: 10) {
                    if !account.email.isEmpty { dato("Email", account.email) }
                    dato("Name", "@" + account.handle)
                    rigaEsterno(.google, collegato: account.google, dettaglio: nil)
                    rigaEsterno(.discord, collegato: account.discord != nil, dettaglio: account.discord.map { "@" + $0 })
                    if let avvisoCollega { RigaAvviso(avvisoCollega) }
                }
                HStack(spacing: 8) {
                    pulsante("Sign out") { Task { await app.servizi.account.esci() } }
                    pulsante(chiedeElimina ? "Cancel" : "Delete account") {
                        withAnimation(Tema.molla) { chiedeElimina.toggle(); conferma = ""; avviso = nil }
                    }
                    Spacer(minLength: 0)
                }
                if chiedeElimina { eliminazione(account) }
            }
        }
    }

    /// Per eliminare l'account bisogna scrivere il proprio nome: non si fa per sbaglio.
    private func eliminazione(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your profile, playlists, friendships and badges are deleted forever. To confirm, type @\(account.handle).")
                .carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Campo(titolo: account.handle, testo: $conferma, prefisso: "@", fondo: Tema.fondo, altezza: 34)
                Button {
                    Task {
                        do { try await app.servizi.account.elimina() } catch { avviso = error.localizedDescription }
                    }
                } label: {
                    Text("Delete forever").carattere(12.5, .grassetto)
                        .foregroundStyle(Tema.fondo)
                        .padding(.horizontal, 16).frame(height: 34)
                        .background(Tema.inchiostro, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(Premuto())
                .disabled(!confermato(account))
                .opacity(confermato(account) ? 1 : 0.35)
            }
            if let avviso { RigaAvviso(avviso) }
        }
        .transition(.opacity)
    }

    private func confermato(_ account: Account) -> Bool {
        conferma.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).lowercased() == account.handle
    }

    /// Google o Discord: collegato o no, e il tasto per cambiarlo. Collegando si apre il browser; finché non si torna,
    /// il tasto annulla.
    private func rigaEsterno(_ esterno: AccountEsterno, collegato: Bool, dettaglio: String?) -> some View {
        HStack(spacing: 10) {
            if esterno == .google { Image("LogoGoogle").resizable().scaledToFit().frame(width: 14, height: 14) }
            Text(esterno.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            Spacer(minLength: 0)
            if collegando == esterno {
                Text("Finish in your browser").carattere(12.5).foregroundStyle(Tema.inchiostro2)
                pulsante("Cancel") { collegamento?.cancel() }
            } else {
                Text(collegato ? (dettaglio ?? "Connected") : "Not connected").carattere(13).foregroundStyle(Tema.inchiostro2)
                pulsante(collegato ? "Disconnect" : "Connect") { cambia(esterno, collegato: collegato) }
                    .disabled(collegando != nil)
            }
        }
    }

    private func cambia(_ esterno: AccountEsterno, collegato: Bool) {
        avvisoCollega = nil
        if collegato {
            Task {
                do { try await app.servizi.account.scollega(esterno) } catch { withAnimation(Tema.breve) { avvisoCollega = error.localizedDescription } }
            }
            return
        }
        collegando = esterno
        collegamento = Task {
            do { try await app.servizi.account.collega(esterno) } catch { withAnimation(Tema.breve) { avvisoCollega = error.localizedDescription } }
            collegando = nil
        }
    }

    private func dato(_ titolo: String, _ valore: String) -> some View {
        HStack(spacing: 12) {
            Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            Spacer(minLength: 0)
            Text(valore).carattere(13).foregroundStyle(Tema.inchiostro2).textSelection(.enabled)
        }
    }

    /// Un pulsante quieto dentro una tessera: sul piano la pillola prende il colore del fondo.
    private func pulsante(_ titolo: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Text(titolo).carattere(12.5, .grassetto)
                .foregroundStyle(Tema.inchiostro)
                .padding(.horizontal, 16).frame(height: 32)
                .background(Tema.fondo, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
    }

    // MARK: Avanzate

    private var sezioneAvanzate: some View {
        Tessera(spazio: 10) {
            TitoloTessera("Advanced")
            VStack(alignment: .leading, spacing: 8) {
                Text("Server address").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                HStack(spacing: 8) {
                    Campo(titolo: Marchio.server, testo: $server, fondo: Tema.fondo, altezza: 34)
                    if server != Marchio.server {
                        pulsante("Reset") { server = Marchio.server }
                    }
                }
            }
        }
    }
}
