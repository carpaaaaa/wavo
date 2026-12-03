import PlayerModels
import SwiftUI

/// La barra del lettore: in basso, larga quanto la finestra, piena (niente vetro: si legge sempre, ed è uguale su
/// ogni sistema). A sinistra il brano, al centro i comandi e l'avanzamento, a destra testo, coda, jam, suono e volume.
struct LettoreBarra: View {
    let spazio: Namespace.ID

    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        let lettore = app.lettore
        HStack(spacing: 16) {
            brano(lettore)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 5) {
                comandi(lettore)
                Avanzamento(lettore: lettore)
            }
            .frame(width: 480)
            extra(lettore)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: Tema.lettoreAltezza)
        .frame(maxWidth: .infinity)
        .background(Tema.fondo)
        .overlay(alignment: .top) { Rectangle().fill(Tema.filo).frame(height: 1) }
        // in una jam, per qualche secondo, il perché di un comando che la stanza non prende: una pillola sopra la barra,
        // al centro, leggibile a ogni larghezza (accanto al titolo a 1080 non ci stava) e anche senza un brano
        .overlay(alignment: .top) {
            if let rifiuto = app.servizi.jam.rifiuto {
                Text(rifiuto).carattere(12.5, .semi).foregroundStyle(Tema.inchiostro)
                    .padding(.horizontal, 14).frame(height: 30)
                    .background(Tema.fondo, in: .capsule)
                    .overlay { Capsule().strokeBorder(Tema.filo, lineWidth: 1) }
                    .offset(y: -42)
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(Tema.breve, value: app.servizi.jam.rifiuto)
    }

    private func brano(_ lettore: Lettore) -> some View {
        HStack(spacing: 12) {
            Button {
                guard lettore.haBrano else { return }
                app.testoAperto.toggle()
            } label: {
                Group {
                    if app.testoAperto {
                        Color.clear
                    } else {
                        Copertina(url: lettore.corrente?.artwork, raggio: 8)
                            .matchedGeometryEffect(id: "copertina", in: spazio)
                    }
                }
                .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the current song")

            if let brano = lettore.corrente {
                Group {
                    if lettore.puoCercareVersioni, lettore.soloAnteprima || lettore.avviso == Lettore.nonTrovato,
                       lettore.avviso == nil || lettore.avviso == "Preview only" || lettore.avviso == Lettore.nonTrovato {
                        // suona solo l'anteprima, o non si trova: accanto all'avviso, il modo di cercare un'altra versione
                        VStack(alignment: .leading, spacing: 1) {
                            Text(brano.title).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                            HStack(spacing: 6) {
                                Text(lettore.soloAnteprima ? "Preview only" : "Not found").carattere(12, .medio).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                                Button { app.pannello = app.pannello == .versioni ? nil : .versioni } label: {
                                    Text(lettore.soloAnteprima ? "Find full version" : "Find a version").carattere(12, .semi).foregroundStyle(aspetto.accentoTesto(schema)).lineLimit(1)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Find the full version of this song")
                            }
                        }
                    } else if lettore.puoCercareVersioni, lettore.versioneAlternativa, lettore.avviso == nil {
                        // suona una versione scelta (a mano o da sola): la si può sempre cambiare
                        VStack(alignment: .leading, spacing: 1) {
                            Text(brano.title).carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
                            HStack(spacing: 6) {
                                Text(brano.artistLine).carattere(12, .medio).foregroundStyle(Tema.inchiostro2).lineLimit(1)
                                Button { app.pannello = app.pannello == .versioni ? nil : .versioni } label: {
                                    Text("Other versions").carattere(12, .semi).foregroundStyle(aspetto.accentoTesto(schema)).lineLimit(1)
                                }
                                .buttonStyle(.plain)
                                .fixedSize()
                                .accessibilityLabel("Choose another version of this song")
                            }
                        }
                    } else {
                        // se il brano non parte, al posto dell'artista c'è il perché
                        DueRighe(sopra: brano.title, sotto: lettore.avviso ?? brano.artistLine)
                    }
                }
                .frame(maxWidth: 260, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 0) {
                    PulsanteIcona(nome: lettore.correntePreferito ? "heart.fill" : "heart",
                                  etichetta: lettore.correntePreferito ? "Unlike" : "Like",
                                  colore: lettore.correntePreferito ? aspetto.accentoTesto(schema) : Tema.inchiostro2) {
                        // il cuore della barra vale come quello delle righe: arriva anche alla libreria
                        if let brano = lettore.corrente { Scaffale.comune.alternaPreferito(brano, in: app) }
                    }
                    // accanto al cuore, il brano che suona in una playlist: c'è quando c'è il cuore
                    PulsantePlaylist(brano: brano, aperto: Bindable(Scaffale.comune).sceltaNellaBarra,
                                     misura: 14, verso: .top, chiaveProva: "barra")
                }
                ReazioniRicevuteChip()
            } else {
                Text("Nothing playing").carattere(13).foregroundStyle(Tema.inchiostro3)
            }
        }
    }

    private func comandi(_ lettore: Lettore) -> some View {
        HStack(spacing: 16) {
            PulsanteIcona(nome: "shuffle", etichetta: "Shuffle", misura: 13,
                          colore: lettore.casuale ? aspetto.accentoTesto(schema) : Tema.inchiostro2) { lettore.casuale.toggle() }
            PulsanteIcona(nome: "backward.end.fill", etichetta: "Previous", misura: 13, colore: Tema.inchiostro) { lettore.indietro() }
            Button { lettore.alterna() } label: {
                Group {
                    if lettore.inCaricamento || Prova.valore("PROVA_ROTELLA") != nil {
                        Rotella(colore: Tema.fondo)
                    } else {
                        Icona(lettore.suona ? "pause.fill" : "play.fill", misura: 13, peso: .semibold)
                            .foregroundStyle(Tema.fondo)
                            // il triangolo pesa a sinistra: un filo a destra e sembra al centro
                            .offset(x: lettore.suona ? 0 : 1)
                    }
                }
                    .frame(width: 32, height: 32)
                    .background(Tema.inchiostro, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(Premuto())
            .accessibilityLabel(lettore.inCaricamento ? "Loading" : lettore.suona ? "Pause" : "Play")
            PulsanteIcona(nome: "forward.end.fill", etichetta: "Next", misura: 13, colore: Tema.inchiostro) { lettore.avanti() }
            PulsanteIcona(nome: lettore.ripeti == .uno ? "repeat.1" : "repeat", etichetta: "Repeat", misura: 13,
                          colore: lettore.ripeti == .no ? Tema.inchiostro2 : aspetto.accentoTesto(schema)) {
                lettore.ripeti = switch lettore.ripeti { case .no: .tutto; case .tutto: .uno; case .uno: .no }
            }
        }
        .frame(height: 32)
    }

    private func extra(_ lettore: Lettore) -> some View {
        @Bindable var lettore = lettore
        return HStack(spacing: 4) {
            // «Listen along»: chi seguo e chi segue me (Design/Insieme.swift), il nome di chi seguo prima. Stanno qui perché a sinistra il titolo
            // e le reazioni riempiono già la barra; con poco posto si stringono
            InsiemeChip()
                .layoutPriority(1)
            AscoltatoriChip()
                .padding(.trailing, 4)
            PulsanteIcona(nome: "quote.bubble", etichetta: "Lyrics",
                          colore: app.testoAperto ? aspetto.accentoTesto(schema) : Tema.inchiostro2) {
                guard lettore.haBrano else { return }
                app.testoAperto.toggle()
            }
            PulsanteIcona(nome: "list.bullet", etichetta: "Queue",
                          colore: app.pannello == .coda ? aspetto.accentoTesto(schema) : Tema.inchiostro2) {
                app.pannello = app.pannello == .coda ? nil : .coda
            }
            PulsanteIcona(nome: "dot.radiowaves.left.and.right", etichetta: "Jam",
                          colore: app.pannello == .jam ? aspetto.accentoTesto(schema) : Tema.inchiostro2) {
                app.pannello = app.pannello == .jam ? nil : .jam
            }
            PulsanteIcona(nome: "slider.horizontal.3", etichetta: "Sound",
                          colore: app.pagina == .suono && !app.testoAperto ? aspetto.accentoTesto(schema) : Tema.inchiostro2) { app.vai(.suono) }
            Icona(lettore.volume == 0 ? "speaker.slash" : "speaker.wave.2", misura: 13)
                .foregroundStyle(Tema.inchiostro2)
                .frame(width: 26)
                .padding(.leading, 4)
            Regolo(valore: $lettore.volume, etichetta: "Volume")
                .frame(minWidth: 36, maxWidth: 84)
        }
    }
}

/// Una barra sottile che si trascina, da 0 a 1.
struct Regolo: View {
    @Binding var valore: Double
    let etichetta: String
    @State private var sopra = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Tema.filo)
                Capsule().fill(sopra ? Tema.inchiostro : Tema.inchiostro2).frame(width: geo.size.width * min(1, max(0, valore)))
            }
            .frame(height: sopra ? 5 : 3)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                valore = Double(min(1, max(0, g.location.x / geo.size.width)))
            })
            .onHover { sopra = $0 }
            .animation(Tema.breve, value: sopra)
        }
        .frame(height: 14)
        .accessibilityElement()
        .accessibilityLabel(etichetta)
        .accessibilityValue("\(Int(valore * 100)) percent")
        .accessibilityAdjustableAction { verso in
            valore = min(1, max(0, valore + (verso == .increment ? 0.05 : -0.05)))
        }
    }
}

