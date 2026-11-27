import Foundation

extension Servizi {
    /// I servizi con i dati di prova: l'app si vede piena senza server né catalogo.
    static func diProva() -> Servizi {
        Servizi(catalogo: ProvaCatalogo(), libreria: ProvaLibreria(), sociale: ProvaSociale(),
                account: ProvaAccount(), jam: ProvaJam(), impostazioni: ProvaImpostazioni())
    }
}
