import Foundation
import PlayerDSP

/// Livelli e spettro per l'interfaccia, letti dal nastro del renderer. Un solo lettore per nastro:
/// chi lo usa lo fa da un thread solo (l'interfaccia, o la prova a mano).
public final class TapMeter {
    public let sampleRate: Double
    public private(set) var levels = Levels.silent
    public private(set) var bands: [Float]

    private let analyzer: SpectrumAnalyzer
    private var left: LevelMeter
    private var right: LevelMeter
    private var bufferL: [Float]
    private var bufferR: [Float]
    private var scratch: [Float]
    private static let capacity = 8192

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        analyzer = SpectrumAnalyzer(sampleRate: sampleRate)
        left = LevelMeter(sampleRate: sampleRate)
        right = LevelMeter(sampleRate: sampleRate)
        bufferL = [Float](repeating: 0, count: Self.capacity)
        bufferR = [Float](repeating: 0, count: Self.capacity)
        scratch = [Float](repeating: 0, count: analyzer.bandCount)
        bands = [Float](repeating: Decibels.floor, count: analyzer.bandCount)
    }

    /// Un giro: gli ultimi `elapsed` secondi di audio per i livelli, gli ultimi 1024 campioni per lo spettro.
    /// La nostra uscita suona subito dopo l'elaborazione, quindi si prende la parte più recente del nastro.
    public func update(from ring: TapeRing, elapsed: Double) {
        let fall = Float(elapsed) * 40
        // appena partito il nastro ha meno campioni di quelli chiesti: si legge quello che c'è
        let available = Int(min(max(ring.latestHead().written, 0), Int64(Self.capacity)))
        let window = min(max(Int(elapsed * sampleRate), 1), Self.capacity, available)
        let gotLevels = window > 0 && bufferL.withUnsafeMutableBufferPointer { l in
            bufferR.withUnsafeMutableBufferPointer { r in
                ring.readLatest(frames: window, left: l.baseAddress!, right: r.baseAddress!) != nil
            }
        }
        if gotLevels {
            bufferL.withUnsafeBufferPointer { left.process($0.baseAddress!, count: window) }
            bufferR.withUnsafeBufferPointer { right.process($0.baseAddress!, count: window) }
        } else {
            let frames = max(Int(elapsed * sampleRate), 1)
            left.decay(frames: frames)
            right.decay(frames: frames)
        }
        levels = Levels(left: left.level, right: right.level)

        let size = analyzer.fftSize
        let gotSpectrum = bufferL.withUnsafeMutableBufferPointer { l in
            bufferR.withUnsafeMutableBufferPointer { r in
                ring.readLatest(frames: size, left: l.baseAddress!, right: r.baseAddress!) != nil
            }
        }
        if gotSpectrum {
            for i in 0..<size { bufferL[i] = (bufferL[i] + bufferR[i]) * 0.5 }
            bufferL.withUnsafeBufferPointer { samples in
                scratch.withUnsafeMutableBufferPointer { analyzer.analyze(samples.baseAddress!, into: $0.baseAddress!) }
            }
            // sale subito, scende piano: le barre non tremano
            for i in bands.indices { bands[i] = max(scratch[i], bands[i] - fall) }
        } else {
            for i in bands.indices { bands[i] = max(bands[i] - fall, Decibels.floor) }
        }
    }

    /// Fa passare tempo senza audio: le lancette scendono.
    public func decay(elapsed: Double) {
        let frames = Int(elapsed * sampleRate)
        left.decay(frames: frames)
        right.decay(frames: frames)
        levels = Levels(left: left.level, right: right.level)
        let fall = Float(elapsed) * 40
        for i in bands.indices { bands[i] = max(bands[i] - fall, Decibels.floor) }
    }
}
