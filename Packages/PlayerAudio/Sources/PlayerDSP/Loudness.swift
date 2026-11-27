import Foundation

/// La pesatura K di ITU-R BS.1770: uno scaffale che alza gli alti e un passa alto che toglie i bassi profondi.
/// I due filtri si ricavano dai prototipi analogici, così valgono a qualunque frequenza di campionamento
/// (la norma dà i numeri solo per 48 kHz).
public enum KWeighting {
    public static let shelfFrequency = 1681.974450955533
    public static let shelfGainDB = 3.999843853973347
    public static let shelfQ = 0.7071752369554196
    public static let highPassFrequency = 38.13547087602444
    public static let highPassQ = 0.5003270373238773

    /// Lo scaffale alto ("pre filtro").
    public static func shelf(sampleRate: Double) -> BiquadCoefficients {
        let k = tan(Double.pi * shelfFrequency / sampleRate)
        let vh = pow(10, shelfGainDB / 20)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / shelfQ + k * k
        return BiquadCoefficients(b0: (vh + vb * k / shelfQ + k * k) / a0,
                                  b1: 2 * (k * k - vh) / a0,
                                  b2: (vh - vb * k / shelfQ + k * k) / a0,
                                  a1: 2 * (k * k - 1) / a0,
                                  a2: (1 - k / shelfQ + k * k) / a0)
    }

    /// Il passa alto ("filtro RLB").
    ///
    /// La norma a 48 kHz lascia il numeratore a 1, -2, 1 senza dividerlo: il filtro guadagna un filo
    /// (+0,04 dB) in banda passante. Alle altre frequenze si tiene lo stesso guadagno, così la misura
    /// non cambia di qualche centesimo solo perché il file ha un altro campionamento.
    public static func highPass(sampleRate: Double) -> BiquadCoefficients {
        let k = tan(Double.pi * highPassFrequency / sampleRate)
        let a0 = 1 + k / highPassQ + k * k
        let k48 = tan(Double.pi * highPassFrequency / 48_000)
        let g = (1 + k48 / highPassQ + k48 * k48) / a0
        return BiquadCoefficients(b0: g, b1: -2 * g, b2: g,
                                  a1: 2 * (k * k - 1) / a0,
                                  a2: (1 - k / highPassQ + k * k) / a0)
    }

    /// La risposta dei due filtri in cascata, in dB.
    public static func responseDB(at frequency: Double, sampleRate: Double) -> Double {
        shelf(sampleRate: sampleRate).frequencyResponse(at: frequency, sampleRate: sampleRate)
            + highPass(sampleRate: sampleRate).frequencyResponse(at: frequency, sampleRate: sampleRate)
    }
}

/// Stima del picco vero: ricostruisce il segnale a quattro volte la frequenza di campionamento
/// e guarda il massimo, perché fra due campioni l'onda può salire più dei campioni stessi.
public struct TruePeakMeter: Sendable {
    static let phases = 4
    static let tapsPerPhase = 12
    /// I coefficienti per fase, calcolati una volta: seno cardinale con finestra di Kaiser.
    static let table: [Float] = {
        let total = phases * tapsPerPhase
        let center = Double(total - 1) / 2
        let beta = 7.0
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1..<40 {
                term *= (x / 2) / Double(k)
                sum += term * term
            }
            return sum
        }
        var h = [Double](repeating: 0, count: total)
        for n in 0..<total {
            let t = (Double(n) - center) / Double(phases)
            let sinc = abs(t) < 1e-12 ? 1 : sin(Double.pi * t) / (Double.pi * t)
            let r = (Double(n) - center) / center
            h[n] = sinc * bessel(beta * (1 - r * r).squareRoot()) / bessel(beta)
        }
        var out = [Float](repeating: 0, count: total)
        for p in 0..<phases {
            var sum = 0.0
            for k in 0..<tapsPerPhase { sum += h[p + k * phases] }
            // Ogni fase ha guadagno uno in continua: un segnale costante resta costante.
            for k in 0..<tapsPerPhase { out[p * tapsPerPhase + k] = Float(h[p + k * phases] / sum) }
        }
        return out
    }()

    private var history: (Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float)
        = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    private var cursor = 0
    /// Il massimo dei campioni così come sono.
    public private(set) var samplePeak: Float = 0
    /// Il massimo del segnale ricostruito (mai sotto `samplePeak`).
    public private(set) var truePeak: Float = 0

    public init() {}

    public mutating func reset() {
        self = TruePeakMeter()
    }

    public mutating func process(_ samples: UnsafePointer<Float>, count: Int, stride: Int = 1) {
        Self.table.withUnsafeBufferPointer { table in
            withUnsafeMutableBytes(of: &history) { raw in
                let h = raw.bindMemory(to: Float.self)
                let taps = Self.tapsPerPhase
                var index = 0
                var peak = samplePeak
                var tp = truePeak
                var pos = cursor
                for _ in 0..<count {
                    let x = samples[index]
                    index += stride
                    h[pos] = x
                    pos = pos + 1 == taps ? 0 : pos + 1
                    let a = abs(x)
                    if a > peak { peak = a }
                    for p in 0..<Self.phases {
                        var acc: Float = 0
                        var j = pos
                        // Il campione più vecchio va col coefficiente più avanti: è una convoluzione.
                        for k in 0..<taps {
                            acc += h[j] * table[p * taps + (taps - 1 - k)]
                            j = j + 1 == taps ? 0 : j + 1
                        }
                        let v = abs(acc)
                        if v > tp { tp = v }
                    }
                }
                samplePeak = peak
                truePeak = max(tp, peak)
                cursor = pos
            }
        }
    }
}

