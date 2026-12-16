import Foundation
import ImageIO

/// Le copertine già viste, pronte da disegnare.
///
/// `AsyncImage` non ne tiene nessuna: una tessera che usciva dallo schermo e rientrava (scorrendo la Libreria in giù e
/// poi di nuovo in su) ripartiva dal riquadro vuoto, rileggeva l'immagine e la decodificava da capo (carpa, 14 dic 2026).
/// Qui ogni immagine si prende una volta sola (dal disco di `URLCache` o dalla rete), si decodifica fuori dal filo
/// principale, al più `lato` pixel per parte, e resta in memoria: chi la ritrova la disegna subito, senza vuoto.
/// La memoria la svuota il sistema quando serve (`NSCache`); il disco resta quello di `URLCache` (512 MB).
final class MemoriaImmagini: @unchecked Sendable {
    static let comune = MemoriaImmagini()

    /// Il lato più lungo di un'immagine decodificata: le copertine del catalogo arrivano già alla misura chiesta
    /// (`ridotta`), quelle caricate da chi usa l'app possono essere grandi.
    static let lato = 1000

    private final class Scatola {
        let immagine: CGImage
        init(_ immagine: CGImage) { self.immagine = immagine }
    }

    private let memoria = NSCache<NSURL, Scatola>()
    private let lock = NSLock()
    private var inViaggio: [URL: Task<CGImage?, Never>] = [:]

    private init() {
        #if os(iOS)
        memoria.totalCostLimit = 160 * 1024 * 1024
        #else
        memoria.totalCostLimit = 320 * 1024 * 1024
        #endif
    }

    /// L'immagine se è già in memoria, senza aspettare niente: per disegnarla nel primo fotogramma.
    func subito(_ url: URL) -> CGImage? {
        memoria.object(forKey: url as NSURL)?.immagine
    }

    /// L'immagine, presa una volta sola anche se la chiedono in tanti insieme.
    func carica(_ url: URL) async -> CGImage? {
        if let pronta = subito(url) { return pronta }
        let viaggio: Task<CGImage?, Never> = lock.withLock {
            if let viaggio = inViaggio[url] { return viaggio }
            let nuovo = Task.detached(priority: .userInitiated) { [self] () -> CGImage? in
                Tempi.segna("copertina presa: \(url.lastPathComponent)")
                guard let dati = await Self.dati(url), let immagine = Self.decodifica(dati, lato: Self.lato) else { return nil }
                memoria.setObject(Scatola(immagine), forKey: url as NSURL, cost: immagine.bytesPerRow * immagine.height)
                return immagine
            }
            inViaggio[url] = nuovo
            return nuovo
        }
        let immagine = await viaggio.value
        lock.withLock { if inViaggio[url] == viaggio { inViaggio[url] = nil } }
        return immagine
    }

    /// Prende in anticipo le immagini che stanno per servire (le copertine della Libreria), una alla volta e senza fretta.
    func prepara(_ indirizzi: [URL]) {
        let mancano = indirizzi.filter { subito($0) == nil }
        guard !mancano.isEmpty else { return }
        Task.detached(priority: .utility) { [self] in
            for url in mancano { _ = await carica(url) }
        }
    }

    /// Le copertine non cambiano a un indirizzo dato (il catalogo e il server di Wavo le danno con l'impronta o con un
    /// anno di validità): quella sul disco vale sempre, anche senza rete.
    private static func dati(_ url: URL) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        var richiesta = URLRequest(url: url)
        richiesta.cachePolicy = .returnCacheDataElseLoad
        guard let (dati, risposta) = try? await URLSession.shared.data(for: richiesta),
              (risposta as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { return nil }
        return dati
    }

    /// Decodifica subito (non al primo disegno, che cadrebbe sul filo principale) e al più `lato` pixel per parte.
    static func decodifica(_ dati: Data, lato: Int) -> CGImage? {
        guard let sorgente = CGImageSourceCreateWithData(dati as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opzioni: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: lato,
        ]
        return CGImageSourceCreateThumbnailAtIndex(sorgente, 0, opzioni as CFDictionary)
    }
}
