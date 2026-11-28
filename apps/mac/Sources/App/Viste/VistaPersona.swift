import SwiftUI

/// Il profilo di un'altra persona: la stessa pagina del mio, con l'amicizia e l'invito alla jam al posto di «Modifica».
struct VistaPersona: View {
    let handle: String

    @Environment(AppModel.self) private var app
    @State private var profilo: Profilo?
    @State private var avviso: String?
    @State private var invitato = false

    var body: some View {
        Group {
            if let profilo {
                PaginaProfilo(profilo: profilo) {
                    if profilo.amicizia == .io {
                        PillolaScheda(titolo: "Edit profile", piena: true) { app.foglio = .modificaProfilo }
                    } else {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                amicizia(profilo)
                                PulsanteSegui(profilo: profilo) { avviso = $0 }
                                if app.servizi.jam.stato != nil {
                                    PillolaScheda(titolo: invitato ? "Invited" : "Invite to jam") { invita(profilo) }
                                        .disabled(invitato)
                                }
                            }
                            if let avviso { RigaAvviso(avviso, centrato: true) }
                        }
                    }
                }
            } else if let avviso {
                VStack(spacing: 6) {
                    Text("@" + handle).carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
                    Text(avviso).carattere(13).foregroundStyle(Tema.inchiostro2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Color.clear
            }
        }
        .task { await carica() }
        // il controllo periodico già in corso porta l'ascolto aggiornato degli amici: il profilo aperto lo segue
        .onChange(of: app.amici) { _, nuovi in profilo?.aggiorna(da: nuovi) }
    }

    /// Il pulsante dell'amicizia: cambia con quello che siamo l'uno per l'altro.
    @ViewBuilder private func amicizia(_ profilo: Profilo) -> some View {
        switch profilo.amicizia {
        case .nessuno:
            PillolaScheda(titolo: "Add friend", piena: true) { fai { try await app.servizi.sociale.chiediAmicizia(handle: profilo.handle) } }
        case .richiestaRicevuta:
            PillolaScheda(titolo: "Accept", piena: true) { fai { try await app.servizi.sociale.rispondi(richiesta: profilo.id, accetta: true) } }
        case .richiestaInviata:
            MenuPillola(titolo: "Request sent") {
                Button("Cancel request") { fai { try await app.servizi.sociale.annulla(richiesta: profilo.id) } }
            }
        case .amico:
            MenuPillola(titolo: "Friends", icona: "checkmark") {
                Button("Remove friend", role: .destructive) { fai { try await app.servizi.sociale.rimuoviAmico(profilo.id) } }
            }
        case .io:
            EmptyView()
        }
    }

    private func carica() async {
        do {
            profilo = try await app.servizi.sociale.profilo(handle: handle)
        } catch {
            avviso = error.localizedDescription
        }
    }

    /// Fa una cosa sul servizio e rilegge il profilo, così il pulsante dice subito com'è andata.
    private func fai(_ azione: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await azione()
                avviso = nil
            } catch {
                avviso = error.localizedDescription
            }
            if let nuovo = try? await app.servizi.sociale.profilo(handle: handle) {
                withAnimation(Tema.breve) { profilo = nuovo }
            }
        }
    }

    private func invita(_ profilo: Profilo) {
        Task {
            do {
                try await app.servizi.jam.invita([profilo.id])
                withAnimation(Tema.breve) { invitato = true }
            } catch {
                avviso = error.localizedDescription
            }
        }
    }
}

/// Una pillola quieta che apre un piccolo menu. Il velo d'inchiostro va bene sia sul fondo sia sulla scheda colorata.
struct MenuPillola<Voci: View>: View {
    let titolo: String
    var icona: String?
    /// Una larghezza fissa, quando più menu stanno in colonna e devono essere uguali.
    var largo: CGFloat?
    @ViewBuilder var voci: Voci

    var body: some View {
        Menu {
            voci
        } label: {
            HStack(spacing: 6) {
                if let icona { Icona(icona, misura: 10.5, peso: .bold) }
                Text(titolo).carattere(12.5, .grassetto)
                if largo != nil { Spacer(minLength: 0) }
                Icona("chevron.down", misura: 8.5, peso: .bold).foregroundStyle(Tema.inchiostro3)
            }
            .foregroundStyle(Tema.inchiostro)
            .padding(.horizontal, 16)
            .frame(width: largo, height: 32)
            .background(Tema.inchiostro.opacity(0.08), in: .capsule)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(titolo)
    }
}
