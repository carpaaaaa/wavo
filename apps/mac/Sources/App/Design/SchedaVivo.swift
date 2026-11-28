import PlayerModels
import SwiftUI

// Quello che rende vivo un profilo: lo stato scritto con l'emoji, la nota veloce sopra la foto e la scheda di cosa
// sta ascoltando una persona, con il tasto per ascoltare insieme. Tutto piatto e quieto, dentro la scheda: l'inchiostro
// segue il tema della scheda, mai l'accento dell'app.

extension EnvironmentValues {
    /// Vero dove la scheda è solo un'anteprima (il foglio per modificare il profilo): mostra lo stato e la nota come
    /// sono, ma senza la scheda dell'ascolto e senza i segni per scrivere.
    @Entry var anteprimaScheda = false
}

extension Profilo {
    /// Quanto più alto è il banner perché la nota ci stia sopra la foto su due righe.
    var altezzaNota: CGFloat { vivo.notaAttiva() == nil ? 0 : 16 }
}

// MARK: - Nota sopra la foto

/// Un fumetto: rettangolo con gli angoli tondi e una piccola coda in basso, al centro, che punta la foto. Un solo disegno,
/// così riempimento e filo non hanno cuciture.
struct FormaFumetto: Shape {
    var raggio: CGFloat = 14
    var coda: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let corpo = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - coda)
        var path = Path(roundedRect: corpo, cornerSize: CGSize(width: raggio, height: raggio), style: .continuous)
        let centro = rect.midX
        path.move(to: CGPoint(x: centro - coda, y: corpo.maxY - 0.5))
        path.addLine(to: CGPoint(x: centro, y: rect.maxY))
        path.addLine(to: CGPoint(x: centro + coda, y: corpo.maxY - 0.5))
        path.closeSubpath()
        return path
    }
}

/// Il fumetto con le parole della nota. Con `testo` vuoto è il segno per scriverne una (solo sul proprio profilo).
struct FumettoNota: View {
    let testo: String
    var larghezza: CGFloat = 200
    var righe = 2
    var segno = false
    /// Il colore del fumetto: il fondo dell'app sulla scheda, il piano rialzato sulle pagine.
    var fondo: Color = Tema.fondo

    var body: some View {
        Text(testo)
            .carattere(12.5, .semi)
            .foregroundStyle(segno ? Tema.inchiostro2 : Tema.inchiostro)
            .multilineTextAlignment(.center)
            .lineLimit(righe)
            .padding(.horizontal, 12)
            .padding(.top, 7).padding(.bottom, 7 + 6)
            .frame(maxWidth: larghezza)
            .fixedSize(horizontal: false, vertical: true)
            .background { FormaFumetto().fill(fondo) }
            .overlay { FormaFumetto().stroke(Tema.inchiostro.opacity(segno ? 0.3 : 0.14), style: StrokeStyle(lineWidth: 1, dash: segno ? [4, 3] : [])) }
    }
}

/// La nota sopra la foto del profilo. Sul proprio profilo è un tasto: si scrive o si cambia la nota in un riquadro.
struct NotaSullaFoto: View {
    let profilo: Profilo

    @Environment(AppModel.self) private var app
    @Environment(\.anteprimaScheda) private var anteprima
    @State private var apertaLaNota = false

    var body: some View {
        let nota = profilo.vivo.notaAttiva()
        let mia = profilo.amicizia == .io && !anteprima
        Group {
            if mia {
                Button { apertaLaNota = true } label: {
                    FumettoNota(testo: nota?.testo ?? "Add a note", segno: nota == nil)
                }
                .buttonStyle(Premuto())
                .accessibilityLabel(nota.map { "Your note: \($0.testo). Change it" } ?? "Add a note")
                .popover(isPresented: $apertaLaNota, arrowEdge: .bottom) {
                    NotaRapida(attuale: nota?.testo ?? "") { apertaLaNota = false }
                }
            } else if let nota {
                FumettoNota(testo: nota.testo)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Note from \(profilo.nome): \(nota.testo)")
            }
        }
        // la sovrapposizione riceve la misura della foto (88): il fumetto ha la sua, più larga, e sta al centro
        .frame(width: 280)
        // la coda sta a 3 punti dalla foto: il fumetto sale dal bordo alto della foto di quanto è alto lui
        .alignmentGuide(.top) { $0[.bottom] + 3 }
    }
}

/// Il riquadro per scrivere la nota veloce: 60 caratteri, dura 24 ore, la vedono gli amici. Si salva da solo.
struct NotaRapida: View {
    let attuale: String
    let chiudi: () -> Void

