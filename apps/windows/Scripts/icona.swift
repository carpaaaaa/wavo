// L'icona di Windows (src/App/Assets/AppIcon.ico) dalla stessa icona del Mac, «Fragola di notte», scelta da carpa il
// 27 novembre 2026: le due forme di apps/mac/Resources/AppIcon.icon con i loro colori, su un quadrato arrotondato del
// colore di fondo. Su Windows non c'è il vetro, quindi è disegnata piatta. Dentro: PNG da 16 a 256 pixel.
//
//   swift apps/windows/Scripts/icona.swift            (dalla cartella del progetto, sul Mac)
//
// L'icona va nell'eseguibile (ApplicationIcon in App.csproj), nella finestra e nell'installatore (pacchetto.sh).
import AppKit

let progetto = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let sorgente = progetto.appendingPathComponent("apps/mac/Resources/AppIcon.icon")
let uscita = progetto.appendingPathComponent("apps/windows/src/App/Assets/AppIcon.ico")
let misure = [16, 20, 24, 32, 40, 48, 64, 128, 256]

func fallito(_ testo: String) -> Never {
    FileHandle.standardError.write(("Fermato: " + testo + "\n").data(using: .utf8)!)
    exit(1)
}

// I colori da icon.json, quelli dell'aspetto di base: «extended-srgb:r,g,b,a».
func colore(_ valore: Any?) -> NSColor {
    guard let specializzazioni = valore as? [[String: Any]],
          let base = specializzazioni.first(where: { $0["appearance"] == nil }),
          let pieno = (base["value"] as? [String: Any])?["solid"] as? String,
          let numeri = pieno.split(separator: ":").last?.split(separator: ",").compactMap({ Double($0) }),
          numeri.count == 4
    else { fallito("colore non letto in icon.json") }
    return NSColor(srgbRed: numeri[0], green: numeri[1], blue: numeri[2], alpha: numeri[3])
}

guard let dati = try? Data(contentsOf: sorgente.appendingPathComponent("icon.json")),
      let documento = try? JSONSerialization.jsonObject(with: dati) as? [String: Any],
      let gruppi = documento["groups"] as? [[String: Any]]
else { fallito("non leggo \(sorgente.path)/icon.json") }
let fondo = colore(documento["fill-specializations"])
// Icon Composer elenca i gruppi dal più alto al più basso: si disegnano al contrario.
let strati: [(NSImage, NSColor)] = gruppi.reversed().flatMap { gruppo in
    ((gruppo["layers"] as? [[String: Any]]) ?? []).map { strato in
        guard let nome = strato["image-name"] as? String,
              let immagine = NSImage(contentsOf: sorgente.appendingPathComponent("Assets/\(nome)"))
        else { fallito("forma non letta in icon.json") }
        return (immagine, colore(strato["fill-specializations"]))
    }
}

func disegna(_ lato: Int) -> Data {
    guard let tela = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: lato, pixelsHigh: lato, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0),
          let contesto = NSGraphicsContext(bitmapImageRep: tela)
    else { fallito("tela da \(lato) pixel") }
    let tutto = NSRect(x: 0, y: 0, width: lato, height: lato)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = contesto
    contesto.imageInterpolation = .high
    let raggio = CGFloat(lato) * 0.2237
    fondo.setFill()
    NSBezierPath(roundedRect: tutto, xRadius: raggio, yRadius: raggio).fill()
    for (immagine, tinta) in strati {
        // la forma (nera nell'SVG) prende il suo colore: prima la forma, poi il colore solo dove c'è la forma
        let pezzo = NSImage(size: tutto.size, flipped: false) { area in
            immagine.draw(in: area)
            tinta.setFill()
            area.fill(using: .sourceAtop)
            return true
        }
        pezzo.draw(in: tutto)
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let png = tela.representation(using: .png, properties: [:]) else { fallito("PNG da \(lato) pixel") }
    return png
}

// Il file .ico: intestazione, una voce per misura, poi i PNG (Windows Vista e dopo li legge così).
var intestazione = Data()
func scrivi16(_ v: Int, in d: inout Data) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
func scrivi32(_ v: Int, in d: inout Data) { for i in 0..<4 { d.append(UInt8((v >> (8 * i)) & 0xFF)) } }
let immagini = misure.map(disegna)
scrivi16(0, in: &intestazione); scrivi16(1, in: &intestazione); scrivi16(misure.count, in: &intestazione)
var posto = 6 + 16 * misure.count
for (lato, png) in zip(misure, immagini) {
    intestazione.append(UInt8(lato >= 256 ? 0 : lato)); intestazione.append(UInt8(lato >= 256 ? 0 : lato))
    intestazione.append(0); intestazione.append(0)
    scrivi16(1, in: &intestazione); scrivi16(32, in: &intestazione)
    scrivi32(png.count, in: &intestazione); scrivi32(posto, in: &intestazione)
    posto += png.count
}
var file = intestazione
immagini.forEach { file.append($0) }
do {
    try FileManager.default.createDirectory(at: uscita.deletingLastPathComponent(), withIntermediateDirectories: true)
    try file.write(to: uscita)
} catch { fallito("non scrivo \(uscita.path): \(error)") }
print("\(uscita.path) (\(misure.map(String.init).joined(separator: ", ")) pixel, \(file.count) byte)")
