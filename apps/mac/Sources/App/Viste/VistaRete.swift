import PlayerModels
import SwiftUI

// Chi segue chi: i numeri sulla scheda del profilo, il pulsante «Follow», le liste di chi segue e di chi è seguito, e
// nella pagina Amici la tessera con le novità e le scelte su chi può seguirmi e reagire.

extension Date {
    /// «now», «9 min ago», «6 h ago», «2 d ago», poi il giorno.
    var comeFa: String {
        let secondi = Int(Date().timeIntervalSince(self))
        if secondi < 45 { return "now" }
        if secondi < 3600 { return "\(max(1, secondi / 60)) min ago" }
        if secondi < 86_400 { return "\(secondi / 3600) h ago" }
        if secondi < 7 * 86_400 { return "\(secondi / 86_400) d ago" }
        return formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_US")))
    }
}

// MARK: - Sulla scheda del profilo

/// Chi apre la lista di chi segue o è seguito: la pagina del profilo (`elenchiRete`), non la scheda. La scheda può avere
/// il tema opposto a quello dell'app, e una finestra aperta da lei lo erediterebbe. Nell'anteprima del foglio del profilo
/// non c'è nessuno e i numeri non aprono niente.
private struct ApriElencoReteChiave: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: (ElencoRete) -> Void = { _ in }
}

extension EnvironmentValues {
    var apriElencoRete: (ElencoRete) -> Void {
        get { self[ApriElencoReteChiave.self] }
        set { self[ApriElencoReteChiave.self] = newValue }
    }
}

private struct ElenchiRete: ViewModifier {
    let profilo: Profilo

    @Environment(AppModel.self) private var app
    @State private var elenco: ElencoRete?

    func body(content: Content) -> some View {
        content
            .environment(\.apriElencoRete) { elenco = $0 }
            .sheet(item: $elenco) { elenco in
                FoglioSeguaci(handle: profilo.handle, nome: profilo.nome, elenco: elenco, mio: profilo.amicizia == .io)
                    .environment(app)
                    .environment(app.aspetto)
            }
    }
}

extension View {
    /// Fa aprire le liste di chi segue e di chi è seguito alla pagina di questo profilo.
    func elenchiRete(profilo: Profilo) -> some View { modifier(ElenchiRete(profilo: profilo)) }
}

/// «318 followers · 64 following» sotto il nome: ogni numero apre la sua lista. Niente se la persona li nasconde.
struct RigaSeguaci: View {
    let profilo: Profilo

    @Environment(AppModel.self) private var app
    @Environment(\.apriElencoRete) private var apri

    var body: some View {
        let rete = app.servizi.rete
        if rete.disponibile, let numeri = rete.rete(di: profilo.handle), numeri.seguaci != nil || numeri.seguiti != nil {
            HStack(spacing: 16) {
                if let seguaci = numeri.seguaci { voce(seguaci, seguaci == 1 ? "follower" : "followers", .seguaci) }
                if let seguiti = numeri.seguiti { voce(seguiti, "following", .seguiti) }
            }
        }
    }

