import PlayerModels
import SwiftUI

/// Il brano in corso a tutta pagina: copertina grande a sinistra, testo che si accende parola per parola a destra.
/// Si apre dalla copertina del lettore, che diventa quella grande.
struct VistaTesto: View {
    let spazio: Namespace.ID

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var schema

    var body: some View {
        let lettore = app.lettore
        // senza testo (a ricerca finita) la copertina sta al centro e più grande; il valore di prova serve agli scatti
        let senzaTesto = lettore.senzaTesto || Prova.valore("PROVA_SENZA_TESTO") != nil
        GeometryReader { geo in
            // Col testo la copertina prende l'altezza che c'è e il testo sta nella metà di destra. Senza, sta al centro e
            // prende tutto quello che l'altezza lascia (meno la barra del lettore e il posto per titolo e artista).
            let lato = senzaTesto
                ? max(160, min(geo.size.height - Tema.lettoreAltezza - 120, geo.size.width * 0.62, 720))
                : min(geo.size.height - 250 - 8, geo.size.width * 0.40, 520)
            // una vista sola per la copertina: cambia misura e posto, e il testo entra o esce di fianco
            HStack(alignment: .center, spacing: 0) {
                VStack(alignment: senzaTesto ? .center : .leading, spacing: senzaTesto ? 22 : 18) {
                    copertina(lettore, lato: lato)
                    titolo(lettore, lato: lato, centrato: senzaTesto)
                }
                .padding(.leading, senzaTesto ? 0 : 56)
                .padding(.bottom, Tema.lettoreAltezza)
                .frame(maxWidth: senzaTesto ? .infinity : nil)

                if !senzaTesto {
                    RigheTesto(lettore: lettore)
                        .padding(.leading, 72)
                        .padding(.trailing, 48)
                        .padding(.top, 60)
                        .padding(.bottom, Tema.lettoreAltezza + 20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .animation(Tema.molla, value: senzaTesto)
        .background { sfondo }
        .clipped()
    }

    /// La copertina grande: premuta, la pagina si chiude. È la stessa che nel lettore, e si muove fra i due posti.
    private func copertina(_ lettore: Lettore, lato: CGFloat) -> some View {
        Copertina(url: lettore.corrente?.artwork, raggio: 24)
            .matchedGeometryEffect(id: "copertina", in: spazio)
            .frame(width: lato, height: lato)
            .shadow(color: .black.opacity(0.35), radius: 30, y: 18)
            .onTapGesture { app.testoAperto = false }
            .accessibilityLabel("Close the current song")
    }

    private func titolo(_ lettore: Lettore, lato: CGFloat, centrato: Bool) -> some View {
        VStack(alignment: centrato ? .center : .leading, spacing: 3) {
            Text(lettore.corrente?.title ?? "").carattere(24, .grassetto, stretto: -0.02).foregroundStyle(Tema.inchiostro).lineLimit(2)
            Text(lettore.corrente?.artistLine ?? "").carattere(15).foregroundStyle(Tema.inchiostro2).lineLimit(1)
        }
        .multilineTextAlignment(centrato ? .center : .leading)
        .frame(width: lato, alignment: centrato ? .center : .leading)
    }

    /// Il colore del disco, sfocato, dietro a tutto.
    private var sfondo: some View {
        ZStack {
            Tema.fondo
            Copertina(url: app.lettore.corrente?.artwork, raggio: 0)
                .scaleEffect(1.4)
                .blur(radius: 70)
                .saturation(1.35)
                .opacity(schema == .dark ? 0.5 : 0.42)
        }
        .drawingGroup()
    }
}

/// Le righe del testo. Quella in corso è piena e le sue parole si riempiono da sinistra a tempo; le altre sono tenui.
struct RigheTesto: View {
    let lettore: Lettore

    @State private var inVista: Int?
    @State private var sopra = false
    @Environment(\.accessibilityReduceMotion) private var fermo

    var body: some View {
        if lettore.righe.isEmpty, let semplice = lettore.testoSemplice {
            // Il testo c'è ma senza tempi: si legge e si scorre a mano.
            ScrollView {
                Text(semplice)
                    .carattere(20, .semi, stretto: -0.01)
                    .lineSpacing(8)
                    .foregroundStyle(Tema.inchiostro.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 60)
            }
            .scrollIndicators(.never)
        } else if lettore.righe.isEmpty {
            Text("No lyrics for this song yet")
                .carattere(15).foregroundStyle(Tema.inchiostro2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TimelineView(.animation(paused: !lettore.suona)) { tempo in
                let adesso = lettore.posizioneTesto(tempo.date)
                let corrente = Self.indice(lettore.righe, a: adesso)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(lettore.righe) { riga in
                            RigaTesto(riga: riga, stato: riga.id == corrente ? .accesa(adesso) : (riga.id < corrente ? .passata : .futura))
                                .id(riga.id)
                                .onTapGesture { lettore.cerca(rigaChe: riga.inizio) }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 220)
                }
                .scrollIndicators(.never)
                .scrollPosition(id: $inVista, anchor: UnitPoint(x: 0, y: 0.36))
                .onChange(of: corrente, initial: true) { _, nuovo in
                    withAnimation(fermo ? nil : .spring(response: 0.7, dampingFraction: 0.9)) { inVista = max(0, nuovo) }
                }
            }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                       .init(color: .black, location: 0.78), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                RegolaTempo(lettore: lettore, visibile: sopra || lettore.scartoUtenteMs != 0)
            }
            .onHover { dentro in withAnimation(Tema.breve) { sopra = dentro } }
        }
    }

    /// La riga in corso a un certo istante (−1 prima di tutto); parte un filo prima, come si legge cantando.
    static func indice(_ righe: [RigaATempo], a tempo: Double, anticipo: Double = 0.12) -> Int {
        var trovato = -1
        for riga in righe {
            if tempo >= riga.inizio - anticipo { trovato = riga.id } else { break }
        }
        return trovato
    }
}

struct RigaTesto: View {
    enum Stato: Equatable { case passata, futura, accesa(Double) }

    let riga: RigaATempo
    let stato: Stato

    var body: some View {
        FlussoParole(spazio: 9, interlinea: 2) {
            ForEach(Array(riga.parole.enumerated()), id: \.offset) { _, parola in
                ParolaTesto(testo: parola.testo, pieno: pieno(parola))
            }
        }
        .opacity(opacita)
        .blur(radius: stato == .futura ? 0.6 : 0)
        .animation(.easeOut(duration: 0.45), value: opacita)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel(riga.parole.map(\.testo).joined(separator: " "))
    }

    private var opacita: Double {
        switch stato { case .accesa: 1; case .passata: 0.36; case .futura: 0.22 }
    }

    private func pieno(_ parola: ParolaATempo) -> Double {
        guard case .accesa(let adesso) = stato else { return 1 }
        guard parola.fine > parola.inizio else { return adesso >= parola.inizio ? 1 : 0 }
        return min(1, max(0, (adesso - parola.inizio) / (parola.fine - parola.inizio)))
    }
}

/// Una parola: sotto tenue, sopra piena, scoperta da sinistra quanto dice `pieno`.
struct ParolaTesto: View {
    let testo: String
    let pieno: Double

    var body: some View {
        Text(testo)
            .carattere(34, .grassetto, stretto: -0.025)
            .foregroundStyle(Tema.inchiostro.opacity(pieno >= 1 ? 1 : 0.5))
            .overlay(alignment: .leading) {
                if pieno > 0, pieno < 1 {
                    Text(testo)
                        .carattere(34, .grassetto, stretto: -0.025)
                        .foregroundStyle(Tema.inchiostro)
                        .fixedSize()
                        .mask(alignment: .leading) {
                            GeometryReader { geo in Rectangle().frame(width: geo.size.width * pieno) }
                        }
                }
            }
    }
}

/// Mette le parole una dopo l'altra e va a capo quando non c'è più posto.
struct FlussoParole: Layout {
    var spazio: CGFloat = 8
    var interlinea: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        disponi(larghezza: proposal.width ?? .infinity, subviews: subviews).misura
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let esito = disponi(larghezza: bounds.width, subviews: subviews)
        for (vista, punto) in zip(subviews, esito.punti) {
            vista.place(at: CGPoint(x: bounds.minX + punto.x, y: bounds.minY + punto.y), proposal: .unspecified)
        }
    }

    private func disponi(larghezza: CGFloat, subviews: Subviews) -> (misura: CGSize, punti: [CGPoint]) {
        var punti: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, riga: CGFloat = 0, largo: CGFloat = 0
        for vista in subviews {
            let m = vista.sizeThatFits(.unspecified)
            if x > 0, x + m.width > larghezza { x = 0; y += riga + interlinea; riga = 0 }
            punti.append(CGPoint(x: x, y: y))
            x += m.width + spazio
            riga = max(riga, m.height)
            largo = max(largo, x - spazio)
        }
        return (CGSize(width: min(largo, larghezza), height: y + riga), punti)
    }
}

/// La correzione del tempo del testo per il brano in corso: compare passando sopra il testo, o quando è già spostato.
/// Un decimo di secondo per volta; il valore resta ricordato per quel brano.
struct RegolaTempo: View {
    let lettore: Lettore
    let visibile: Bool

    var body: some View {
        HStack(spacing: 2) {
            PulsanteIcona(nome: "minus", etichetta: "Lyrics later", misura: 11, lato: 26) { lettore.spostaTesto(di: -100) }
            Button { lettore.spostaTesto(di: 0) } label: {
                Text(etichetta)
                    .carattere(12, .semi)
                    .monospacedDigit()
                    .foregroundStyle(lettore.scartoUtenteMs == 0 ? Tema.inchiostro2 : Tema.inchiostro)
                    .frame(minWidth: 86)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Click to reset")
            .accessibilityLabel("Lyrics timing")
            .accessibilityValue(etichetta)
            PulsanteIcona(nome: "plus", etichetta: "Lyrics earlier", misura: 11, lato: 26) { lettore.spostaTesto(di: 100) }
        }
        .padding(.horizontal, 4)
        .frame(height: 32)
        .background(Tema.piano.opacity(0.9), in: .capsule)
        .opacity(visibile ? 1 : 0)
        .allowsHitTesting(visibile)
        .padding(.bottom, 8)
    }

    private var etichetta: String {
        let ms = lettore.scartoUtenteMs
        guard ms != 0 else { return "Lyrics timing" }
        return String(format: "%@%.1f s", ms > 0 ? "+" : "\u{2212}", Double(abs(ms)) / 1000)
    }
}
