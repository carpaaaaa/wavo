import Foundation

/// I cinque coefficienti di un filtro del secondo ordine, già divisi per a0.
/// Le formule sono quelle del ricettario di Robert Bristow-Johnson (Audio EQ Cookbook).
public struct BiquadCoefficients: Sendable, Equatable, BitwiseCopyable {
    public var b0: Double
    public var b1: Double
    public var b2: Double
    public var a1: Double
    public var a2: Double

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// Il filtro che non fa niente.
    public static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// Campana: alza o abbassa intorno a `frequency`.
    public static func peaking(frequency: Double, gainDB: Double, q: Double, sampleRate: Double) -> BiquadCoefficients {
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2 * q)
        let a0 = 1 + alpha / a
        return BiquadCoefficients(b0: (1 + alpha * a) / a0, b1: (-2 * cosW) / a0, b2: (1 - alpha * a) / a0,
                                  a1: (-2 * cosW) / a0, a2: (1 - alpha / a) / a0)
    }

    /// Scaffale basso: il guadagno pieno sta sotto `frequency`, a `frequency` è a metà strada (in dB).
    public static func lowShelf(frequency: Double, gainDB: Double, q: Double = 0.7071067811865476, sampleRate: Double) -> BiquadCoefficients {
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosW = cos(w0)
        let beta = 2 * sqrt(a) * sin(w0) / (2 * q)
        let a0 = (a + 1) + (a - 1) * cosW + beta
        return BiquadCoefficients(b0: a * ((a + 1) - (a - 1) * cosW + beta) / a0,
                                  b1: 2 * a * ((a - 1) - (a + 1) * cosW) / a0,
                                  b2: a * ((a + 1) - (a - 1) * cosW - beta) / a0,
                                  a1: -2 * ((a - 1) + (a + 1) * cosW) / a0,
                                  a2: ((a + 1) + (a - 1) * cosW - beta) / a0)
    }

    /// Scaffale alto: il guadagno pieno sta sopra `frequency`.
    public static func highShelf(frequency: Double, gainDB: Double, q: Double = 0.7071067811865476, sampleRate: Double) -> BiquadCoefficients {
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosW = cos(w0)
        let beta = 2 * sqrt(a) * sin(w0) / (2 * q)
        let a0 = (a + 1) - (a - 1) * cosW + beta
        return BiquadCoefficients(b0: a * ((a + 1) + (a - 1) * cosW + beta) / a0,
                                  b1: -2 * a * ((a - 1) + (a + 1) * cosW) / a0,
                                  b2: a * ((a + 1) + (a - 1) * cosW - beta) / a0,
                                  a1: 2 * ((a - 1) - (a + 1) * cosW) / a0,
                                  a2: ((a + 1) - (a - 1) * cosW - beta) / a0)
    }

    /// Passa basso.
    public static func lowPass(frequency: Double, q: Double = 0.7071067811865476, sampleRate: Double) -> BiquadCoefficients {
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2 * q)
        let a0 = 1 + alpha
        return BiquadCoefficients(b0: (1 - cosW) / 2 / a0, b1: (1 - cosW) / a0, b2: (1 - cosW) / 2 / a0,
                                  a1: (-2 * cosW) / a0, a2: (1 - alpha) / a0)
    }

    /// Passa alto.
    public static func highPass(frequency: Double, q: Double = 0.7071067811865476, sampleRate: Double) -> BiquadCoefficients {
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2 * q)
        let a0 = 1 + alpha
        return BiquadCoefficients(b0: (1 + cosW) / 2 / a0, b1: -(1 + cosW) / a0, b2: (1 + cosW) / 2 / a0,
                                  a1: (-2 * cosW) / a0, a2: (1 - alpha) / a0)
    }

    /// Il quadrato del modulo della risposta, dato `phi = sin²(w/2)`.
    /// Questa forma non perde cifre alle frequenze basse, dove quella coi coseni sottrae numeri quasi uguali.
    @inlinable public func magnitudeSquared(phi: Double) -> Double {
        let num = (b0 + b1 + b2) * (b0 + b1 + b2) - 4 * (b0 * b1 + 4 * b0 * b2 + b1 * b2) * phi + 16 * b0 * b2 * phi * phi
        let den = (1 + a1 + a2) * (1 + a1 + a2) - 4 * (a1 + 4 * a2 + a1 * a2) * phi + 16 * a2 * phi * phi
        return den > 0 ? max(num, 0) / den : 0
    }

    /// Il modulo della risposta in dB a una frequenza. Serve alle prove e a disegnare la curva.
    public func frequencyResponse(at frequency: Double, sampleRate: Double) -> Double {
        let s = sin(Double.pi * frequency / sampleRate)
        let m = magnitudeSquared(phi: s * s)
        return m > 1e-30 ? 10 * log10(m) : -300
    }
}

/// Un filtro del secondo ordine in forma diretta II trasposta, con lo stato di due canali.
/// I conti sono in doppia precisione: a 31 Hz e 192 kHz la singola non basta.
public struct Biquad: Sendable {
    public var coefficients: BiquadCoefficients
    @usableFromInline var z1: (Double, Double) = (0, 0)
    @usableFromInline var z2: (Double, Double) = (0, 0)

    public init(_ coefficients: BiquadCoefficients = .identity) {
        self.coefficients = coefficients
    }

    public mutating func reset() {
        z1 = (0, 0)
        z2 = (0, 0)
    }

    /// Filtra sul posto `count` campioni di un canale (0 o 1). `stride` è il passo fra un campione e il successivo.
    @inlinable public mutating func process(_ samples: UnsafeMutablePointer<Float>, count: Int, stride: Int = 1, channel: Int = 0) {
        let c = coefficients
        var s1 = channel == 0 ? z1.0 : z1.1
        var s2 = channel == 0 ? z2.0 : z2.1
        var index = 0
        for _ in 0..<count {
            let x = Double(samples[index])
            let y = c.b0 * x + s1
            s1 = c.b1 * x - c.a1 * y + s2
            s2 = c.b2 * x - c.a2 * y
            samples[index] = Float(y)
            index += stride
        }
        if channel == 0 { z1.0 = s1; z2.0 = s2 } else { z1.1 = s1; z2.1 = s2 }
    }

    /// Un campione alla volta, in doppia precisione (lo usa il misuratore di volume).
    @inlinable public mutating func step(_ x: Double, channel: Int) -> Double {
        let c = coefficients
        if channel == 0 {
            let y = c.b0 * x + z1.0
            z1.0 = c.b1 * x - c.a1 * y + z2.0
            z2.0 = c.b2 * x - c.a2 * y
            return y
        } else {
            let y = c.b0 * x + z1.1
            z1.1 = c.b1 * x - c.a1 * y + z2.1
            z2.1 = c.b2 * x - c.a2 * y
            return y
        }
    }
}
