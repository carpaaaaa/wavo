import Foundation

/// Trasformata di Fourier veloce a base 2, in Swift semplice. Le tabelle si fanno una volta, i conti sono sul posto.
public final class FFT: @unchecked Sendable {
    public let size: Int
    private let stages: Int
    private let cosTable: UnsafeMutablePointer<Float>
    private let sinTable: UnsafeMutablePointer<Float>
    private let reversed: UnsafeMutablePointer<Int>

    /// `size` deve essere una potenza di due.
    public init(size: Int) {
        precondition(size >= 2 && size & (size - 1) == 0, "la misura deve essere una potenza di due")
        self.size = size
        stages = size.trailingZeroBitCount
        cosTable = .allocate(capacity: size / 2)
        sinTable = .allocate(capacity: size / 2)
        reversed = .allocate(capacity: size)
        for i in 0..<size / 2 {
            let angle = -2 * Double.pi * Double(i) / Double(size)
            cosTable[i] = Float(cos(angle))
            sinTable[i] = Float(sin(angle))
        }
        for i in 0..<size {
            var r = 0
            var v = i
            for _ in 0..<stages {
                r = (r << 1) | (v & 1)
                v >>= 1
            }
            reversed[i] = r
        }
    }

    deinit {
        cosTable.deallocate()
        sinTable.deallocate()
        reversed.deallocate()
    }

    /// Trasforma sul posto: `real` e `imag` hanno `size` elementi.
    public func forward(real: UnsafeMutablePointer<Float>, imag: UnsafeMutablePointer<Float>) {
        for i in 0..<size {
            let j = reversed[i]
            if j > i {
                let tr = real[i]; real[i] = real[j]; real[j] = tr
                let ti = imag[i]; imag[i] = imag[j]; imag[j] = ti
            }
        }
        var half = 1
        while half < size {
            let stride = size / (half * 2)
            var start = 0
            while start < size {
                var k = 0
                for j in start..<start + half {
                    let wr = cosTable[k]
                    let wi = sinTable[k]
                    let xr = real[j + half] * wr - imag[j + half] * wi
                    let xi = real[j + half] * wi + imag[j + half] * wr
                    real[j + half] = real[j] - xr
                    imag[j + half] = imag[j] - xi
                    real[j] += xr
                    imag[j] += xi
                    k += stride
                }
                start += half * 2
            }
            half *= 2
        }
    }
}

/// Lo spettro per l'interfaccia: poche bande distribuite in modo logaritmico, in dBFS.
/// Si usa fuori dal thread audio, su una fotografia degli ultimi campioni.
public final class SpectrumAnalyzer: @unchecked Sendable {
    public let fftSize: Int
    public let bandCount: Int
    public let sampleRate: Double
    /// La frequenza centrale di ogni banda.
    public let bandFrequencies: [Double]

    private let fft: FFT
    private let window: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imag: UnsafeMutablePointer<Float>
    private let power: UnsafeMutablePointer<Float>
    private let bandLow: UnsafeMutablePointer<Double>    // in numero di riga, con la virgola
    private let bandHigh: UnsafeMutablePointer<Double>
    private let scale: Float

    public init(sampleRate: Double, fftSize: Int = 1024, bandCount: Int = 32, lowestFrequency: Double = 30, highestFrequency: Double = 18_000) {
        self.fftSize = fftSize
        self.bandCount = bandCount
        self.sampleRate = sampleRate
        fft = FFT(size: fftSize)
        window = .allocate(capacity: fftSize)
        real = .allocate(capacity: fftSize)
        imag = .allocate(capacity: fftSize)
        power = .allocate(capacity: fftSize / 2 + 1)
        bandLow = .allocate(capacity: bandCount)
        bandHigh = .allocate(capacity: bandCount)
        var sum: Float = 0
        for i in 0..<fftSize {
            // Finestra di Hann: senza, una nota sporcherebbe tutte le bande.
            window[i] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(fftSize)))
            sum += window[i]
        }
        // Con questa scala un seno a fondo scala legge 0 dB.
        scale = 2 / sum
        let top = min(highestFrequency, sampleRate / 2 * 0.98)
        let low = min(lowestFrequency, top / 2)
        let ratio = pow(top / low, 1 / Double(bandCount))
        var centers: [Double] = []
        let binWidth = sampleRate / Double(fftSize)
        for b in 0..<bandCount {
            let f0 = low * pow(ratio, Double(b))
            let f1 = f0 * ratio
            centers.append((f0 * f1).squareRoot())
            bandLow[b] = f0 / binWidth
            bandHigh[b] = f1 / binWidth
        }
        bandFrequencies = centers
    }

    deinit {
        window.deallocate()
        real.deallocate()
        imag.deallocate()
        power.deallocate()
        bandLow.deallocate()
        bandHigh.deallocate()
    }

    /// Analizza `fftSize` campioni e scrive `bandCount` valori in dBFS.
    public func analyze(_ samples: UnsafePointer<Float>, into bands: UnsafeMutablePointer<Float>) {
        for i in 0..<fftSize {
            real[i] = samples[i] * window[i]
            imag[i] = 0
        }
        fft.forward(real: real, imag: imag)
        let half = fftSize / 2
        for i in 0...half {
            let re = real[i] * scale
            let im = imag[i] * scale
            power[i] = re * re + im * im
        }
        for b in 0..<bandCount {
            let lo = bandLow[b]
            let hi = bandHigh[b]
            var value: Float = 0
            let first = Int(lo.rounded(.up))
            let last = Int(hi.rounded(.down))
            if first <= last {
                // La banda contiene delle righe: vale la più forte.
                for i in max(first, 0)...min(last, half) { value = max(value, power[i]) }
            }
            // In basso le bande sono più strette di una riga: si legge fra le due righe vicine.
            let center = (lo + hi) / 2
            let i0 = min(max(Int(center.rounded(.down)), 0), half)
            let i1 = min(i0 + 1, half)
            let t = Float(center - Double(i0))
            value = max(value, power[i0] * (1 - t) + power[i1] * t)
            bands[b] = value > 1e-16 ? max(10 * log10f(value), Decibels.floor) : Decibels.floor
        }
    }

    /// Comodità per le prove e per chi ha un array.
    public func analyze(_ samples: [Float]) -> [Float] {
        precondition(samples.count >= fftSize)
        var out = [Float](repeating: 0, count: bandCount)
        samples.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                analyze(s.baseAddress!, into: o.baseAddress!)
            }
        }
        return out
    }
}
