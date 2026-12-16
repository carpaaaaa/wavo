import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// I badge del profilo, ridisegnati dalla tavola design/tavola-profilo: ognuno ha la sua forma, i suoi colori e il suo
// movimento. Tutto sta in un quadrato di 24 unità come l'svg della tavola, poi si scala a `lato`: così i perni dei
// movimenti restano quelli della tavola, in unità del disegno.

// MARK: - Il badge

/// Il disegno di un badge dal suo identificativo del server. `livello` serve solo a "member" (1, 2, 3).
struct DisegnoBadge: View {
    let id: String
    var livello: Int? = nil
    var lato: CGFloat = 22
    /// Vero mentre il puntatore ci sta sopra: parte il movimento del badge.
    var attivo = false
    /// Vero quando i movimenti vanno spenti (movimento ridotto o scelta di chi guarda): niente animazioni.
    var fermo = false
    /// Solo per le prove: blocca il movimento a questo istante (secondi dall'inizio). nil nell'app.
    var istante: Double? = nil

    /// Quando è partito il movimento; nil a riposo.
    @State private var inizio: Date?
    /// Vero quando i movimenti di una volta sono finiti e niente gira: il tempo si ferma sull'ultima posa.
    @State private var finito = false

    var body: some View {
        let disegno = CatalogoBadge.disegno(id, livello: livello)
        // Come l'svg della tavola (overflow visible) i pezzi in moto possono uscire dal quadrato: la tela è più grande
        // del posto che occupa.
        let bordo = lato * 0.3
        let durata = disegno.durata
        let gira = disegno.gira
        Group {
            if fermo {
                TelaBadge(disegno: disegno, tempo: nil, lato: lato, bordo: bordo)
            } else if let istante {
                TelaBadge(disegno: disegno, tempo: max(0, istante), lato: lato, bordo: bordo)
            } else if let inizio {
                TimelineView(.animation(paused: finito)) { contesto in
                    TelaBadge(disegno: disegno, tempo: max(0, contesto.date.timeIntervalSince(inizio)), lato: lato, bordo: bordo)
                }
            } else {
                TelaBadge(disegno: disegno, tempo: nil, lato: lato, bordo: bordo)
            }
        }
        .frame(width: lato + bordo * 2, height: lato + bordo * 2)
        .allowsHitTesting(false)
        .frame(width: lato, height: lato)
        // il primo posto del mese ha l'aura «Raggi» (scelta di carpa, 30 novembre): sempre, dove si vede il badge
        .background {
            if id == "season_champion" {
                // `fermo` del badge vale anche per i raggi
                RaggiCoppa(lato: lato).transformEnvironment(\.effettiSpenti) { $0 = $0 || fermo }
            }
        }
        .contentShape(Rectangle())
        .onChange(of: attivo, initial: true) { _, acceso in
            // Come sulla tavola: si riparte da capo a ogni passaggio, e quando il puntatore esce si torna a riposo.
            inizio = acceso ? Date() : nil
            finito = false
        }
        .task(id: attivo) {
            guard attivo, !gira else { return }
            try? await Task.sleep(for: .seconds(durata + 0.1))
            if !Task.isCancelled { finito = true }
        }
    }
}

/// La tela che disegna il badge in una posa: `tempo` nil è la posa a riposo.
private struct TelaBadge: View {
    let disegno: DisegnoDelBadge
    let tempo: Double?
    let lato: CGFloat
    let bordo: CGFloat

    var body: some View {
        Canvas { contesto, _ in
            contesto.translateBy(x: bordo, y: bordo)
            contesto.scaleBy(x: lato / 24, y: lato / 24)
            disegno.disegna(in: contesto, tempo: tempo)
        }
    }
}

// MARK: - Il cartellino

/// Il cartellino che compare sopra un badge, come su Discord: fondo quasi nero, nome in grassetto, una riga sotto,
/// freccina in basso che punta al badge. `freccia` è la x della punta, in punti dal bordo sinistro del cartellino.
/// La freccina sta dentro la misura della vista: il fondo della vista è la punta.
struct CartellinoBadge: View {
    let titolo: String
    var dettaglio: String? = nil
    var freccia: CGFloat? = nil   // nil = al centro

    var body: some View {
        LarghezzaMassima(massimo: 220) {
            VStack(spacing: 1) {
                Text(titolo)
                    .font(CaratteriCartellino.titolo)
                    .foregroundStyle(Color.white)
                if let dettaglio, !dettaglio.isEmpty {
                    Text(dettaglio)
                        .font(CaratteriCartellino.dettaglio)
                        .foregroundStyle(Color.white.opacity(0.62))
                }
            }
            .multilineTextAlignment(.center)
        }
        .padding(.top, 7)
        .padding(.bottom, 8)
        .padding(.horizontal, 11)
        .background {
            // dal basso: l'ombra morbida, il filo chiaro di un punto, il fondo
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .circular)
                    .fill(CaratteriCartellino.fondo)
                    .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 8)
                RoundedRectangle(cornerRadius: 10, style: .circular)
                    .fill(Color.white.opacity(0.07))
                    .padding(-1)
                RoundedRectangle(cornerRadius: 9, style: .circular)
                    .fill(CaratteriCartellino.fondo)
            }
        }
        .overlay {
            GeometryReader { geo in
                let larghezza = geo.size.width
                let x = min(max(freccia ?? larghezza / 2, 14), max(14, larghezza - 14))
                PuntaCartellino()
                    .fill(CaratteriCartellino.fondo)
                    .frame(width: 10, height: 5)
                    .position(x: x, y: geo.size.height + 2.5)
            }
        }
        .padding(.bottom, 5)
    }
}

/// I caratteri del cartellino: Plus Jakarta Sans se c'è, altrimenti quello di sistema nello stesso peso.
private enum CaratteriCartellino {
    static let fondo = Color(.sRGB, red: 0x11 / 255, green: 0x11 / 255, blue: 0x10 / 255, opacity: 1)
    static let titolo: Font = NSFont(name: "PlusJakartaSans-Bold", size: 13) != nil
        ? .custom("PlusJakartaSans-Bold", fixedSize: 13) : .system(size: 13, weight: .bold)
    static let dettaglio: Font = NSFont(name: "PlusJakartaSans-Medium", size: 11.5) != nil
        ? .custom("PlusJakartaSans-Medium", fixedSize: 11.5) : .system(size: 11.5, weight: .medium)
}

