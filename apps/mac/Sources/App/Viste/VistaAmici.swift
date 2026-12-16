import PlayerModels
import SwiftUI

/// Gli amici: chi sta ascoltando adesso, tutti gli altri, le richieste da sbrigare e il campo per aggiungerne.
struct VistaAmici: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    @State private var inAscolto: [AmicoInAscolto] = []
    @State private var amici: [Persona] = []
    @State private var richieste: [RichiestaAmicizia] = []
    @State private var riservatezza = Riservatezza()
    @State private var nome = ""
    /// Com'è andata l'ultima richiesta mandata dal campo: una frase, e se è andata bene.
    @State private var esito: (testo: String, bene: Bool)?

    var body: some View {
        ScrollView {
            Colonne(spazio: 22) {
                VStack(alignment: .leading, spacing: 26) {
                    StrisciaNote(amici: amici).zIndex(1)
                    if !inAscolto.isEmpty { ascolto }
                    tutti
                }
            } seconda: {
                VStack(spacing: 14) {
                    condivisione
                    aggiungi
                    if !richieste.isEmpty { daSbrigare }
                    TesseraRete(condivido: riservatezza.condividiAscolto)
                }
                .larghezzaMac(300)
            }
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .task { await carica() }
        .task {
            // i gusti degli amici e i miei, per le percentuali; e, se la condivisione è accesa, la sintesi del giorno
            await app.gusti.aggiorna(app)
            await app.gusti.sincronizza(app)
        }
    }

    // MARK: Colonna grande

    private var ascolto: some View {
        VStack(alignment: .leading, spacing: 10) {
            TitoloSezione("Listening now")
            VStack(spacing: 2) {
                ForEach(inAscolto) { amico in
                    RigaAmicoInAscolto(amico: amico, apri: { app.vai(.persona(amico.handle)) }) { ascoltaCon(amico) }
                }
            }
            // le righe rientrano di 8: così la foto resta allineata al titolo anche con il fondo che compare al passaggio
            .padding(.horizontal, -8)
        }
    }

    /// Il tasto play di un amico che suona: si segue la sua sessione («Listen along»), dal punto in cui è arrivato. Se
    /// non si può (in pausa, o non lo permette) suona il suo brano dall'inizio, come prima.
    private func ascoltaCon(_ amico: AmicoInAscolto) {
        guard let brano = amico.brano else { return }
        guard amico.suona else { app.lettore.suona(brano); return }
        let persona = Persona(id: amico.id, handle: amico.handle, nome: amico.nome, foto: amico.foto, colore: amico.colore, amicizia: .amico)
        Task {
            do { try await app.insieme.inizia(con: persona) } catch { app.lettore.suona(brano) }
        }
    }

    private var tutti: some View {
        VStack(alignment: .leading, spacing: 12) {
            TitoloSezione("All friends")
            if amici.isEmpty {
                Text("No one yet. Add someone by their @name.").carattere(13).foregroundStyle(Tema.inchiostro2)
            } else {
                LazyVGrid(columns: Piattaforma.griglia(3, telefono: 2), spacing: 8) {
                    ForEach(amici) { amico in
                        TesseraAmico(persona: amico, compatibilita: app.gusti.percento(amico: amico.id)) { app.vai(.persona(amico.handle)) }
                            .contextMenu {
                                Button("Remove friend", role: .destructive) { fai { try await app.servizi.sociale.rimuoviAmico(amico.id) } }
                            }
                    }
                }
            }
        }
    }

    // MARK: Colonna stretta

    /// I due interruttori veloci: cosa vedono gli amici di quello che ascolto.
    private var condivisione: some View {
        Tessera(spazio: 14) {
            RigaInterruttore(titolo: "Share what I listen to", sotto: "Friends see the current song",
                             valore: Binding(get: { riservatezza.condividiAscolto }, set: { riservatezza.condividiAscolto = $0; salva() }))
            RigaInterruttore(titolo: "Private session", sotto: "For a while nothing shows or counts toward the leaderboard",
                             valore: Binding(get: { riservatezza.sessionePrivata }, set: { riservatezza.sessionePrivata = $0; salva() }))
        }
    }

    private var aggiungi: some View {
        Tessera(spazio: 10) {
            TitoloTessera("Add by @name")
            HStack(spacing: 8) {
                Campo(titolo: "name", testo: $nome, prefisso: "@", fondo: Tema.fondo, altezza: 34, invio: chiedi)
                Pillola(titolo: "Add", azione: chiedi)
                    .disabled(nome.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let esito {
                if esito.bene {
                    HStack(spacing: 6) {
                        Icona("checkmark", misura: 11, peso: .bold).foregroundStyle(aspetto.accentoTesto(schema))
                        Text(esito.testo).carattere(12, .semi).foregroundStyle(Tema.inchiostro)
                    }
                } else {
                    RigaAvviso(esito.testo)
                }
            }
        }
    }

    private var daSbrigare: some View {
        Tessera(spazio: 12) {
            let ricevute = richieste.filter(\.ricevuta), inviate = richieste.filter { !$0.ricevuta }
            if !ricevute.isEmpty {
                TitoloTessera("Want to add you")
                ForEach(ricevute) { richiesta in
                    rigaRichiesta(richiesta) {
                        PulsanteIcona(nome: "xmark", etichetta: "Decline \(richiesta.persona.nome)", misura: 11) {
                            fai { try await app.servizi.sociale.rispondi(richiesta: richiesta.id, accetta: false) }
                        }
                        Pillola(titolo: "Accept") { fai { try await app.servizi.sociale.rispondi(richiesta: richiesta.id, accetta: true) } }
                    }
                }
            }
            if !inviate.isEmpty {
                TitoloTessera("Waiting for a reply").padding(.top, ricevute.isEmpty ? 0 : 6)
                ForEach(inviate) { richiesta in
                    rigaRichiesta(richiesta) {
                        PulsanteParole(titolo: "Cancel") { fai { try await app.servizi.sociale.annulla(richiesta: richiesta.id) } }
                            .accessibilityLabel("Cancel the request to \(richiesta.persona.nome)")
                    }
                }
            }
        }
    }

    private func rigaRichiesta(_ richiesta: RichiestaAmicizia, @ViewBuilder azioni: () -> some View) -> some View {
        HStack(spacing: 10) {
            Button { app.vai(.persona(richiesta.persona.handle)) } label: {
                HStack(spacing: 10) {
                    Avatar(url: richiesta.persona.foto, nome: richiesta.persona.nome, lato: 34, colore: Color(hex: richiesta.persona.colore))
                    DueRighe(sopra: richiesta.persona.nome, sotto: "@" + richiesta.persona.handle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(richiesta.persona.nome), @\(richiesta.persona.handle)")
            azioni()
        }
    }

    // MARK: Azioni

    private func carica() async {
        let sociale = app.servizi.sociale
        inAscolto = ((try? await sociale.amiciInAscolto()) ?? []).filter { $0.brano != nil }
        amici = (try? await sociale.amici()) ?? []
        richieste = (try? await sociale.richieste()) ?? []
        if let scelte = try? await sociale.riservatezza() { riservatezza = scelte }
    }

    private func salva() {
        let scelte = riservatezza
        Task { try? await app.servizi.sociale.salva(scelte) }
    }

    private func chiedi() {
        let scritto = nome.trimmingCharacters(in: .whitespaces)
        guard !scritto.isEmpty else { return }
        Task {
            do {
                try await app.servizi.sociale.chiediAmicizia(handle: scritto)
                let pulito = scritto.trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased()
                withAnimation(Tema.breve) { esito = ("Request sent to @\(pulito)", true) }
                nome = ""
            } catch {
                withAnimation(Tema.breve) { esito = (error.localizedDescription, false) }
            }
            await carica()
        }
    }

    private func fai(_ azione: @escaping @MainActor () async throws -> Void) {
        Task {
            try? await azione()
            let sociale = app.servizi.sociale
            let nuoviAmici = (try? await sociale.amici()) ?? []
            let nuoveRichieste = (try? await sociale.richieste()) ?? []
            let nuovoAscolto = ((try? await sociale.amiciInAscolto()) ?? []).filter { $0.brano != nil }
            withAnimation(Tema.molla) {
                amici = nuoviAmici
                richieste = nuoveRichieste
                inAscolto = nuovoAscolto
            }
        }
    }
}

/// Un amico che sta ascoltando: foto, nome, il brano, e un tasto per ascoltarlo anche tu.
struct RigaAmicoInAscolto: View {
    let amico: AmicoInAscolto
    let apri: () -> Void
    let ascolta: () -> Void

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false

    var body: some View {
        HStack(spacing: 12) {
            #if os(iOS)
            // su iPhone non c'è posto per tre colonne: il nome sopra, il brano sotto, come una riga di messaggi
            Button(action: apri) {
                HStack(spacing: 12) {
                    Avatar(url: amico.foto, nome: amico.nome, lato: 40, colore: Color(hex: amico.colore))
                    DueRighe(sopra: amico.nome, sotto: amico.brano.map { "\($0.title) · \($0.artistLine)" } ?? "@\(amico.handle)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(amico.nome), @\(amico.handle)")

            if let brano = amico.brano {
                if amico.suona {
                    Barre(colore: aspetto.accentoTesto(schema))
                } else {
                    Icona("pause.fill", misura: 10, peso: .semibold).foregroundStyle(Tema.inchiostro3)
                        .accessibilityLabel("Paused")
                }
                comandi(brano)
            }
            #else
            Button(action: apri) {
                HStack(spacing: 12) {
                    Avatar(url: amico.foto, nome: amico.nome, lato: 40, colore: Color(hex: amico.colore))
                    Text(amico.nome).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                        .frame(width: 96, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(amico.nome), @\(amico.handle)")

            if let brano = amico.brano {
                Copertina(url: brano.artwork, raggio: 8).frame(width: 36, height: 36)
                DueRighe(sopra: brano.title, sotto: brano.artistLine)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if amico.suona {
                    Barre(colore: aspetto.accentoTesto(schema))
                } else {
                    Text("Paused").carattere(12).foregroundStyle(Tema.inchiostro3)
                }
                comandi(brano)
            }
            #endif
        }
        .padding(.horizontal, 8)
        .frame(height: 56)
        .rigaSensibile(sopra, raggio: 14)
        .onHover { sopra = $0 }
    }

    /// Ascolta insieme e la reazione, in fondo alla riga.
    @ViewBuilder private func comandi(_ brano: Track) -> some View {
        Button(action: ascolta) {
            Icona("play.fill", misura: 11, peso: .semibold)
                .foregroundStyle(Tema.fondo)
                .offset(x: 0.5)
                .frame(width: 30, height: 30)
                .background(Tema.inchiostro, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(Premuto())
        .padding(.leading, 6)
        .accessibilityLabel("Listen along to \(brano.title)")
        .help("Listen along")
        PulsanteReazione(amico: Persona(id: amico.id, handle: amico.handle, nome: amico.nome, foto: amico.foto, colore: amico.colore), brano: brano)
    }
}

/// Un amico nella griglia: foto, nome e @nome. Angoli concentrici: 15 fuori, la foto tonda a 5 dal bordo.
struct TesseraAmico: View {
    let persona: Persona
    /// Quanto i gusti combaciano con i miei, se si può dire.
    var compatibilita: Int? = nil
    let azione: () -> Void
    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            HStack(spacing: 11) {
                Avatar(url: persona.foto, nome: persona.nome, lato: 40, colore: Color(hex: persona.colore))
                DueRighe(sopra: persona.nome, sotto: "@" + persona.handle)
                Spacer(minLength: 4)
                if let compatibilita { PercentualeGusti(percento: compatibilita) }
            }
            .padding(8)
            .background(Tema.piano.opacity(sopra ? 1 : 0.86), in: .rect(cornerRadius: 15, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .accessibilityLabel("\(persona.nome), @\(persona.handle)")
    }
}
