import PlayerCloud
import SwiftUI

// Le decorazioni della foto: figure piatte disegnate con le forme di SwiftUI, nel colore dell'anello. Niente alone,
// niente rilievo, nessuna immagine. Il catalogo e le regole di sblocco stanno in PlayerCloud (`AvatarDecoration`) e sul
// server, che le fa rispettare; qui ci sono i nomi e il disegno.
//
// Il disegno è in «unità da 88 punti» (la foto del profilo) e si scala con il lato: la stessa figura serve alla scheda
// e alle tessere del foglio. L'angolo 0 è in alto e cresce in senso orario.
//
// Movimento: un solo passaggio di luce, una volta, quando la scheda si apre e di nuovo passandoci sopra. Sono due
// fasce più chiare dello stesso colore che girano attorno alla foto; niente lampeggi, niente movimento continuo.
// Con il movimento ridotto non c'è nemmeno quello.

extension AvatarDecoration {
    /// Il nome come si legge.
    var nome: String {
        switch self {
        case .stitch: "Stitch"
        case .beads: "Beads"
        case .dial: "Dial"
        case .grooves: "Grooves"
        case .seal: "Seal"
        case .rays: "Rays"
        case .spectrum: "Spectrum"
        case .laurel: "Laurel"
        case .crown: "Crown"
        case .gems: "Gems"
        case .orbit: "Orbit"
        default: rawValue.capitalized
        }
    }

    /// Cosa serve per sbloccarla, a parole; nullo se è per tutti.
    var requisito: String? {
        switch self {
        case .seal: "Founder, contributor or first hundred badge"
        case .rays: "A streak badge, from 7 days in a row"
        case .spectrum: "A listening badge, from 1,000 minutes"
        case .laurel: "A leaderboard badge"
        case .crown: "First place on the monthly leaderboard"
        case .gems: "Supporter or member badge"
        case .orbit: "Member badge, tier 2 or 3"
        default: isFree ? nil : "A badge you don't have yet"
        }
    }
}

extension Profilo {
    /// I badge che ho, nella forma del server: le regole di sblocco stanno in PlayerCloud.
    private var badgePerRegole: [PlayerCloud.Badge] {
        (badgeOttenuti.isEmpty ? badge : badgeOttenuti).map {
            PlayerCloud.Badge(id: BadgeID(rawValue: $0.id), awardedAt: ServerTime(milliseconds: 0), season: $0.stagione, rank: $0.posto, tier: $0.livello)
        }
    }

    /// Vero se questa decorazione è aperta per me. Il server fa comunque la sua verifica quando si salva.
    func puoUsare(_ decorazione: AvatarDecoration) -> Bool { decorazione.isUnlocked(by: badgePerRegole) }
    func puoUsare(id: String) -> Bool { puoUsare(AvatarDecoration(rawValue: id)) }
}

/// Il disegno di una decorazione attorno a una foto di `lato` punti. Si disegna anche fuori dal riquadro della foto.
struct DisegnoDecorazione: View {
    let decorazione: AvatarDecoration
    let colore: Color
    var lato: CGFloat = 88
    /// Il passaggio della luce, da 0 a 1; nullo quando è ferma.
    var luce: Double?

    /// Quanto spazio serve attorno alla foto, in unità da 88.
    static let margine: CGFloat = 34

