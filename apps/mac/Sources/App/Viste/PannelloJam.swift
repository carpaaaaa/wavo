import AppKit
import PlayerModels
import SwiftUI

/// La jam: ascoltare insieme, con una coda sola. Si apre dalla barra del lettore, su una lastra di vetro.
struct PannelloJam: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var codice = ""
    @State private var avviso: String?
    @State private var attesa = false
    @State private var copiato = false
    @State private var invita = false
    @State private var amici: [Persona] = []

    var body: some View {
        Lastra(raggio: 22) {
            Group {
                if let jam = app.servizi.jam.stato { dentro(jam) } else { fuori }
            }
            .padding(16)
            .frame(width: 340)
        }
        // negli scatti di prova il vetro non si vede: con `PROVA_OPACO` la lastra prende un fondo pieno
        .background {
            if Prova.valore("PROVA_OPACO") != nil { RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Tema.piano) }
        }
        .animation(Tema.molla, value: app.servizi.jam.stato)
    }

    // MARK: Fuori da una jam

    private var fuori: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Jam").carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                Text("The same music at the same time, with a queue you fill together.")
                    .carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            }
            PillolaLarga(titolo: "Start a jam", attesa: attesa) { fai { try await app.servizi.jam.apri() } }
            Rectangle().fill(Tema.filo).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                Text("Join with a code").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                HStack(spacing: 8) {
                    Campo(titolo: "Six characters", testo: $codice, fondo: Tema.filo, altezza: 34, invio: entra)
                    Button(action: entra) {
                        Text("Join").carattere(12.5, .grassetto)
                            .foregroundStyle(Tema.inchiostro)
                            .padding(.horizontal, 16).frame(height: 34)
                            .background(Tema.filo, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(Premuto())
                    .disabled(codice.count != 6)
                    .opacity(codice.count == 6 ? 1 : 0.5)
                }
                if let avviso { RigaAvviso(avviso) }
            }
        }
        .onChange(of: codice) { _, nuovo in
            // il codice è di sei lettere o cifre, maiuscole
            let pulito = String(nuovo.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(6))
            if pulito != nuovo { codice = pulito }
        }
    }

    // MARK: Dentro una jam

    private func dentro(_ jam: StatoJam) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // il codice, grande: si copia con un tocco
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(jam.sonoIlPadrone ? "Your jam" : "\(jam.padrone.nome)'s jam").carattere(13, .semi).foregroundStyle(Tema.inchiostro2)
                    Text(jam.codice).carattere(28, .extra, stretto: 0.08).monospacedDigit().foregroundStyle(Tema.inchiostro)
                        .textSelection(.enabled)
                        .accessibilityLabel("Code \(jam.codice.map(String.init).joined(separator: " "))")
                }
                Spacer(minLength: 0)
                PulsanteIcona(nome: copiato ? "checkmark" : "doc.on.doc", etichetta: copiato ? "Copied" : "Copy the code",
                              colore: copiato ? aspetto.accentoTesto(schema) : Tema.inchiostro2) { copia(jam.codice) }
            }
            persone(jam)
            if jam.sonoIlPadrone {
                VStack(spacing: 10) {
                    RigaInterruttore(titolo: "Guests can add songs", valore: Binding(get: { jam.ospitiAggiungono }, set: { nuovo in
                        Task { try? await app.servizi.jam.imposta(ospitiAggiungono: nuovo, ospitiControllano: jam.ospitiControllano) }
                    }))
                    RigaInterruttore(titolo: "Guests can control the music", valore: Binding(get: { jam.ospitiControllano }, set: { nuovo in
                        Task { try? await app.servizi.jam.imposta(ospitiAggiungono: jam.ospitiAggiungono, ospitiControllano: nuovo) }
                    }))
                }
            }
            Rectangle().fill(Tema.filo).frame(height: 1)
            if invita { inviti(jam) } else { coda(jam) }
            if let avviso { RigaAvviso(avviso) }
            HStack(alignment: .center, spacing: 8) {
                pulsante(invita ? "Back to queue" : "Invite friends") {
                    withAnimation(Tema.molla) { invita.toggle() }
                    if invita, amici.isEmpty { Task { amici = (try? await app.servizi.sociale.amici()) ?? [] } }
                }
                pulsante("Leave") {
                    invita = false
                    Task { await app.servizi.jam.esci() }
                }
                if jam.sonoIlPadrone, jam.persone.count > 1 {
                    Text("The jam goes on with the others").carattere(12).foregroundStyle(Tema.inchiostro2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 2)
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// Chi c'è: le foto in fila, e accanto al nome di chi ha aperto la jam una piccola corona.
    private func persone(_ jam: StatoJam) -> some View {
        let visibili = Array(jam.persone.prefix(6)), altri = jam.persone.count - visibili.count
        return HStack(alignment: .top, spacing: 6) {
            ForEach(visibili) { persona in
                let padrone = persona.id == jam.padrone.id
                VStack(spacing: 5) {
                    Avatar(url: persona.foto, nome: persona.nome, lato: 34, colore: Color(hex: persona.colore))
                    HStack(spacing: 2) {
                        if padrone { Icona("crown", misura: 8, peso: .semibold) }
                        Text(persona.amicizia == .io ? "You" : persona.nome).carattere(10.5, .semi).lineLimit(1)
                    }
                    .foregroundStyle(padrone ? Tema.inchiostro : Tema.inchiostro2)
                }
                .frame(width: 46)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(persona.nome + (padrone ? ", started the jam" : ""))
            }
            if altri > 0 {
                Text("+\(altri)").carattere(12, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro2)
                    .frame(width: 34, height: 34)
                    .background(Tema.filo, in: .circle)
            }
        }
    }

    /// La coda condivisa: righe semplici, con la foto piccola di chi ha messo il brano.
    private func coda(_ jam: StatoJam) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("In the queue").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Spacer()
                if let brano = app.lettore.corrente, jam.sonoIlPadrone || jam.ospitiAggiungono {
                    PulsanteIcona(nome: "plus", etichetta: "Add the song you're listening to", misura: 12, lato: 24) {
                        fai { try await app.servizi.jam.aggiungi([brano]) }
                    }
                }
            }
            if jam.coda.isEmpty {
                Text("Nothing yet. Add the first song.").carattere(12.5).foregroundStyle(Tema.inchiostro2)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(jam.coda) { voce in
                            HStack(spacing: 8) {
                                // angoli concentrici: la lastra ha raggio 22, la copertina sta a 16 dal bordo
                                RigaBranoBreve(brano: voce.brano, lato: 36, raggio: 6)
                                if voce.brano == jam.corrente { Barre(colore: aspetto.accentoTesto(schema)) }
                                if let chi = voce.aggiuntoDa {
                                    Avatar(url: chi.foto, nome: chi.nome, lato: 20, colore: Color(hex: chi.colore))
                                        .help("Added by \(chi.nome)")
                                        .accessibilityLabel("Added by \(chi.nome)")
                                }
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                // quattro righe e mezza: la quinta si affaccia e dice che la coda continua
                .frame(maxHeight: 190)
            }
        }
    }

    private func inviti(_ jam: StatoJam) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Invite friends").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(amici.filter { amico in !jam.persone.contains { $0.id == amico.id } }) { amico in
                        let invitato = jam.invitati.contains(amico.id)
                        HStack(spacing: 10) {
                            Avatar(url: amico.foto, nome: amico.nome, lato: 34, colore: Color(hex: amico.colore))
                            DueRighe(sopra: amico.nome, sotto: "@" + amico.handle).frame(maxWidth: .infinity, alignment: .leading)
                            Button { fai { try await app.servizi.jam.invita([amico.id]) } } label: {
                                Text(invitato ? "Invited" : "Invite").carattere(12, .grassetto)
                                    .foregroundStyle(invitato ? Tema.inchiostro2 : aspetto.sopraAccento)
                                    .padding(.horizontal, 12).frame(height: 28)
                                    .background(invitato ? Tema.filo : aspetto.accento, in: .capsule)
                                    .contentShape(.capsule)
                            }
                            .buttonStyle(Premuto())
                            .disabled(invitato)
                            .accessibilityLabel(invitato ? "\(amico.nome) has been invited" : "Invite \(amico.nome)")
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: 176)
        }
    }

    /// Un pulsante quieto sul vetro.
    private func pulsante(_ titolo: String, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Text(titolo).carattere(12.5, .grassetto)
                .foregroundStyle(Tema.inchiostro)
                .padding(.horizontal, 14).frame(height: 32)
                .background(Tema.filo, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
    }

    // MARK: Azioni

    private func entra() {
        guard codice.count == 6 else { return }
        fai { try await app.servizi.jam.entra(codice: codice) }
    }

    private func copia(_ codice: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(codice, forType: .string)
        withAnimation(Tema.breve) { copiato = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(Tema.breve) { copiato = false }
        }
    }

    private func fai(_ azione: @escaping @MainActor () async throws -> Void) {
        guard !attesa else { return }
        attesa = true
        avviso = nil
        Task {
            do { try await azione() } catch { withAnimation(Tema.breve) { avviso = error.localizedDescription } }
            attesa = false
        }
    }
}
