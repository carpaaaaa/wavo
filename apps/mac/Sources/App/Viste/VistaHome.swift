import PlayerCore
import PlayerModels
import SwiftUI

/// La Home: dall'alto, cosa hai ascoltato da poco, i consigli fatti sui tuoi gusti, poi i generi che ascolti di più con
/// quello che ci gira adesso, le classifiche e tutti i generi. Le sezioni arrivano una per volta, appena pronte.
struct VistaHome: View {
    @Environment(AppModel.self) private var app
    @State private var largo: CGFloat = 760

    private var scoperta: Scoperta { app.scoperta }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                Text(saluto)
                    .carattere(30, .extra, stretto: -0.03)
                    .foregroundStyle(Tema.inchiostro)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, -6)
                ForEach(scoperta.sezioni) { sezione in
                    VistaSezione(sezione: sezione, largo: largo)
                        .transition(.opacity)
                }
                if scoperta.sezioni.isEmpty {
                    if scoperta.caricando || !scoperta.provato {
                        Rotella(colore: Tema.inchiostro3).frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        RigaSola("Can't load recommendations right now").padding(.top, 60)
                    }
                }
            }
            .misuraLarghezza($largo)
            .padding(.leading, Tema.margine)
            // la lastra degli amici sta sopra a destra, come una colonna fissa: i contenuti le lasciano il posto
            .padding(.trailing, app.amiciAperti ? 286 : Tema.margine)
            .padding(.top, 8)
            // spazio per la barra del lettore
            .padding(.bottom, Tema.sottoLettore)
            .animation(Tema.breve, value: scoperta.sezioni.map(\.id))
        }
        .scrollIndicators(.never)
        // si legge a ogni ritorno sulla Home e dopo l'accesso; una Home fatta da poco si lascia com'è
        .task(id: app.servizi.account.account?.id) { await scoperta.carica(app) }
        .onChange(of: app.cronologia.versione) { scoperta.aggiornaLocali(app) }
    }

    private var saluto: String {
        let ora = Calendar.current.component(.hour, from: Date())
        let parte = ora < 5 ? "Good night" : ora < 12 ? "Good morning" : ora < 18 ? "Good afternoon" : "Good evening"
        guard let nome = app.profilo?.nome.split(separator: " ").first.map(String.init), !nome.isEmpty else { return parte }
        return "\(parte), \(nome)"
    }
}

/// Una sezione della Home: il titolo e una fila che scorre, o la griglia dei generi.
private struct VistaSezione: View {
    let sezione: SezioneHome
    let largo: CGFloat

    @Environment(AppModel.self) private var app

    /// Quante schede stanno nella larghezza: da due a sei, mai più strette di 160.
    private var colonne: Int { min(6, Griglia.colonne(largo, minimo: 160, spazio: 16)) }

    private var vaiAlGenere: (testo: String, fai: () -> Void)? {
        sezione.genere.map { genere in ("See all", { app.vai(.genere(genere)) }) }
    }