/// La freccina: un triangolo con la punta in basso.
private struct PuntaCartellino: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Il testo va a capo oltre `massimo` punti, ma il cartellino resta stretto quanto il testo.
private struct LarghezzaMassima: Layout {
    let massimo: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let vista = subviews.first else { return .zero }
        let larghezza = min(proposal.width ?? .infinity, massimo)
        return vista.sizeThatFits(ProposedViewSize(width: larghezza, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let vista = subviews.first else { return }
        vista.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                    proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

// MARK: - Il modello: strati, gruppi, movimenti

/// Come si dipinge una forma: colore pieno o sfumatura dall'alto in basso.
private enum Vernice: Sendable {
    case tinta(Color)
    /// `da` in cima, `a` in fondo. Con `y1`/`y2` la sfumatura va da y1 a y2 in unità del disegno (userSpaceOnUse);
    /// senza, copre il riquadro della forma (objectBoundingBox).
    case sfumatura(da: Color, a: Color, y1: CGFloat?, y2: CGFloat?)
}

private struct Tratto: Sendable {
    let colore: Color
    let spessore: CGFloat
    let punta: CGLineCap
    let giunto: CGLineJoin
}

/// Una forma con il suo riempimento e/o il suo tratto.
private struct Strato: Sendable {
    let forma: Path
    let riempi: Vernice?
    let tratto: Tratto?
    let riquadro: CGRect
}

/// Un gruppo: i suoi figli si muovono insieme attorno al perno, o stanno fermi con una trasformazione fissa.
private struct Gruppo: Sendable {
    var moto: Moto?
    var perno: CGPoint = .zero
    var fisso: CGAffineTransform = .identity
    /// Opacità a riposo (i coriandoli a riposo non si vedono).
    var opacita: Double = 1
    var figli: [Nodo]
}

private enum Nodo: Sendable {
    case strato(Strato)
    case gruppo(Gruppo)
}

/// Un badge pronto da disegnare.
private struct DisegnoDelBadge: Sendable {
    let nodi: [Nodo]
    /// Fine dell'ultimo movimento di una volta, in secondi.
    let durata: Double
    /// Vero se qualcosa gira all'infinito (disco, fiamma, vapore).
    let gira: Bool

    init(_ nodi: [Nodo]) {
        self.nodi = nodi
        var durata = 0.0, gira = false
        func visita(_ nodi: [Nodo]) {
            for nodo in nodi {
                guard case .gruppo(let g) = nodo else { continue }
                if let m = g.moto {
                    if m.ciclico { gira = true } else { durata = max(durata, m.ritardo + m.durata) }
                }
                visita(g.figli)
            }
        }
        visita(nodi)
        self.durata = durata
        self.gira = gira
    }

    func disegna(in contesto: GraphicsContext, tempo: Double?) {
        DisegnoDelBadge.disegna(nodi, in: contesto, tempo: tempo)
    }

    private static func disegna(_ nodi: [Nodo], in contesto: GraphicsContext, tempo: Double?) {
        for nodo in nodi {
            switch nodo {
            case .strato(let s):
                s.disegna(in: contesto)
            case .gruppo(let g):
                var c = contesto
                var opacita = g.opacita
                if let moto = g.moto {
                    if let tempo, let posa = moto.posa(tempo) {
                        c.concatenate(posa.matrice(perno: g.perno, ruotaPrima: moto.ruotaPrima))
                        if let o = posa.opacita { opacita = o }
                    }
                } else {
                    c.concatenate(g.fisso)
                }
                guard opacita > 0.001 else { continue }
                c.opacity *= opacita
                disegna(g.figli, in: c, tempo: tempo)
            }
        }
    }
}

private extension Strato {
    func disegna(in contesto: GraphicsContext) {
        if let riempi {
            switch riempi {
            case .tinta(let colore):
                contesto.fill(forma, with: .color(colore))
            case .sfumatura(let da, let a, let y1, let y2):
                let x = riquadro.minX
                contesto.fill(forma, with: .linearGradient(Gradient(colors: [da, a]),
                                                           startPoint: CGPoint(x: x, y: y1 ?? riquadro.minY),
                                                           endPoint: CGPoint(x: x, y: y2 ?? riquadro.maxY)))
            }
        }
        if let tratto {
            contesto.stroke(forma, with: .color(tratto.colore),
                            style: StrokeStyle(lineWidth: tratto.spessore, lineCap: tratto.punta, lineJoin: tratto.giunto, miterLimit: 4))
        }
    }
}

// MARK: - I movimenti, come i keyframe CSS della tavola

/// Una curva di tempo cubic-bezier, come in CSS.
private struct Curva: Sendable {
    let x1, y1, x2, y2: Double

    static let lineare = Curva(x1: 0, y1: 0, x2: 1, y2: 1)
    static let easeOut = Curva(x1: 0, y1: 0, x2: 0.58, y2: 1)
    static let easeInOut = Curva(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
    /// cubic-bezier(.3,.7,.4,1): salti e ventagli.
    static let molla = Curva(x1: 0.3, y1: 0.7, x2: 0.4, y2: 1)
    /// cubic-bezier(.3,.7,.3,1): i giri.
    static let giro = Curva(x1: 0.3, y1: 0.7, x2: 0.3, y2: 1)

    func valore(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        if x1 == y1 && x2 == y2 { return x }
        let cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx
        let cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by
        func sx(_ t: Double) -> Double { ((ax * t + bx) * t + cx) * t }
        func sy(_ t: Double) -> Double { ((ay * t + by) * t + cy) * t }
        func dx(_ t: Double) -> Double { (3 * ax * t + 2 * bx) * t + cx }
        // prima Newton, poi la bisezione se non basta
        var t = x
        for _ in 0..<8 {
            let e = sx(t) - x
            if abs(e) < 1e-7 { return sy(t) }
            let d = dx(t)
            if abs(d) < 1e-6 { break }
            t -= e / d
        }
        var basso = 0.0, alto = 1.0
        t = x
        for _ in 0..<60 {
            let v = sx(t)
            if abs(v - x) < 1e-7 { break }
            if x > v { basso = t } else { alto = t }
            t = (basso + alto) / 2
        }
        return sy(t)
    }
}

private enum Canale: Sendable {
    case dx, dy, giro, scala, sx, sy, sghembo, opacita
}

private struct Chiave: Sendable {
    let t: Double
    let v: Double
}

private struct Traccia: Sendable {
    let canale: Canale
    let chiavi: [Chiave]

    /// Le chiavi mancanti a 0% e 100% valgono il riposo, come in CSS.
    init(_ canale: Canale, _ coppie: [(Double, Double)], riposo: Double) {
        self.canale = canale
        var chiavi = coppie.map { Chiave(t: $0.0, v: $0.1) }
        if (chiavi.first?.t ?? 1) > 0 { chiavi.insert(Chiave(t: 0, v: riposo), at: 0) }
        if (chiavi.last?.t ?? 0) < 1 { chiavi.append(Chiave(t: 1, v: riposo)) }
        self.chiavi = chiavi
    }

    /// La curva vale per ogni tratto fra due chiavi di questo canale, come in CSS.
    func valore(_ p: Double, curva: Curva) -> Double {
        for i in 0..<(chiavi.count - 1) {
            let a = chiavi[i], b = chiavi[i + 1]
            if p <= b.t || i == chiavi.count - 2 {
                let lunghezza = b.t - a.t
                let q = lunghezza > 0 ? min(1, max(0, (p - a.t) / lunghezza)) : 1
                return a.v + (b.v - a.v) * curva.valore(q)
            }
        }
        return chiavi.last?.v ?? 0
    }
}

/// La posa di un gruppo in un istante: spostamento, giro, scala, sghembo (in unità del disegno e gradi).
private struct Posa {
    var dx = 0.0, dy = 0.0, giro = 0.0, sx = 1.0, sy = 1.0, sghembo = 0.0
    var opacita: Double?

    /// Come transform-origin + transform in CSS: perno · spostamento · giro · scala · sghembo · perno⁻¹,
    /// con giro e spostamento scambiati quando nel CSS il rotate viene prima.
    func matrice(perno: CGPoint, ruotaPrima: Bool) -> CGAffineTransform {
        let giroM = CGAffineTransform(rotationAngle: giro * .pi / 180)
        let sposta = CGAffineTransform(translationX: dx, y: dy)
        var m = CGAffineTransform(translationX: -perno.x, y: -perno.y)
        m = m.concatenating(CGAffineTransform(a: 1, b: 0, c: tan(sghembo * .pi / 180), d: 1, tx: 0, ty: 0))
        m = m.concatenating(CGAffineTransform(scaleX: sx, y: sy))
        m = ruotaPrima ? m.concatenating(sposta).concatenating(giroM) : m.concatenating(giroM).concatenating(sposta)
        return m.concatenating(CGAffineTransform(translationX: perno.x, y: perno.y))
    }
}

/// Un'animazione CSS: durata, ritardo, curva, ripetizione e le sue chiavi.
private struct Moto: Sendable {
    var durata: Double
    var ritardo: Double = 0
    var curva: Curva
    /// infinite
    var ciclico = false
    /// alternate: un giro avanti, uno indietro
    var alterna = false
    /// fill-mode both: tiene la posa finale (e la prima durante il ritardo)
    var tiene = false
    /// Vero quando nel CSS il rotate viene prima del translate.
    var ruotaPrima = false
    var tracce: [Traccia]

    /// nil = posa a riposo.
    func posa(_ tempo: Double) -> Posa? {
        let locale = tempo - ritardo
        if locale < 0 { return tiene ? valori(0) : nil }
        if ciclico {
            let giri = (locale / durata).rounded(.down)
            var p = locale / durata - giri
            if alterna && Int(giri) % 2 == 1 { p = 1 - p }
            return valori(p)
        }
        if locale >= durata { return tiene ? valori(1) : nil }
        return valori(locale / durata)
    }

    private func valori(_ p: Double) -> Posa {
        var posa = Posa()
        for traccia in tracce {
            let v = traccia.valore(p, curva: curva)
            switch traccia.canale {
            case .dx: posa.dx = v
            case .dy: posa.dy = v
            case .giro: posa.giro = v
            case .scala: posa.sx = v; posa.sy = v
            case .sx: posa.sx = v
            case .sy: posa.sy = v
            case .sghembo: posa.sghembo = v
            case .opacita: posa.opacita = v
            }
        }
        return posa
    }
}

/// I movimenti della tavola, uno per classe CSS.
private extension Moto {
    /// .k-crown: corona .7s
    static let corona = Moto(durata: 0.7, curva: .molla, tracce: [
        Traccia(.dy, [(0.4, -2), (0.7, 0)], riposo: 0),
        Traccia(.giro, [(0.4, -7), (0.7, 4)], riposo: 0),
    ])
    /// .k-tw, .k-small, .k-spark: brilla
    static func brilla(_ durata: Double, ritardo: Double, tiene: Bool) -> Moto {
        Moto(durata: durata, ritardo: ritardo, curva: .easeOut, tiene: tiene, tracce: [Traccia(.scala, [(0.4, 1.5)], riposo: 1)])
    }
    /// .k-big: giro .8s
    static let giro = Moto(durata: 0.8, curva: .giro, tracce: [Traccia(.giro, [(1, 90)], riposo: 0)])
    /// .k-steam: vapore 1.4s infinito
    static func vapore(ritardo: Double) -> Moto {
        Moto(durata: 1.4, ritardo: ritardo, curva: .easeInOut, ciclico: true, tracce: [
            Traccia(.dy, [(0, 1), (1, -3)], riposo: 0),
            Traccia(.opacita, [(0, 0.2), (0.5, 1), (1, 0)], riposo: 1),
        ])
    }
    /// Il diamante: un piccolo salto con un filo di giro, .8s
    static let gemma = Moto(durata: 0.8, curva: .molla, tracce: [
        Traccia(.dy, [(0.35, -1.6), (0.7, 0.3)], riposo: 0),
        Traccia(.giro, [(0.35, -5), (0.7, 2)], riposo: 0),
    ])
    /// La luce che passa su una faccia del diamante: un velo bianco che sale e scende, una faccia dopo l'altra.
    static func luceFaccia(_ turno: Int) -> Moto {
        Moto(durata: 0.9, ritardo: Double(turno) * 0.07, curva: .easeInOut, tracce: [Traccia(.opacita, [(0, 0), (0.4, 0.3), (1, 0)], riposo: 0)])
    }
    /// Il riflesso del diamante: si spegne mentre passa la luce e torna.
    static let riflesso = Moto(durata: 0.9, curva: .easeOut, tiene: true, tracce: [
        Traccia(.opacita, [(0, 0.85), (0.3, 0), (0.6, 0.95), (1, 0.9)], riposo: 0.9),
    ])
    /// .k-l, .k-r: le parentesi si allargano
    static func parentesi(_ dx: Double) -> Moto {
        Moto(durata: 0.6, curva: .easeInOut, tracce: [Traccia(.dx, [(0.5, dx)], riposo: 0)])
    }
    /// .k-sl: barra
    static let barra = Moto(durata: 0.6, curva: .easeInOut, tracce: [Traccia(.giro, [(0.5, 22)], riposo: 0)])
    /// .k-leaf: foglia 1.1s
    static let foglia = Moto(durata: 1.1, curva: .easeInOut, tracce: [
        Traccia(.giro, [(0.25, -12), (0.55, 7), (0.8, -3)], riposo: 0),
    ])
    /// .k-tro, .k-box: salto .6s
    static let salto = Moto(durata: 0.6, curva: .molla, tracce: [Traccia(.dy, [(0.4, -3), (0.75, 0.5)], riposo: 0)])
    /// .k-cf: coriandolo .8s
    static func coriandolo(_ dx: Double, ritardo: Double) -> Moto {
        Moto(durata: 0.8, ritardo: ritardo, curva: .easeOut, tracce: [
            Traccia(.opacita, [(0, 0), (0.3, 1), (1, 0)], riposo: 0),
            Traccia(.dx, [(0, 0), (1, dx)], riposo: 0),
            Traccia(.dy, [(0, 3), (1, -4)], riposo: 0),
            Traccia(.giro, [(0, 0), (1, 140)], riposo: 0),
        ])
    }
    /// .k-med: pendolo 1.2s
    static let pendolo = Moto(durata: 1.2, curva: .easeOut, tracce: [
        Traccia(.giro, [(0.15, 15), (0.38, -11), (0.6, 6), (0.8, -2)], riposo: 0),
    ])
    /// .k-ros: ruota .7s
    static let ruota = Moto(durata: 0.7, curva: .giro, tracce: [Traccia(.giro, [(1, 45)], riposo: 0)])
    /// .k-vin: disco 1.3s infinito
    static let disco = Moto(durata: 1.3, curva: .lineare, ciclico: true, tracce: [Traccia(.giro, [(0, 0), (1, 360)], riposo: 0)])
    /// .k-fl: fiamma .5s infinita, avanti e indietro
    static let fiamma = Moto(durata: 0.5, curva: .easeInOut, ciclico: true, alterna: true, tracce: [
        Traccia(.sy, [(0, 1), (0.33, 1.09), (0.66, 0.95), (1, 1.05)], riposo: 1),
        Traccia(.sghembo, [(0, 0), (0.33, -3), (0.66, 2), (1, -1)], riposo: 0),
    ])
    /// .k-c1, .k-c2, .k-c3: il ventaglio del curatore, resta aperto
    static func ventaglio(giro: Double, dx: Double = 0, dy: Double = 0) -> Moto {
        Moto(durata: 0.6, curva: .molla, tiene: true, ruotaPrima: true, tracce: [
            Traccia(.giro, [(1, giro)], riposo: 0),
            Traccia(.dx, [(1, dx)], riposo: 0),
            Traccia(.dy, [(1, dy)], riposo: 0),
        ])
    }
    /// .k-hp: cenno 1s
    static let cenno = Moto(durata: 1, curva: .easeInOut, tracce: [
        Traccia(.giro, [(0.2, -9), (0.45, 8), (0.7, -5), (0.9, 2)], riposo: 0),
    ])
    /// .k-fll, .k-flr: le alette della scatola si alzano e restano su
    static func aletta(_ giro: Double) -> Moto {
        Moto(durata: 0.6, curva: .easeOut, tiene: true, tracce: [Traccia(.giro, [(1, giro)], riposo: 0)])
    }
}

// MARK: - I disegni

private enum CatalogoBadge {
    static func disegno(_ id: String, livello: Int?) -> DisegnoDelBadge {
        if id == "member" {
            let l = min(3, max(1, livello ?? 1))
            return tutti["member\(l)"] ?? sigillo
        }
        return tutti[id] ?? sigillo
    }

    static let sigillo = DisegnoDelBadge(Fa.sigillo())

    static let tutti: [String: DisegnoDelBadge] = {
        var d: [String: DisegnoDelBadge] = [:]
        d["founder"] = DisegnoDelBadge(Fa.founder())
        d["founder_friend"] = DisegnoDelBadge(Fa.founderFriend())
        d["early_supporter"] = DisegnoDelBadge(Fa.earlySupporter())
        d["supporter"] = DisegnoDelBadge(Fa.supporter())
        d["member1"] = DisegnoDelBadge(Fa.brillante(livello: 1))
        d["member2"] = DisegnoDelBadge(Fa.brillante(livello: 2))
        d["member3"] = DisegnoDelBadge(Fa.brillante(livello: 3))
        d["contributor"] = DisegnoDelBadge(Fa.contributor())
        d["season_champion"] = DisegnoDelBadge(Fa.seasonChampion())
        d["season_podium"] = DisegnoDelBadge(Fa.seasonPodium())
        d["season_top10"] = DisegnoDelBadge(Fa.seasonTop10())
        d["minutes_1k"] = DisegnoDelBadge(Fa.vinile(disco: Fa.vin, solco: 0x4A4E5A, etichetta: 0x8DB5F2, riflesso: 0x5E6372, solcoInterno: nil))
        d["minutes_10k"] = DisegnoDelBadge(Fa.vinile(disco: Fa.vin, solco: 0x4A4E5A, etichetta: 0xF49AC1, riflesso: 0x6E7384, solcoInterno: 0x4A4E5A))
        d["minutes_100k"] = DisegnoDelBadge(Fa.vinile(disco: Fa.vinOro, solco: 0xB8861F, etichetta: 0xFFF0C2, riflesso: 0xFFE08A, solcoInterno: 0xB8861F))
        d["streak_7"] = DisegnoDelBadge(Fa.streak7())
        d["streak_30"] = DisegnoDelBadge(Fa.streak30())
        d["streak_100"] = DisegnoDelBadge(Fa.streak100())
        d["curator"] = DisegnoDelBadge(Fa.curator())
        d["curator_100"] = DisegnoDelBadge(Fa.curator100())
        d["curator_1k"] = DisegnoDelBadge(Fa.curator1k())
        d["host"] = DisegnoDelBadge(Fa.host())
        d["mover"] = DisegnoDelBadge(Fa.mover())
        return d
    }()
}

/// Gli attrezzi per comporre i disegni, con i nomi e le misure della tavola.
private enum Fa {
    // i colori e le sfumature dei <defs> della tavola
    static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
    static func tinta(_ hex: UInt32) -> Vernice { .tinta(rgb(hex)) }
    static func sfuma(_ da: UInt32, _ a: UInt32, y1: CGFloat? = nil, y2: CGFloat? = nil) -> Vernice {
        .sfumatura(da: rgb(da), a: rgb(a), y1: y1, y2: y2)
    }

    static let oro = sfuma(0xFFDD80, 0xE8A62C, y1: 3, y2: 20)        // gGold
    static let oroScuro = sfuma(0xD99A26, 0xB07410)                  // gGoldD
    static let rosa = sfuma(0xFFBBD8, 0xEC78AE)                      // gPink
    static let fogliaChiara = sfuma(0xBDE8C1, 0x7DC287)              // gLeaf
    static let fogliaScura = sfuma(0x95D09C, 0x5EA369)               // gLeafD
    static let tazza = sfuma(0xF3C895, 0xD0965A)                     // gCup
    static let esagono = sfuma(0xABCBFF, 0x6A97E6)                   // gHex
    static let fuoco = sfuma(0xFFB372, 0xEC6A30, y1: 3, y2: 20)      // gFlame
    static let fuocoRosso = sfuma(0xFF7C95, 0xDC345A)                // gFlameR
    static let cuffie = sfuma(0xBDEEDC, 0x7CC8AC)                    // gHp
    static let scatola = sfuma(0xEED8A8, 0xCFAF72)                   // gBox
    static let curatore = sfuma(0xE8DEFC, 0xC2AEF0)                  // gCur
    static let argento = sfuma(0xE4E9F1, 0xA9B3C5)                   // gSilver
    static let bronzo = sfuma(0xF4C49A, 0xD58B57, y1: 3, y2: 16)     // gBronze
    static let vin = sfuma(0x40444E, 0x202228)                       // gVin
    static let vinOro = sfuma(0xF7CB62, 0xD29524)                    // gVinG

    // le forme
    static func p(_ d: String) -> Path { PercorsoSVG.leggi(d) }

    /// st() della tavola: la stella concava a quattro punte.
    static func stella(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ k: CGFloat = 0.2) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: cx, y: cy - r))
        p.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + k * r, y: cy - k * r))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + k * r, y: cy + k * r))
        p.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - k * r, y: cy + k * r))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - k * r, y: cy - k * r))
        p.closeSubpath()
        return p
    }
    static func cerchio(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }
    static func rett(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rx: CGFloat = 0) -> Path {
        let r = CGRect(x: x, y: y, width: w, height: h)
        return rx > 0 ? Path(roundedRect: r, cornerSize: CGSize(width: rx, height: rx), style: .circular) : Path(r)
    }

    // i nodi
    static func forma(_ path: Path, _ vernice: Vernice) -> Nodo {
        .strato(Strato(forma: path, riempi: vernice, tratto: nil, riquadro: path.cgPath.boundingBoxOfPath))
    }
    /// Solo tratto, senza riempimento. In SVG il tratto parte con punta piatta e giunto ad angolo.
    static func linea(_ path: Path, _ colore: UInt32, _ spessore: CGFloat, punta: CGLineCap = .butt, giunto: CGLineJoin = .miter) -> Nodo {
        .strato(Strato(forma: path, riempi: nil, tratto: Tratto(colore: rgb(colore), spessore: spessore, punta: punta, giunto: giunto),
                       riquadro: path.cgPath.boundingBoxOfPath))
    }
    static func muove(_ moto: Moto, _ x: CGFloat, _ y: CGFloat, opacita: Double = 1, _ figli: [Nodo]) -> Nodo {
        .gruppo(Gruppo(moto: moto, perno: CGPoint(x: x, y: y), opacita: opacita, figli: figli))
    }

    // le tre fiamme della tavola
    static let fuori = "M12 2.6c.9 3.6 6 5.8 6 11.2a6 6 0 0 1-12 0c0-3.3 2.4-4.6 2.9-7.3 1.3 1 2 2.4 2 3.9 1.4-1.6 1.7-4.6 1.1-7.8z"
    static let mezzo = "M12 7.4c.7 2.4 4.4 4 4.4 7.8a4.4 4.4 0 0 1-8.8 0c0-2.3 1.6-3.1 2.1-5 .9.7 1.4 1.7 1.4 2.8 1-1.2 1.2-3.3.9-5.6z"
    static let cuore = "M12 12.4c1.4 1.4 3 2.4 3 4.2a3 3 0 0 1-6 0c0-1.5 1-2.3 1.5-3.5.6.5.9 1.2.9 2 .6-.8.8-1.7.6-2.7z"

    // MARK: ognuno dei badge

    static func founder() -> [Nodo] {
        [muove(.corona, 12, 20, [
            forma(p("M3.2 8.6 7.6 12.4 12 5.2l4.4 7.2 4.4-3.8-1.6 8.6H4.8z"), oro),
            forma(p("M4.8 17.2h14.4l-.5 2.6a1 1 0 0 1-1 .8H6.3a1 1 0 0 1-1-.8z"), oroScuro),
            muove(.brilla(0.7, ritardo: 0, tiene: true), 3.2, 8.6, [forma(cerchio(3.2, 8.6, 1.6), oro)]),
            muove(.brilla(0.7, ritardo: 0.08, tiene: true), 12, 5.2, [forma(cerchio(12, 5.2, 1.7), oro)]),
            muove(.brilla(0.7, ritardo: 0.16, tiene: true), 20.8, 8.6, [forma(cerchio(20.8, 8.6, 1.6), oro)]),
            forma(p("M12 11.4l1.4 2-1.4 2-1.4-2z"), tinta(0xE5604D)),
        ])]
    }

    /// GOAT (id founder_friend): la capra Rosa della tavola del badge GOAT (scelta di carpa, 11 dicembre 2026). Testa di
    /// fronte nel rosa del badge di prima, corna d'oro, barbetta e la stellina di prima. Passandoci sopra scuote la testa
    /// e la stella brilla.
    static func founderFriend() -> [Nodo] {
        let corno = sfuma(0xFFE39A, 0xDE9C2A)
        let narice = { (cx: CGFloat) in Path(ellipseIn: CGRect(x: cx - 0.45, y: 16.04, width: 0.9, height: 0.72)) }
        return [
            muove(.cenno, 12, 20, [
                forma(p("M9.6 7.2C9 5.1 7.6 3.8 5.6 3.4c1.1 1.1 1.8 2.6 2.1 4.6z"), corno),
                forma(p("M14.4 7.2c.6-2.1 2-3.4 4-3.8-1.1 1.1-1.8 2.6-2.1 4.6z"), corno),
                forma(p("M7.8 9.6C6 8.9 3.9 9.3 2.4 10.8c1.7 1.1 3.8 1.1 5.6.2z"), tinta(0xE56CA2)),
                forma(p("M16.2 9.6c1.8-.7 3.9-.3 5.4 1.2-1.7 1.1-3.8 1.1-5.6.2z"), tinta(0xE56CA2)),
                forma(p("M10.7 18.2c.2 1.8.7 3.2 1.3 4 .6-.8 1.1-2.2 1.3-4z"), tinta(0xD9558F)),
                forma(p("M7.3 8.8c0-1.9 2-2.7 4.7-2.7s4.7.8 4.7 2.7c0 3.6-1.2 6.6-2.3 8.5-.6 1.1-1.4 1.6-2.4 1.6s-1.8-.5-2.4-1.6c-1.1-1.9-2.3-4.9-2.3-8.5z"), rosa),
                forma(rett(8.9, 10.8, 1.9, 1, 0.5), tinta(0x5B1D3B)),
                forma(rett(13.2, 10.8, 1.9, 1, 0.5), tinta(0x5B1D3B)),
                forma(narice(11.1), tinta(0xA83A6C)),
                forma(narice(12.9), tinta(0xA83A6C)),
            ]),
            muove(.brilla(0.6, ritardo: 0.1, tiene: false), 21.2, 6.4, [forma(stella(21.2, 6.4, 2), tinta(0xD9558F))]),
        ]
    }

    static func earlySupporter() -> [Nodo] {
        [
            linea(p("M3.2 20.8 5.8 18.2"), 0x4E8456, 1.7, punta: .round),
            muove(.foglia, 5.4, 18.6, [
                forma(p("M5 19C5 10.2 10.2 5 19 5c0 8.8-5.2 14-14 14z"), fogliaChiara),
                forma(p("M5 19C5 10.2 10.2 5 19 5z"), fogliaScura),
                linea(p("M5.8 18.2 14.8 9.2"), 0x4E8456, 1.4, punta: .round),
            ]),
        ]
    }

    static func supporter() -> [Nodo] {
        [
            muove(.vapore(ritardo: 0), 0, 0, [linea(p("M9.6 7.6c-1.1-1 .9-2 0-3.4"), 0xC9A27E, 1.5, punta: .round)]),
            muove(.vapore(ritardo: 0.35), 0, 0, [linea(p("M13.2 7.6c-1.1-1 .9-2 0-3.4"), 0xC9A27E, 1.5, punta: .round)]),
            linea(p("M17 11.2h1.2a2.3 2.3 0 0 1 0 4.6h-1.6"), 0xC98F55, 1.8),
            forma(p("M4.6 9.6h12.8v4.2a5 5 0 0 1-5 5h-2.8a5 5 0 0 1-5-5z"), tazza),
            forma(p("M4.6 9.6h12.8v1.9H4.6z"), tinta(0x7A4A2C)),
            forma(rett(2.8, 19.6, 16.4, 1.8, 0.9), tinta(0xC98F55)),
        ]
    }

    /// Il diamante dei membri, taglio brillante visto di lato: corona in alto, punta in basso, ogni faccia col suo
    /// tono (dal più chiaro al più scuro) e un riflesso bianco netto. Ametista, zaffiro, rubino; dal secondo livello
    /// la punta ha una faccia in più, al terzo c'è il lampo. Passandoci sopra fa un salto e la luce corre sulle facce.
    static func brillante(livello: Int) -> [Nodo] {
        let toni: [UInt32] = switch livello {
        case 1: [0xF3EEFF, 0xD8CDFF, 0xB9A7F8, 0x937AE7, 0x6B53C6]
        case 2: [0xECF3FF, 0xC5D8FF, 0x95B6FA, 0x6088ED, 0x3E60CC]
        default: [0xFFF0F7, 0xFFC9DF, 0xF89CC4, 0xE3659F, 0xB63F79]
        }
        let g = CGPoint(x: 3.2, y: 9.4), h = CGPoint(x: 20.8, y: 9.4), punta = CGPoint(x: 12, y: 21.4)
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        var facce: [([CGPoint], Int, Int)] = [
            ([g, pt(7.8, 4.4), pt(9.9, 9.4)], 1, 0), ([pt(7.8, 4.4), pt(12, 4.4), pt(9.9, 9.4)], 0, 1),
            ([pt(12, 4.4), pt(14.1, 9.4), pt(9.9, 9.4)], 1, 2), ([pt(12, 4.4), pt(16.2, 4.4), pt(14.1, 9.4)], 2, 3),
            ([pt(16.2, 4.4), h, pt(14.1, 9.4)], 3, 4),
        ]
        if livello == 1 {
            facce += [([g, pt(9.9, 9.4), punta], 2, 1), ([pt(9.9, 9.4), pt(14.1, 9.4), punta], 1, 2), ([pt(14.1, 9.4), h, punta], 4, 4)]
        } else {
            facce += [([g, pt(7.4, 9.4), punta], 2, 0), ([pt(7.4, 9.4), pt(12, 9.4), punta], 1, 1),
                      ([pt(12, 9.4), pt(16.6, 9.4), punta], 3, 3), ([pt(16.6, 9.4), h, punta], 4, 4)]
        }
        var pietra: [Nodo] = []
        for (punti, tono, turno) in facce {
            var forma = Path()
            forma.addLines(punti)
            forma.closeSubpath()
            // il tratto dello stesso colore chiude i fili di fondo fra una faccia e l'altra
            pietra.append(.strato(Strato(forma: forma, riempi: tinta(toni[tono]),
                                         tratto: Tratto(colore: rgb(toni[tono]), spessore: 0.35, punta: .round, giunto: .round),
                                         riquadro: forma.cgPath.boundingBoxOfPath)))
            pietra.append(muove(.luceFaccia(turno), 12, 12, opacita: 0, [Fa.forma(forma, tinta(0xFFFFFF))]))
        }
        pietra.append(muove(.riflesso, 12, 12, opacita: 0.9, [Fa.forma(p("M8.9 5.4H11L9.5 7.9Z"), tinta(0xFFFFFF))]))
        var nodi = [muove(.gemma, 12, 13, pietra)]
        if livello >= 3 {
            nodi.append(muove(.brilla(0.6, ritardo: 0.25, tiene: false), 20.4, 3.4, [Fa.forma(stella(20.4, 3.4, 2.6), tinta(0xFFE6F1))]))
        }
        return nodi
    }

    static func contributor() -> [Nodo] {
        [
            forma(p("M12 2.4l8.6 4.9v9.4L12 21.6l-8.6-4.9V7.3z"), esagono),
            muove(.parentesi(-1.6), 0, 0, [linea(p("M9.6 8.8 6.9 12l2.7 3.2"), 0x173761, 1.8, punta: .round, giunto: .round)]),
            muove(.parentesi(1.6), 0, 0, [linea(p("M14.4 8.8l2.7 3.2-2.7 3.2"), 0x173761, 1.8, punta: .round, giunto: .round)]),
            muove(.barra, 12, 12, [linea(p("M13 8.4 11 15.6"), 0x173761, 1.8, punta: .round)]),
        ]
    }

    static func seasonChampion() -> [Nodo] {
        [
            muove(.salto, 12, 21, [
                linea(p("M7.4 6.4H5.2a2.7 2.7 0 0 0 2.6 4.4M16.6 6.4h2.2a2.7 2.7 0 0 1-2.6 4.4"), 0xC98F1E, 1.6),
                forma(p("M7 3.6h10V9a5 5 0 0 1-10 0z"), oro),
                forma(p("M10.9 13.6h2.2v3.2h-2.2z"), oroScuro),
                forma(rett(7.6, 16.6, 8.8, 3.8, 1.1), oroScuro),
                forma(stella(12, 8.2, 2.8), tinta(0xFFE7A3)),
            ]),
            muove(.coriandolo(-2, ritardo: 0), 4.4, 4.6, opacita: 0, [forma(rett(3.6, 3.8, 1.7, 1.7), tinta(0xF49AC1))]),
            muove(.coriandolo(2, ritardo: 0.06), 19.6, 3.4, opacita: 0, [forma(rett(18.8, 2.6, 1.7, 1.7), tinta(0x8DB5F2))]),
            muove(.coriandolo(3, ritardo: 0.12), 20.8, 10.2, opacita: 0, [forma(rett(20, 9.4, 1.6, 1.6), tinta(0x9FD3A5))]),
        ]
    }

    static func seasonPodium() -> [Nodo] {
        [muove(.pendolo, 12, 2.5, [
            forma(p("M7 2.5h3.6l2.6 6.2-3 1.4z"), tinta(0x6F8FF0)),
            forma(p("M17 2.5h-3.6l-2.6 6.2 3 1.4z"), tinta(0x4F6FD6)),
            forma(cerchio(12, 15, 6.4), argento),
            forma(cerchio(12, 15, 4.5), tinta(0xE3E8F0)),
            forma(stella(12, 15, 3.2), tinta(0x8F9BB2)),
        ])]
    }

    /// Gli otto petali della coccarda, con le coordinate arrotondate a due cifre come nella tavola.
    static func petali(_ cx: CGFloat, _ cy: CGFloat, _ vernice: Vernice) -> [Nodo] {
        stride(from: 0.0, to: 360.0, by: 45.0).map { a in
            let x = ((cx + 5.1 * cos(a * .pi / 180)) * 100).rounded() / 100
            let y = ((cy + 5.1 * sin(a * .pi / 180)) * 100).rounded() / 100
            return forma(cerchio(x, y, 2.9), vernice)
        }
    }

    static func seasonTop10() -> [Nodo] {
        [
            forma(p("M8.6 14.2 6.6 21.4l2.7-1.3 1.7 2.2 1.3-6.8z"), tinta(0xB86E40)),
            forma(p("M15.4 14.2l2 7.2-2.7-1.3-1.7 2.2-1.3-6.8z"), tinta(0xCF8957)),
            muove(.ruota, 12, 10, petali(12, 10, bronzo) + [
                forma(cerchio(12, 10, 5.6), bronzo),
                forma(cerchio(12, 10, 3.4), tinta(0xC47E4E)),
            ]),
        ]
    }

    /// vinile() della tavola: i dischi dei minuti di ascolto.
    static func vinile(disco: Vernice, solco: UInt32, etichetta: UInt32, riflesso: UInt32, solcoInterno: UInt32?) -> [Nodo] {
        var nodi: [Nodo] = [
            forma(cerchio(12, 12, 9.6), disco),
            linea(cerchio(12, 12, 7.6), solco, 1),
        ]
        if let solcoInterno { nodi.append(linea(cerchio(12, 12, 5.6), solcoInterno, 1)) }
        nodi += [
            forma(cerchio(12, 12, 3.6), tinta(etichetta)),
            forma(cerchio(12, 12, 1), tinta(0x202228)),
            linea(p("M12 2.4a9.6 9.6 0 0 1 6.8 2.8"), riflesso, 1.3, punta: .round),
        ]
        return [muove(.disco, 12, 12, nodi)]
    }

    static func streak7() -> [Nodo] {
        // la fiamma piccola: translate(1.8 2.8) scale(.85) dentro il gruppo che si muove
        let piccola = CGAffineTransform(scaleX: 0.85, y: 0.85).concatenating(CGAffineTransform(translationX: 1.8, y: 2.8))
        return [muove(.fiamma, 12, 20, [.gruppo(Gruppo(fisso: piccola, figli: [forma(p(fuori), fuoco)]))])]
    }

    static func streak30() -> [Nodo] {
        [muove(.fiamma, 12, 20, [forma(p(fuori), fuoco), forma(p(cuore), tinta(0xFFD36B))])]
    }

    static func streak100() -> [Nodo] {
        [muove(.fiamma, 12, 20, [forma(p(fuori), fuocoRosso), forma(p(mezzo), tinta(0xF28B50)), forma(p(cuore), tinta(0xFFD36B))])]
    }

    /// Le tre carte del curatore, che si aprono a ventaglio. Il terzo livello ha una scintilla sull'angolo in alto a
    /// destra della carta dietro: viaggia con la carta e brilla come quella di "member" 3.
    static func carte(dietro: UInt32, mezzo: UInt32, davanti: Vernice, gioca: UInt32, scintilla: UInt32? = nil) -> [Nodo] {
        var ultima: [Nodo] = [forma(rett(9, 3, 12, 12, 2.6), tinta(dietro))]
        if let scintilla {
            ultima.append(muove(.brilla(0.6, ritardo: 0.25, tiene: false), 20.2, 3.8, [forma(stella(20.2, 3.8, 2.9), tinta(scintilla))]))
        }
        return [
            muove(.ventaglio(giro: 14, dx: 1.5, dy: -1), 15, 9, ultima),
            muove(.ventaglio(giro: 4), 12, 12, [forma(rett(6, 6, 12, 12, 2.6), tinta(mezzo))]),
            muove(.ventaglio(giro: -8, dx: -1, dy: 0.5), 9, 15, [
                forma(rett(3, 9, 12, 12, 2.6), davanti),
                forma(p("M7.7 12.4v5.2l4.4-2.6z"), tinta(gioca)),
            ]),
        ]
    }

    /// 10 persone seguono una sua playlist: lavanda, come nella tavola.
    static func curator() -> [Nodo] {
        carte(dietro: 0x8E6FE0, mezzo: 0xB39AEC, davanti: curatore, gioca: 0x6A4CC2)
    }

    /// 100 persone: azzurro acqua.
    static func curator100() -> [Nodo] {
        carte(dietro: 0x3E8FB0, mezzo: 0x6FB3D2, davanti: sfuma(0xCDEBF7, 0x9FD3EA), gioca: 0x1F5F80)
    }

    /// 1.000 persone: oro, con la scintilla.
    static func curator1k() -> [Nodo] {
        carte(dietro: 0xC98F1E, mezzo: 0xE9B949, davanti: sfuma(0xFFE7A3, 0xF2C14E), gioca: 0x8A5A0A, scintilla: 0xFFE7A3)
    }

    static func host() -> [Nodo] {
        [muove(.cenno, 12, 13, [
            linea(p("M4.8 14.4V12a7.2 7.2 0 0 1 14.4 0v2.4"), 0x5FAE93, 2, punta: .round),
            forma(rett(3, 13, 5, 7.6, 2.1), cuffie),
            forma(rett(16, 13, 5, 7.6, 2.1), cuffie),
            forma(rett(5.8, 14.6, 2.2, 4.4, 1.1), tinta(0x5FAE93)),
            forma(rett(16, 14.6, 2.2, 4.4, 1.1), tinta(0x5FAE93)),
        ])]
    }

    static func mover() -> [Nodo] {
        [muove(.salto, 12, 21, [
            muove(.aletta(-38), 4, 9.6, [forma(p("M4 9.6 2.4 6.4h8.2L12 9.6z"), tinta(0xCDB078))]),
            muove(.aletta(38), 20, 9.6, [forma(p("M20 9.6l1.6-3.2h-8.2L12 9.6z"), tinta(0xBFA067))]),
            forma(p("M4 9.6h16v9.2a1.4 1.4 0 0 1-1.4 1.4H5.4A1.4 1.4 0 0 1 4 18.8z"), scatola),
            forma(p("M10.6 9.6h2.8v4.4h-2.8z"), tinta(0xB8955A)),
        ])]
    }

    /// Per un badge che l'app non conosce ancora: un sigillo grigio a otto lobi, nello stile degli altri.
    static func sigillo() -> [Nodo] {
        let grigio = sfuma(0xD3D8E1, 0x9AA4B5, y1: 3, y2: 21)
        return [muove(.ruota, 12, 12, petali(12, 12, grigio) + [
            forma(cerchio(12, 12, 5.6), grigio),
            forma(cerchio(12, 12, 3.4), tinta(0x8C96A8)),
        ])]
    }
}

