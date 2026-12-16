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
    /// Sull'iPhone: il foglio della playlist nuova si apre solo quando quello della scelta è chiuso del tutto.
    @State private var nuovaDopo = false

    private var inProva: Bool { chiaveProva != nil && Prova.valore("PROVA_SCELTA_PLAYLIST") == chiaveProva }

    var body: some View {
        TastoConEsito(nome: "text.badge.plus", etichetta: "Add to playlist", misura: misura, lato: lato, esito: conferma.esito,
                      suCopertina: suCopertina) {
            aperto.toggle()
        }
        .opacity(visibile || aperto || inProva || conferma.esito != nil ? 1 : 0)
        #if os(iOS)
        // sull'iPhone il riquadro del Mac diventava un foglio intero con una scatoletta in mezzo: qui il foglio vero
        .sheet(isPresented: $aperto, onDismiss: {
            if nuovaDopo { nuovaDopo = false; app.foglio = .nuovaPlaylistCon([brano]) }
        }) {
            FoglioSceltaPlaylist(brano: brano, scegli: aggiungi, nuova: {
                nuovaDopo = true
                aperto = false
            })
            .environment(app)
        }
        #else
        .popover(isPresented: $aperto, arrowEdge: verso) {
            SceltaPlaylist(brano: brano, scegli: aggiungi, nuova: nuova)
        }
        #endif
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

#if os(iOS)
// MARK: - Foglio del telefono

/// «Add to playlist» sull'iPhone: un foglio grande. In cima il brano, poi la ricerca (con tante playlist), «New playlist»
/// e le playlist con le copertine grandi. Toccata una, la spunta rossa per un attimo, poi il foglio si chiude e il brano
/// entra. Dove il brano c'è già la riga è velata, con la spunta, e non lo aggiunge una seconda volta.
struct FoglioSceltaPlaylist: View {
    let brano: Track
    let scegli: (Raccolta) -> Void
    let nuova: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var chiudi
    @State private var letta = false
    @State private var cercato = ""
    /// La playlist appena toccata: la sua spunta, poi il foglio si chiude.
    @State private var scelta: String?

    /// Da quante playlist in su compare il campo per cercarne una.
    private static let conRicerca = 6

    var body: some View {
        let scaffale = Scaffale.comune
        let tutte = scaffale.modificabili(io: app.servizi.account.account?.id)
        let testo = cercato.trimmingCharacters(in: .whitespaces)
        let liste = testo.isEmpty ? tutte : tutte.filter { $0.titolo.localizedStandardContains(testo) }
        VStack(spacing: 0) {
            testata
            if tutte.count >= Self.conRicerca {
                Campo(titolo: "Find a playlist", testo: $cercato, icona: "magnifyingglass", altezza: 42, misura: 15)
                    .padding(.horizontal, 18)
                    .padding(.top, 18)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if testo.isEmpty { RigaFoglioNuova(azione: nuova) }
                    if tutte.isEmpty, !letta {
                        Rotella(colore: Tema.inchiostro3).frame(maxWidth: .infinity).frame(height: 72)
                    } else if liste.isEmpty, !testo.isEmpty {
                        Text("No playlist called “\(testo)”").carattere(15).foregroundStyle(Tema.inchiostro2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 72)
                    } else {
                        ForEach(liste) { lista in
                            RigaFoglioPlaylist(lista: lista, presente: scaffale.contiene(brano, in: lista),
                                               scelta: scelta == lista.id) { tocca(lista) }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .padding(.top, 22)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // il colore pieno dell'app: il vetro del sistema prendeva la tinta del lettore sotto (e Windows non ce l'ha)
        .presentationBackground(Tema.fondo)
        .sensoryFeedback(.success, trigger: scelta) { _, nuova in nuova != nil }
        .task {
            await scaffale.rileggi(app)
            letta = true
        }
    }

    private var testata: some View {
        HStack(spacing: 12) {
            Copertina(url: brano.artwork?.ridotta(a: 150), raggio: 9)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text("Add to playlist").carattere(20, .extra, stretto: -0.01).foregroundStyle(Tema.inchiostro)
                Text([brano.title, brano.artistLine].filter { !$0.isEmpty }.joined(separator: ", "))
                    .carattere(13).foregroundStyle(Tema.inchiostro2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { chiudi() } label: {
                Icona("xmark", misura: 13, peso: .bold)
                    .foregroundStyle(Tema.inchiostro2)
                    .frame(width: 36, height: 36)
                    .background(Tema.inchiostro.opacity(0.08), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(Premuto())
            .accessibilityLabel("Close")
        }
        .padding(.leading, 22)
        .padding(.trailing, 18)
    }

    private func tocca(_ lista: Raccolta) {
        guard scelta == nil else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { scelta = lista.id }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            scegli(lista)
        }
    }
}

/// Una playlist nel foglio: copertina da 56 con raggio 10, a 8 dal bordo di una riga di raggio 18.
private struct RigaFoglioPlaylist: View {
    let lista: Raccolta
    let presente: Bool
    let scelta: Bool
    let azione: () -> Void

    @Environment(Aspetto.self) private var aspetto

    var body: some View {
        Button { if !presente { azione() } } label: {
            HStack(spacing: 14) {
                Copertina(url: lista.figura?.ridotta(a: 250), raggio: 10)
                    .overlay { if lista.figura == nil { Icona("music.note", misura: 18).foregroundStyle(Tema.inchiostro3) } }
                    .frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lista.titolo).carattere(16, .grassetto).foregroundStyle(Tema.inchiostro).lineLimit(1)
                    // quelle a più mani degli altri: di chi sono
                    let chi = lista.proprietario?.nome ?? lista.sottotitolo
                    if !lista.mia, !chi.isEmpty {
                        Text("By \(chi)").carattere(13).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if presente {
                    Icona("checkmark", misura: 16, peso: .semibold)
                        .foregroundStyle(Tema.inchiostro)
                        .padding(.trailing, 10)
                } else if scelta {
                    Icona("checkmark", misura: 13, peso: .bold)
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(aspetto.accento, in: .circle)
                        .padding(.trailing, 6)
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 72)
            .contentShape(.rect)
        }
        .buttonStyle(RigaPremuta(accesa: scelta))
        .opacity(presente ? 0.55 : 1)
        .accessibilityLabel(lista.titolo)
        .accessibilityValue(presente ? "Already added" : scelta ? "Added" : "")
    }
}

/// La prima riga del foglio: il posto tratteggiato della playlist nuova, che nasce con dentro questo brano.
private struct RigaFoglioNuova: View {
    let azione: () -> Void

    var body: some View {
        Button(action: azione) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Tema.inchiostro3.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .overlay { Icona("plus", misura: 20, peso: .semibold).foregroundStyle(Tema.inchiostro2) }
                    .frame(width: 56, height: 56)
                Text("New playlist").carattere(16, .grassetto).foregroundStyle(Tema.inchiostro)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .frame(height: 72)
            .contentShape(.rect)
        }
        .buttonStyle(RigaPremuta())
        .accessibilityLabel("New playlist with this song")
    }
}

/// Una riga del foglio premuta (o appena scelta): il piano chiaro dietro, raggio 18.
private struct RigaPremuta: ButtonStyle {
    var accesa = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed || accesa ? Tema.inchiostro.opacity(0.08) : .clear,
                        in: .rect(cornerRadius: 18, style: .continuous))
            .animation(Tema.breve, value: configuration.isPressed)
    }
}

extension View {
    /// Il foglio «Add to playlist» aperto dal menu di un brano (`AppModel.branoPerPlaylist`). Sta sotto le schede e dentro
    /// il lettore grande: chi è coperto dal lettore non può aprire fogli, quindi lì `attivo` è falso.
    func sceltaPlaylistDalMenu(_ app: AppModel, attivo: Bool) -> some View {
        modifier(SceltaPlaylistDalMenu(app: app, attivo: attivo))
    }
}

private struct SceltaPlaylistDalMenu: ViewModifier {
    let app: AppModel
    let attivo: Bool
    /// La playlist nuova con questo brano: si apre quando il foglio della scelta è chiuso del tutto.
    @State private var nuovaCon: Track?

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { attivo ? app.branoPerPlaylist : nil }, set: { app.branoPerPlaylist = $0 }),
                      onDismiss: {
                          if let brano = nuovaCon { nuovaCon = nil; app.foglio = .nuovaPlaylistCon([brano]) }
                      }) { brano in
            FoglioSceltaPlaylist(brano: brano, scegli: { lista in
                app.branoPerPlaylist = nil
                Scaffale.comune.aggiungi([brano], a: lista.id, in: app)
            }, nuova: {
                nuovaCon = brano
                app.branoPerPlaylist = nil
            })
            .environment(app)
            .environment(app.aspetto)
        }
    }
}
#endif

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
        #if !os(iOS)
        let liste = scaffale.modificabili(io: app.servizi.account.account?.id)
        #endif
        let piace = app.lettore.preferiti.contains(brano.key)
        Button("Play", action: suona)
        Button("Play next") { app.lettore.riproduciDopo(brano) }
        Button("Add to queue") { app.lettore.accoda(brano) }
        #if os(iOS)
        // sull'iPhone lo stesso foglio del tasto nel lettore, al posto del sottomenu
        Button("Add to playlist…") { app.branoPerPlaylist = brano }
        #else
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
        #endif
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
