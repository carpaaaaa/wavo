import PlayerModels
import SwiftUI

// Mettere un brano da qualche parte: in una playlist (col selettore) o in fondo alla coda. Gli stessi tasti stanno nella
// barra del lettore, sulle righe dei brani, sulle schede della Home e nella coda. La conferma è dove si è premuto: per
// un attimo la spunta al posto dell'icona, poi l'icona torna. Niente avvisi altrove.

/// Com'è andata l'ultima azione di un tasto.
enum EsitoAzione: Equatable {
    case fatto
    /// Il perché, nel suggerimento del tasto.
    case errore(String)
}

/// La conferma di un tasto: l'esito resta per un attimo, poi sparisce da solo. A chi non vede lo si dice a voce.
@MainActor @Observable
final class Conferma {
    private(set) var esito: EsitoAzione?
    @ObservationIgnored private var giro = 0

    func mostra(_ nuovo: EsitoAzione, annuncio: String) {
        giro += 1
        let questo = giro
        withAnimation(Tema.breve) { esito = nuovo }
        AccessibilityNotification.Announcement(annuncio).post()
        Task {
            try? await Task.sleep(for: .seconds(nuovo == .fatto ? 1.4 : 3))
            if giro == questo { withAnimation(Tema.breve) { esito = nil } }
        }
    }
}

/// Un tasto d'icona come `PulsanteIcona`, che per un attimo cambia l'icona con la spunta (o col segno d'errore).
struct TastoConEsito: View {
    let nome: String
    let etichetta: String
    var misura: CGFloat = 14
    var lato: CGFloat = 28
    var colore: Color = Tema.inchiostro2
    var esito: EsitoAzione?
    /// Sopra una copertina: un tondo scuro e il segno bianco, che si leggono su ogni immagine (come la pillola delle stanze).
    var suCopertina = false
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false

    private var simbolo: String {
        switch esito {
        case .fatto: "checkmark"
        case .errore: "exclamationmark.circle"
        case nil: nome
        }
    }

    private var suggerimento: String {
        if case .errore(let perche) = esito { return perche }
        return etichetta
    }

    var body: some View {
        Button(action: azione) {
            Image(systemName: simbolo)
                .font(.system(size: misura, weight: esito == .fatto ? .semibold : .medium))
                .foregroundStyle(suCopertina ? .white : esito == .fatto ? aspetto.accentoTesto(schema) : colore)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: lato, height: lato)
                .background(suCopertina ? Color(hex: 0x0A0A0C, alfa: sopra ? 0.88 : 0.78) : .clear, in: .circle)
                .contentShape(suCopertina ? AnyShape(.circle) : AnyShape(.rect))
                .opacity(sopra || suCopertina ? 1 : 0.86)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .help(suggerimento)
        .accessibilityLabel(etichetta)
    }
}

// MARK: - Coda

/// «Add to queue»: il brano va subito dopo quello in corso, dietro a quelli già messi in coda (in una jam, nella coda
/// della stanza, come dal menu). «Play next» sta nel menu del brano.
struct PulsanteCoda: View {
    let brano: Track
    var misura: CGFloat = 13
    var lato: CGFloat = 28
    /// Falso finché la riga non è sotto il puntatore: il posto resta, il tasto no. La spunta si vede comunque.
    var visibile = true
    var suCopertina = false

    @Environment(AppModel.self) private var app
    @State private var conferma = Conferma()

    var body: some View {
        TastoConEsito(nome: "text.line.last.and.arrowtriangle.forward", etichetta: "Add to queue",
                      misura: misura, lato: lato, esito: conferma.esito, suCopertina: suCopertina) {
            app.lettore.accoda(brano)
            // in una jam la spunta dice che la richiesta è partita; se non posso aggiungere non parte niente e la barra
            // del lettore dice perché
            if let jam = app.servizi.jam.stato {
                if jam.possoAggiungere { conferma.mostra(.fatto, annuncio: "Added to the jam queue") }
            } else {
                conferma.mostra(.fatto, annuncio: "Added to queue")
            }
        }
        .opacity(visibile || conferma.esito != nil ? 1 : 0)
    }
}

// MARK: - Playlist

/// «Add to playlist»: apre sopra di sé il selettore delle playlist. Scelta una, il selettore si chiude e il brano entra;
/// al posto dell'icona, per un attimo, la spunta.
struct PulsantePlaylist: View {
    let brano: Track
    @Binding var aperto: Bool
    var misura: CGFloat = 13
    var lato: CGFloat = 28
    var visibile = true
    var suCopertina = false
    /// Da che parte si apre il selettore: sopra nella barra del lettore, sotto sulle righe.
    var verso: Edge = .bottom
    /// Solo nelle prove: con `PROVA_SCELTA_PLAYLIST=<chiave>` il selettore si disegna aperto nella finestra (quello vero è
    /// una finestra a parte, che gli scatti fuori schermo non prendono).
    var chiaveProva: String? = nil

    @Environment(AppModel.self) private var app
    @State private var conferma = Conferma()