/// Misuratore di volume percepito secondo ITU-R BS.1770-4 / EBU R128.
///
/// Riceve l'audio a pezzi, in qualunque misura; tiene blocchi di 400 ms sovrapposti al 75 %, scarta quelli
/// sotto -70 LUFS e poi quelli più di 10 LU sotto la media, e rende il volume integrato. Dà anche il valore
/// momentaneo (400 ms), quello a breve termine (3 s), il picco dei campioni e il picco vero.
/// Non alloca memoria mentre misura: i blocchi finiscono in un istogramma a passi di 0,1 LU.
public final class LoudnessMeter: @unchecked Sendable {
    public let sampleRate: Double
    public let channels: Int
    /// Un file mono suona da tutte e due le casse: con questo acceso conta come due canali uguali.
    public let dualMono: Bool

    private var shelf: Biquad
    private var highPass: Biquad
    private var peaks: (TruePeakMeter, TruePeakMeter) = (TruePeakMeter(), TruePeakMeter())

    private let stepFrames: Int             // 100 ms
    private var stepFill = 0
    private var stepEnergy = 0.0            // somma dei quadrati pesati nel passo corrente
    private let recent: UnsafeMutablePointer<Double>   // energia media degli ultimi 30 passi (3 s)
    private var recentCount = 0
    private var recentCursor = 0

    private static let histogramBins = 800  // da -70 a +10 LUFS
    private static let binWidth = 0.1
    private let binCount: UnsafeMutablePointer<UInt32>
    private let binEnergy: UnsafeMutablePointer<Double>

    public private(set) var momentary = -Double.infinity
    public private(set) var shortTerm = -Double.infinity
    /// Quanti campioni sono passati.
    public private(set) var framesProcessed: Int64 = 0

    public static let absoluteGate = -70.0
    public static let relativeGate = -10.0

    public init(sampleRate: Double, channels: Int, dualMono: Bool = true) {
        self.sampleRate = sampleRate
        self.channels = min(max(channels, 1), 2)
        self.dualMono = dualMono
        shelf = Biquad(KWeighting.shelf(sampleRate: sampleRate))
        highPass = Biquad(KWeighting.highPass(sampleRate: sampleRate))
        stepFrames = max(Int((sampleRate * 0.1).rounded()), 1)
        recent = .allocate(capacity: 30)
        recent.initialize(repeating: 0, count: 30)
        binCount = .allocate(capacity: Self.histogramBins)
        binCount.initialize(repeating: 0, count: Self.histogramBins)
        binEnergy = .allocate(capacity: Self.histogramBins)
        binEnergy.initialize(repeating: 0, count: Self.histogramBins)
    }

    deinit {
        recent.deallocate()
        binCount.deallocate()
        binEnergy.deallocate()
    }