    @Environment(AppModel.self) private var app
    @State private var testo = ""
    @State private var attesa = false
    @State private var avviso: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your note").carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                Text("Friends see it above your photo for 24 hours.").carattere(12).foregroundStyle(Tema.inchiostro2)
            }
            Campo(titolo: "What are you listening to?", testo: $testo, altezza: 36, invio: salva)
            HStack(spacing: 10) {
                Text("\(testo.count) of \(NotaVeloce.massimo)").carattere(11.5).monospacedDigit()
                    .foregroundStyle(testo.count >= NotaVeloce.massimo ? Tema.inchiostro : Tema.inchiostro3)
                Spacer(minLength: 8)
                if !attuale.isEmpty { PulsanteParole(titolo: "Delete") { cambia(nil) } }
                Pillola(titolo: attesa ? "One moment" : "Share") { salva() }
                    .disabled(attesa || testo.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let avviso { RigaAvviso(avviso) }
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { testo = attuale }
        .onChange(of: testo) { _, nuovo in
            // una riga sola, al massimo 60 caratteri
            let pulito = String(nuovo.replacingOccurrences(of: "\n", with: " ").prefix(NotaVeloce.massimo))
            if pulito != nuovo { testo = pulito }
        }
    }

    private func salva() {
        let scritto = testo.trimmingCharacters(in: .whitespaces)
        if !scritto.isEmpty { cambia(scritto) }
    }

    private func cambia(_ nuova: String?) {
        guard !attesa else { return }
        attesa = true
        avviso = nil
        Task {
            do {
                try await app.servizi.sociale.imposta(nota: nuova)
                if let profilo = try? await app.servizi.sociale.profilo(handle: nil) { app.profilo = profilo }
                chiudi()
            } catch {
                avviso = error.localizedDescription
            }
            attesa = false
        }
    }
}

// MARK: - Stato scritto

/// Lo stato scritto sulla scheda: l'emoji e le parole in una pillola quieta sotto il nome.
struct StatoSullaScheda: View {
    let profilo: Profilo
    var larghezza: CGFloat = 270

    var body: some View {
        if let stato = profilo.vivo.statoAttivo() {
            HStack(spacing: 6) {
                if !stato.emoji.isEmpty { Text(stato.emoji).font(.system(size: 14)) }
                if !stato.testo.isEmpty {
                    Text(stato.testo).carattere(12.5, .medio).foregroundStyle(Tema.inchiostro)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Tema.inchiostro.opacity(0.08), in: .capsule)
            .frame(maxWidth: larghezza)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Status: \(stato.testo)")
        }
    }
}

/// Il nome con, accanto, l'emoji dello stato scritto (se c'è e non è scaduto).
struct NomeVivo: View {
    let nome: String
    let vivo: Vivo
    var misura: CGFloat = 13

    var body: some View {
        let stato = vivo.statoAttivo()
        HStack(spacing: 5) {
            Text(nome).carattere(misura, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
            if let emoji = stato?.emoji, !emoji.isEmpty {
                Text(emoji).font(.system(size: misura)).accessibilityLabel(stato?.testo ?? "Status")
            }
        }
    }
}

/// Due righe di un elenco: il nome con l'emoji dello stato e, sotto, quello che si passa (di solito @nome o il brano).
/// Con `statoSotto` la seconda riga è lo stato scritto, se c'è, e l'emoji non si ripete accanto al nome.
struct DueRigheVive: View {
    let nome: String
    let sotto: String
    let vivo: Vivo
    var misura: CGFloat = 13
    var statoSotto = false

    var body: some View {
        let scritto = statoSotto ? vivo.statoAttivo().map { ($0.emoji + " " + $0.testo).trimmingCharacters(in: .whitespaces) } : nil
        VStack(alignment: .leading, spacing: 1) {
            if scritto == nil {
                NomeVivo(nome: nome, vivo: vivo, misura: misura)
            } else {
                Text(nome).carattere(misura, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
            }
            Text(scritto ?? sotto).carattere(misura - 1, .medio).foregroundStyle(Tema.inchiostro2).lineLimit(1)
        }
    }
}

// MARK: - Cosa sta ascoltando

/// La scheda dell'ascolto sul profilo: copertina grande, titolo, artista, la barra che avanza da sola e, per un amico, un
/// tasto solo: «Listen with me», oppure «Join their jam» se ospita una stanza. Sul proprio profilo segue il lettore di
/// questo Mac e non ha tasti. Niente richieste: la barra si calcola da quello che l'amico ha detto e dall'ora.
struct SchedaAscolto: View {
    let profilo: Profilo
    let tinta: TintaProfilo