    private var inProva: Bool { chiaveProva != nil && Prova.valore("PROVA_SCELTA_PLAYLIST") == chiaveProva }

    var body: some View {
        TastoConEsito(nome: "text.badge.plus", etichetta: "Add to playlist", misura: misura, lato: lato, esito: conferma.esito,
                      suCopertina: suCopertina) {
            aperto.toggle()
        }
        .opacity(visibile || aperto || inProva || conferma.esito != nil ? 1 : 0)
        .popover(isPresented: $aperto, arrowEdge: verso) {
            SceltaPlaylist(brano: brano, scegli: aggiungi, nuova: nuova)
        }
        .overlay(alignment: verso == .top ? .bottom : .top) {
            if inProva {
                SceltaPlaylist(brano: brano, scegli: { _ in }, nuova: {})
                    .background(Tema.fondo, in: .rect(cornerRadius: 14, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tema.filo) }
                    .shadow(color: .black.opacity(0.16), radius: 24, y: 10)
                    .fixedSize()
                    // il bordo del riquadro a 8 punti dal tasto, come la freccia di un popover
                    .offset(y: verso == .top ? -(lato + 8) : lato + 8)
            }
        }
    }

    private func aggiungi(_ lista: Raccolta) {
        aperto = false
        Task {
            do {
                try await Scaffale.comune.aggiungiAdesso([brano], a: lista.id, in: app)
                conferma.mostra(.fatto, annuncio: "Added to \(lista.titolo)")
            } catch {
                let perche = (error as? Avviso)?.testo ?? "Couldn't add it. Try again"
                conferma.mostra(.errore(perche), annuncio: perche)
            }
        }
    }

    private func nuova() {
        aperto = false
        app.foglio = .nuovaPlaylistCon([brano])
    }
}

/// Il selettore: in cima il posto per una playlist nuova con questo brano, poi le playlist in cui posso mettere brani
/// (le mie e quelle a più mani di cui sono collaboratore), con copertina e nome. Dove il brano c'è già, la spunta: quella
/// riga non lo aggiunge una seconda volta.
struct SceltaPlaylist: View {
    let brano: Track
    let scegli: (Raccolta) -> Void
    let nuova: () -> Void

    @Environment(AppModel.self) private var app
    @State private var letta = false
    @State private var cercato = ""

    private static let altoRiga: CGFloat = 44
    private static let spazio: CGFloat = 2
    /// Quante righe si vedono prima di scorrere: mezza in più dice che sotto ce ne sono altre.
    private static let righeInVista: CGFloat = 6.5
    /// Da quante playlist in su compare il campo per cercarne una.
    private static let conRicerca = 8

