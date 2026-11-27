import PlayerModels
import SwiftUI

/// La coda: il brano in ascolto e quelli che vengono dopo. Si apre dalla barra del lettore, sopra i contenuti.
struct PannelloCoda: View {
    @Environment(AppModel.self) private var app
    @Environment(Aspetto.self) private var aspetto
    @Environment(\.colorScheme) private var schema
    @Environment(\.accessibilityReduceMotion) private var fermo

    @State private var trascino = Trascinamento()

    private static let altoRiga: CGFloat = 44
    private static let spazio: CGFloat = 2
    /// Quante righe si vedono prima di scorrere: mezza in più dice che sotto ce ne sono altre.
    private static let righeInVista: CGFloat = 6.5

    var body: some View {
        let lettore = app.lettore
        Lastra(raggio: 22) {
            VStack(alignment: .leading, spacing: 0) {
                if let corrente = lettore.corrente {
                    titolo("Now playing")
                    RigaCoda(brano: corrente) {
                        Barre(attive: lettore.suona, colore: aspetto.accentoTesto(schema))
                    }
                    HStack(alignment: .firstTextBaseline) {
                        titolo("Up next")
                        Spacer()
                        if !lettore.prossimi.isEmpty {
                            AzioneScritta("Clear") { svuota() }
                                .padding(.trailing, 4)
                                .accessibilityLabel("Clear the queue")
                        }
                    }
                    .padding(.top, 12)
                    prossimi(lettore)
                } else {
                    vuota
                }
            }
            .padding(12)
            .frame(width: 340)
            // negli scatti fuori schermo il vetro non si disegna: lì la lastra prende il piano pieno, per poterla leggere
            .background(Self.scatto ? Tema.piano : .clear, in: .rect(cornerRadius: 22, style: .continuous))
        }
        .task { await Scaffale.comune.prepara(app) }
    }

    private static let scatto = ProcessInfo.processInfo.environment["SCATTO"] != nil

    private func titolo(_ testo: String) -> some View {
        Text(testo).carattere(14, .grassetto).foregroundStyle(Tema.inchiostro)
            .padding(.horizontal, 4).padding(.bottom, 6)
    }

    @ViewBuilder private func prossimi(_ lettore: Lettore) -> some View {
        let righe = Self.conNome(lettore.prossimi)
        if righe.isEmpty {
            Text("Nothing after this song")
                .carattere(12).foregroundStyle(Tema.inchiostro2)
                .padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 6)
        } else {
            let alto = CGFloat(righe.count) * (Self.altoRiga + Self.spazio) - Self.spazio
            let inVista = Self.righeInVista * (Self.altoRiga + Self.spazio)
            ScrollView {
                LazyVStack(spacing: Self.spazio) {
                    ForEach(Array(righe.enumerated()), id: \.element.nome) { posto, riga in
                        RigaCoda(brano: riga.brano, premi: { lettore.salta(a: riga.brano) }, togli: {
                            withAnimation(.molla(fermo: fermo)) { lettore.togliDaiProssimi(posto) }
                        })
                        .opacity(trascino.inMano == riga.nome ? 0.4 : 1)
                        .onDrag {
                            trascino.comincia(riga.nome)
                            return NSItemProvider(object: "\(riga.brano.title), \(riga.brano.artistLine)" as NSString)
                        } preview: {
                            BranoInMano(brano: riga.brano)
                        }
                        .onDrop(of: [.plainText], delegate: SpostaInCoda(bersaglio: riga.nome, lettore: lettore, trascino: trascino, fermo: fermo))
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(height: min(alto, inVista))
            // quando la lista continua sotto, l'ultima riga sfuma invece di essere tagliata di netto
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: alto > inVista ? 0.88 : 1),
                                       .init(color: alto > inVista ? .clear : .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private var vuota: some View {
        VStack(spacing: 2) {
            Text("The queue is empty").carattere(13, .semi).foregroundStyle(Tema.inchiostro)
            Text("Play a song and you'll find what's next here").carattere(12).foregroundStyle(Tema.inchiostro2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
    }

    private func svuota() {
        withAnimation(.molla(fermo: fermo)) {
            for _ in app.lettore.prossimi { app.lettore.togliDaiProssimi(0) }
        }
    }

    /// Lo stesso brano può stare in coda più volte: a ogni riga un nome suo, che la segue quando cambia posto.
    static func conNome(_ brani: [Track]) -> [(nome: String, brano: Track)] {
        var visti: [String: Int] = [:]
        return brani.map { brano in
            let volta = visti[brano.key, default: 0]
            visti[brano.key] = volta + 1
            return ("\(brano.key)#\(volta)", brano)
        }
    }
}

/// Una riga della coda. La copertina ha raggio 6: sta a 4 dal bordo di una riga di raggio 10, che a sua volta
/// sta a 12 dal bordo della lastra di raggio 22.
private struct RigaCoda<Coda: View>: View {
    let brano: Track
    var premi: (() -> Void)? = nil
    var togli: (() -> Void)? = nil
    @ViewBuilder var coda: Coda

    @State private var sopra = false

    var body: some View {
        HStack(spacing: 10) {
            Copertina(url: brano.artwork?.ridotta(a: 250), raggio: 6).frame(width: 36, height: 36)
            DueRighe(sopra: brano.title, sotto: brano.artistLine)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let togli, sopra {
                // l'area da premere sporge un poco: la crocetta finisce sulla stessa linea di «Svuota»
                PulsanteIcona(nome: "xmark", etichetta: "Remove from queue", misura: 10, lato: 26, azione: togli)
                    .padding(.trailing, -8)
            }
            coda
        }
        .padding(4)
        .frame(height: 44)
        .background(sopra && premi != nil ? Tema.piano.opacity(0.7) : .clear, in: .rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .onHover { sopra = $0 }
        .onTapGesture { premi?() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(brano.title), \(brano.artistLine)")
        .accessibilityAddTraits(premi == nil ? [] : .isButton)
        .accessibilityAction { premi?() }
    }
}

extension RigaCoda where Coda == EmptyView {
    init(brano: Track, premi: (() -> Void)? = nil, togli: (() -> Void)? = nil) {
        self.init(brano: brano, premi: premi, togli: togli) { EmptyView() }
    }
}

/// Sposta le righe della coda mentre se ne trascina una.
private struct SpostaInCoda: DropDelegate {
    let bersaglio: String
    let lettore: Lettore
    let trascino: Trascinamento
    let fermo: Bool

    func validateDrop(info: DropInfo) -> Bool { trascino.inMano != nil }

    func dropEntered(info: DropInfo) {
        let righe = PannelloCoda.conNome(lettore.prossimi)
        guard let inMano = trascino.inMano, inMano != bersaglio,
              let da = righe.firstIndex(where: { $0.nome == inMano }),
              let a = righe.firstIndex(where: { $0.nome == bersaglio }) else { return }
        withAnimation(.molla(fermo: fermo)) { lettore.spostaNeiProssimi(da: da, a: a) }
        // il nome dipende dal posto fra i doppioni: dopo lo spostamento si riprende quello della riga mossa
        let dopo = PannelloCoda.conNome(lettore.prossimi)
        if dopo.indices.contains(a) { trascino.rinomina(dopo[a].nome) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        trascino.finisci()
        return true
    }
}