// MARK: - Il lettore dei percorsi SVG

/// Legge l'attributo `d` di un path SVG (M L H V C S Q T A Z, maiuscole e minuscole) e lo fa diventare un Path.
private enum PercorsoSVG {
    static func leggi(_ d: String) -> Path {
        var lettore = Scorritore(byte: Array(d.utf8))
        var path = Path()
        var punto = CGPoint.zero, partenza = CGPoint.zero
        var ultimoC: CGPoint?, ultimoQ: CGPoint?
        var comando: UInt8 = 0

        while let prossimo = lettore.sbircia() {
            if Scorritore.lettera(prossimo) {
                comando = prossimo
                lettore.i += 1
            } else if comando == 0 || comando == UInt8(ascii: "Z") || comando == UInt8(ascii: "z") {
                break
            }
            let relativo = comando >= UInt8(ascii: "a")
            let base = relativo ? punto : .zero
            var c: CGPoint?, q: CGPoint?
            switch comando | 0x20 {
            case UInt8(ascii: "m"):
                guard let x = lettore.numero(), let y = lettore.numero() else { return path }
                punto = CGPoint(x: base.x + x, y: base.y + y)
                path.move(to: punto)
                partenza = punto
                // le coppie che seguono un M sono linee
                comando = relativo ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"):
                guard let x = lettore.numero(), let y = lettore.numero() else { return path }
                punto = CGPoint(x: base.x + x, y: base.y + y)
                path.addLine(to: punto)
            case UInt8(ascii: "h"):
                guard let x = lettore.numero() else { return path }
                punto = CGPoint(x: base.x + x, y: punto.y)
                path.addLine(to: punto)
            case UInt8(ascii: "v"):
                guard let y = lettore.numero() else { return path }
                punto = CGPoint(x: punto.x, y: base.y + y)
                path.addLine(to: punto)
            case UInt8(ascii: "c"):
                guard let x1 = lettore.numero(), let y1 = lettore.numero(), let x2 = lettore.numero(), let y2 = lettore.numero(),
                      let x = lettore.numero(), let y = lettore.numero() else { return path }
                let c1 = CGPoint(x: base.x + x1, y: base.y + y1), c2 = CGPoint(x: base.x + x2, y: base.y + y2)
                punto = CGPoint(x: base.x + x, y: base.y + y)
                path.addCurve(to: punto, control1: c1, control2: c2)
                c = c2
            case UInt8(ascii: "s"):
                guard let x2 = lettore.numero(), let y2 = lettore.numero(), let x = lettore.numero(), let y = lettore.numero() else { return path }
                let c1 = ultimoC.map { CGPoint(x: 2 * punto.x - $0.x, y: 2 * punto.y - $0.y) } ?? punto
                let c2 = CGPoint(x: base.x + x2, y: base.y + y2)
                punto = CGPoint(x: base.x + x, y: base.y + y)
                path.addCurve(to: punto, control1: c1, control2: c2)
                c = c2
            case UInt8(ascii: "q"):
                guard let x1 = lettore.numero(), let y1 = lettore.numero(), let x = lettore.numero(), let y = lettore.numero() else { return path }
                let c1 = CGPoint(x: base.x + x1, y: base.y + y1)
                punto = CGPoint(x: base.x + x, y: base.y + y)
                path.addQuadCurve(to: punto, control: c1)
                q = c1
            case UInt8(ascii: "t"):
                guard let x = lettore.numero(), let y = lettore.numero() else { return path }
                let c1 = ultimoQ.map { CGPoint(x: 2 * punto.x - $0.x, y: 2 * punto.y - $0.y) } ?? punto
                punto = CGPoint(x: base.x + x, y: base.y + y)
                path.addQuadCurve(to: punto, control: c1)
                q = c1
            case UInt8(ascii: "a"):
                guard let rx = lettore.numero(), let ry = lettore.numero(), let rotazione = lettore.numero(),
                      let grande = lettore.bandiera(), let orario = lettore.bandiera(),
                      let x = lettore.numero(), let y = lettore.numero() else { return path }
                let fine = CGPoint(x: base.x + x, y: base.y + y)
                arco(&path, da: punto, a: fine, rx: rx, ry: ry, rotazione: rotazione, grande: grande, orario: orario)
                punto = fine
            case UInt8(ascii: "z"):
                path.closeSubpath()
                punto = partenza
            default:
                return path
            }
            ultimoC = c
            ultimoQ = q
        }
        return path
    }

