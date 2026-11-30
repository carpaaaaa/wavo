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
    /// Il titolo «Autoplay» sopra il primo brano arrivato da solo, con il suo respiro.
    private static let altoTitoloAutomatici: CGFloat = 30
    /// Quante righe si vedono prima di scorrere: mezza in più dice che sotto ce ne sono altre.
    private static let righeInVista: CGFloat = 6.5

    var body: some View {
        let lettore = app.lettore
        Lastra(raggio: 22, galleggia: true) {
            VStack(alignment: .leading, spacing: 0) {
                if let corrente = lettore.corrente {
                    titolo("Now playing")
                    RigaCoda(brano: corrente) {
                        Barre(attive: lettore.suona, colore: aspetto.accentoTesto(schema))
                    }
                    HStack(alignment: .firstTextBaseline) {
                        titolo("Up next")
                        Spacer()
                        // la riproduzione automatica: finita la coda ne arrivano di nuove, mai una già sentita. In una jam
                        // la coda è della stanza, che continua sempre coi consigliati: l'interruttore lì non c'è
                        if app.servizi.jam.stato == nil {
                            AzioneScritta(lettore.continua ? "Autoplay on" : "Autoplay off") { lettore.continua.toggle() }
                                .padding(.trailing, lettore.prossimi.isEmpty ? 4 : 10)
                                .accessibilityLabel(lettore.continua ? "Turn autoplay off" : "Turn autoplay on")
                        }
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
        }
        .task { await Scaffale.comune.prepara(app) }
    }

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
            // dove cominciano i brani arrivati da soli: lì sta il titolo «Autoplay»
            let primoAutomatico = righe.firstIndex { lettore.automatici.contains($0.brano.key) }
            let alto = CGFloat(righe.count) * (Self.altoRiga + Self.spazio) - Self.spazio + (primoAutomatico == nil ? 0 : Self.altoTitoloAutomatici)
            let inVista = Self.righeInVista * (Self.altoRiga + Self.spazio)
            ScrollView {
                LazyVStack(spacing: Self.spazio) {
                    ForEach(Array(righe.enumerated()), id: \.element.nome) { posto, riga in
                        VStack(alignment: .leading, spacing: Self.spazio) {
                            if posto == primoAutomatico {
                                Text("Autoplay").carattere(12, .semi).foregroundStyle(Tema.inchiostro2)
                                    .padding(.horizontal, 4)
                                    .frame(height: Self.altoTitoloAutomatici - Self.spazio, alignment: .bottom)
                                    .padding(.bottom, 2)
                            }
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
        withAnimation(.molla(fermo: fermo)) { app.lettore.svuotaProssimi() }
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
    @State private var sceltaAperta = false

    var body: some View {
        // col selettore aperto la riga resta com'è sotto il puntatore: il tasto da cui parte non si sposta
        let acceso = sopra || sceltaAperta
        HStack(spacing: 10) {
            Copertina(url: brano.artwork?.ridotta(a: 250), raggio: 6).frame(width: 36, height: 36)
            DueRighe(sopra: brano.title, sotto: brano.artistLine)
                .frame(maxWidth: .infinity, alignment: .leading)
            // in coda il brano c'è già: qui solo «Add to playlist», col suo posto fisso
            PulsantePlaylist(brano: brano, aperto: $sceltaAperta, misura: 12, lato: 26, visibile: sopra)
                .padding(.trailing, togli != nil && acceso ? -10 : 0)
            if let togli, acceso {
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
        .sopraInProva(brano, posto: nil, $sopra)
        .onTapGesture { premi?() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(brano.title), \(brano.artistLine)")
        .accessibilityAddTraits(premi == nil ? [] : .isButton)
        .accessibilityAction { premi?() }
        .accessibilityAction(named: "Add to playlist") { sceltaAperta = true }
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