    @Environment(AppModel.self) private var app
    @Environment(\.anteprimaScheda) private var anteprima
    @Environment(\.effettiSpenti) private var spenti

    var body: some View {
        if !anteprima {
            if profilo.amicizia == .io {
                if profilo.vivo.condivide, let brano = app.lettore.corrente {
                    CartaAscolto(profilo: profilo, tinta: tinta, io: true, brano: brano, suona: app.lettore.suona)
                }
            } else if profilo.amicizia == .amico {
                if let ascolto = profilo.vivo.ascolto {
                    CartaAscolto(profilo: profilo, tinta: tinta, io: false, brano: ascolto.brano, suona: ascolto.suona)
                } else if let stanza = profilo.vivo.stanza {
                    // ospita una stanza ma non ascolta niente: la scheda è solo l'invito
                    SoloStanza(profilo: profilo, codice: stanza)
                }
            }
        }
    }
}

/// La scheda vera: etichetta, copertina, titolo, riga del testo, barra, tasto.
private struct CartaAscolto: View {
    let profilo: Profilo
    let tinta: TintaProfilo
    /// Vero sul proprio profilo: la posizione è quella del lettore, non quella detta al server.
    let io: Bool
    let brano: Track
    let suona: Bool

    @Environment(AppModel.self) private var app
    @Environment(\.effettiSpenti) private var spenti
    @State private var righe: [RigaATempo] = []

    private var ascolto: AscoltoVivo? { profilo.vivo.ascolto }

    var body: some View {
        VStack(spacing: 8) {
            // il tempo scorre a scatti di un secondo, solo se suona; in pausa la scheda sta ferma
            TimelineView(.animation(minimumInterval: 1, paused: !suona || spenti)) { tempo in
                scheda(adesso: tempo.date)
            }
            if !io { tasto }
        }
        .task(id: brano.key) { await leggiTesto() }
    }

    // MARK: Il quadro

