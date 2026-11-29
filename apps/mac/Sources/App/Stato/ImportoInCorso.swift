import Foundation

/// Un'importazione in corso (o appena finita), tenuta dall'app e non dal foglio: chi chiude il foglio può continuare a
/// usare Wavo mentre i brani si portano, e la barra in basso a sinistra (`BarraImporto`) mostra a che punto è.
@MainActor @Observable
final class ImportoInCorso {
    enum Fase: Equatable {
        case corsa
        case finito
        case fallito(String)
    }

    var fase: Fase = .corsa
    /// Da 0 a 1.
    var quota = 0.0
    /// Il brano (o la lista) che si sta portando adesso.
    var voce = ""
    var esito: EsitoImportazione?
    @ObservationIgnored var lavoro: Task<Void, Never>?

    /// Ferma il lavoro: quello che è già nella libreria ci resta, e riportando di nuovo si riprende da lì.
    func ferma() {
        lavoro?.cancel()
        lavoro = nil
    }
}
