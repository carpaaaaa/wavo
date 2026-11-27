import Foundation

/// Le dieci bande dell'equalizzatore, uguali su ogni piattaforma (vedi il file condiviso dei preset).
public enum EQBands {
    public static let count = 10
    public static let frequencies: [Double] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    /// Ogni cursore va da -12 a +12 dB.
    public static let gainLimitDB: Float = 12
    /// Le otto bande di mezzo sono campane larghe un'ottava.
    public static let peakingQ = 1.414
    /// La prima e l'ultima sono scaffali con pendenza 1 (Q 0,707): la curva non fa gobbe.
    public static let shelfQ = 0.7071067811865476
    /// Una banda sopra questa parte della frequenza di campionamento non si può disegnare bene: resta spenta.
    public static let bypassRatio = 0.45

    public static func isActive(band: Int, sampleRate: Double) -> Bool {
        frequencies[band] <= bypassRatio * sampleRate
    }

    /// I coefficienti di una banda a un certo guadagno.
    public static func coefficients(band: Int, gainDB: Double, sampleRate: Double) -> BiquadCoefficients {
        guard isActive(band: band, sampleRate: sampleRate) else { return .identity }
        let f = frequencies[band]
        if band == 0 { return .lowShelf(frequency: f, gainDB: gainDB, q: shelfQ, sampleRate: sampleRate) }
        if band == count - 1 { return .highShelf(frequency: f, gainDB: gainDB, q: shelfQ, sampleRate: sampleRate) }
        return .peaking(frequency: f, gainDB: gainDB, q: peakingQ, sampleRate: sampleRate)
    }

    static func clamp(_ gain: Float) -> Float {
        gain.isFinite ? min(max(gain, -gainLimitDB), gainLimitDB) : 0
    }
}

/// Le impostazioni dell'equalizzatore come le salva l'app.
public struct EQSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Dieci guadagni in dB, uno per banda.
    public var gains: [Float] {
        didSet { gains = Self.normalized(gains) }
    }
    /// Guadagno generale prima dei filtri, in dB.
    public var preampDB: Float
    /// "Evita la distorsione": abbassa da solo il guadagno generale di quanto la curva intera sale sopra lo zero.
    public var autoPreamp: Bool

    public init(enabled: Bool = false, gains: [Float] = [], preampDB: Float = 0, autoPreamp: Bool = true) {
        self.enabled = enabled
        self.gains = Self.normalized(gains)
        self.preampDB = preampDB.isFinite ? min(max(preampDB, -24), 12) : 0
        self.autoPreamp = autoPreamp
    }

    public static let flat = EQSettings()

    private enum CodingKeys: String, CodingKey { case enabled, gains, preampDB, autoPreamp }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
                  gains: try c.decodeIfPresent([Float].self, forKey: .gains) ?? [],
                  preampDB: try c.decodeIfPresent(Float.self, forKey: .preampDB) ?? 0,
                  autoPreamp: try c.decodeIfPresent(Bool.self, forKey: .autoPreamp) ?? true)
    }

    /// Vero se la curva non cambia niente.
    public var isFlat: Bool {
        !enabled || (gains.allSatisfy { $0 == 0 } && preampDB == 0)
    }

    /// Le stesse impostazioni con i guadagni di un preset.
    public func applying(_ preset: EQPreset) -> EQSettings {
        var copy = self
        copy.gains = preset.gains
        copy.enabled = true
        return copy
    }

    static func normalized(_ gains: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: EQBands.count)
        for i in 0..<min(gains.count, EQBands.count) { out[i] = EQBands.clamp(gains[i]) }
        return out
    }
}

/// Una curva pronta, con il suo nome nelle lingue dell'app.
public struct EQPreset: Sendable, Equatable, Identifiable, Codable {
    public var id: String
    /// Il nome per lingua (`it`, `en`…).
    public var names: [String: String]
    public var gains: [Float]

    public init(id: String, names: [String: String], gains: [Float]) {
        self.id = id
        self.names = names
        self.gains = EQSettings.normalized(gains)
    }

    /// Il nome nella lingua chiesta, poi in inglese, poi l'identificativo.
    public func name(for language: String) -> String {
        names[language] ?? names["en"] ?? names.values.sorted().first ?? id
    }
}

/// I preset del file condiviso, letti dalla copia che viaggia col pacchetto.
public enum EQPresetLibrary {
    public enum LoadError: Error { case missingResource, malformed }

    /// L'indirizzo della copia dentro il pacchetto.
    public static var bundledFileURL: URL? {
        Bundle.module.url(forResource: "eq-presets", withExtension: "json")
    }