    var body: some View {
        let scaffale = Scaffale.comune
        let tutte = scaffale.modificabili(io: app.servizi.account.account?.id)
        let testo = cercato.trimmingCharacters(in: .whitespaces)
        let liste = testo.isEmpty ? tutte : tutte.filter { $0.titolo.localizedStandardContains(testo) }
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Add to playlist").carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                Text(brano.title).carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            .padding(.horizontal, 4)
            if tutte.count >= Self.conRicerca {
                Campo(titolo: "Find a playlist", testo: $cercato, icona: "magnifyingglass", altezza: 32)
            }
            VStack(spacing: Self.spazio) {
                if testo.isEmpty { RigaNuovaPlaylist(azione: nuova) }
                if tutte.isEmpty, !letta {
                    Rotella(colore: Tema.inchiostro3).frame(maxWidth: .infinity).frame(height: Self.altoRiga)
                } else if liste.isEmpty, !testo.isEmpty {
                    Text("No playlist called “\(testo)”").carattere(12).foregroundStyle(Tema.inchiostro2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4).frame(height: Self.altoRiga)
                } else {
                    elenco(liste)
                }
            }
        }
        .padding(12)
        .frame(width: 300)
        .task {
            await scaffale.rileggi(app)
            letta = true
        }
    }

    @ViewBuilder private func elenco(_ liste: [Raccolta]) -> some View {
        let alto = CGFloat(liste.count) * (Self.altoRiga + Self.spazio) - Self.spazio
        let inVista = Self.righeInVista * (Self.altoRiga + Self.spazio)
        ScrollView {
            LazyVStack(spacing: Self.spazio) {
                ForEach(liste) { lista in
                    RigaSceltaPlaylist(lista: lista, presente: Scaffale.comune.contiene(brano, in: lista)) { scegli(lista) }
                }
            }
        }
        .scrollIndicators(.never)
        .frame(height: max(0, min(alto, inVista)))
        // quando la lista continua sotto, l'ultima riga sfuma invece di essere tagliata di netto
        .mask {
            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: alto > inVista ? 0.88 : 1),
                                   .init(color: alto > inVista ? .clear : .black, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Una playlist nel selettore. La copertina ha raggio 6: sta a 4 dal bordo di una riga di raggio 10.
private struct RigaSceltaPlaylist: View {
    let lista: Raccolta
    /// Il brano c'è già: la spunta, e premere non fa niente.
    let presente: Bool
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @State private var sopra = false

    var body: some View {
        Button { if !presente { azione() } } label: {
            HStack(spacing: 10) {
                Copertina(url: lista.figura?.ridotta(a: 250), raggio: 6)
                    .overlay { if lista.figura == nil { Icona("music.note", misura: 13).foregroundStyle(Tema.inchiostro3) } }
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(lista.titolo).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                    // quelle a più mani degli altri: di chi sono
                    let chi = lista.proprietario?.nome ?? lista.sottotitolo
                    if !lista.mia, !chi.isEmpty {
                        Text("By \(chi)").carattere(12).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if presente {
                    Icona("checkmark", misura: 12, peso: .semibold)
                        .foregroundStyle(aspetto.accentoTesto(schema))
                        .padding(.trailing, 6)
                }
            }
            .padding(4)
            .frame(height: 44)
            .background(sopra && !presente ? Tema.inchiostro.opacity(0.06) : .clear, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .help(presente ? "Already in this playlist" : "Add to \(lista.titolo)")
        .accessibilityLabel(lista.titolo)
        .accessibilityValue(presente ? "Already added" : "")
    }
}

/// La prima riga del selettore: un posto tratteggiato, come la tessera «New playlist» della Libreria. Apre il foglio della
/// playlist nuova, che nasce con dentro questo brano.
private struct RigaNuovaPlaylist: View {
    let azione: () -> Void
    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Tema.inchiostro3.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .overlay { Icona("plus", misura: 13).foregroundStyle(sopra ? Tema.inchiostro : Tema.inchiostro2) }
                    .frame(width: 36, height: 36)
                Text("New playlist").carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(4)
            .frame(height: 44)
            .background(sopra ? Tema.inchiostro.opacity(0.06) : .clear, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { sopra = $0 }
        .help("New playlist with this song")
        .accessibilityLabel("New playlist with this song")
    }
}

// MARK: - Menu

/// Le voci del menu di un brano, uguali sulle righe e sulle schede: ascoltare, metterlo in coda o in una playlist, il
/// cuore, andare al disco o all'artista.
struct MenuBrano: View {
    let brano: Track
    let suona: () -> Void
    var togli: (() -> Void)? = nil

    @Environment(AppModel.self) private var app

    var body: some View {
        let scaffale = Scaffale.comune
        let liste = scaffale.modificabili(io: app.servizi.account.account?.id)
        let piace = app.lettore.preferiti.contains(brano.key)
        Button("Play", action: suona)
        Button("Play next") { app.lettore.riproduciDopo(brano) }
        Button("Add to queue") { app.lettore.accoda(brano) }
        Menu("Add to playlist") {
            ForEach(liste) { lista in
                if scaffale.contiene(brano, in: lista) {
                    // c'è già: segnata, e non si aggiunge una seconda volta
                    Button {} label: { Label(lista.titolo, systemImage: "checkmark") }
                        .disabled(true)
                } else {
                    Button(lista.titolo) { scaffale.aggiungi([brano], a: lista.id, in: app) }
                }
            }
            if !liste.isEmpty { Divider() }
            // la stessa playlist nuova del selettore: nasce con dentro questo brano
            Button("New playlist…") { app.foglio = .nuovaPlaylistCon([brano]) }
        }
        Divider()
        Button(piace ? "Unlike" : "Like") { scaffale.alternaPreferito(brano, in: app) }
        Divider()
        // la radio è di chi ascolta da solo: in una jam la coda è della stanza
        if app.servizi.jam.stato == nil {
            Button("Play radio") { app.suonaRadio(brano) }
        }
        Button("Go to album") {
            if let id = brano.album?.id { app.vai(.album(id)) }
        }
        .disabled(brano.album?.id == nil)
        Button("Go to artist") {
            if let id = brano.artists.first?.id { app.vai(.artista(id)) }
        }
        .disabled(brano.artists.first?.id == nil)
        if let togli {
            Divider()
            Button("Remove from playlist", role: .destructive, action: togli)
        }
    }
}

extension View {
    /// Solo nelle prove: `PROVA_SOPRA=<n>` (il posto nella lista, da 1) o `PROVA_SOPRA=<testo>` (un pezzo del titolo)
    /// fa come se il puntatore fosse sopra quel brano. La finestra degli scatti non riceve il mouse.
    /// Il posto si chiede solo nelle prove: contarlo in una lista lunga a ogni disegno costerebbe anche nell'app vera.
    func sopraInProva(_ brano: Track, posto: @autoclosure @escaping () -> Int?, _ sopra: Binding<Bool>) -> some View {
        onAppear {
            guard let prova = Prova.valore("PROVA_SOPRA") else { return }
            if let numero = Int(prova) { if numero == posto() { sopra.wrappedValue = true } }
            else if brano.title.localizedCaseInsensitiveContains(prova) { sopra.wrappedValue = true }
        }
    }
}
