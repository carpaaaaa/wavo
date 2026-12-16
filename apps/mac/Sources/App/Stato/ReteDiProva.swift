import Foundation
import PlayerCloud
import PlayerCore

/// La rete per le prove di velocità, solo nelle build di prova (`Prova.valore`): sta davanti alle due strade che vanno
/// su internet (il catalogo di `Nucleo.rete` e il server di `Server`) e le conta, le rallenta o le spegne.
///
///   PROVA_RETE=conta        conta e basta
///   PROVA_RETE=lenta:<ms>   ogni richiesta aspetta <ms> prima di partire (la rete di un telefono)
///   PROVA_RETE=spenta       ogni richiesta fallisce come senza rete
///   PROVA_TEMPI=1           `Tempi.segna` scrive sul terminale quando compare cosa, con le richieste fatte fin lì
///
/// Le copertine non passano di qui (`AsyncImage` e la loro memoria su disco): si contano solo i dati.
struct ReteDiProva: HTTPClient, HTTPTransport {
    enum Modo: Equatable { case conta, lenta(Int), spenta }

    /// Il modo scelto, o nulla: allora la rete è quella di sempre e niente di questo file entra in gioco.
    static let modo: Modo? = {
        guard let valore = Prova.valore("PROVA_RETE") else { return nil }
        if valore == "spenta" { return .spenta }
        if valore.hasPrefix("lenta:"), let ms = Int(valore.dropFirst(6)) { return .lenta(ms) }
        return .conta
    }()

    let tipo: Contatore.Tipo
    let dentro: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        Contatore.comune.conta(tipo)
        switch Self.modo {
        case .spenta: throw URLError(.notConnectedToInternet)
        case .lenta(let ms): try await Task.sleep(for: .milliseconds(ms))
        case .conta, nil: break
        }
        return try await dentro(request)
    }

    /// Le richieste fatte da quando l'app è partita, per strada.
    final class Contatore: @unchecked Sendable {
        enum Tipo: String { case catalogo, server }
        static let comune = Contatore()
        private let lock = NSLock()
        private var conti: [Tipo: Int] = [:]

        func conta(_ tipo: Tipo) { lock.lock(); conti[tipo, default: 0] += 1; lock.unlock() }
        var riassunto: String {
            lock.lock(); defer { lock.unlock() }
            return "catalogo \(conti[.catalogo] ?? 0), server \(conti[.server] ?? 0)"
        }
    }
}

/// Quando le cose compaiono, per le prove di velocità (`PROVA_TEMPI=1`): millisecondi dall'avvio e richieste fatte.
enum Tempi {
    static let attivi = Prova.valore("PROVA_TEMPI") != nil
    private static let partenza = Date()

    /// Da chiamare all'avvio, perché lo zero sia l'avvio e non la prima misura.
    static func avvia() { _ = partenza }

    /// Il testo si costruisce solo con le misure accese: fuori dalle prove `segna` non costa niente.
    static func segna(_ cosa: @autoclosure () -> String) {
        guard attivi else { return }
        let ms = Int(Date().timeIntervalSince(partenza) * 1000)
        FileHandle.standardError.write(Data("[tempi] +\(ms) ms \(cosa()) (richieste: \(ReteDiProva.Contatore.comune.riassunto))\n".utf8))
    }
}
