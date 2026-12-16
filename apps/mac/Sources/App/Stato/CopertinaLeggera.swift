import Foundation
import ImageIO
import UniformTypeIdentifiers

/// La copertina di una playlist come parte per il server: girata dritta, col lato lungo al massimo di 1200 pixel, in JPEG.
/// Prima partiva il file com'era, anche 4 MB, e una ventina di foto riempivano lo spazio dell'account (64 MB in tutto).
/// Resta PNG solo un'immagine che usa davvero la trasparenza; le animate (GIF, PNG o WebP a più fotogrammi) partono come
/// sono, se no perderebbero il movimento. Va bene anche per le foto HEIC dell'iPhone, che il server non accetterebbe.
enum CopertinaLeggera {
    /// 1200: le copertine più grandi sono quelle a tutto schermo della Home sull'iPhone (402 punti × 3).
    static let lato = 1200
    static let qualita = 0.85
    /// I formati che il server accetta così come sono.
    static let tipiDelServer: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/gif"]

    /// I dati da mandare e il loro tipo. Se l'immagine non si legge torna com'è: decide il server.
    static func prepara(_ dati: Data, tipo: String) -> (dati: Data, tipo: String) {
        guard let sorgente = CGImageSourceCreateWithData(dati as CFData, nil), CGImageSourceGetCount(sorgente) > 0 else {
            return (dati, tipo)
        }
        let letto = (CGImageSourceGetType(sorgente) as String?).flatMap { UTType($0)?.preferredMIMEType } ?? tipo
        let animabile: Set<String> = ["image/gif", "image/png", "image/webp"]
        if CGImageSourceGetCount(sorgente) > 1, animabile.contains(letto) { return (dati, letto) }

        let opzioni: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: lato]
        guard let figura = CGImageSourceCreateThumbnailAtIndex(sorgente, 0, opzioni as CFDictionary) else { return (dati, tipo) }
        // Le strade possibili; parte la più leggera, così una copertina non pesa mai più di prima. Le foto finiscono in
        // JPEG; una grafica a tinte piatte può pesare meno in PNG; un file già piccolo in un formato del server resta com'è.
        var strade: [(dati: Data, tipo: String)] = []
        if tipiDelServer.contains(letto) { strade.append((dati, letto)) }
        if usaTrasparenza(figura) {
            if let png = codifica(figura, png: true) { strade.append((png, "image/png")) }
        } else {
            if let jpeg = codifica(figura, png: false) { strade.append((jpeg, "image/jpeg")) }
            if letto == "image/png" || letto == "image/gif", let png = codifica(figura, png: true) { strade.append((png, "image/png")) }
        }
        return strade.min { $0.dati.count < $1.dati.count } ?? (dati, tipo)
    }

    /// Vero se almeno un pixel non è pieno: un canale alfa tutto a 255 (gli screenshot) non conta.
    static func usaTrasparenza(_ figura: CGImage) -> Bool {
        switch figura.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let larga = figura.width, alta = figura.height
        guard let contesto = CGContext(data: nil, width: larga, height: alta, bitsPerComponent: 8, bytesPerRow: larga * 4,
                                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let memoria = contesto.data else { return true }
        contesto.draw(figura, in: CGRect(x: 0, y: 0, width: larga, height: alta))
        let byte = memoria.bindMemory(to: UInt8.self, capacity: larga * alta * 4)
        for indice in stride(from: 3, to: larga * alta * 4, by: 4) where byte[indice] < 255 { return true }
        return false
    }

    private static func codifica(_ figura: CGImage, png: Bool) -> Data? {
        let uscita = NSMutableData()
        guard let destinazione = CGImageDestinationCreateWithData(uscita, (png ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil)
        else { return nil }
        // i pixel sono già dritti: orientamento 1 scritto apposta
        var proprieta: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if !png { proprieta[kCGImageDestinationLossyCompressionQuality] = qualita }
        CGImageDestinationAddImage(destinazione, figura, proprieta as CFDictionary)
        guard CGImageDestinationFinalize(destinazione) else { return nil }
        return uscita as Data
    }
}
