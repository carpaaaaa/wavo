import Foundation
import PlayerImport

/// Le corrispondenze sicure delle importazioni passate, su disco (Application Support, `Corrispondenze.json`): un
/// brano già trovato nel catalogo non si cerca più, quindi reimportare una libreria (o una playlist che ha brani in
/// comune con un'altra già portata) non aspetta il catalogo. Senza file vive solo in memoria.
actor MemoriaCorrispondenze: MatchMemory {
    private struct Voce: Codable {
        var m: RememberedMatch
        /// Quando è stata ricordata: oltre il massimo restano le più recenti.
        var t: Double
    }

    /// Circa 500 byte a voce: una libreria grande sta in qualche megabyte.
    static let massimo = 20_000

    private let file: URL?
    private var voci: [String: Voce]?
    private var cambiate = false

    init(file: URL?) { self.file = file }

    private func tutte() -> [String: Voce] {
        if let voci { return voci }
        var lette: [String: Voce] = [:]
        if let file, let dati = try? Data(contentsOf: file),
           let decodificate = try? JSONDecoder().decode([String: Voce].self, from: dati) {
            lette = decodificate
        }
        voci = lette
        return lette
    }

    func recall(_ key: String) -> RememberedMatch? {
        tutte()[key]?.m
    }

    func remember(_ key: String, _ match: RememberedMatch) {
        _ = tutte()
        // sul posto: una copia dell'elenco a ogni brano costerebbe quanto tutto l'elenco
        voci?[key] = Voce(m: match, t: Date().timeIntervalSince1970)
        cambiate = true
    }

    /// Scrive su disco quello che è cambiato, tenendo al massimo le `massimo` più recenti.
    func salva() {
        guard cambiate, let file, var elenco = voci else { return }
        if elenco.count > Self.massimo {
            let tenute = elenco.sorted { $0.value.t > $1.value.t }.prefix(Self.massimo)
            elenco = Dictionary(uniqueKeysWithValues: tenute.map { ($0.key, $0.value) })
            voci = elenco
        }
        guard let dati = try? JSONEncoder().encode(elenco) else { return }
        try? dati.write(to: file, options: .atomic)
        cambiate = false
    }
}