    /// L'arco SVG dai due estremi al centro (appendice F.6.5 della specifica), poi in curve cubiche da al più 90°.
    private static func arco(_ path: inout Path, da p1: CGPoint, a p2: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat,
                             rotazione: CGFloat, grande: Bool, orario: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        if p1 == p2 { return }
        if rx == 0 || ry == 0 { path.addLine(to: p2); return }
        let phi = rotazione * .pi / 180
        let cosP = cos(phi), sinP = sin(phi)
        let mx = (p1.x - p2.x) / 2, my = (p1.y - p2.y) / 2
        let x1 = cosP * mx + sinP * my
        let y1 = -sinP * mx + cosP * my
        // raggi troppo piccoli: si allargano quanto basta
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { let s = lambda.squareRoot(); rx *= s; ry *= s }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = den > 0 ? max(0, num / den).squareRoot() : 0
        if grande == orario { coef = -coef }
        let cxp = coef * rx * y1 / ry
        let cyp = -coef * ry * x1 / rx
        let cx = cosP * cxp - sinP * cyp + (p1.x + p2.x) / 2
        let cy = sinP * cxp + cosP * cyp + (p1.y + p2.y) / 2
        func angolo(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta1 = angolo(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angolo((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !orario && delta > 0 { delta -= 2 * .pi }
        if orario && delta < 0 { delta += 2 * .pi }

        let pezzi = max(1, Int((abs(delta) / (.pi / 2) - 1e-6).rounded(.up)))
        let passo = delta / CGFloat(pezzi)
        let alfa = 4.0 / 3.0 * tan(passo / 4)
        func punto(_ t: CGFloat) -> CGPoint {
            let x = rx * cos(t), y = ry * sin(t)
            return CGPoint(x: cx + cosP * x - sinP * y, y: cy + sinP * x + cosP * y)
        }
        func tangente(_ t: CGFloat) -> CGPoint {
            let x = -rx * sin(t), y = ry * cos(t)
            return CGPoint(x: cosP * x - sinP * y, y: sinP * x + cosP * y)
        }
        var t = theta1
        for i in 0..<pezzi {
            let t2 = t + passo
            let a = punto(t), b = i == pezzi - 1 ? p2 : punto(t2)
            let da = tangente(t), db = tangente(t2)
            path.addCurve(to: b,
                          control1: CGPoint(x: a.x + alfa * da.x, y: a.y + alfa * da.y),
                          control2: CGPoint(x: b.x - alfa * db.x, y: b.y - alfa * db.y))
            t = t2
        }
    }

    /// Scorre i caratteri: numeri compatti come "1.4-1.6" o ".9.6", bandiere degli archi, comandi.
    private struct Scorritore {
        let byte: [UInt8]
        var i = 0

        static func lettera(_ c: UInt8) -> Bool {
            (c >= UInt8(ascii: "A") && c <= UInt8(ascii: "Z") && c != UInt8(ascii: "E"))
                || (c >= UInt8(ascii: "a") && c <= UInt8(ascii: "z") && c != UInt8(ascii: "e"))
        }

        mutating func salta() {
            while i < byte.count, byte[i] == 32 || byte[i] == 44 || byte[i] == 9 || byte[i] == 10 || byte[i] == 13 { i += 1 }
        }

        mutating func sbircia() -> UInt8? {
            salta()
            return i < byte.count ? byte[i] : nil
        }

        mutating func numero() -> CGFloat? {
            salta()
            let inizio = i
            if i < byte.count, byte[i] == UInt8(ascii: "+") || byte[i] == UInt8(ascii: "-") { i += 1 }
            var cifre = false, punto = false
            while i < byte.count {
                let c = byte[i]
                if c >= 48 && c <= 57 { cifre = true; i += 1 }
                else if c == UInt8(ascii: ".") && !punto { punto = true; i += 1 }
                else { break }
            }
            if cifre, i < byte.count, byte[i] == UInt8(ascii: "e") || byte[i] == UInt8(ascii: "E") {
                var j = i + 1
                if j < byte.count, byte[j] == UInt8(ascii: "+") || byte[j] == UInt8(ascii: "-") { j += 1 }
                if j < byte.count, byte[j] >= 48 && byte[j] <= 57 {
                    i = j
                    while i < byte.count, byte[i] >= 48 && byte[i] <= 57 { i += 1 }
                }
            }
            guard cifre, let v = Double(String(decoding: byte[inizio..<i], as: UTF8.self)) else { i = inizio; return nil }
            return CGFloat(v)
        }

        mutating func bandiera() -> Bool? {
            salta()
            guard i < byte.count, byte[i] == 48 || byte[i] == 49 else { return nil }
            i += 1
            return byte[i - 1] == 49
        }
    }
}