    var body: some View {
        switch sezione.contenuto {
        case .brani(let brani):
            Carosello(titolo: sezione.titolo, azione: vaiAlGenere, quante: brani.count, colonne: colonne) { i in
                SchedaBrano(brano: brani[i]) { app.lettore.suona(brani[i], coda: brani) }
            }
        case .album(let album):
            Carosello(titolo: sezione.titolo, azione: vaiAlGenere, quante: album.count, colonne: colonne) { i in
                SchedaRaccolta(figura: album[i].artwork, sopra: album[i].title, sotto: album[i].artistLine,
                               suona: { Scaffale.comune.suona(album: album[i].id, in: app) }) { app.vai(.album(album[i].id)) }
            }
        case .artisti(let artisti):
            Carosello(titolo: sezione.titolo, quante: artisti.count, colonne: colonne) { i in
                SchedaRaccolta(figura: artisti[i].image, sopra: artisti[i].name, tonda: true) { app.vai(.artista(artisti[i].id)) }
            }
        case .playlist(let liste):
            Carosello(titolo: sezione.titolo, quante: liste.count, colonne: colonne) { i in
                SchedaRaccolta(figura: liste[i].copertina, sopra: liste[i].titolo, sotto: liste[i].sottotitolo,
                               suona: { Scaffale.comune.suona(playlist: liste[i].id, in: app) }) { app.vai(.playlist(liste[i].id)) }
            }
        case .stanze(let stanze):
            // «See all» porta alla pagina Rooms, con le stesse stanze nello stesso ordine
            Carosello(titolo: sezione.titolo, azione: ("See all", { app.vai(.stanze) }), quante: stanze.count, colonne: colonne) { i in
                SchedaStanza(stanza: stanze[i])
            }
        case .generi(let generi):
            VStack(alignment: .leading, spacing: 12) {
                TitoloSezione(sezione.titolo)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: max(2, min(4, colonne))), spacing: 12) {
                    ForEach(generi) { genere in TesseraGenere(genere: genere) }
                }
            }
        }
    }
}

/// Una fila di schede che scorre di lato: le frecce accanto al titolo vanno avanti e indietro di una pagina.
struct Carosello<Scheda: View>: View {
    let titolo: String
    var azione: (testo: String, fai: () -> Void)? = nil
    let quante: Int
    let colonne: Int
    @ViewBuilder let scheda: (Int) -> Scheda

    @State private var primo: Int? = 0
    @Environment(\.accessibilityReduceMotion) private var fermo

    private var inizio: Int { primo ?? 0 }
    private var ultimaPagina: Int { max(0, quante - colonne) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                TitoloSezione(titolo)
                if let azione { AzioneScritta(azione.testo, azione: azione.fai).fixedSize() }
                if quante > colonne {
                    HStack(spacing: 6) {
                        Freccia(nome: "chevron.left", etichetta: "Previous", attiva: inizio > 0) { vai(-colonne) }
                        Freccia(nome: "chevron.right", etichetta: "Next", attiva: inizio < ultimaPagina) { vai(colonne) }
                    }
                }
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(0..<quante, id: \.self) { i in
                        scheda(i).containerRelativeFrame(.horizontal, count: colonne, spacing: 16)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $primo, anchor: .leading)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.never)
        }
        // se la fila si accorcia (le sezioni si rileggono) non si resta oltre la fine
        .onChange(of: quante) { if inizio > ultimaPagina { primo = ultimaPagina } }
    }

    private func vai(_ passo: Int) {
        withAnimation(.molla(fermo: fermo)) { primo = max(0, min(ultimaPagina, inizio + passo)) }
    }
}

/// Una freccia piccola e tonda, per le file che scorrono.
private struct Freccia: View {
    let nome: String
    let etichetta: String
    let attiva: Bool
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            Icona(nome, misura: 11, peso: .bold)
                .foregroundStyle(Tema.inchiostro)
                .frame(width: 28, height: 28)
                .background(Tema.piano, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(Premuto())
        .disabled(!attiva)
        .opacity(attiva ? 1 : 0.4)
        .accessibilityLabel(etichetta)
    }
}

/// Un genere: un riquadro pieno col nome al centro. Si preme per aprire la sua pagina.
struct TesseraGenere: View {
    let genere: Genre

    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.vai(.genere(genere)) } label: {
            Text(genere.name)
                .carattere(15, .grassetto, stretto: -0.01)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 84)
                .background(ColoreGenere.colore(genere), in: .rect(cornerRadius: 16, style: .continuous))
                .contentShape(.rect(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(Premuto())
        .accessibilityLabel(genere.name)
    }
}

/// Una tessera bassa: copertina piccola e titolo. Angoli concentrici: 15 fuori, 10 dentro a 5 dal bordo.
struct TesseraAlbum: View {
    let album: Album
    @State private var sopra = false

