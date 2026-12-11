import PlayerModels
import SwiftUI

/// La libreria: le playlist, i brani col cuore, gli album salvati, gli artisti seguiti.
struct VistaLibreria: View {
    @Environment(AppModel.self) private var app

    @State private var playlist: [Raccolta] = []
    /// Le righe scelte insieme (⌘-clic, ⇧-clic) per un'azione sola.
    @State private var selezione = SelezioneBrani()
    @State private var brani: [Track] = []
    @State private var album: [Album] = []
    @State private var artisti: [Artist] = []
    @State private var letta = false
    @State private var largo: CGFloat = 1156

    private var scaffale: Scaffale { .comune }

    var body: some View {
        @Bindable var scaffale = scaffale
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Library")
                    .carattere(30, .extra, stretto: -0.03)
                    .foregroundStyle(Tema.inchiostro)
                HStack(spacing: 8) {
                    Segmenti(voci: [(Scaffale.Scheda.playlist, "Playlists"), (.brani, "Songs"), (.album, "Albums"), (.artisti, "Artists")],
                             scelta: $scaffale.scheda)
                        .frame(width: 372)
                        // il fondo dei segmenti è quello della pagina: un filo lo fa leggere come un comando
                        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tema.filo) }
                    Spacer()
                    if scaffale.scheda == .brani, !brani.isEmpty {
                        Pillola(titolo: "Shuffle", quieta: true) { scaffale.suona(brani, casuale: true, in: app) }
                        Pillola(titolo: "Play") { scaffale.suona(brani, in: app) }
                    }
                }
                .frame(height: 34)
                .padding(.top, 14)

                Group {
                    switch scaffale.scheda {
                    case .playlist: schedaPlaylist
                    case .brani: schedaBrani
                    case .album: schedaAlbum
                    case .artisti: schedaArtisti
                    }
                }
                .padding(.top, 22)
                .opacity(letta ? 1 : 0)
            }
            .misuraLarghezza($largo)
            .padding(.horizontal, Tema.margine)
            .padding(.top, 8)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .task(id: [scaffale.versione, scaffale.cuori]) { await leggi() }
        // il cuore nella barra del lettore non passa dalla libreria: lo si raccoglie qui
        .task(id: app.lettore.preferiti) { await scaffale.allineaPreferiti(app) }
    }

    private func leggi() async {
        await scaffale.prepara(app)
        let libreria = app.servizi.libreria
        let liste = (try? await libreria.playlist()) ?? []
        let amati = (try? await libreria.preferiti()) ?? []
        let dischi = (try? await libreria.albumSalvati()) ?? []
        let seguiti = (try? await libreria.artistiSeguiti()) ?? []
        withAnimation(Tema.breve) {
            // le fissate in cima
            playlist = Scaffale.ordina(liste); brani = amati; album = dischi; artisti = seguiti
            letta = true
        }
    }

    // MARK: Schede

    private var schedaPlaylist: some View {
        LazyVGrid(columns: Griglia.schede(largo), spacing: 18) {
            NuovaPlaylist { app.foglio = .nuovaPlaylist }
            ForEach(playlist) { lista in
                SchedaRaccolta(figura: lista.figura, sopra: lista.titolo, sotto: lista.sottotitolo,
                               suona: lista.voci.isEmpty ? nil : { scaffale.suona(lista.voci.map(\.brano), in: app) },
                               // le mie si possono fissare in cima, fino a tre
                               fissa: lista.mia ? { scaffale.fissa(lista, !lista.fissata, in: app) } : nil,
                               fissata: lista.fissata, puoFissare: scaffale.puoFissare(lista)) {
                    app.vai(.playlist(lista.id))
                }
            }
        }
    }

    @ViewBuilder private var schedaBrani: some View {
        if brani.isEmpty {
            vuota("Songs you like show up here")
        } else {
            LazyVStack(spacing: 2) {
                ForEach(brani) { brano in
                    RigaBrano(brano: brano, coda: brani)
                }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
            .sceltaMultipla(selezione, brani.map { SelezioneBrani.Voce(id: $0.key, brano: $0) })
        }
    }

    @ViewBuilder private var schedaAlbum: some View {
        if album.isEmpty {
            vuota("Albums you add to your library show up here")
        } else {
            LazyVGrid(columns: Griglia.schede(largo), spacing: 18) {
                ForEach(album) { disco in
                    SchedaRaccolta(figura: disco.artwork, sopra: disco.title, sotto: disco.artistLine,
                                   suona: { scaffale.suona(album: disco.id, in: app) }) {
                        app.vai(.album(disco.id))
                    }
                }
            }
        }
    }

    @ViewBuilder private var schedaArtisti: some View {
        if artisti.isEmpty {
            vuota("Artists you follow show up here")
        } else {
            LazyVGrid(columns: Griglia.tondi(largo), spacing: 22) {
                ForEach(artisti) { artista in
                    SchedaRaccolta(figura: artista.image, sopra: artista.name, tonda: true) { app.vai(.artista(artista.id)) }
                }
            }
        }
    }

    private func vuota(_ testo: String) -> some View {
        Text(testo)
            .carattere(13)
            .foregroundStyle(Tema.inchiostro2)
            .frame(maxWidth: .infinity)
            .padding(.top, 150)
    }
}

/// La prima tessera delle playlist: un posto vuoto, tratteggiato, che ne apre una nuova.
private struct NuovaPlaylist: View {
    let azione: () -> Void

    @State private var sopra = false

    var body: some View {
        Button(action: azione) {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: Tema.raggioCopertina, style: .continuous)
                    .fill(Tema.piano.opacity(sopra ? 1 : 0))
                    .overlay {
                        RoundedRectangle(cornerRadius: Tema.raggioCopertina, style: .continuous)
                            .strokeBorder(Tema.inchiostro3.opacity(sopra ? 0 : 0.7), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                    }
                    .overlay { Icona("plus", misura: 15).foregroundStyle(sopra ? Tema.inchiostro : Tema.inchiostro2) }
                    .aspectRatio(1, contentMode: .fit)
                Text("New playlist").carattere(13, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(Premuto())
        .onHover { sopra = $0 }
        .animation(Tema.breve, value: sopra)
        .accessibilityLabel("New playlist")
    }
}
