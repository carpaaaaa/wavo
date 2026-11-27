import PlayerModels
import SwiftUI

/// La Home: da dove riprendere e cosa c'è di nuovo per te.
struct VistaHome: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TitoloSezione("Jump back in")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(app.riprendi.prefix(6)) { album in
                        TesseraAlbum(album: album)
                    }
                }
                TitoloSezione("Made for you").padding(.top, 10)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 4), spacing: 18) {
                    ForEach(app.perTe.prefix(8)) { brano in
                        SchedaBrano(brano: brano) { app.lettore.suona(brano, coda: app.perTe) }
                    }
                }
            }
            .padding(.leading, Tema.margine)
            // la lastra degli amici sta sopra a destra: i contenuti le lasciano il posto
            .padding(.trailing, app.amiciAperti ? 286 : Tema.margine)
            .padding(.top, 8)
            // spazio per la barra del lettore
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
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

/// Una scheda: copertina grande, titolo e artista. Si preme per ascoltare.
struct SchedaBrano: View {
    let brano: Track
    let azione: () -> Void
    @State private var sopra = false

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
        .onHover { sopra = $0 }
        .animation(Tema.breve, value: sopra)
        .accessibilityLabel("\(brano.title), \(brano.artistLine)")
    }
}

/// La lastra di vetro degli amici: chi ascolta cosa, e gli inviti alle jam.
struct LastraAmici: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema

    var body: some View {
        Lastra(raggio: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Friends listening").carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
                    .padding(.horizontal, 4).padding(.bottom, 6)
                ForEach(app.amici) { amico in
                    HStack(spacing: 10) {
                        Avatar(url: amico.foto, nome: amico.nome, lato: 34, colore: Color(hex: amico.colore))
                        DueRighe(sopra: amico.nome, sotto: amico.brano.map { "\($0.title), \($0.artistLine)" } ?? "Paused")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if amico.suona { Barre(colore: aspetto.accentoTesto(schema)) }
                    }
                    .padding(.vertical, 5).padding(.horizontal, 4)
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
