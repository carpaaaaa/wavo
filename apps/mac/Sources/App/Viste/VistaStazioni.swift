import PlayerModels
import SwiftUI

/// La pagina Radio («Su misura», tavola del 13 dic): in cima «Your station», la radio dei miei artisti, su un mosaico
/// di copertine che scivola piano; sotto i mood e le stazioni di genere, prima quelle più vicine ai miei gusti. Una
/// tessera premuta fa partire la stazione. Sul Mac si apre dal binario, sull'iPhone dalla fila «Radio» nella Home.
struct VistaStazioni: View {
    @Environment(AppModel.self) private var app
    @State private var largo: CGFloat = 760

    private var stazioni: Stazioni { app.stazioni }

    /// Quante tessere in una fila: sull'iPhone due; sul Mac quante ce ne stanno (mai più strette di 150), ma scelte
    /// così che le file siano piene (sei mood stanno in una fila da sei o in due da tre, mai cinque e una da sola).
    private func colonne(_ quante: Int) -> Int {
        #if os(iOS)
        return 2
        #else
        let massimo = max(2, Griglia.colonne(largo, minimo: 150, spazio: 12))
        return (2...massimo).reversed().first { quante % $0 == 0 } ?? massimo
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Radio")
                    .carattere(34, .extra, stretto: -0.03)
                    .foregroundStyle(Tema.inchiostro)
                    .accessibilityAddTraits(.isHeader)
                EroeTua(largo: largo).padding(.top, 18)
                gruppo("Moods for you", stazioni.moodVisibili).padding(.top, 30)
                gruppo("More stations", stazioni.generiVisibili).padding(.top, 30)
            }
            .misuraLarghezza($largo)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tema.margine)
            .padding(.top, 14)
            .padding(.bottom, Tema.sottoLettore)
        }
        .scrollIndicators(.never)
        .task { await stazioni.prepara(app) }
    }

    @ViewBuilder private func gruppo(_ titolo: String, _ elenco: [Stazione]) -> some View {
        if !elenco.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(titolo)
                    .carattere(21, .extra, stretto: -0.02)
                    .foregroundStyle(Tema.inchiostro)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: colonne(elenco.count)), spacing: 12) {
                    ForEach(elenco) { stazione in
                        TesseraStazione(stazione: stazione, altezza: 132, raggio: 20, nome: 19, conArtisti: true)
                    }
                }
            }
        }
    }
}

/// «Your station»: un mosaico di copertine dei brani della stazione, scurito, con il nome, i tre artisti da cui nasce
/// e Play. Tutto il riquadro è il pulsante.
private struct EroeTua: View {
    let largo: CGFloat

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var fermo
    @State private var deriva = false

    private var stazioni: Stazioni { app.stazioni }
    private var pronta: Bool { !stazioni.tua.isEmpty }
    private var colonne: Int { largo > 600 ? 4 : 2 }
    private var suona: Bool { stazioni.suona(Stazioni.tuaId, app) }

