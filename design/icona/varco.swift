// Le varianti di «Varco», il disco pieno attraversato da un'onda vuota a forma di W.
// L'onda è un coseno vero (due conche e la cresta in mezzo), campionato fitto e contornato in una sagoma piena.
//   swift varco.swift      scrive segni/varco-<variante>[-sopra|-sotto].svg
import CoreGraphics
import Foundation

let lato: CGFloat = 1024
let cartella = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("segni")
try? FileManager.default.createDirectory(at: cartella, withIntermediateDirectories: true)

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
    let testo = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" width=\"1024\" height=\"1024\"><path fill=\"#000\" d=\"\(svg(p))\"/></svg>"
    try! testo.write(to: cartella.appendingPathComponent(nome + ".svg"), atomically: true, encoding: .utf8)
}

struct Variante {
    var nome: String
    /// Raggio del disco sul quadrato di 1024.
    var raggio: CGFloat = 300
    /// Altezza dell'onda (metà dello scarto fra creste e conche) e spessore del vuoto.
    var ampiezza: CGFloat = 70
    var vuoto: CGFloat = 60
    /// Dove sta l'onda: positivo più in basso del centro.
    var abbassa: CGFloat = 40
    /// Quanto è larga l'onda rispetto al disco (1 = da bordo a bordo); sotto 1 il vuoto finisce dentro, a capo tondo.
    var larghezza: CGFloat = 1.25
    /// Vero per tenere le due parti come strati separati (sopra e sotto), per il vetro.
    var strati = false
}

/// L'onda: y = abbassa + A·cos(4πx/L) con la cresta in mezzo (y verso il basso: la cresta ha y minore).
func onda(_ v: Variante) -> CGPath {
    let L = 2 * v.raggio * v.larghezza
    let m = CGMutablePath()
    let passi = 240
    for i in 0...passi {
        let x = -L / 2 + L * CGFloat(i) / CGFloat(passi)
        let y = v.abbassa + v.ampiezza * cos(4 * .pi * x / L + .pi)
        let p = CGPoint(x: lato / 2 + x, y: lato / 2 + y)
        if i == 0 { m.move(to: p) } else { m.addLine(to: p) }
    }
    let capo: CGLineCap = v.larghezza < 1 ? .round : .butt
    return m.copy(strokingWithWidth: v.vuoto, lineCap: capo, lineJoin: .round, miterLimit: 4)
}

func disco(_ v: Variante) -> CGPath {
    CGPath(ellipseIn: CGRect(x: lato / 2 - v.raggio, y: lato / 2 - v.raggio, width: 2 * v.raggio, height: 2 * v.raggio), transform: nil)
}

let varianti: [Variante] = [
    Variante(nome: "originale", raggio: 300, ampiezza: 70, vuoto: 64, abbassa: 30, larghezza: 1.2),
    Variante(nome: "sottile", raggio: 300, ampiezza: 62, vuoto: 40, abbassa: 40, larghezza: 1.2),
    Variante(nome: "orizzonte", raggio: 300, ampiezza: 54, vuoto: 46, abbassa: 92, larghezza: 1.2),
    Variante(nome: "insenatura", raggio: 300, ampiezza: 64, vuoto: 52, abbassa: 40, larghezza: 0.72),
    Variante(nome: "marea", raggio: 300, ampiezza: 62, vuoto: 46, abbassa: 40, larghezza: 1.2, strati: true),
    Variante(nome: "notte", raggio: 300, ampiezza: 62, vuoto: 46, abbassa: 40, larghezza: 1.2),
]

for v in varianti {
    let d = disco(v), o = onda(v)
    scrivi("varco-\(v.nome)", d.subtracting(o).normalized())
    if v.strati {
        // le due parti staccate dall'onda: sopra tutto quello che sta sopra la linea dell'onda, sotto il resto
        let L = 2 * v.raggio * v.larghezza
        let sopraOnda = CGMutablePath()
        sopraOnda.move(to: CGPoint(x: lato / 2 - L / 2, y: 0))
        for i in 0...240 {
            let x = -L / 2 + L * CGFloat(i) / 240
            sopraOnda.addLine(to: CGPoint(x: lato / 2 + x, y: lato / 2 + v.abbassa + v.ampiezza * cos(4 * .pi * x / L + .pi)))
        }
        sopraOnda.addLine(to: CGPoint(x: lato / 2 + L / 2, y: 0))
        sopraOnda.closeSubpath()
        let parti = d.subtracting(o).normalized()
        scrivi("varco-\(v.nome)-sopra", parti.intersection(sopraOnda).normalized())
        scrivi("varco-\(v.nome)-sotto", parti.subtracting(sopraOnda).normalized())
    }
    print(v.nome)
}
