import PlayerModels
import SwiftUI

/// La radio di un brano: lui per primo, poi canzoni simili scelte dal catalogo. Si apre da «Play radio» nel menu di un
/// brano, che la fa anche partire; da qui si riascolta, si mescola, si sceglie un brano o se ne scelgono tanti.
struct VistaRadio: View {
    let seme: Track

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var fermo

    /// I brani della radio: nil finché arrivano, vuota se il catalogo non ha risposto.
    @State private var brani: [Track]?
    @State private var selezione = SelezioneBrani()
    /// Cresce a ogni «Try again»: rifà la domanda.
    @State private var giro = 0

    private var scaffale: Scaffale { .comune }
    private var suonaDaQui: Bool { brani?.contains { $0.key == app.lettore.corrente?.key } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                intestazione
                comandi.padding(.top, 22)
                elenco.padding(.top, 14)
            }
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: giro) {
            let trovati = await app.radio(di: seme)
            withAnimation(.molla(fermo: fermo)) { brani = trovati }
        }
    }

    private var intestazione: some View {
        Intestazione(tipo: "Song radio", titolo: seme.title) {
            CopertinaViva(url: seme.artwork?.ridotta(a: 500), raggio: 14)
        } sotto: {
            Button {
                if let id = seme.artists.first?.id { app.vai(.artista(id)) }
            } label: {
                Text(seme.artistLine).carattere(15, .semi).foregroundStyle(Tema.inchiostro).lineLimit(1).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(seme.artists.first?.id == nil)
            .padding(.top, 6)
            .accessibilityLabel("Go to \(seme.artistLine)")
            Text("Starts with this song, then plays songs like it")
                .carattere(13)
                .foregroundStyle(Tema.inchiostro2)
                .padding(.top, 8)
        }
    }

    private var comandi: some View {
        let pronti = brani ?? []
        return HStack(spacing: 4) {
            PulsanteAscolta(suona: suonaDaQui && app.lettore.suona) {
                if suonaDaQui { app.lettore.alterna() } else { scaffale.suona(pronti, in: app) }
            }
            .padding(.trailing, 8)
            PulsanteIcona(nome: "shuffle", etichetta: "Shuffle", misura: 15, lato: 36) { scaffale.suona(pronti, casuale: true, in: app) }
            Spacer(minLength: 0)
        }
        .disabled(pronti.isEmpty)
        .opacity(pronti.isEmpty ? 0.4 : 1)
    }

    @ViewBuilder private var elenco: some View {
        if let brani, brani.isEmpty {
            VStack(spacing: 14) {
                Text("Couldn't find songs like this one right now").carattere(13).foregroundStyle(Tema.inchiostro2)
                Pillola(titolo: "Try again", quieta: true) { self.brani = nil; giro += 1 }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 60)
        } else if let brani {
            LazyVStack(spacing: 2) {
                ForEach(Array(brani.enumerated()), id: \.element.key) { posto, brano in
                    RigaBrano(brano: brano, coda: brani, numero: posto + 1)
                }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
            .sceltaMultipla(selezione, brani.map { SelezioneBrani.Voce(id: $0.key, brano: $0) })
        } else {
            VStack(spacing: 2) {
                ForEach(0..<8, id: \.self) { _ in RigaInArrivo() }
            }
            .padding(.horizontal, -RigaBrano.sporgenza)
        }
    }
}