    var body: some View {
        Button { stazioni.suonaTua(in: app) } label: {
            ZStack {
                mosaico
                Color(hex: 0x0C0C0C).opacity(0.58)
                VStack(spacing: 6) {
                    Text("Your station")
                        .carattere(28, .extra, stretto: -0.02)
                    Text(stazioni.artistiTua.joined(separator: ", "))
                        .carattere(14)
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                        .opacity(stazioni.artistiTua.isEmpty ? 0 : 1)
                    HStack(spacing: 8) {
                        Icona(suona ? "speaker.wave.2.fill" : "play.fill", misura: 14, peso: .bold)
                        Text(suona ? "Playing" : "Play").carattere(15, .grassetto)
                    }
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .background(app.aspetto.accento, in: .capsule)
                    .padding(.top, 12)
                    .opacity(pronta ? 1 : 0.5)
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            }
            .frame(height: 214)
            .frame(maxWidth: .infinity)
            .clipShape(.rect(cornerRadius: 24, style: .continuous))
            .contentShape(.rect(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(Premuto())
        .disabled(!pronta || !stazioni.disponibile(app))
        .accessibilityLabel("Your station")
        .accessibilityValue(stazioni.artistiTua.joined(separator: ", "))
        .accessibilityHint("Plays a radio made from the artists you listen to most")
        .onAppear { if !fermo { withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { deriva = true } } }
    }

    /// Le copertine in due file; finché non arrivano, il fondo scuro.
    private var mosaico: some View {
        let copertine = stazioni.copertineTua
        return GeometryReader { spazio in
            let lato = spazio.size.width / CGFloat(colonne)
            let alto = spazio.size.height / 2
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<2, id: \.self) { fila in
                    GridRow {
                        ForEach(0..<colonne, id: \.self) { colonna in
                            let posto = fila * colonne + colonna
                            Group {
                                if copertine.isEmpty {
                                    Color(hex: 0x2A2928)
                                } else {
                                    Copertina(url: copertine[posto % copertine.count].ridotta(a: 500), raggio: 0)
                                }
                            }
                            .frame(width: lato, height: alto)
                        }
                    }
                }
            }
            // il mosaico scivola piano, come sulla tavola: un po' più grande e un po' più in là, avanti e indietro
            .scaleEffect(deriva ? 1.14 : 1.04)
            .offset(x: deriva ? -10 : 0, y: deriva ? -6 : 0)
        }
        .background(Color(hex: 0x2A2928))
        .animation(Tema.breve, value: copertine)
    }
}

/// Una stazione: la copertina di un suo brano sfocata, il nome al centro e, sulla pagina Radio, due artisti.
struct TesseraStazione: View {
    let stazione: Stazione
    var altezza: CGFloat
    var raggio: CGFloat
    var nome: CGFloat
    var conArtisti: Bool

    @Environment(AppModel.self) private var app

    private var stazioni: Stazioni { app.stazioni }

    var body: some View {
        let artisti = stazioni.artisti(stazione)
        let suona = stazioni.suona(stazione.id, app)
        Button { stazioni.suona(stazione, in: app) } label: {
            ZStack {
                // finché la copertina non arriva, un fondo scuro: il testo bianco si legge anche col tema chiaro
                ZStack {
                    Color(hex: 0x2A2928)
                    if let url = stazioni.copertina(stazione) {
                        Copertina(url: url.ridotta(a: 250), raggio: 0)
                            .scaleEffect(1.4)
                            .blur(radius: 16)
                            .saturation(1.5)
                            .transition(.opacity)
                    }
                }
                // disegnata in un pezzo solo, come lo sfondo del testo: la sfocatura c'è sempre, anche sul Mac
                .drawingGroup()
                // un velo un po' più scuro della tavola (0,3): sulle copertine chiare il bianco si perdeva
                Color(hex: 0x0A0A0A).opacity(0.38)
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        if suona { Icona("speaker.wave.2.fill", misura: nome * 0.7, peso: .bold) }
                        Text(stazione.nome)
                            .carattere(nome, .extra, stretto: -0.01)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    if conArtisti {
                        Text(artisti.joined(separator: ", "))
                            .carattere(12)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                            .opacity(artisti.isEmpty ? 0 : 1)
                    }
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.25), radius: 8)
                .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity)
            .frame(height: altezza)
            .clipShape(.rect(cornerRadius: raggio, style: .continuous))
            .contentShape(.rect(cornerRadius: raggio, style: .continuous))
            .animation(Tema.breve, value: stazioni.copertina(stazione))
        }
        .buttonStyle(Premuto())
        .disabled(!stazioni.disponibile(app))
        .opacity(stazioni.disponibile(app) ? 1 : 0.45)
        .accessibilityLabel("\(stazione.nome) radio")
        .accessibilityValue(suona ? "Playing" : artisti.joined(separator: ", "))
        .accessibilityHint("Plays this station")
    }
}
