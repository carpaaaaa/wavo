import PlayerModels
import SwiftUI

/// La finestra: una fila di icone a sinistra, i contenuti su un piano unico, la barra del lettore in basso,
/// larga quanto la finestra e piena: i contenuti finiscono sopra di lei.
struct Finestra: View {
    @Environment(AppModel.self) private var app
    @Namespace private var spazio

    var body: some View {
        if app.servizi.account.account == nil {
            VistaAccesso()
        } else if app.servizi.account.account?.scegliHandle == true {
            VistaSceltaHandle()
        } else {
            finestra
        }
    }

    private var finestra: some View {
        ZStack(alignment: .bottom) {
          HStack(spacing: 0) {
            Binario()
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    BarraAlta()
                    pagina
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // se c'è posto per la lastra degli amici accanto alla classifica (cambia solo quando passa la soglia)
                .onGeometryChange(for: Bool.self) { $0.size.width >= AppModel.larghezzaPerLastra } action: { app.paginaLarga = $0 }
                .overlay(alignment: .topTrailing) {
                    // una lastra alla volta: con la coda o la jam aperte, quella degli amici si fa da parte. Sulla Home
                    // sempre; sulla classifica solo con la finestra larga abbastanza
                    if app.pagina == .home || (app.pagina == .classifica && app.paginaLarga), app.amiciAperti, !app.testoAperto, app.pannello == nil {
                        LastraAmici()
                            .padding(.top, 70)
                            .padding(.trailing, 16)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
                    }
                }

                if app.testoAperto {
                    VistaTesto(spazio: spazio)
                        .transition(.opacity)
                }

            }
          }
          // le lastre che si aprono dalla barra: la coda e la jam, in basso a destra sopra la barra
          if let pannello = app.pannello {
              Group {
                  switch pannello {
                  case .coda: PannelloCoda()
                  case .jam: PannelloJam()
                  case .versioni: PannelloVersioni()
                  }
              }
              .frame(maxWidth: .infinity, alignment: .trailing)
              .padding(.trailing, 16)
              .padding(.bottom, Tema.lettoreAltezza + 12)
              .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
          }
          // l'importazione che va avanti a foglio chiuso: in basso a sinistra sopra la barra, fuori dalla fila delle playlist
          if let importo = app.importo {
              BarraImporto(importo: importo)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(.leading, Tema.binario + 16)
                  .padding(.bottom, Tema.lettoreAltezza + 12)
                  .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomLeading)))
          }
          LettoreBarra(spazio: spazio)
        }
        .background(Tema.fondo)
        .animation(Tema.molla, value: app.importo?.fase)
        .animation(Tema.molla, value: app.importo == nil)
        .animation(Tema.molla, value: app.pannello)
        #if DEBUG
        // per le catture: `PROVA_BARRA=corsa:0.42|finito|fallito` tiene accesa la barra dell'importazione
        .onAppear {
            guard let prova = Prova.valore("PROVA_BARRA"), app.importo == nil else { return }
            let i = ImportoInCorso()
            if prova.hasPrefix("corsa") {
                i.quota = Double(prova.split(separator: ":").last ?? "0.42") ?? 0.42
                i.voce = "Heroes, David Bowie"
            } else if prova == "finito" {
                i.esito = EsitoImportazione(liste: (0..<17).map { .init(id: "\($0)", nome: "Lista \($0)", trovati: 20, incerti: 0, mancanti: 0) },
                                            avvisi: [], incerti: [.init(id: "x", lista: "Lista 1", cercato: "Clocks", candidati: [])])
                i.fase = .finito
            } else {
                i.fase = .fallito("The server is busy right now. Try again in a moment.")
            }
            app.importo = i
        }
        #endif
        .onChange(of: app.suono.dissolvenza) { app.aggiornaSuono() }
        .onChange(of: app.suono.albumSenzaPause) { app.aggiornaSuono() }
        .onChange(of: app.suono.volume) { app.aggiornaSuono() }
        .onChange(of: app.suono.guadagni) { app.aggiornaSuono() }
        .onChange(of: app.suono.equalizzatore) { app.aggiornaSuono() }
        .onChange(of: app.suono.ricordaPerUscita) { app.aggiornaSuono() }
        .onChange(of: app.suono.equalizzatoreWeb) { app.aggiornaSuono() }
        .sheet(item: Bindable(app).foglio) { foglio in
            Group {
                switch foglio {
                case .modificaProfilo: FoglioModificaProfilo()
                case .importa: FoglioImporta()
                case .nuovaPlaylist: FoglioPlaylist(id: nil)
                case .nuovaPlaylistCon(let brani): FoglioPlaylist(id: nil, brani: brani)
                case .modificaPlaylist(let id): FoglioPlaylist(id: id)
                }
            }
            .environment(app)
            .environment(app.aspetto)
        }
        .ignoresSafeArea()
        .animation(Tema.molla, value: app.testoAperto)
        .animation(Tema.molla, value: app.amiciAperti)
    }

    @ViewBuilder private var pagina: some View {
        switch app.pagina {
        case .home: VistaHome()
        case .cerca: VistaCerca()
        case .libreria: VistaLibreria()
        case .amici: VistaAmici()
        case .classifica: VistaClassifica()
        case .suono: VistaSuono()
        case .profilo: VistaProfilo()
        case .impostazioni: VistaImpostazioni()
        case .playlist(let id): VistaRaccolta(tipo: .playlist, id: id).id(id)
        case .album(let id): VistaRaccolta(tipo: .album, id: id).id(id)
        case .artista(let id): VistaArtista(id: id).id(id)
        case .persona(let handle): VistaPersona(handle: handle).id(handle)
        case .annoInMusica: VistaAnnoInMusica()
        case .genere(let genere): VistaGenere(genere: genere).id(genere.id)
        case .stanze: VistaStanze()
        case .stazioni: VistaStazioni()
        case .radio(let brano): VistaRadio(seme: brano).id(brano.key)
        }
    }
}

