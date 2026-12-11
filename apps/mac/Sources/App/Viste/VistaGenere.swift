import PlayerCore
import PlayerModels
import SwiftUI

/// La pagina di un genere: i brani, i dischi e gli artisti più ascoltati adesso in quel genere.
struct VistaGenere: View {
    let genere: Genre

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var fermo

    @State private var letto: Charts?
    /// Le righe scelte insieme (⌘-clic, ⇧-clic) per un'azione sola.
    @State private var selezione = SelezioneBrani()
    @State private var mancante: String?
    @State private var tuttiIBrani = false
    @State private var largo: CGFloat = 1156

    private var scaffale: Scaffale { .comune }
    private var suonaDaQui: Bool { letto?.tracks.contains { $0.key == app.lettore.corrente?.key } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                intestazione
                if let letto {
                    comandi(letto).padding(.top, 20)
                    VStack(alignment: .leading, spacing: 26) {
                        if !letto.tracks.isEmpty { brani(letto.tracks) }
                        if !letto.albums.isEmpty { dischi(letto.albums) }
                        if !letto.artists.isEmpty { artisti(letto.artists) }
                    }
                    .padding(.top, 24)
                    .transition(.opacity)
                } else if let mancante {
                    RigaSola(mancante).padding(.top, 60)
                } else {
                    Rotella(colore: Tema.inchiostro3).frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .misuraLarghezza($largo)
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await leggi() }
    }

    private func leggi() async {
        do {
            let lette = try await app.nucleo.catalogo.genreCharts(id: genere.id, limit: 50)
            withAnimation(Tema.breve) { letto = lette }
        } catch is CancellationError {
        } catch {
            mancante = "Can't open this genre right now"
        }
    }

    /// Un riquadro pieno col nome al centro, come la tessera da cui si arriva.
    private var intestazione: some View {
        Text(genere.name)
            .carattere(34, .extra, stretto: -0.03)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 140)
            .background(ColoreGenere.colore(genere), in: .rect(cornerRadius: 22, style: .continuous))
            .accessibilityAddTraits(.isHeader)
    }

    private func comandi(_ letto: Charts) -> some View {
        HStack(spacing: 4) {
            PulsanteAscolta(suona: suonaDaQui && app.lettore.suona) {
                if suonaDaQui { app.lettore.alterna() } else { scaffale.suona(letto.tracks, in: app) }
            }
            .padding(.trailing, 8)
            PulsanteIcona(nome: "shuffle", etichetta: "Shuffle", misura: 15, lato: 36) { scaffale.suona(letto.tracks, casuale: true, in: app) }
        }
        .disabled(letto.tracks.isEmpty)
    }

    private func brani(_ brani: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TitoloConAzione(titolo: "Top songs", azione: brani.count > 10 ? (tuttiIBrani ? "Show less" : "Show all") : nil) {
                withAnimation(.molla(fermo: fermo)) { tuttiIBrani.toggle() }
            }
            let visti = tuttiIBrani ? brani : Array(brani.prefix(10))
            VStack(spacing: 2) {
                ForEach(Array(visti.enumerated()), id: \.offset) { posto, brano in
                    RigaBrano(brano: brano, coda: brani, numero: posto + 1, idRiga: "\(posto)")
                }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
            .sceltaMultipla(selezione, visti.enumerated().map { SelezioneBrani.Voce(id: "\($0.offset)", brano: $0.element) })
        }
    }

    private func dischi(_ album: [Album]) -> some View {
        let colonne = Griglia.schede(largo)
        return VStack(alignment: .leading, spacing: 14) {
            TitoloSezione("Top albums")
            LazyVGrid(columns: colonne, spacing: 18) {
                ForEach(album.prefix(colonne.count * 2)) { disco in
                    SchedaRaccolta(figura: disco.artwork, sopra: disco.title, sotto: disco.artistLine,
                                   suona: { scaffale.suona(album: disco.id, in: app) }) { app.vai(.album(disco.id)) }
                }
            }
        }
    }

    private func artisti(_ artisti: [Artist]) -> some View {
        let colonne = Griglia.tondi(largo)
        return VStack(alignment: .leading, spacing: 14) {
            TitoloSezione("Top artists")
            LazyVGrid(columns: colonne, spacing: 18) {
                ForEach(artisti.prefix(colonne.count)) { artista in
                    SchedaRaccolta(figura: artista.image, sopra: artista.name, tonda: true) { app.vai(.artista(artista.id)) }
                }
            }
        }
    }
}
