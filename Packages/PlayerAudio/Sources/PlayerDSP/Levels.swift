import Foundation

/// Picco e livello medio di un canale, in dBFS.
public struct ChannelLevel: Sendable, Equatable {
    public var peakDB: Float
    public var rmsDB: Float

    public init(peakDB: Float = Decibels.floor, rmsDB: Float = Decibels.floor) {
        self.peakDB = peakDB
        self.rmsDB = rmsDB
    }

    public static let silent = ChannelLevel()
}

/// I livelli dei due canali da mostrare nell'interfaccia.
public struct Levels: Sendable, Equatable {
    public var left: ChannelLevel
    public var right: ChannelLevel

    public init(left: ChannelLevel = .silent, right: ChannelLevel = .silent) {
        self.left = left
        self.right = right
    }

    public static let silent = Levels()
}

/// Misuratore di un canale con la balistica di uno strumento vero:
/// il picco sale subito e scende a velocità fissa, il livello medio segue con una costante di tempo.
public struct LevelMeter: Sendable {
    private let peakDecay: Float       // fattore per campione
    private let rmsCoefficient: Float
    public private(set) var peak: Float = 0
    public private(set) var meanSquare: Float = 0

    /// - Parameters:
    ///   - peakFallDBPerSecond: quanto in fretta scende la lancetta del picco.
    ///   - rmsSeconds: costante di tempo del livello medio.
    public init(sampleRate: Double, peakFallDBPerSecond: Double = 20, rmsSeconds: Double = 0.3) {
        peakDecay = Float(pow(10, -peakFallDBPerSecond / 20 / sampleRate))
        rmsCoefficient = Float(1 - exp(-1 / (rmsSeconds * sampleRate)))
    }

    public mutating func reset() {
        peak = 0
        meanSquare = 0
    }

    public mutating func process(_ samples: UnsafePointer<Float>, count: Int, stride: Int = 1) {
        var p = peak
        var ms = meanSquare
        var index = 0
        for _ in 0..<count {
            let x = samples[index]
            index += stride
            let a = abs(x)
            p = max(a, p * peakDecay)
            ms += (x * x - ms) * rmsCoefficient
        }
        // Sotto questa soglia è silenzio: si azzera per non trascinare numeri minuscoli.
        peak = p < 1e-9 ? 0 : p
        meanSquare = ms < 1e-18 ? 0 : ms
    }

    /// Fa passare del tempo senza audio (pausa): le lancette scendono lo stesso.
    public mutating func decay(frames: Int) {
        guard frames > 0 else { return }
        peak *= powf(peakDecay, Float(frames))
        meanSquare *= powf(1 - rmsCoefficient, Float(frames))
        if peak < 1e-9 { peak = 0 }
        if meanSquare < 1e-18 { meanSquare = 0 }
    }

    public var level: ChannelLevel {
        ChannelLevel(peakDB: Decibels.fromLinear(peak), rmsDB: Decibels.fromLinear(meanSquare.squareRoot()))
    }
}
