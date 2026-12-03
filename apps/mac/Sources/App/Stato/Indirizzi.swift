import Foundation

/// Gli indirizzi delle immagini che arrivano da fuori (server, amici, cataloghi). Un file del disco si apre solo se l'ha
/// scelto la persona qui, o se sta nelle cartelle dell'app (ritagli, prove), ed è un file vero di misura ragionevole.
/// Prima un `file:///dev/zero` messo nella foto di un profilo faceva leggere all'app un file senza fine. Su Windows la
/// stessa regola è `Rete.SiApre`.
enum Indirizzi {
    private static let chiave = NSLock()
    nonisolated(unsafe) private static var scelti: Set<String> = []

    /// Oltre questa misura un file non è una copertina.
    static let massimo = 50_000_000

    /// Un file che la persona ha appena scelto (una copertina, una foto): da adesso si può mostrare.
    @discardableResult
    static func scelto(_ file: URL) -> URL {
        guard file.isFileURL else { return file }
        chiave.lock()
        scelti.insert(file.standardizedFileURL.path)
        chiave.unlock()
        return file
    }

    /// Vero se l'immagine si può leggere: un indirizzo della rete, o un file come detto sopra.
    static func siApre(_ url: URL) -> Bool {
        guard url.isFileURL else {
            guard let schema = url.scheme?.lowercased(), schema == "https" || schema == "http" else { return false }
            return !(url.host ?? "").isEmpty
        }
        let percorso = url.standardizedFileURL.path
        chiave.lock()
        let sceltoQui = scelti.contains(percorso)
        chiave.unlock()
        let vero = url.standardizedFileURL.resolvingSymlinksInPath()
        guard sceltoQui || cartelleMie.contains(where: { vero.path.hasPrefix($0) }) else { return false }
        guard let valori = try? vero.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              valori.isRegularFile == true, (valori.fileSize ?? 0) <= massimo else { return false }
        return true
    }

    /// L'indirizzo se si può leggere, se no nullo: l'immagine resta vuota.
    static func permesso(_ url: URL?) -> URL? {
        guard let url, siApre(url) else { return nil }
        return url
    }

    private static let cartelleMie: [String] = {
        let gestore = FileManager.default
        var cartelle = [gestore.temporaryDirectory]
        if let id = Bundle.main.bundleIdentifier, let cache = gestore.urls(for: .cachesDirectory, in: .userDomainMask).first {
            cartelle.append(cache.appending(path: id))
        }
        if let supporto = gestore.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            cartelle.append(supporto.appending(path: Marchio.cartella))
        }
        return cartelle.map { $0.standardizedFileURL.resolvingSymlinksInPath().path + "/" }
    }()
}