    var body: some View {
        HStack(spacing: 11) {
            Copertina(url: album.artwork, raggio: 10)
                .frame(width: 46, height: 46)
            Text(album.title).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
            Spacer(minLength: 4)
        }
        .padding(5)
        .background(Tema.piano.opacity(sopra ? 1 : 0.86), in: .rect(cornerRadius: 15, style: .continuous))
        .onHover { sopra = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// Una stanza pubblica in «Rooms for you», come sulla tavola: la copertina di quello che suona (o la tinta di chi la
/// ospita, se non suona niente), in alto la foto di chi la ospita e quante persone ascoltano, sotto il titolo e @ospite
/// con la riga. Un clic entra nella stanza, come un invito; si può sempre uscire. Il pannello della jam si apre solo se
/// si è entrati davvero; se no il perché compare sulla copertina stessa, e una stanza che non c'è più (404) dopo
/// averlo detto esce dalla fila.
struct SchedaStanza: View {
    let stanza: StanzaPubblica
    /// Sulla Home dell'iPhone la copertina è larga e bassa (250 per 160, come sulla tavola), non quadrata.
    var larga = false

    @Environment(AppModel.self) private var app
    @State private var sopra = false

    /// Avviso e attesa stanno in `Scoperta`, per codice: questa scheda è per posto nella fila, la stanza no.
    private var attesa: Bool { app.scoperta.stanzeInEntrata.contains(stanza.codice) }
    /// Perché non si è entrati, sulla copertina per qualche secondo.
    private var avviso: String? { app.scoperta.avvisiStanze[stanza.codice] }

    var body: some View {
        Button(action: entra) {
            VStack(alignment: .leading, spacing: 8) {
                copertina
                    .aspectRatio(larga ? 250.0 / 160.0 : 1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: Tema.raggioCopertina, style: .continuous))
                    .overlay(alignment: .topLeading) { gente.padding(8) }
                    .overlay {
                        RoundedRectangle(cornerRadius: Tema.raggioCopertina, style: .continuous)
                            .fill(Color.black.opacity(sopra ? 0.08 : 0))
                    }
                    .overlay(alignment: .bottomLeading) {
                        if let avviso { avvisoSopra(avviso).padding(8).transition(.opacity) }
                    }
                    .opacity(attesa ? 0.7 : 1)
                DueRighe(sopra: stanza.titolo, sotto: "@" + stanza.ospite.handle + (stanza.riga.isEmpty ? "" : " · " + stanza.riga))
            }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .animation(Tema.breve, value: sopra)
        .disabled(attesa)
        .help(stanza.brano.map { "Playing \($0)" + (stanza.artista.map { " by \($0)" } ?? "") } ?? stanza.titolo)
        .accessibilityLabel("\(stanza.titolo), hosted by @\(stanza.ospite.handle), \(stanza.ascoltano) listening. Join")
        .accessibilityValue(avviso ?? "")
        // solo nelle prove: `PROVA_ENTRA_STANZA=<codice>` fa come un clic su quella scheda appena c'è
        .task {
            guard Prova.valore("PROVA_ENTRA_STANZA") == stanza.codice else { return }
            try? await Task.sleep(for: .milliseconds(300))
            entra()
        }
    }

    /// L'avviso sulla copertina: la stessa pillola scura di «N listening», in due righe al massimo. Raggio 4: sta a 8
    /// punti dal bordo di una copertina di raggio 12.
    private func avvisoSopra(_ testo: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Icona("exclamationmark.circle", misura: 11.5)
            Text(testo).carattere(12, .semi).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: 0x0A0A0C, alfa: 0.78), in: .rect(cornerRadius: Tema.raggioCopertina - 8, style: .continuous))
    }

    @ViewBuilder private var copertina: some View {
        if let figura = stanza.copertina {
            Copertina(url: figura, raggio: 0)
        } else {
            // niente copertina: la tinta di chi la ospita, piena, con un segno quieto al centro
            Color(hex: stanza.ospite.colore)
                .overlay { Icona("person.2", misura: 22).foregroundStyle(Tema.sopra(stanza.ospite.colore).opacity(0.55)) }
        }
    }

    /// La foto di chi ospita e quante persone ascoltano, su una pillola scura che si legge su ogni copertina.
    private var gente: some View {
        HStack(spacing: 6) {
            Avatar(url: stanza.ospite.foto, nome: stanza.ospite.nome, lato: 22, colore: Color(hex: stanza.ospite.colore))
                .overlay { Circle().strokeBorder(Color.black.opacity(0.6), lineWidth: 1.5) }
            Text("\(stanza.ascoltano) listening").carattere(11.5, .grassetto).monospacedDigit().foregroundStyle(.white)
                .padding(.trailing, 4)
        }
        .padding(2)
        .background(Color(hex: 0x0A0A0C, alfa: 0.78), in: .capsule)
    }

    private func entra() {
        let codice = stanza.codice
        let scoperta = app.scoperta
        guard !scoperta.stanzeInEntrata.contains(codice) else { return }
        scoperta.entrando(codice, true)
        withAnimation(Tema.breve) { scoperta.avvisa(stanza: codice, nil) }
        Task {
            do {
                try await app.servizi.jam.entra(codice: codice)
                scoperta.entrando(codice, false)
                withAnimation(Tema.molla) { app.pannello = .jam }
            } catch {
                scoperta.entrando(codice, false)
                let chiusa = error is StanzaChiusa
                let testo = error.localizedDescription
                withAnimation(Tema.breve) { scoperta.avvisa(stanza: codice, testo) }
                // solo nelle prove: `PROVA_AVVISO_FERMO=1` lo lascia lì (lo scatto non deve indovinare il momento)
                if Prova.valore("PROVA_AVVISO_FERMO") != nil { return }
                // il tempo di leggerlo; poi l'avviso va via (se nel frattempo non ne è arrivato un altro) e una stanza
                // chiusa esce dalla fila
                try? await Task.sleep(for: .seconds(chiusa ? 2.8 : 4))
                if chiusa {
                    withAnimation(Tema.molla) { scoperta.togliStanza(codice) }
                } else if scoperta.avvisiStanze[codice] == testo {
                    withAnimation(Tema.breve) { scoperta.avvisa(stanza: codice, nil) }
                }
            }
        }
    }
}

/// Una scheda: copertina grande, titolo e artista. Si preme per ascoltare; passando sopra, in alto a destra sulla
/// copertina, i tasti per metterla in coda o in una playlist.
struct SchedaBrano: View {
    let brano: Track
    let azione: () -> Void
    @Environment(AppModel.self) private var app
    @State private var sopra = false
    @State private var sceltaAperta = false

