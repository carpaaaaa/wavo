import Foundation

/// Come deve suonare una piastra: l'app ci copia sopra le sue impostazioni dell'audio.
///
/// Con la strada «solo volume» (quella che vale oggi per il lettore web, vedi `WebSoundPath`) conta solo
/// `normalizationGainDB`, e solo per abbassare: equalizzatore, preamplificatore, limitatore e mono non si possono fare.
public struct WebSoundSettings: Codable, Sendable, Equatable {
    public var eqEnabled: Bool
    /// Dieci guadagni in dB, uno per banda di `WebEqualizer.frequencies`, fra -12 e +12.
    public var gains: [Double]
    /// Il preamplificatore scelto a mano, in dB. A questo si somma quello automatico contro la distorsione.
    public var preampDB: Double
    /// Il guadagno che porta il brano al volume percepito voluto, in dB.
    public var normalizationGainDB: Double
    public var limiterEnabled: Bool
    public var mono: Bool

    public init(eqEnabled: Bool = false, gains: [Double] = Array(repeating: 0, count: WebEqualizer.bandCount), preampDB: Double = 0,
                normalizationGainDB: Double = 0, limiterEnabled: Bool = true, mono: Bool = false) {
        self.eqEnabled = eqEnabled; self.gains = gains; self.preampDB = preampDB
        self.normalizationGainDB = normalizationGainDB; self.limiterEnabled = limiterEnabled; self.mono = mono
    }

    /// I dieci guadagni come vanno davvero al grafo: sempre dieci, sempre dentro il limite.
    public var clampedGains: [Double] {
        (0..<WebEqualizer.bandCount).map { i in
            let g = i < gains.count ? gains[i] : 0
            return g.isFinite ? min(WebEqualizer.limitDB, max(-WebEqualizer.limitDB, g)) : 0
        }
    }

    /// Il preamplificatore automatico: quanto abbassare perché la curva, nel suo punto più alto, non superi zero dB.
    public var autoPreampDB: Double { eqEnabled ? WebEqualizer.autoPreampDB(gains: clampedGains) : 0 }

    /// Il messaggio unico che va alla pagina.
    public var message: WebSoundMessage {
        WebSoundMessage(eq: eqEnabled, gains: clampedGains, preampDB: eqEnabled ? preampDB + autoPreampDB : 0,
                        normalizationGainDB: normalizationGainDB.isFinite ? normalizationGainDB : 0,
                        limiter: limiterEnabled, mono: mono)
    }
}

/// Quello che `sound.js` riceve: i parametri già pronti, col preamplificatore automatico già sommato.
public struct WebSoundMessage: Codable, Sendable, Equatable {
    public var eq: Bool
    public var gains: [Double]
    public var preampDB: Double
    public var normalizationGainDB: Double
    public var limiter: Bool
    public var mono: Bool

    /// Il testo JSON, con le chiavi in ordine: uguale a ogni chiamata, così si può confrontare.
    public func json() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

/// L'equalizzatore a dieci bande di `spec/eq-presets.json`, in numeri: serve per calcolare qui, senza la pagina,
/// quanto la curva sale e quindi di quanto abbassare prima.
public enum WebEqualizer {
    public static let frequencies: [Double] = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let q = 1.414
    public static let limitDB = 12.0
    public static var bandCount: Int { frequencies.count }

    enum Kind { case lowShelf, peaking, highShelf }

    static func kind(of band: Int) -> Kind {
        band == 0 ? .lowShelf : (band == bandCount - 1 ? .highShelf : .peaking)
    }

    /// Il guadagno in dB di una banda sola a una frequenza: le stesse formule dei filtri di Web Audio.
    static func bandResponseDB(kind: Kind, center: Double, gainDB: Double, at frequency: Double, sampleRate: Double) -> Double {
        guard gainDB != 0 else { return 0 }
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * center / sampleRate
        let cosw = cos(w0), sinw = sin(w0)
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch kind {
        case .peaking:
            let alpha = sinw / (2 * q)
            b0 = 1 + alpha * a; b1 = -2 * cosw; b2 = 1 - alpha * a
            a0 = 1 + alpha / a; a1 = -2 * cosw; a2 = 1 - alpha / a
        case .lowShelf:
            // pendenza uno: lo scaffale di Web Audio non usa Q
            let k = 2 * (sinw / 2 * 2.0.squareRoot()) * a.squareRoot()
            b0 = a * ((a + 1) - (a - 1) * cosw + k); b1 = 2 * a * ((a - 1) - (a + 1) * cosw); b2 = a * ((a + 1) - (a - 1) * cosw - k)
            a0 = (a + 1) + (a - 1) * cosw + k; a1 = -2 * ((a - 1) + (a + 1) * cosw); a2 = (a + 1) + (a - 1) * cosw - k
        case .highShelf:
            let k = 2 * (sinw / 2 * 2.0.squareRoot()) * a.squareRoot()
            b0 = a * ((a + 1) + (a - 1) * cosw + k); b1 = -2 * a * ((a - 1) + (a + 1) * cosw); b2 = a * ((a + 1) + (a - 1) * cosw - k)
            a0 = (a + 1) - (a - 1) * cosw + k; a1 = 2 * ((a - 1) - (a + 1) * cosw); a2 = (a + 1) - (a - 1) * cosw - k
        }
        let w = 2 * Double.pi * frequency / sampleRate
        let c1 = cos(w), c2 = cos(2 * w)
        let top = b0 * b0 + b1 * b1 + b2 * b2 + 2 * (b0 * b1 + b1 * b2) * c1 + 2 * b0 * b2 * c2
        let bottom = a0 * a0 + a1 * a1 + a2 * a2 + 2 * (a0 * a1 + a1 * a2) * c1 + 2 * a0 * a2 * c2
        guard top > 0, bottom > 0 else { return 0 }
        return 10 * log10(top / bottom)
    }

    /// Il guadagno in dB di tutta la curva a una frequenza.
    public static func responseDB(gains: [Double], at frequency: Double, sampleRate: Double = 48_000) -> Double {
        var total = 0.0
        for (i, gain) in gains.prefix(bandCount).enumerated() {
            total += bandResponseDB(kind: kind(of: i), center: frequencies[i], gainDB: gain, at: frequency, sampleRate: sampleRate)
        }
        return total
    }

    /// Il punto più alto della curva fra 20 Hz e 20 kHz, in dB (mai sotto zero).
    public static func peakDB(gains: [Double], sampleRate: Double = 48_000) -> Double {
        var peak = 0.0
        let steps = 240
        for i in 0...steps {
            let f = 20 * pow(1000, Double(i) / Double(steps))
            guard f < sampleRate / 2 else { break }
            peak = max(peak, responseDB(gains: gains, at: f, sampleRate: sampleRate))
        }
        return peak
    }

    /// Di quanto abbassare prima dell'equalizzatore perché le bande alzate non distorcano: l'opposto del punto più alto.
    public static func autoPreampDB(gains: [Double], sampleRate: Double = 48_000) -> Double {
        let peak = peakDB(gains: gains, sampleRate: sampleRate)
        return peak > 0 ? -peak : 0
    }
}
