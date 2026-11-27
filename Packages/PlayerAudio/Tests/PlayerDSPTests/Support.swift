import Foundation
@testable import PlayerDSP

/// Scatola per condividere un valore fra due thread nelle prove. Col lucchetto: qui non c'è niente in tempo reale,
/// e così l'analizzatore di corse critiche guarda solo il codice sotto prova.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// Un seno: `amplitude` è il picco.
func sine(frequency: Double, amplitude: Double, sampleRate: Double, frames: Int, phase: Double = 0) -> [Float] {
    (0..<frames).map { Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / sampleRate + phase)) }
}

func decibels(_ linear: Double) -> Double { 20 * log10(max(linear, 1e-30)) }

func rms(_ x: ArraySlice<Float>) -> Double {
    guard !x.isEmpty else { return 0 }
    return (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
}

func peak(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }

/// L'ampiezza della componente a `frequency` in un tratto (correlazione con seno e coseno).
func amplitude(of x: ArraySlice<Float>, frequency: Double, sampleRate: Double) -> Double {
    var re = 0.0, im = 0.0
    for (i, v) in x.enumerated() {
        let a = 2 * Double.pi * frequency * Double(i) / sampleRate
        re += Double(v) * cos(a)
        im += Double(v) * sin(a)
    }
    return 2 * (re * re + im * im).squareRoot() / Double(x.count)
}

/// Fa passare due canali a blocchi dentro `body` (sinistra, destra, campioni, posizione del primo).
func runStereo(_ left: inout [Float], _ right: inout [Float], block: Int = 512,
               _ body: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int, Int64) -> Void) {
    let total = min(left.count, right.count)
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            var offset = 0
            while offset < total {
                let n = min(block, total - offset)
                body(l.baseAddress! + offset, r.baseAddress! + offset, n, Int64(offset))
                offset += n
            }
        }
    }
}

/// Lo stesso per un canale solo.
func runMono(_ samples: inout [Float], block: Int = 512, _ body: (UnsafeMutablePointer<Float>, Int, Int64) -> Void) {
    let total = samples.count
    samples.withUnsafeMutableBufferPointer { s in
        var offset = 0
        while offset < total {
            let n = min(block, total - offset)
            body(s.baseAddress! + offset, n, Int64(offset))
            offset += n
        }
    }
}

/// Rumore ripetibile: stesso seme, stessi numeri.
struct Noise {
    private var state: UInt64
    init(seed: UInt64 = 0x9E37_79B9_7F4A_7C15) { state = seed }
    mutating func next() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int32(truncatingIfNeeded: state >> 32)) / Float(Int32.max)
    }
    mutating func samples(_ count: Int, amplitude: Float = 1) -> [Float] {
        (0..<count).map { _ in next() * amplitude }
    }
}