    var body: some View {
        let k = lato / 88
        let tela = lato + 2 * Self.margine * k
        Canvas { contesto, misura in
            var base = contesto
            let centro = CGPoint(x: misura.width / 2, y: misura.height / 2)
            Self.disegna(decorazione, in: &base, centro: centro, raggio: lato / 2, k: k, colore: colore)
            guard let luce, luce > 0, luce < 1 else { return }
            // la luce: la testa parte a sinistra e fa un giro intero; entra e esce piano
            let forza = min(1, luce / 0.12, (1 - luce) / 0.12)
            let testa = -Double.pi / 2 + luce * 2 * .pi
            for (apertura, quanto) in [(0.5, 0.42), (0.2, 0.82)] {
                var chiara = contesto
                var spicchio = Path()
                spicchio.move(to: centro)
                spicchio.addArc(center: centro, radius: misura.width, startAngle: .radians(testa - apertura - .pi / 2),
                                endAngle: .radians(testa + apertura - .pi / 2), clockwise: false)
                spicchio.closeSubpath()
                chiara.clip(to: spicchio)
                Self.disegna(decorazione, in: &chiara, centro: centro, raggio: lato / 2, k: k, colore: colore.mix(with: .white, by: quanto * forza))
            }
        }
        .frame(width: tela, height: tela)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Le figure

    private static func punto(_ centro: CGPoint, _ angolo: Double, _ raggio: CGFloat) -> CGPoint {
        CGPoint(x: centro.x + CGFloat(sin(angolo)) * raggio, y: centro.y - CGFloat(cos(angolo)) * raggio)
    }

    private static func arco(_ centro: CGPoint, _ da: Double, _ a: Double, _ raggio: CGFloat) -> Path {
        var percorso = Path()
        percorso.addArc(center: centro, radius: raggio, startAngle: .radians(da - .pi / 2), endAngle: .radians(a - .pi / 2), clockwise: false)
        return percorso
    }

    private static func segmento(_ centro: CGPoint, _ angolo: Double, _ da: CGFloat, _ a: CGFloat) -> Path {
        var percorso = Path()
        percorso.move(to: punto(centro, angolo, da))
        percorso.addLine(to: punto(centro, angolo, a))
        return percorso
    }

    private static func tondo(_ centro: CGPoint, _ diametro: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: centro.x - diametro / 2, y: centro.y - diametro / 2, width: diametro, height: diametro))
    }

    static func disegna(_ decorazione: AvatarDecoration, in c: inout GraphicsContext, centro: CGPoint, raggio r: CGFloat, k: CGFloat, colore: Color) {
        let pieno = GraphicsContext.Shading.color(colore)
        let giro = 2 * Double.pi
        switch decorazione {
        case .stitch:
            // un anello a trattini: 30 segmenti con un po' d'aria
            let R = r + 11 * k, passo = giro / 30
            for i in 0..<30 {
                c.stroke(arco(centro, Double(i) * passo, Double(i) * passo + passo * 0.56, R), with: pieno, style: StrokeStyle(lineWidth: 2.1 * k, lineCap: .round))
            }
        case .beads:
            // 24 perline, ogni sesta più grande
            for i in 0..<24 {
                let grande = i % 6 == 0
                c.fill(tondo(punto(centro, Double(i) * giro / 24, r + 11 * k), (grande ? 5.6 : 3.6) * k), with: pieno)
            }
        case .dial:
            // le tacche di un quadrante: 60, ogni quinta più lunga
            for i in 0..<60 {
                let grande = i % 5 == 0
                c.stroke(segmento(centro, Double(i) * giro / 60, r + 9 * k, r + (grande ? 16 : 13) * k), with: .color(colore.opacity(grande ? 1 : 0.62)),
                         style: StrokeStyle(lineWidth: (grande ? 2.1 : 1.3) * k, lineCap: .round))
            }
        case .grooves:
            // i solchi di un disco: tre archi sempre più larghi, mai chiusi
            let solchi: [(Double, Double, CGFloat, CGFloat, Double)] = [(0.35, 5.2, 10, 2.5, 1), (2.1, 4.6, 14, 2, 0.75), (3.6, 3.8, 17.8, 1.6, 0.52)]
            for (da, quanto, fuori, spessore, opacita) in solchi {
                c.stroke(arco(centro, da, da + quanto, r + fuori * k), with: .color(colore.opacity(opacita)), style: StrokeStyle(lineWidth: spessore * k, lineCap: .round))
            }
        case .seal:
            // un sigillo: una fascia con il bordo a smerli
            let smerli = 26, dentro = r + 7.5 * k, fuori = r + 9.5 * k, altezza = 4.2 * k
            var fascia = Path()
            for passo in 0...360 {
                let angolo = Double(passo) * giro / 360
                let onda = abs(sin(angolo * Double(smerli) / 2))
                let p = punto(centro, angolo, fuori + altezza * CGFloat(onda))
                if passo == 0 { fascia.move(to: p) } else { fascia.addLine(to: p) }
            }
            fascia.closeSubpath()
            fascia.addPath(tondo(centro, dentro * 2))
            c.fill(fascia, with: pieno, style: FillStyle(eoFill: true))
        case .rays:
            // sedici raggi corti: uno lungo, uno breve
            for i in 0..<16 {
                let lungo = i % 2 == 0
                c.stroke(segmento(centro, Double(i) * giro / 16, r + 10 * k, r + (lungo ? 19 : 14.5) * k), with: pieno,
                         style: StrokeStyle(lineWidth: (lungo ? 2.5 : 2.1) * k, lineCap: .round))
            }
        case .spectrum:
            // le barre di uno spettro tutt'attorno, ognuna di una lunghezza sua e sempre la stessa
            for i in 0..<48 {
                let onda = abs(sin(Double(i) * 0.9)) * (0.6 + 0.4 * cos(Double(i) * 0.31))
                c.stroke(segmento(centro, Double(i) * giro / 48, r + 9 * k, r + (12.5 + 8 * onda) * k), with: pieno,
                         style: StrokeStyle(lineWidth: 2.2 * k, lineCap: .round))
            }
        case .laurel:
            // due rami di alloro che salgono dal basso: foglie a coppie lungo un filo
            let R = r + 10.5 * k
            for lato in [-1.0, 1.0] {
                let inizio = Double.pi + lato * 0.34, fine = Double.pi + lato * 2.3
                c.stroke(arco(centro, min(inizio, fine), max(inizio, fine), R), with: .color(colore.opacity(0.85)), style: StrokeStyle(lineWidth: 1.3 * k, lineCap: .round))
                for i in 0..<9 {
                    let angolo = inizio + (fine - inizio) * Double(i) / 8
                    for verso in [-1.0, 1.0] {
                        // la foglia sta un po' dentro o un po' fuori dal filo, inclinata verso la cima del ramo
                        let p = punto(centro, angolo, R + CGFloat(verso) * 2.2 * k)
                        var foglia = c
                        foglia.translateBy(x: p.x, y: p.y)
                        foglia.rotate(by: .radians(angolo + (lato < 0 ? 0 : Double.pi) + verso * 0.62))
                        foglia.fill(Path(ellipseIn: CGRect(x: -4.3 * k, y: -2 * k, width: 8.6 * k, height: 4 * k)), with: pieno)
                    }
                }
            }
        case .crown:
            // una corona sul bordo in alto: tre punte, una fascia e le palline in cima
            let base = centro.y - (r + 3.5 * k)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: centro.x + x * k, y: base - y * k) }
            var corona = Path()
            corona.move(to: p(-16, 0))
            corona.addLine(to: p(-16, 16))
            corona.addLine(to: p(-8, 8.5))
            corona.addLine(to: p(0, 21))
            corona.addLine(to: p(8, 8.5))
            corona.addLine(to: p(16, 16))
            corona.addLine(to: p(16, 0))
            corona.closeSubpath()
            c.fill(corona, with: pieno)
            c.stroke(corona, with: pieno, style: StrokeStyle(lineWidth: 2.4 * k, lineJoin: .round))
            for punta in [p(-16, 16), p(0, 21), p(16, 16)] { c.fill(tondo(CGPoint(x: punta.x, y: punta.y - 0.6 * k), 5.2 * k), with: pieno) }
            c.stroke(segmento2(p(-14, 4.8), p(14, 4.8)), with: .color(.white.opacity(0.42)), style: StrokeStyle(lineWidth: 1.3 * k, lineCap: .round))
        case .gems:
            // quattro rombi ai punti cardinali e quattro puntini fra uno e l'altro
            for i in 0..<4 {
                let angolo = Double(i) * giro / 4
                let mezzo = punto(centro, angolo, r + 12.5 * k)
                var rombo = c
                rombo.translateBy(x: mezzo.x, y: mezzo.y)
                rombo.rotate(by: .radians(angolo))
                // un rombo con un rombo più piccolo e chiaro dentro: due tagli, piatti
                var forma = Path()
                forma.move(to: CGPoint(x: 0, y: -7.4 * k)); forma.addLine(to: CGPoint(x: 5.2 * k, y: 0))
                forma.addLine(to: CGPoint(x: 0, y: 7.4 * k)); forma.addLine(to: CGPoint(x: -5.2 * k, y: 0)); forma.closeSubpath()
                rombo.fill(forma, with: pieno)
                var faccia = Path()
                faccia.move(to: CGPoint(x: 0, y: -3.6 * k)); faccia.addLine(to: CGPoint(x: 2.5 * k, y: -0.4 * k))
                faccia.addLine(to: CGPoint(x: 0, y: 3.6 * k)); faccia.addLine(to: CGPoint(x: -2.5 * k, y: -0.4 * k)); faccia.closeSubpath()
                rombo.fill(faccia, with: .color(.white.opacity(0.38)))
                c.fill(tondo(punto(centro, angolo + giro / 8, r + 10.5 * k), 3 * k), with: .color(colore.opacity(0.62)))
            }
        case .orbit:
            // un'orbita inclinata tutta fuori dalla foto e un pianeta fermo sopra
            var orbita = c
            orbita.translateBy(x: centro.x, y: centro.y)
            orbita.rotate(by: .degrees(-20))
            let a = r + 19 * k, b = r + 8.5 * k
            orbita.stroke(Path(ellipseIn: CGRect(x: -a, y: -b, width: 2 * a, height: 2 * b)), with: .color(colore.opacity(0.55)), style: StrokeStyle(lineWidth: 1.5 * k))
            let fase = 0.95
            orbita.fill(tondo(CGPoint(x: a * CGFloat(cos(fase)), y: -b * CGFloat(sin(fase))), 7 * k), with: pieno)
        default:
            break
        }
    }

    private static func segmento2(_ da: CGPoint, _ a: CGPoint) -> Path {
        var percorso = Path()
        percorso.move(to: da)
        percorso.addLine(to: a)
        return percorso
    }
}