/// La riga dell'avanzamento: tempo, barra che si può trascinare, durata.
struct Avanzamento: View {
    let lettore: Lettore

    @State private var trascinata: Double?
    @State private var sopra = false

    var body: some View {
        HStack(spacing: 9) {
            Text((trascinata ?? lettore.posizione).comeTempo)
                .frame(width: 34, alignment: .trailing)
            GeometryReader { geo in
                let quota = lettore.durata > 0 ? (trascinata ?? lettore.posizione) / lettore.durata : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Tema.filo)
                    Capsule().fill(Tema.inchiostro).frame(width: max(0, geo.size.width * min(1, quota)))
                }
                .frame(height: sopra || trascinata != nil ? 5 : 3)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard lettore.durata > 0 else { return }
                        trascinata = Double(min(1, max(0, g.location.x / geo.size.width))) * lettore.durata
                    }
                    .onEnded { _ in
                        if let trascinata { lettore.cerca(a: trascinata) }
                        trascinata = nil
                    })
                .onHover { sopra = $0 }
                .animation(Tema.breve, value: sopra)
            }
            .frame(height: 12)
            Text(lettore.durata.comeTempo)
                .frame(width: 34, alignment: .leading)
        }
        .carattere(10.5)
        .monospacedDigit()
        .foregroundStyle(Tema.inchiostro3)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(lettore.posizione.comeTempo) of \(lettore.durata.comeTempo)")
    }
}