    var body: some View {
        Button(action: azione) {
            VStack(alignment: .leading, spacing: 8) {
                Copertina(url: brano.artwork)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                        Icona("play.fill", misura: 13, peso: .bold)
                            .foregroundStyle(Tema.fondo)
                            .frame(width: 36, height: 36)
                            .background(Tema.inchiostro, in: .circle)
                            .padding(8)
                            .opacity(sopra ? 1 : 0)
                            .offset(y: sopra ? 0 : 4)
                    }
                DueRighe(sopra: brano.title, sotto: brano.artistLine)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .accessibilityLabel("\(brano.title), \(brano.artistLine)")
        .accessibilityAction(named: "Add to queue") { app.lettore.accoda(brano) }
        .accessibilityAction(named: "Play next") { app.lettore.riproduciDopo(brano) }
        .accessibilityAction(named: "Add to playlist") { sceltaAperta = true }
        // fuori dal tasto della scheda, sopra: un tasto dentro un altro non si preme. L'angolo in alto a destra della scheda
        // è quello della copertina
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                PulsanteCoda(brano: brano, misura: 12, visibile: sopra, suCopertina: true)
                PulsantePlaylist(brano: brano, aperto: $sceltaAperta, misura: 12, visibile: sopra, suCopertina: true)
            }
            .padding(8)
            .offset(y: sopra || sceltaAperta ? 0 : -4)
        }
        .contextMenu { MenuBrano(brano: brano, suona: azione) }
        .onHover { sopra = $0 }
        .sopraInProva(brano, posto: nil, $sopra)
        .animation(Tema.breve, value: sopra)
    }
}