/// La decorazione sulla foto di un profilo: ferma, con un passaggio di luce quando compare e passandoci sopra.
struct DecorazioneFoto: View {
    let decorazione: AvatarDecoration
    let colore: Color
    var lato: CGFloat = 88

    @Environment(\.effettiSpenti) private var spenti
    @State private var partenza: Date?
    @State private var corre = false

    private static let durata = 1.9
    /// Solo nelle prove: `PROVA_DECORAZIONE_T=0.4` ferma la luce a quel punto del passaggio (da 0 a 1).
    private let fissa = Prova.valore("PROVA_DECORAZIONE_T").flatMap(Double.init)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !corre)) { tempo in
            DisegnoDecorazione(decorazione: decorazione, colore: colore, lato: lato, luce: luce(a: tempo.date))
        }
        .contentShape(.circle)
        .onAppear(perform: parte)
        .onHover { dentro in if dentro { parte() } }
        .onChange(of: decorazione) { parte() }
    }

    private func luce(a istante: Date) -> Double? {
        if let fissa { return spenti ? nil : fissa }
        guard corre, !spenti, let partenza else { return nil }
        return istante.timeIntervalSince(partenza) / Self.durata
    }

    private func parte() {
        guard !spenti, !corre, fissa == nil else { return }
        let adesso = Date()
        partenza = adesso
        corre = true
        Task {
            try? await Task.sleep(for: .seconds(Self.durata + 0.05))
            if partenza == adesso { corre = false }
        }
    }
}