    private func voce(_ numero: Int, _ etichetta: String, _ quale: ElencoRete) -> some View {
        Button { apri(quale) } label: {
            HStack(spacing: 4) {
                Text(VistaRaccolta.numero(numero) ?? "0").carattere(13, .grassetto).monospacedDigit().foregroundStyle(Tema.inchiostro)
                Text(etichetta).carattere(12.5).foregroundStyle(Tema.inchiostro2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel("\(numero) \(etichetta)")
        .accessibilityHint("Shows the list")
    }
}

/// «Follow» o «Following» sulla pagina di un'altra persona. Per chi ha chiuso i follower, e per se stessi, non c'è.
struct PulsanteSegui: View {
    let profilo: Profilo
    /// Cosa fare se il server rifiuta: la pagina lo scrive sotto i pulsanti.
    var errore: (String) -> Void = { _ in }

    @Environment(AppModel.self) private var app

    var body: some View {
        let rete = app.servizi.rete
        if rete.disponibile, profilo.amicizia != .io, let numeri = rete.rete(di: profilo.handle) {
            if numeri.seguo {
                MenuPillola(titolo: "Following", icona: "checkmark") {
                    Button("Unfollow") { cambia(segui: false) }
                }
            } else if numeri.puoSeguire {
                PillolaScheda(titolo: "Follow") { cambia(segui: true) }
                    .accessibilityLabel("Follow \(profilo.nome)")
            }
        }
    }

    private func cambia(segui: Bool) {
        let rete = app.servizi.rete
        Task {
            do {
                if segui { try await rete.segui(profilo.handle) } else { try await rete.smettiDiSeguire(profilo.handle) }
            } catch {
                errore(error.localizedDescription)
            }
        }
    }
}

// MARK: - Le liste

/// Chi segue una persona, o chi lei segue: foto, nome, e un tasto per seguire o smettere. Nel mio elenco di follower
/// col tasto destro si toglie qualcuno.
struct FoglioSeguaci: View {
    let handle: String
    let nome: String
    let elenco: ElencoRete
    let mio: Bool

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var chiudi
    @State private var voci: [PersonaRete] = []
    @State private var dopo: String?
    @State private var finito = false
    @State private var errore: String?
    @State private var inCorso = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(elenco.titolo).carattere(17, .grassetto, stretto: -0.01).foregroundStyle(Tema.inchiostro)
                    Text(mio ? "Your account" : nome).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                }
                Spacer()
                PulsanteIcona(nome: "xmark", etichetta: "Close", misura: 11, lato: 30) { chiudi() }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            Rectangle().fill(Tema.filo).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(voci) { voce in
                        riga(voce)
                            .contextMenu {
                                if mio, elenco == .seguaci, voce.persona.amicizia != .io {
                                    Button("Remove follower", role: .destructive) { togli(voce) }
                                }
                            }
                    }
                    if dopo != nil {
                        // l'ultima riga visibile chiede le altre
                        Color.clear.frame(height: 1).onAppear { Task { await carica() } }
                    }
                    if finito, voci.isEmpty {
                        Text(vuoto).carattere(13).foregroundStyle(Tema.inchiostro2).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                    if let errore { RigaAvviso(errore, centrato: true).padding(.top, 20) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .scrollIndicators(.never)
        }
        .frame(width: 420, height: 540)
        .background(Tema.fondo)
        .task { await carica() }
    }

    private var vuoto: String {
        switch (elenco, mio) {
        case (.seguaci, true): "No one follows you yet.\nPeople who follow you show up here."
        case (.seguaci, false): "No followers yet."
        case (.seguiti, true): "You don't follow anyone yet.\nFollow people from their profile."
        case (.seguiti, false): "Not following anyone yet."
        }
    }

    private func riga(_ voce: PersonaRete) -> some View {
        HStack(spacing: 12) {
            Button {
                chiudi()
                app.vai(.persona(voce.persona.handle))
            } label: {
                HStack(spacing: 12) {
                    Avatar(url: voce.persona.foto, nome: voce.persona.nome, lato: 40, colore: Color(hex: voce.persona.colore))
                    DueRighe(sopra: voce.persona.nome, sotto: "@" + voce.persona.handle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(voce.persona.nome), @\(voce.persona.handle)")
            if voce.persona.amicizia != .io { PillolaSeguaci(voce: voce) { segui in cambia(voce, segui: segui) } }
        }
        .padding(.horizontal, 8)
        .frame(height: 56)
    }

    private func carica() async {
        guard !inCorso, !finito else { return }
        inCorso = true
        defer { inCorso = false }
        do {
            let pagina = try await app.servizi.rete.persone(elenco, di: handle, dopo: dopo)
            voci += pagina.voci.filter { nuova in !voci.contains { $0.id == nuova.id } }
            dopo = pagina.dopo
            if pagina.dopo == nil { finito = true }
            errore = nil
        } catch {
            errore = error.localizedDescription
            dopo = nil
            finito = true
        }
    }

    private func cambia(_ voce: PersonaRete, segui: Bool) {
        let rete = app.servizi.rete
        guard let posto = voci.firstIndex(where: { $0.id == voce.id }) else { return }
        Task {
            do {
                if segui { try await rete.segui(voce.persona.handle) } else { try await rete.smettiDiSeguire(voce.persona.handle) }
                withAnimation(Tema.breve) { voci[posto].seguo = segui }
                errore = nil
            } catch {
                errore = error.localizedDescription
            }
        }
    }

    private func togli(_ voce: PersonaRete) {
        Task {
            do {
                try await app.servizi.rete.togliSeguace(voce.persona.id)
                withAnimation(Tema.molla) { voci.removeAll { $0.id == voce.id } }
                finito = dopo == nil
            } catch {
                errore = error.localizedDescription
            }
        }
    }
}

/// Il tasto piccolo di una riga: pieno d'inchiostro per seguire, quieto per chi già si segue. Alto 30, come i tasti
/// tondi delle altre righe.
private struct PillolaSeguaci: View {
    let voce: PersonaRete
    let cambia: (Bool) -> Void

    var body: some View {
        Button { cambia(!voce.seguo) } label: {
            Text(voce.seguo ? "Following" : "Follow")
                .carattere(12, .grassetto)
                .foregroundStyle(voce.seguo ? Tema.inchiostro : Tema.fondo)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(voce.seguo ? Tema.inchiostro.opacity(0.08) : Tema.inchiostro, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(voce.seguo ? "Unfollow \(voce.persona.nome)" : "Follow \(voce.persona.nome)")
    }
}

// MARK: - Nella pagina Amici

/// Le due tessere della colonna a destra della pagina Amici: chi mi segue con le novità, e le scelte su chi può
/// seguirmi e reagire a quello che ascolto. Non compaiono se il server non conosce queste funzioni.
struct TesseraRete: View {
    @Environment(AppModel.self) private var app
    @State private var elenco: ElencoRete?
    @State private var scelte = ImpostazioniRete()
    @State private var lette = false
    /// Se condivido quello che ascolto (l'interruttore accanto, nella pagina Amici): senza, non c'è una sessione da seguire.
    var condivido = true

    var body: some View {
        let rete = app.servizi.rete
        Group {
            if rete.disponibile {
                VStack(spacing: 14) {
                    seguaci(rete)
                    riservatezza
                }
                .task {
                    if let nuove = try? await rete.impostazioni() { scelte = nuove }
                }
                .onDisappear { Task { await rete.segnaLette() } }
            }
        }
    }

    private var handle: String { app.servizi.account.account?.handle ?? app.profilo?.handle ?? "" }

    private func seguaci(_ rete: any ServizioRete) -> some View {
        let numeri = rete.rete(di: handle)
        return Tessera(spazio: 12) {
            TitoloTessera("Followers")
            HStack(spacing: 8) {
                numero(numeri?.seguaci, "Followers", .seguaci)
                numero(numeri?.seguiti, "Following", .seguiti)
            }
            if !rete.novita.isEmpty {
                Rectangle().fill(Tema.filo).frame(height: 1)
                Text("Updates").carattere(12, .semi).foregroundStyle(Tema.inchiostro2)
                VStack(spacing: 10) {
                    ForEach(rete.novita.prefix(5)) { novita in RigaNovita(novita: novita) }
                }
            }
        }
        .sheet(item: $elenco) { elenco in
            FoglioSeguaci(handle: handle, nome: app.profilo?.nome ?? "", elenco: elenco, mio: true)
                .environment(app)
                .environment(app.aspetto)
        }
    }

    private func numero(_ valore: Int?, _ titolo: String, _ quale: ElencoRete) -> some View {
        Button { elenco = quale } label: {
            VStack(spacing: 1) {
                Text(valore.flatMap { VistaRaccolta.numero($0) } ?? "0").carattere(19, .extra, stretto: -0.02).monospacedDigit().foregroundStyle(Tema.inchiostro)
                Text(titolo).carattere(12).foregroundStyle(Tema.inchiostro2)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            // la tessera ha raggio 18 e 18 di margine: qui dentro 12, concentrico a una distanza di 6 dal bordo di una riga alta
            .background(Tema.fondo, in: .rect(cornerRadius: 12, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel("\(valore ?? 0) \(titolo.lowercased())")
        .accessibilityHint("Shows the list")
    }

    private var riservatezza: some View {
        Tessera(spazio: 12) {
            TitoloTessera("Who can")
            RigaScelta(titolo: "Follow me", valore: Binding(get: { scelte.chiMiSegue }, set: { scelte.chiMiSegue = $0; salva() }),
                       voci: [(.tutti, "Everyone"), (.nessuno, "Nobody")])
            RigaInterruttore(titolo: "See my follower numbers", sotto: "Off hides the numbers and the lists from everyone else",
                             valore: Binding(get: { scelte.mostraNumeri }, set: { scelte.mostraNumeri = $0; salva() }))
            RigaScelta(titolo: "React to my songs", valore: Binding(get: { scelte.chiReagisce }, set: { scelte.chiReagisce = $0; salva() }),
                       voci: [(.amici, "Friends"), (.amiciESeguaci, "Friends and followers"), (.nessuno, "Nobody")])
            // seguire la mia sessione: chi lo fa compare fra chi mi sta ascoltando, accanto al brano in corso
            RigaScelta(titolo: "Listen along with me", valore: Binding(get: { scelte.chiAscolta }, set: { scelte.chiAscolta = $0; salva() }),
                       voci: [(.tutti, "Everyone"), (.amiciESeguaci, "Friends and followers"), (.amici, "Friends"), (.nessuno, "Nobody")])
                .disabled(!condivido)
                .opacity(condivido ? 1 : 0.5)
            if !condivido {
                Text("Turn on Share what I listen to first").carattere(12).foregroundStyle(Tema.inchiostro2)
            }
        }
    }

    private func salva() {
        let nuove = scelte
        Task { try? await app.servizi.rete.salva(nuove) }
    }
}

/// Un titolo a sinistra e, a destra, la scelta attuale in una pillola che apre il menu.
private struct RigaScelta<Valore: Hashable>: View {
    let titolo: String
    @Binding var valore: Valore
    let voci: [(Valore, String)]

    var body: some View {
        HStack(spacing: 10) {
            Text(titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            Spacer(minLength: 0)
            Menu {
                ForEach(Array(voci.enumerated()), id: \.offset) { _, voce in
                    Button { valore = voce.0 } label: {
                        if valore == voce.0 { Label(voce.1, systemImage: "checkmark") } else { Text(voce.1) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(voci.first { $0.0 == valore }?.1 ?? "").carattere(12.5, .semi).foregroundStyle(Tema.inchiostro)
                    Icona("chevron.down", misura: 8.5, peso: .bold).foregroundStyle(Tema.inchiostro3)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Tema.fondo, in: .capsule)
                .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// Una novità: la persona, la frase, i segni dati (per le reazioni) e quando.
struct RigaNovita: View {
    let novita: Novita

    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if let handle = novita.persona?.handle { app.vai(.persona(handle)) }
            } label: {
                Avatar(url: novita.persona?.foto, nome: novita.persona?.nome ?? "?", lato: 32, colore: Color(hex: novita.persona?.colore ?? app.aspetto.accentoHex))
            }
            .buttonStyle(.plain)
            .disabled(novita.persona == nil)
            VStack(alignment: .leading, spacing: 5) {
                Text(novita.testo)
                    .carattere(12.5, novita.letta ? .medio : .semi)
                    .foregroundStyle(novita.letta ? Tema.inchiostro2 : Tema.inchiostro)
                    .fixedSize(horizontal: false, vertical: true)
                if !novita.segni.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(novita.segni) { segno in ChipReazione(reazione: segno, quante: nil) }
                    }
                }
                Text(novita.quando.comeFa).carattere(11.5).foregroundStyle(Tema.inchiostro3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(novita.testo), \(novita.quando.comeFa)" + (novita.letta ? "" : ", new"))
    }
}

/// Quante novità sociali sono ancora da leggere, sull'icona degli amici nella fila a sinistra. Sparisce quando si è
/// sulla pagina Amici (lì le novità si vedono) e non c'è se il server non conosce queste funzioni.
struct BadgeNovita: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto

    var body: some View {
        let rete = app.servizi.rete
        let quante = rete.disponibile && app.pagina != .amici ? rete.novitaDaLeggere : 0
        if quante > 0 {
            Text(quante > 9 ? "9+" : "\(quante)")
                .carattere(10, .grassetto)
                .foregroundStyle(aspetto.sopraAccento)
                .padding(.horizontal, 4)
                .frame(minWidth: 16, minHeight: 16)
                .background(aspetto.accento, in: .capsule)
                .offset(x: -1, y: 1)
                .allowsHitTesting(false)
                .accessibilityLabel("\(quante) new")
        }
    }
}
