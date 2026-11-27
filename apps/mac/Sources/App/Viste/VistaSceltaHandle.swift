import SwiftUI

/// Il primo passo di chi entra con Google o con Discord: scegliere il proprio @nome. Il server ne dà uno provvisorio e
/// casuale, che non dice niente della persona; finché non ne sceglie uno vero l'app mostra solo questa pagina (si
/// può solo uscire). La scelta non conta fra i cambi del @nome.
struct VistaSceltaHandle: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var handle = ""
    @State private var esito: EsitoHandle?
    @State private var errore: String?
    @State private var attesa = false

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Text(Marchio.nome.lowercased())
                    .carattere(34, .extra, stretto: -0.04)
                    .foregroundStyle(Tema.inchiostro)
                    .padding(.bottom, 28)
                VStack(spacing: 6) {
                    Text("Choose your @name")
                        .carattere(20, .grassetto, stretto: -0.02)
                        .foregroundStyle(Tema.inchiostro)
                        .accessibilityAddTraits(.isHeader)
                    Text("It's how friends find you and how you appear in jams. You can change it later.")
                        .carattere(13)
                        .foregroundStyle(Tema.inchiostro2)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 22)
                VStack(spacing: 10) {
                    VStack(spacing: 6) {
                        Campo(titolo: "name", testo: $handle, prefisso: "@", altezza: 40, invio: scegli)
                        stato
                    }
                    if let errore { RigaAvviso(errore).padding(.horizontal, 14) }
                    PillolaLarga(titolo: "Continue", attesa: attesa, azione: scegli)
                        .padding(.top, 6)
                        .disabled(esito != .libero)
                        .opacity(esito == .libero || attesa ? 1 : 0.5)
                    PulsanteParole(titolo: "Sign out") { Task { await app.servizi.account.esci() } }
                        .padding(.top, 8)
                }
            }
            .frame(width: 320)
            .padding(.top, max(72, geo.size.height * 0.19))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Tema.fondo)
        .onChange(of: handle) { _, nuovo in
            // sempre minuscolo e senza spazi né chiocciola: lo si sistema mentre si scrive
            let pulito = nuovo.lowercased().filter { !$0.isWhitespace && $0 != "@" }
            if pulito != nuovo { handle = pulito }
            errore = nil
        }
        .task(id: handle) { await controlla() }
    }

    /// Sotto il campo: le regole finché è vuoto, poi se è libero o cosa non va.
    @ViewBuilder private var stato: some View {
        Group {
            if handle.isEmpty {
                Text(RegoleHandle.spiegazione).carattere(12).foregroundStyle(Tema.inchiostro2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                switch esito {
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

    private func controlla() async {
        esito = nil
        guard !handle.isEmpty else { return }
        // si aspetta che la scrittura si fermi
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        // il provvisorio dato dal server non vale come scelta: va scritto un nome proprio
        if handle == app.servizi.account.account?.handle {
            esito = .nonValido("Pick a name of your own")
            return
        }
        let risposta = await app.servizi.account.handleLibero(handle)
        guard !Task.isCancelled else { return }
        esito = risposta
    }

    private func scegli() {
        guard esito == .libero, !attesa else { return }
        attesa = true
        errore = nil
        Task {
            do { try await app.servizi.account.scegliHandle(handle) } catch {
                withAnimation(Tema.breve) { errore = error.localizedDescription }
            }
            attesa = false
        }
    }
}
