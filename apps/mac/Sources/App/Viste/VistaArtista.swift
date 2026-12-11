import PlayerModels
import SwiftUI

/// La pagina di un artista: la foto e il nome, i brani più ascoltati, i dischi, chi gli somiglia.
struct VistaArtista: View {
    let id: String

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var fermo

    @State private var pagina: PaginaArtista?
    /// Le righe scelte insieme (⌘-clic, ⇧-clic) per un'azione sola.
    @State private var selezione = SelezioneBrani()
    @State private var mancante: String?
    @State private var seguito = false
    @State private var tuttiIBrani = false
    @State private var tuttiIDischi = false
    @State private var largo: CGFloat = 1156

    private var scaffale: Scaffale { .comune }
    private var suonaDaQui: Bool { pagina?.brani.contains { $0.key == app.lettore.corrente?.key } ?? false }

    var body: some View {
        Group {
            if let mancante {
                RigaSola(mancante)
            } else {
                ScrollView {
                    if let pagina {
                        VStack(alignment: .leading, spacing: 0) {
                            intestazione(pagina)
                            comandi(pagina).padding(.top, 22)
                            VStack(alignment: .leading, spacing: 26) {
                                if !pagina.brani.isEmpty { popolari(pagina.brani) }
                                if !pagina.album.isEmpty { dischi(pagina.album) }
                                if !pagina.simili.isEmpty { simili(pagina.simili) }
                            }
                            .padding(.top, 24)
                        }
                        .misuraLarghezza($largo)
                        .padding(.horizontal, Tema.margine)
                        .padding(.top, 14)
                        .padding(.bottom, Tema.sottoLettore)
                        .transition(.opacity)
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await leggi() }
    }

    private func leggi() async {
        await scaffale.prepara(app)
        do {
            let letta = try await app.servizi.catalogo.artista(id)
            withAnimation(Tema.breve) { pagina = letta }
            seguito = ((try? await app.servizi.libreria.artistiSeguiti()) ?? []).contains { $0.id == id }
        } catch is CancellationError {
        } catch {
            mancante = (error as? Avviso)?.testo ?? "Can't open this page"
        }
    }

    private func intestazione(_ pagina: PaginaArtista) -> some View {
        Intestazione(tipo: "Artist", titolo: pagina.artista.name) {
            Copertina(url: pagina.artista.image?.ridotta(a: 500), raggio: 0).clipShape(.circle)
        } sotto: {
            Button { segui(pagina.artista) } label: {
                Gettone(icona: seguito ? "checkmark" : "plus", testo: seguito ? "Following" : "Follow")
            }
            .buttonStyle(Premuto())
            .padding(.top, 14)
        }
    }

    private func comandi(_ pagina: PaginaArtista) -> some View {
        HStack(spacing: 4) {
            PulsanteAscolta(suona: suonaDaQui && app.lettore.suona) {
                if suonaDaQui { app.lettore.alterna() } else { scaffale.suona(pagina.brani, in: app) }
            }
            .padding(.trailing, 8)
            PulsanteIcona(nome: "shuffle", etichetta: "Shuffle", misura: 15, lato: 36) { scaffale.suona(pagina.brani, casuale: true, in: app) }
        }
        .disabled(pagina.brani.isEmpty)
    }

    private func popolari(_ brani: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TitoloConAzione(titolo: "Popular", azione: brani.count > 5 ? (tuttiIBrani ? "Show less" : "Show all") : nil) {
                withAnimation(.molla(fermo: fermo)) { tuttiIBrani.toggle() }
            }
            let visti = tuttiIBrani ? brani : Array(brani.prefix(5))
            VStack(spacing: 2) {
                ForEach(Array(visti.enumerated()), id: \.element.id) { posto, brano in
                    RigaBrano(brano: brano, coda: brani, numero: posto + 1)
                }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
            .sceltaMultipla(selezione, visti.map { SelezioneBrani.Voce(id: $0.key, brano: $0) })
        }
    }

    private func dischi(_ album: [Album]) -> some View {
        let colonne = Griglia.schede(largo)
        // due file, poi il resto a richiesta
        let quanti = colonne.count * 2
        return VStack(alignment: .leading, spacing: 14) {
            TitoloConAzione(titolo: "Albums", azione: album.count > quanti ? (tuttiIDischi ? "Show less" : "Show all") : nil) {
                withAnimation(.molla(fermo: fermo)) { tuttiIDischi.toggle() }
            }
            LazyVGrid(columns: colonne, spacing: 18) {
                ForEach(tuttiIDischi ? album : Array(album.prefix(quanti))) { disco in
                    // l'artista è quello della pagina: sotto il titolo dice di più l'anno
                    SchedaRaccolta(figura: disco.artwork, sopra: disco.title, sotto: disco.year.map(String.init) ?? "",
                                   suona: { scaffale.suona(album: disco.id, in: app) }) {
                        app.vai(.album(disco.id))
                    }
                }
            }
        }
    }

    private func simili(_ artisti: [Artist]) -> some View {
        let colonne = Griglia.tondi(largo)
        return VStack(alignment: .leading, spacing: 14) {
            TitoloSezione("Similar")
            LazyVGrid(columns: colonne, spacing: 18) {
                ForEach(artisti.prefix(colonne.count)) { artista in
                    SchedaRaccolta(figura: artista.image, sopra: artista.name, tonda: true) { app.vai(.artista(artista.id)) }
                }
            }
        }
    }

    private func segui(_ artista: Artist) {
        withAnimation(Tema.breve) { seguito.toggle() }
        let ora = seguito
        Task {
            try? await app.servizi.libreria.imposta(seguito: ora, artista)
            await scaffale.cambiata(app)
        }
    }
}