    public func reset() {
        shelf.reset()
        highPass.reset()
        peaks = (TruePeakMeter(), TruePeakMeter())
        stepFill = 0
        stepEnergy = 0
        recentCount = 0
        recentCursor = 0
        for i in 0..<30 { recent[i] = 0 }
        for i in 0..<Self.histogramBins { binCount[i] = 0; binEnergy[i] = 0 }
        momentary = -.infinity
        shortTerm = -.infinity
        framesProcessed = 0
    }

    /// Misura un pezzo di audio. `right` è `nil` per il mono; `stride` è il passo fra i campioni.
    public func process(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, stride: Int = 1, frames: Int) {
        guard frames > 0 else { return }
        peaks.0.process(left, count: frames, stride: stride)
        if let right { peaks.1.process(right, count: frames, stride: stride) }
        let monoWeight = (right == nil && dualMono) ? 2.0 : 1.0
        var index = 0
        for _ in 0..<frames {
            let l = highPass.step(shelf.step(Double(left[index]), channel: 0), channel: 0)
            var energy = l * l * monoWeight
            if let right {
                let r = highPass.step(shelf.step(Double(right[index]), channel: 1), channel: 1)
                energy += r * r
            }
            index += stride
            stepEnergy += energy
            stepFill += 1
            if stepFill == stepFrames { closeStep() }
        }
        framesProcessed += Int64(frames)
    }

    /// Lo stesso per un buffer intrecciato (sinistra, destra, sinistra, destra…).
    public func process(interleaved: UnsafePointer<Float>, frames: Int) {
        if channels == 1 {
            process(interleaved, nil, stride: 1, frames: frames)
        } else {
            process(interleaved, interleaved + 1, stride: 2, frames: frames)
        }
    }

    /// Il volume integrato in LUFS. Meno infinito se niente ha superato la soglia (silenzio).
    public var integrated: Double {
        var count = 0.0
        var sum = 0.0
        for i in 0..<Self.histogramBins where binCount[i] > 0 {
            count += Double(binCount[i])
            sum += binEnergy[i]
        }
        guard count > 0 else { return -.infinity }
        let relative = Self.loudness(sum / count) + Self.relativeGate
        var gatedCount = 0.0
        var gatedSum = 0.0
        for i in 0..<Self.histogramBins where binCount[i] > 0 {
            // Un cassetto sta dentro o fuori tutto intero: decide il suo volume medio.
            if Self.loudness(binEnergy[i] / Double(binCount[i])) > relative {
                gatedCount += Double(binCount[i])
                gatedSum += binEnergy[i]
            }
        }
        guard gatedCount > 0 else { return -.infinity }
        return Self.loudness(gatedSum / gatedCount)
    }

    /// Il picco dei campioni in dBFS.
    public var samplePeakDB: Double {
        Double(Decibels.fromLinear(max(peaks.0.samplePeak, peaks.1.samplePeak)))
    }

    /// Il picco vero stimato in dBTP.
    public var truePeakDB: Double {
        Double(Decibels.fromLinear(max(peaks.0.truePeak, peaks.1.truePeak)))
    }

    /// Da energia media pesata a LUFS.
    public static func loudness(_ energy: Double) -> Double {
        energy > 1e-30 ? -0.691 + 10 * log10(energy) : -.infinity
    }

    private func closeStep() {
        recent[recentCursor] = stepEnergy / Double(stepFrames)
        recentCursor = recentCursor + 1 == 30 ? 0 : recentCursor + 1
        recentCount = min(recentCount + 1, 30)
        stepEnergy = 0
        stepFill = 0

        if recentCount >= 4 {
            // Blocco da 400 ms: gli ultimi quattro passi. Ne nasce uno ogni 100 ms, cioè sovrapposti al 75 %.
            var block = 0.0
            for k in 1...4 { block += recent[(recentCursor - k + 30) % 30] }
            block /= 4
            momentary = Self.loudness(block)
            if momentary > Self.absoluteGate {
                let bin = min(max(Int((momentary - Self.absoluteGate) / Self.binWidth), 0), Self.histogramBins - 1)
                binCount[bin] += 1
                binEnergy[bin] += block
            }
        }
        var long = 0.0
        for k in 0..<recentCount { long += recent[k] }
        shortTerm = recentCount >= 4 ? Self.loudness(long / Double(recentCount)) : -.infinity
    }
}