    /// Tutti i preset, nell'ordine del file. Vuoto solo se la risorsa manca o è rotta.
    public static let all: [EQPreset] = (try? load()) ?? []

    public static func preset(id: String) -> EQPreset? {
        all.first { $0.id == id }
    }

    public static func load() throws -> [EQPreset] {
        guard let url = bundledFileURL else { throw LoadError.missingResource }
        return try parse(Data(contentsOf: url))
    }

    /// Legge il formato del file condiviso: `preset` è una lista di oggetti con `id`, `db` e un nome per lingua.
    public static func parse(_ data: Data) throws -> [EQPreset] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["preset"] as? [[String: Any]] else { throw LoadError.malformed }
        var out: [EQPreset] = []
        for entry in list {
            guard let id = entry["id"] as? String, let db = entry["db"] as? [NSNumber], db.count == EQBands.count else {
                throw LoadError.malformed
            }
            var names: [String: String] = [:]
            for (key, value) in entry where key != "id" && key != "db" {
                if let text = value as? String { names[key] = text }
            }
            out.append(EQPreset(id: id, names: names, gains: db.map { $0.floatValue }))
        }
        return out
    }
}

/// I conti sulla curva dell'equalizzatore che non stanno nel percorso audio: disegno e guadagno automatico.
public enum EQDesign {
    /// La risposta di tutte le bande insieme, in dB, a una frequenza (senza il guadagno generale).
    public static func combinedResponseDB(gains: [Float], at frequency: Double, sampleRate: Double) -> Double {
        let g = EQSettings.normalized(gains)
        let s = sin(Double.pi * min(frequency, sampleRate / 2) / sampleRate)
        var total = 0.0
        for band in 0..<EQBands.count where g[band] != 0 && EQBands.isActive(band: band, sampleRate: sampleRate) {
            let m = EQBands.coefficients(band: band, gainDB: Double(g[band]), sampleRate: sampleRate).magnitudeSquared(phi: s * s)
            total += m > 1e-30 ? 10 * log10(m) : -300
        }
        return total
    }

    /// Il punto più alto della curva intera, in dB. Guarda da 0 Hz fino a Nyquist su una griglia fitta.
    public static func peakDB(gains: [Float], sampleRate: Double) -> Double {
        let g = EQSettings.normalized(gains)
        var filters: [BiquadCoefficients] = []
        for band in 0..<EQBands.count where g[band] != 0 && EQBands.isActive(band: band, sampleRate: sampleRate) {
            filters.append(EQBands.coefficients(band: band, gainDB: Double(g[band]), sampleRate: sampleRate))
        }
        guard !filters.isEmpty else { return 0 }
        let nyquist = sampleRate / 2
        let points = 512
        var peak = -Double.infinity
        for i in 0...points + 1 {
            // Griglia logaritmica da 5 Hz a Nyquist, più gli estremi: gli scaffali hanno il massimo proprio lì.
            let f: Double
            if i == points { f = 0 } else if i == points + 1 { f = nyquist } else {
                f = min(5 * pow(nyquist / 5, Double(i) / Double(points - 1)), nyquist)
            }
            let s = sin(Double.pi * f / sampleRate)
            var total = 0.0
            for c in filters {
                let m = c.magnitudeSquared(phi: s * s)
                total += m > 1e-30 ? 10 * log10(m) : -300
            }
            peak = max(peak, total)
        }
        return peak
    }

    /// Di quanto abbassare perché la curva intera non superi lo zero. Mai positivo.
    public static func autoPreampDB(gains: [Float], sampleRate: Double) -> Double {
        -max(0, peakDB(gains: gains, sampleRate: sampleRate))
    }

    /// Il guadagno generale che si applica davvero: quello scelto a mano, o quello automatico se è più basso.
    public static func effectivePreampDB(_ settings: EQSettings, sampleRate: Double) -> Double {
        guard settings.enabled else { return 0 }
        let manual = Double(settings.preampDB)
        guard settings.autoPreamp else { return manual }
        return min(manual, autoPreampDB(gains: settings.gains, sampleRate: sampleRate))
    }

    /// La curva da disegnare: un valore in dB per ogni frequenza chiesta, guadagno generale compreso.
    public static func responseCurve(_ settings: EQSettings, frequencies: [Double], sampleRate: Double) -> [Float] {
        guard settings.enabled else { return [Float](repeating: 0, count: frequencies.count) }
        let preamp = effectivePreampDB(settings, sampleRate: sampleRate)
        return frequencies.map { Float(combinedResponseDB(gains: settings.gains, at: $0, sampleRate: sampleRate) + preamp) }
    }
}