/// La lastra degli amici: chi ascolta cosa, e gli inviti alle jam.
struct LastraAmici: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        Lastra(raggio: 22) {
            VStack(alignment: .leading, spacing: 6) {
                // il titolo al centro della lastra, con lo stesso respiro sopra e sotto
                Text("Friends listening").carattere(14, .grassetto, stretto: -0.01).foregroundStyle(Tema.inchiostro)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4).padding(.bottom, 8)
                if app.amici.isEmpty {
                    // nessuno in ascolto: lo si dice, al centro, invece di una lastra vuota
                    VStack(spacing: 8) {
                        Icona("headphones", misura: 18).foregroundStyle(Tema.inchiostro3)
                        Text("No one is listening right now").carattere(13, .semi).foregroundStyle(Tema.inchiostro2)
                        Text("When your friends play something, it shows up here.")
                            .carattere(12).foregroundStyle(Tema.inchiostro3)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
                ForEach(app.amici) { amico in
                    RigaAmicoNellaLastra(amico: amico)
                }
                // l'invito vero arriva dal server; con i dati di prova se ne mostra uno d'esempio
                if Server.comune.invitoJam != nil || app.servizi.jam is ProvaJam {
                    invito.padding(.top, 8)
                }
            }
            .padding(12)
            .frame(width: 250)
        }
    }

    /// Un invito a una jam. Raggio 10: è a 12 dal bordo di una lastra di raggio 22.
    private var invito: some View {
        VStack(spacing: 10) {
            let vero = Server.comune.invitoJam
            HStack(spacing: -7) {
                if let vero {
                    Avatar(url: vero.da.foto, nome: vero.da.nome, lato: 28, colore: Color(hex: vero.da.colore))
                } else {
                    ForEach(app.amici.prefix(2)) { amico in
                        Avatar(url: amico.foto, nome: amico.nome, lato: 28, colore: Color(hex: amico.colore))
                    }
                }
            }
            VStack(spacing: 1) {
                Text("\(vero?.da.nome ?? app.amici.first?.nome ?? "A friend") invites you to a jam").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                Text("Join and listen together").carattere(12).foregroundStyle(Tema.inchiostro2)
            }
            .multilineTextAlignment(.center)
            Pillola(titolo: "Join") {
                guard let vero else { app.pannello = .jam; return }
                Task {
                    try? await app.servizi.jam.entra(codice: vero.codice)
                    Server.comune.invitoJam = nil
                    app.pannello = .jam
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tema.filo) }
    }
}

/// Un amico nella lastra: tutta la riga apre il suo profilo, dove si vede bene cosa ascolta e com'è fatto. Al passaggio il
/// fondo si alza appena, come nelle altre liste.
private struct RigaAmicoNellaLastra: View {
    let amico: AmicoInAscolto

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false

    var body: some View {
        Button { app.vai(.persona(amico.handle)) } label: {
            HStack(spacing: 10) {
                Avatar(url: amico.foto, nome: amico.nome, lato: 34, colore: Color(hex: amico.colore))
                DueRighe(sopra: amico.nome, sotto: amico.brano.map { "\($0.title), \($0.artistLine)" } ?? "Paused")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if amico.suona { Barre(colore: aspetto.accentoTesto(schema)) }
            }
            .padding(.vertical, 5).padding(.horizontal, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(amico.nome), @\(amico.handle)")
        .rigaSensibile(sopra, raggio: 12)
        .onHover { sopra = $0 }
    }
}
