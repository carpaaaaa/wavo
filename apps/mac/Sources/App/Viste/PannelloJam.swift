#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PlayerModels
import SwiftUI

/// La jam: ascoltare insieme, con una coda sola. Si apre dalla barra del lettore, su una lastra.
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
    /// Titolo, riga e pubblica della stanza che si apre (o che si sta cambiando).
    @State private var annuncio = AnnuncioStanza()
    @State private var cambiaAnnuncio = false

    var body: some View {
        Lastra(raggio: 22, galleggia: true) {
            Group {
                if let jam = app.servizi.jam.stato { dentro(jam) } else { fuori }
            }
            .padding(16)
            .frame(width: 340)
        }
        .animation(Tema.molla, value: app.servizi.jam.stato)
        // solo nelle prove: `PROVA_CAMBIA_ANNUNCIO=1` apre subito il riquadro della matita, appena c'è la stanza
        .task(id: app.servizi.jam.stato?.codice) {
            guard Prova.valore("PROVA_CAMBIA_ANNUNCIO") != nil, let jam = app.servizi.jam.stato, jam.sonoIlPadrone else { return }
            annuncio = jam.annuncio
            cambiaAnnuncio = true
        }
    }

    // MARK: Fuori da una jam

    /// Vero se posso aprire stanze pubbliche: la stanza può avere un titolo e stare in «Rooms for you». Viene con
    /// qualsiasi sostegno, anche un caffè solo (`perks.rooms`); la membership serve solo per il profilo.
    private var membro: Bool { app.profilo?.stanzePubbliche ?? false }

    private var fuori: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Jam").carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                Text("The same music at the same time, with a queue you fill together.")
                    .carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
            }
            if membro {
                // come sulla tavola: titolo, una riga e se compare nei consigliati degli altri. Titolo e riga arrivano già
                // scritti, quelli dell'ultima stanza aperta su questo Mac (`UltimaStanza`), e si possono cambiare
                CampiAnnuncio(annuncio: $annuncio)
                PillolaLarga(titolo: annuncio.vuoto ? "Start a jam" : "Start room", attesa: attesa) {
                    let voluto = annuncio
                    let chi = app.servizi.account.account?.id
                    fai {
                        try await app.servizi.jam.apri(annuncio: voluto)
                        UltimaStanza.ricorda(voluto, account: chi)
                    }
                }
            } else {
                PillolaLarga(titolo: "Start a jam", attesa: attesa) { fai { try await app.servizi.jam.apri() } }
                Button { app.apriPaginaMembri(stanze: true) } label: {
                    HStack(spacing: 8) {
                        Text("Name your room and show it in Rooms for you. Any support unlocks it, even a single coffee.")
                            .carattere(12).foregroundStyle(Tema.inchiostro2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        CartellinoMembri(testo: CartellinoMembri.sostenitori)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(Premuto())
                .help("Public rooms come with any support, even a single coffee: opens Buy Me a Coffee")
            }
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
        .onAppear(perform: precompila)
        // il diritto può arrivare col pannello aperto (un caffè appena offerto): allora i campi compaiono già scritti
        .onChange(of: membro) { precompila() }
    }

    /// Titolo e riga dell'ultima stanza, se i campi sono vuoti e se posso usarli: senza il diritto alle stanze pubbliche
    /// i campi non ci sono e niente parte, come vuole il server. «Show in Rooms for you» resta spento: si sceglie ogni volta.
    private func precompila() {
        guard membro, annuncio.vuoto, let ultima = UltimaStanza.leggi(account: app.servizi.account.account?.id) else { return }
        annuncio = AnnuncioStanza(titolo: ultima.titolo, riga: ultima.riga, pubblica: false)
    }

    // MARK: Dentro una jam

    private func dentro(_ jam: StatoJam) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // il codice, grande: si copia con un tocco
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    let titolo = jam.annuncio.titolo.trimmingCharacters(in: .whitespaces)
                    Text(titolo.isEmpty ? (jam.sonoIlPadrone ? "Your jam" : "\(jam.padrone.nome)'s jam") : titolo)
                        .carattere(13, .semi).foregroundStyle(titolo.isEmpty ? Tema.inchiostro2 : Tema.inchiostro).lineLimit(1)
                    Text(jam.codice).carattere(28, .extra, stretto: 0.08).monospacedDigit().foregroundStyle(Tema.inchiostro)
                        .textSelection(.enabled)
                        .accessibilityLabel("Code \(jam.codice.map(String.init).joined(separator: " "))")
                }
                Spacer(minLength: 0)
                // chi ospita e ha il diritto alle stanze pubbliche può dare o cambiare titolo, riga e pubblica; chi ospita
                // senza (stanza ereditata, diritto perso) la vede solo se c'è qualcosa da togliere, e può solo togliere
                if jam.sonoIlPadrone, membro || haAnnuncio(jam) {
                    PulsanteIcona(nome: cambiaAnnuncio ? "xmark" : "pencil",
                                  etichetta: cambiaAnnuncio ? "Close" : (membro ? "Name the room" : "Room title and listing")) {
                        withAnimation(Tema.molla) {
                            cambiaAnnuncio.toggle()
                            if cambiaAnnuncio { annuncio = jam.annuncio }
                        }
                    }
                }
                PulsanteIcona(nome: copiato ? "checkmark" : "doc.on.doc", etichetta: copiato ? "Copied" : "Copy the code",
                              colore: copiato ? aspetto.accentoTesto(schema) : Tema.inchiostro2) { copia(jam.codice) }
            }
            if !jam.annuncio.riga.isEmpty, !cambiaAnnuncio {
                Text(jam.annuncio.riga).carattere(12.5).foregroundStyle(Tema.inchiostro2).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, -8)
            }
            if jam.annuncio.pubblica, !cambiaAnnuncio {
                HStack(spacing: 6) {
                    Icona("globe", misura: 11)
                    Text("Shown in Rooms for you").carattere(12, .semi)
                }
                .foregroundStyle(Tema.inchiostro2)
                .padding(.top, -8)
            }
            if cambiaAnnuncio, membro {
                VStack(alignment: .leading, spacing: 10) {
                    CampiAnnuncio(annuncio: $annuncio)
                    HStack {
                        Spacer(minLength: 0)
                        pulsante("Save") {
                            let voluto = annuncio
                            let chi = app.servizi.account.account?.id
                            fai {
                                try await app.servizi.jam.imposta(annuncio: voluto)
                                // un titolo nuovo diventa quello che la prossima stanza propone
                                if jam.sonoIlPadrone { UltimaStanza.ricorda(voluto, account: chi) }
                                withAnimation(Tema.molla) { cambiaAnnuncio = false }
                            }
                        }
                    }
                }
                .transition(.opacity)
            } else if cambiaAnnuncio {
                soloTogliere(jam).transition(.opacity)
            }
            persone(jam)
            if jam.sonoIlPadrone {
                VStack(spacing: 10) {
                    RigaInterruttore(titolo: "Guests can add songs", valore: Binding(get: { jam.ospitiAggiungono }, set: { nuovo in
                        Task { try? await app.servizi.jam.imposta(ospitiAggiungono: nuovo, ospitiControllano: jam.ospitiControllano) }
                    }))
                    // tutti entrano e ascoltano; i brani li mettono solo gli amici di chi ospita
                    RigaInterruttore(titolo: "Only friends add songs", sotto: "Anyone with the code can still join and listen",
                                     valore: Binding(get: { jam.soloAmiciAggiungono }, set: { nuovo in
                        Task { try? await app.servizi.jam.imposta(soloAmiciAggiungono: nuovo) }
                    }))
                    .disabled(!jam.ospitiAggiungono)
                    .opacity(jam.ospitiAggiungono ? 1 : 0.45)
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

    /// Vero se la stanza ha un titolo, una riga o sta in «Rooms for you»: qualcosa che chi ospita può togliere.
    private func haAnnuncio(_ jam: StatoJam) -> Bool {
        !jam.annuncio.titolo.trimmingCharacters(in: .whitespaces).isEmpty || !jam.annuncio.riga.isEmpty || jam.annuncio.pubblica
    }

    /// Per chi ospita senza il diritto alle stanze pubbliche una stanza col titolo o pubblica (l'ha ereditata, o ha perso
    /// il diritto): si può solo togliere, che il server permette sempre. «Show in Rooms for you» si spegne e basta (il
    /// titolo resta); «Clear» toglie titolo, riga e consigliati insieme.
    private func soloTogliere(_ jam: StatoJam) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if jam.annuncio.pubblica {
                RigaInterruttore(titolo: "Show in Rooms for you", sotto: "Only supporters can turn it back on",
                                 valore: Binding(get: { jam.annuncio.pubblica }, set: { acceso in
                                     guard !acceso else { return }
                                     var voluto = jam.annuncio
                                     voluto.pubblica = false
                                     fai { try await app.servizi.jam.imposta(annuncio: voluto) }
                                 }))
            }
            if !jam.annuncio.titolo.trimmingCharacters(in: .whitespaces).isEmpty || !jam.annuncio.riga.isEmpty {
                HStack(spacing: 8) {
                    Text("Title and line").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    Spacer(minLength: 0)
                    pulsante("Clear") {
                        fai {
                            try await app.servizi.jam.imposta(annuncio: AnnuncioStanza())
                            withAnimation(Tema.molla) { cambiaAnnuncio = false }
                        }
                    }
                }
            }
            Button { app.apriPaginaMembri(stanze: true) } label: {
                HStack(spacing: 8) {
                    Text("A new title or listing comes with any support").carattere(12).foregroundStyle(Tema.inchiostro2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    CartellinoMembri(testo: CartellinoMembri.sostenitori)
                }
                .contentShape(.rect)
            }
            .buttonStyle(Premuto())
            .help("Public rooms come with any support, even a single coffee: opens Buy Me a Coffee")
        }
        // senza più niente da togliere il riquadro si chiude da solo
        .onChange(of: haAnnuncio(jam)) { _, ancora in
            if !ancora { withAnimation(Tema.molla) { cambiaAnnuncio = false } }
        }
    }

    /// Chi c'è: le foto in fila, ognuna con la decorazione e il tema del suo anello come sul profilo (a chi ne ha il
    /// diritto: lo decide il server), e accanto al nome di chi ha aperto la jam una piccola corona. Con le decorazioni
    /// la fila prende un po' d'aria sopra e fra foto e nome: le figure escono dal tondo.
    private func persone(_ jam: StatoJam) -> some View {
        // sei in fila se ci stanno tutte; se no cinque e il «+N»
        let visibili = Array(jam.persone.prefix(jam.persone.count > 6 ? 5 : 6)), altri = jam.persone.count - visibili.count
        let decorate = visibili.contains { $0.anello != nil }
        return HStack(alignment: .top, spacing: 4) {
            ForEach(visibili) { persona in
                let padrone = persona.id == jam.padrone.id
                VStack(spacing: decorate ? 9 : 5) {
                    FotoPersona(persona: persona, lato: 34)
                    HStack(spacing: 2) {
                        if padrone { Icona("crown", misura: 8, peso: .semibold) }
                        Text(persona.amicizia == .io ? "You" : persona.nome).carattere(10.5, .semi).lineLimit(1)
                    }
                    .foregroundStyle(padrone ? Tema.inchiostro : Tema.inchiostro2)
                }
                // sei colonne da 48 con 4 di spazio riempiono i 308 punti della lastra
                .frame(width: 48)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(persona.nome + (padrone ? ", started the jam" : ""))
            }
            if altri > 0 {
                Text("+\(altri)").carattere(12, .semi).monospacedDigit().foregroundStyle(Tema.inchiostro2)
                    .frame(width: 34, height: 34)
                    .background(Tema.filo, in: .circle)
            }
        }
        .padding(.top, decorate ? 6 : 0)
    }

    /// Se posso comandare la musica della stanza: chi ospita sempre, gli altri se chi ospita lo permette.
    private func comando(_ jam: StatoJam) -> Bool { jam.sonoIlPadrone || jam.ospitiControllano }

    /// La coda condivisa: righe semplici, con la foto piccola di chi ha messo il brano.
    private func coda(_ jam: StatoJam) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("In the queue").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Spacer()
                if let brano = app.lettore.corrente, jam.possoAggiungere {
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
                                if voce.automatico {
                                    // finita la coda la stanza continua da sola: al posto della foto, il segno di Wavo
                                    SegnoWavo(lato: 20).help("Added by Autoplay").accessibilityLabel("Added by Autoplay")
                                } else if let chi = voce.aggiuntoDa {
                                    // la stessa foto della fila sopra, piccola: decorazione e tema in proporzione, ma
                                    // ferma (la coda arriva a 200 righe: un tema che gira per riga costerebbe troppo;
                                    // fermo il Neon è tutto acceso, i temi al loro angolo di partenza)
                                    FotoPersona(persona: chi, lato: 20)
                                        .environment(\.effettiSpenti, true)
                                        .padding(.horizontal, chi.anello == nil ? 0 : 4)
                                        .help("Added by \(chi.nome)")
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel("Added by \(chi.nome)")
                                }
                            }
                            .contentShape(.rect)
                            // un clic fa suonare quel brano per tutti, a chi può comandare; col destro anche togliere
                            // (non quello che suona già: lo farebbe ripartire da capo per tutti)
                            .onTapGesture { if comando(jam), voce.brano != jam.corrente { app.lettore.salta(a: voce.brano) } }
                            .contextMenu {
                                if comando(jam), voce.brano != jam.corrente { Button("Play now") { app.lettore.salta(a: voce.brano) } }
                                // le regole della stanza: chi non comanda toglie solo i suoi, e non quello che suona
                                if comando(jam) || (voce.aggiuntoDa?.amicizia == .io && voce.brano != jam.corrente) {
                                    Button("Remove from queue") { fai { try await app.servizi.jam.togli(voce: voce.id) } }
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

    /// Un pulsante quieto sulla lastra.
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

    fileprivate func fai(_ azione: @escaping @MainActor () async throws -> Void) {
        guard !attesa else { return }
        attesa = true
        avviso = nil
        Task {
            do { try await azione() } catch { withAnimation(Tema.breve) { avviso = error.localizedDescription } }
            attesa = false
        }
    }
}

/// Titolo, riga e «Show in Rooms for you» di una stanza, come sulla tavola. Solo per chi ha il diritto alle stanze
/// pubbliche (qualsiasi sostegno). Senza titolo l'interruttore non si accende: nei consigliati una stanza si riconosce
/// dal titolo.
struct CampiAnnuncio: View {
    @Binding var annuncio: AnnuncioStanza

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Title").carattere(12, .semi).foregroundStyle(Tema.inchiostro2)
            Campo(titolo: "Late night synths", testo: $annuncio.titolo, fondo: Tema.filo, altezza: 34)
            Text("A line about it").carattere(12, .semi).foregroundStyle(Tema.inchiostro2).padding(.top, 2)
            Campo(titolo: "Optional", testo: $annuncio.riga, fondo: Tema.filo, altezza: 34)
            RigaInterruttore(titolo: "Show in Rooms for you", sotto: "Anyone can join. People into similar music see it first",
                             valore: Binding(get: { annuncio.pubblica && !senzaTitolo },
                                             set: { annuncio.pubblica = $0 && !senzaTitolo }))
                .disabled(senzaTitolo)
                .opacity(senzaTitolo ? 0.55 : 1)
                .padding(.top, 4)
        }
        // al massimo 40 e 80 code point, come li conta il server (un'emoji composta ne vale più di uno)
        .onChange(of: annuncio.titolo) { _, nuovo in
            let pulito = AnnuncioStanza.taglia(nuovo.replacingOccurrences(of: "\n", with: " "), AnnuncioStanza.massimoTitolo)
            if pulito != nuovo { annuncio.titolo = pulito }
            if senzaTitolo { annuncio.pubblica = false }
        }
        .onChange(of: annuncio.riga) { _, nuova in
            let pulita = AnnuncioStanza.taglia(nuova.replacingOccurrences(of: "\n", with: " "), AnnuncioStanza.massimoRiga)
            if pulita != nuova { annuncio.riga = pulita }
        }
    }

    private var senzaTitolo: Bool { annuncio.titolo.trimmingCharacters(in: .whitespaces).isEmpty }
}
