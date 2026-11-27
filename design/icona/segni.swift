// I segni di Wavo per la tavola delle icone: forme piene, una sola, monocrome. Ogni tratto è già contornato in una
// sagoma piena (le immagini piatte che Xcode ricava dall'icona riempiono i tratti chiusi): niente `stroke` nello SVG.
//   swift segni.swift      scrive segni/<nome>.svg (spazio 1024 x 1024, segno dentro un quadrato di circa 560)
import CoreGraphics
import Foundation

let lato: CGFloat = 1024
let qui = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let cartella = qui.appendingPathComponent("segni")
try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)

/// Il tracciato in coordinate SVG (y verso il basso), con le curve così come sono.
func svg(_ p: CGPath) -> String {
    var d = ""
    p.applyWithBlock { el in
        let e = el.pointee, pt = e.points
        func f(_ q: CGPoint) -> String { String(format: "%.2f %.2f", q.x, q.y) }
        switch e.type {
        case .moveToPoint: d += "M\(f(pt[0]))"
        case .addLineToPoint: d += "L\(f(pt[0]))"
        case .addQuadCurveToPoint: d += "Q\(f(pt[0])) \(f(pt[1]))"
        case .addCurveToPoint: d += "C\(f(pt[0])) \(f(pt[1])) \(f(pt[2]))"
        case .closeSubpath: d += "Z"
        @unknown default: break
        }
    }
    return d
}

func scrivi(_ nome: String, _ p: CGPath) {
    let testo = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
    <path fill="#000" fill-rule="nonzero" d="\(svg(p))"/>
    </svg>
    """
    try! testo.write(to: cartella.appendingPathComponent(nome + ".svg"), atomically: true, encoding: .utf8)
    let b = p.boundingBoxOfPath
    print(nome, String(format: "ingombro %.0f x %.0f, centro %.0f %.0f", b.width, b.height, b.midX, b.midY))
}

/// Rimette il segno al centro del quadrato e alla misura voluta (il lato più lungo).
func centra(_ p: CGPath, misura: CGFloat) -> CGPath {
    let b = p.boundingBoxOfPath
    let s = misura / max(b.width, b.height)
    var t = CGAffineTransform(translationX: lato / 2, y: lato / 2).scaledBy(x: s, y: s).translatedBy(x: -b.midX, y: -b.midY)
    return p.copy(using: &t)!
}

// «Cresta»: una W piena. Le due valli sono punte vive, il colmo in mezzo è la cresta tonda di un'onda;
// le estremità in alto finiscono tagliate di traverso, come i tratti.
func cresta() -> CGPath {
    let m = CGMutablePath()
    let w: CGFloat = 132
    m.move(to: CGPoint(x: 0, y: 0))
    m.addLine(to: CGPoint(x: 150, y: 470))
    m.addLine(to: CGPoint(x: 270, y: 150))
    m.addArc(center: CGPoint(x: 340, y: 150), radius: 70, startAngle: .pi, endAngle: 0, clockwise: false)
    m.addLine(to: CGPoint(x: 530, y: 470))
    m.addLine(to: CGPoint(x: 680, y: 0))
    return centra(m.copy(strokingWithWidth: w, lineCap: .butt, lineJoin: .miter, miterLimit: 4).normalized(), misura: 600)
}

// «Onda»: un tratto solo, morbido, di peso uguale dall'inizio alla fine: due conche e tre creste che fanno la W.
func onda() -> CGPath {
    let m = CGMutablePath()
    m.move(to: CGPoint(x: 0, y: 40))
    m.addCurve(to: CGPoint(x: 170, y: 360), control1: CGPoint(x: 40, y: 330), control2: CGPoint(x: 110, y: 360))
    m.addCurve(to: CGPoint(x: 340, y: 110), control1: CGPoint(x: 240, y: 360), control2: CGPoint(x: 280, y: 110))
    m.addCurve(to: CGPoint(x: 510, y: 360), control1: CGPoint(x: 400, y: 110), control2: CGPoint(x: 440, y: 360))
    m.addCurve(to: CGPoint(x: 680, y: 40), control1: CGPoint(x: 570, y: 360), control2: CGPoint(x: 640, y: 330))
    return centra(m.copy(strokingWithWidth: 112, lineCap: .round, lineJoin: .round, miterLimit: 4).normalized(), misura: 620)
}

// «Varco»: un disco pieno attraversato da un'onda vuota a forma di W. Forma piena e fessura, niente altro.
func varco() -> CGPath {
    let disco = CGPath(ellipseIn: CGRect(x: -300, y: -300, width: 600, height: 600), transform: nil)
    let m = CGMutablePath()
    m.move(to: CGPoint(x: -360, y: -90))
    m.addCurve(to: CGPoint(x: -150, y: 110), control1: CGPoint(x: -300, y: 80), control2: CGPoint(x: -230, y: 110))
    m.addCurve(to: CGPoint(x: 0, y: -40), control1: CGPoint(x: -80, y: 110), control2: CGPoint(x: -50, y: -40))
    m.addCurve(to: CGPoint(x: 150, y: 110), control1: CGPoint(x: 50, y: -40), control2: CGPoint(x: 80, y: 110))
    m.addCurve(to: CGPoint(x: 360, y: -90), control1: CGPoint(x: 230, y: 110), control2: CGPoint(x: 300, y: 80))
    let fessura = m.copy(strokingWithWidth: 64, lineCap: .butt, lineJoin: .round, miterLimit: 4)
    return centra(disco.subtracting(fessura).normalized(), misura: 600)
}

// «Gemelle»: due V piene e arrotondate, una accanto all'altra, che si toccano in alto: la W fatta di due onde.
func gemelle() -> CGPath {
    func vu(_ x: CGFloat) -> CGPath {
        let m = CGMutablePath()
        m.move(to: CGPoint(x: x, y: 0))
        m.addLine(to: CGPoint(x: x + 170, y: 440))
        m.addLine(to: CGPoint(x: x + 340, y: 0))
        return m.copy(strokingWithWidth: 128, lineCap: .round, lineJoin: .round, miterLimit: 4)
    }
    return centra(vu(0).union(vu(330)).normalized(), misura: 600)
}

scrivi("cresta", cresta())
scrivi("onda", onda())
scrivi("varco", varco())
scrivi("gemelle", gemelle())