    private func scheda(adesso: Date) -> some View {
        let durata = io ? app.lettore.durata : (ascolto?.durata ?? brano.duration ?? 0)
        let posizione = io ? app.lettore.posizioneOra(adesso) : (ascolto?.posizioneOra(adesso) ?? 0)
        let frazione = durata > 0 ? min(1, max(0, posizione / durata)) : 0
        let riga = rigaDelTesto(a: io ? app.lettore.posizioneTesto(adesso) : posizione)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Barre(attive: suona && !spenti, colore: tinta.nome)
                Text(io ? (suona ? "Listening now" : "Paused") : (ascolto?.etichetta(adesso) ?? "Listening now"))
                    .carattere(12, .semi).foregroundStyle(Tema.inchiostro2)
                Spacer(minLength: 0)
                // reagire a quello che suona (Design/Reazioni.swift), solo sul profilo di un amico
                if !io {
                    PulsanteReazione(amico: Persona(id: profilo.id, handle: profilo.handle, nome: profilo.nome, foto: profilo.foto),
                                     brano: brano, lato: 26, riservaPosto: false)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                // angoli concentrici: la scheda ha raggio 18 e la copertina sta a 10 dal bordo, quindi 8
                Copertina(url: brano.artwork, raggio: 8).frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: 3) {
                    Text(brano.title).carattere(14, .grassetto, stretto: -0.01).foregroundStyle(Tema.inchiostro)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(brano.artistLine).carattere(12.5).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                    Spacer(minLength: 0)
                    if let riga {
                        Text(riga).carattere(12, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 84, alignment: .topLeading)
            }
            VStack(spacing: 5) {
                Capsule().fill(Tema.inchiostro.opacity(0.14)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule().fill(Tema.inchiostro).frame(width: max(4, geo.size.width * frazione))
                                .animation(spenti || !suona ? nil : .linear(duration: 1), value: frazione)
                        }
                    }
                HStack {
                    Text(posizione.comeTempo)
                    Spacer()
                    Text(durata > 0 ? durata.comeTempo : "")
                }
                .carattere(11).monospacedDigit().foregroundStyle(Tema.inchiostro2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Progress")
            .accessibilityValue(durata > 0 ? "\(posizione.comeTempo) of \(durata.comeTempo)" : posizione.comeTempo)
        }
        .padding(10)
        .background(Tema.inchiostro.opacity(0.08), in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    // MARK: Il testo

    /// La riga del testo che si canta adesso, se si ha il testo a tempo. Sul proprio profilo è quello del lettore; per
    /// un amico si legge il testo del brano (con la cache del testo, una volta sola) senza chiedere niente a Wavo.
    private func rigaDelTesto(a tempo: Double) -> String? {
        guard suona else { return nil }
        let elenco = io ? app.lettore.righe : righe
        guard !elenco.isEmpty else { return nil }
        let posto = RigheTesto.indice(elenco, a: tempo)
        guard elenco.indices.contains(posto) else { return nil }
        let riga = elenco[posto]
        // una riga finita da un pezzo non resta lì
        guard tempo <= max(riga.fine, riga.inizio) + 4 else { return nil }
        let testo = riga.parole.map(\.testo).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return testo.isEmpty ? nil : testo
    }

    private func leggiTesto() async {
        righe = []
        guard !io, suona else { return }
        let esito = await app.nucleo.righe(per: brano, durata: brano.duration)
        guard !Task.isCancelled else { return }
        righe = esito.righe
    }

    // MARK: Il tasto

    private var tasto: some View {
        TastoAscolto(profilo: profilo, ascolto: ascolto, suona: suona)
    }
}

/// Solo l'invito alla stanza di un amico che non sta ascoltando niente.
private struct SoloStanza: View {
    let profilo: Profilo
    let codice: String

    var body: some View {
        TastoAscolto(profilo: profilo, ascolto: nil, suona: false)
    }
}

/// Il tasto sotto la scheda: «Listen with me» se suona, «Join their jam» se ospita una stanza. Dopo, dice com'è andata:
/// «Invited» finché l'altra persona non entra, mai che c'è già.
struct TastoAscolto: View {
    let profilo: Profilo
    let ascolto: AscoltoVivo?
    let suona: Bool

    @Environment(AppModel.self) private var app
    @State private var attesa = false
    @State private var avviso: String?

    private enum Voce { case ascolta, entra(String), dentro, invitato, insieme }

    private var voce: Voce? {
        let jam = app.servizi.jam.stato
        if let stanza = profilo.vivo.stanza {
            return jam?.codice == stanza ? .dentro : .entra(stanza)
        }
        guard ascolto != nil, suona else { return nil }
        if jam?.persone.contains(where: { $0.id == profilo.id }) == true { return .insieme }
        if jam?.invitati.contains(profilo.id) == true { return .invitato }
        return .ascolta
    }

    var body: some View {
        if let voce {
            VStack(spacing: 6) {
                Button(action: { azione(voce) }) {
                    HStack(spacing: 7) {
                        if let icona = icona(voce) { Icona(icona, misura: 12, peso: .semibold) }
                        Text(titolo(voce)).carattere(13, .grassetto)
                    }
                    .foregroundStyle(attivo(voce) ? Tema.fondo : Tema.inchiostro2)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(attivo(voce) ? Tema.inchiostro : Tema.inchiostro.opacity(0.08), in: .capsule)
                    .contentShape(.capsule)
                    .opacity(attesa ? 0.7 : 1)
                }
                .buttonStyle(Premuto())
                .disabled(!attivo(voce) || attesa)
                .accessibilityLabel(titolo(voce))
                if let avviso { RigaAvviso(avviso, centrato: true) }
            }
        }
    }

    private func attivo(_ voce: Voce) -> Bool {
        switch voce {
        case .ascolta, .entra: true
        default: false
        }
    }

    private func titolo(_ voce: Voce) -> String {
        if attesa { return "One moment" }
        switch voce {
        case .ascolta: return "Listen with me"
        case .entra: return "Join their jam"
        case .dentro: return "You're in their jam"
        case .invitato: return "Invited"
        case .insieme: return "Listening together"
        }
    }

    private func icona(_ voce: Voce) -> String? {
        switch voce {
        case .ascolta: "headphones"
        case .entra: "person.2"
        case .dentro, .insieme: "checkmark"
        case .invitato: nil
        }
    }

    private func azione(_ voce: Voce) {
        guard !attesa else { return }
        attesa = true
        avviso = nil
        let persona = Persona(id: profilo.id, handle: profilo.handle, nome: profilo.nome, foto: profilo.foto,
                              colore: profilo.accento ?? profilo.tinta, amicizia: profilo.amicizia)
        Task {
            do {
                switch voce {
                case .entra(let codice): try await app.servizi.jam.entra(codice: codice)
                case .ascolta:
                    guard let ascolto else { break }
                    try await app.servizi.jam.ascolta(con: persona, brano: ascolto.brano, posizione: ascolto.posizioneOra())
                default: break
                }
                // la jam si apre accanto: lì si vede chi c'è e a chi è partito l'invito
                withAnimation(Tema.molla) { app.pannello = .jam }
            } catch {
                withAnimation(Tema.breve) { avviso = error.localizedDescription }
            }
            attesa = false
        }
    }
}