/// Una pagina non ancora costruita: dice cosa ci sarà.
struct InArrivo: View {
    let titolo: String

    init(_ titolo: String) { self.titolo = titolo }

    var body: some View {
        VStack(spacing: 6) {
            Text(titolo).carattere(21, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro)
            Text("In the works").carattere(13).foregroundStyle(Tema.inchiostro2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// La fila di icone a sinistra: le pagine, poi le playlist come copertine.
struct Binario: View {
    @Environment(AppModel.self) private var app

    private let voci: [(AppModel.Pagina, String, String)] = [
        (.home, "house", "Home"),
        (.cerca, "magnifyingglass", "Search"),
        (.libreria, "rectangle.stack", "Library"),
        (.amici, "person.2", "Friends"),
        // le stanze pubbliche: la stessa icona del pulsante della jam nella barra del lettore
        (.stanze, "dot.radiowaves.left.and.right", "Rooms"),
        // le stazioni: una radio vera, non le onde (quelle sono delle stanze)
        (.stazioni, "radio", "Radio"),
        (.classifica, "trophy", "Leaderboard"),
    ]

    var body: some View {
        VStack(spacing: 6) {
            // lo spazio dei tre pulsanti della finestra
            Color.clear.frame(height: 44)
            ForEach(voci, id: \.0) { voce in
                VoceBinario(icona: voce.1, etichetta: voce.2, attiva: app.pagina == voce.0 && !app.testoAperto) {
                    app.vai(voce.0)
                }
                .overlay(alignment: .topTrailing) { if voce.0 == .amici { BadgeNovita() } }
            }
            Rectangle().fill(Tema.filo).frame(width: 24, height: 1).padding(.vertical, 6)
            ScrollView(.vertical, showsIndicators: false) {
                // il fondo di ognuna sta dentro i suoi 44 punti: lo scorrimento non taglia niente
                VStack(spacing: 0) {
                    ForEach(app.playlist) { lista in
                        PlaylistBinario(nome: lista.nome, copertina: lista.copertina,
                                        aperta: app.pagina == .playlist(lista.id) && !app.testoAperto) {
                            app.vai(.playlist(lista.id))
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            VoceBinario(icona: "gearshape", etichetta: "Settings", attiva: app.pagina == .impostazioni && !app.testoAperto) {
                app.vai(.impostazioni)
            }
            // sopra la barra del lettore
            .padding(.bottom, Tema.lettoreAltezza + 12)
        }
        .frame(width: Tema.binario)
    }
}

struct VoceBinario: View {
    let icona: String
    let etichetta: String
    let attiva: Bool
    let azione: () -> Void

    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            Icona(icona, misura: 15)
                .foregroundStyle(attiva ? Tema.inchiostro : Tema.inchiostro2)
                .frame(width: 40, height: 40)
                .background(attiva || sopra ? Tema.piano : .clear, in: .rect(cornerRadius: 12, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .accessibilityLabel(etichetta)
        .help(etichetta)
    }
}

/// Una playlist nella fila a sinistra: la copertina, col piano dietro quando è aperta o sotto il puntatore, come le
/// pagine sopra. Prima quella aperta aveva un filo chiaro attorno, bocciato da carpa («sto bordo che fa schifo»).
struct PlaylistBinario: View {
    let nome: String
    let copertina: URL?
    let aperta: Bool
    let azione: () -> Void

    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            Copertina(url: copertina, raggio: 10)
                .frame(width: 36, height: 36)
                .padding(4)
                // concentrico alla copertina: 10 + 4 di distanza
                .background(aperta || sopra ? Tema.piano : .clear, in: .rect(cornerRadius: 14, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .help(nome)
        .accessibilityLabel(nome)
        .accessibilityAddTraits(aperta ? .isSelected : [])
    }
}

/// In alto: indietro e avanti, il campo di ricerca al centro, il profilo a destra.
struct BarraAlta: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        ZStack {
            HStack(spacing: 8) {
                tondo("chevron.left", "Back", attivo: app.puoIndietro || app.testoAperto) { app.indietro() }
                tondo("chevron.right", "Forward", attivo: app.puoAvanti) { app.avanti() }
                Spacer()
                Button { app.vai(.profilo) } label: {
                    HStack(spacing: 8) {
                        Avatar(url: app.profilo?.foto, nome: app.profilo?.nome ?? "", lato: 28, colore: app.aspetto.accento)
                        Text(app.profilo?.nome ?? "Profile").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
                    }
                    .padding(.leading, 3).padding(.trailing, 12)
                    .frame(height: 34)
                    .background(Tema.piano, in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(Premuto())
                .accessibilityLabel("Profile")
            }
            HStack(spacing: 9) {
                Icona("magnifyingglass", misura: 13).foregroundStyle(Tema.inchiostro3)
                TextField("Songs, artists, playlists, @friends", text: $app.ricerca)
                    .textFieldStyle(.plain)
                    .carattere(13)
                    .foregroundStyle(Tema.inchiostro)
                    .onSubmit { app.vai(.cerca) }
            }
            .padding(.horizontal, 14)
            .frame(width: 420, height: 38)
            .background(Tema.piano, in: .capsule)
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private func tondo(_ icona: String, _ etichetta: String, attivo: Bool, _ azione: @escaping () -> Void) -> some View {
        Button(action: azione) {
            Icona(icona, misura: 12, peso: .semibold)
                .foregroundStyle(attivo ? Tema.inchiostro2 : Tema.inchiostro3.opacity(0.6))
                .frame(width: 28, height: 28)
                .background(Tema.piano, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(Premuto())
        .disabled(!attivo)
        .accessibilityLabel(etichetta)
    }
}
