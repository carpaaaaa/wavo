import Foundation

/// Trova il silenzio in testa e in coda a un brano: tutto quello che resta sotto la soglia (di serie -60 dBFS).
/// Serve a decidere se e quanto accorciare gli stacchi fra un brano e il successivo.
public struct SilenceDetector: Sendable {
    public let threshold: Float
    /// Campioni passati in tutto.
    public private(set) var totalFrames: Int64 = 0
    private var firstLoud: Int64 = -1
    private var lastLoud: Int64 = -1

    public init(thresholdDB: Float = -60) {
        threshold = Decibels.toLinear(thresholdDB)
    }

    public mutating func reset() {
        totalFrames = 0
        firstLoud = -1
        lastLoud = -1
    }

    /// Guarda un pezzo di audio. `right` è `nil` per il mono.
    public mutating func process(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, stride: Int = 1, frames: Int) {
        var index = 0
        for i in 0..<frames {
            let a = max(abs(left[index]), abs(right?[index] ?? 0))
            index += stride
            if a > threshold {
                let position = totalFrames + Int64(i)
                if firstLoud < 0 { firstLoud = position }
                lastLoud = position
            }
        }
        totalFrames += Int64(frames)
    }

    /// Vero se non c'è stato nessun campione sopra la soglia.
    public var isAllSilent: Bool { firstLoud < 0 }

    /// Quanti campioni di silenzio prima del primo suono (tutti, se non c'è suono).
    public var leadingFrames: Int64 { firstLoud < 0 ? totalFrames : firstLoud }

    /// Quanti campioni di silenzio dopo l'ultimo suono (zero se non c'è suono: non c'è niente da tagliare due volte).
    public var trailingFrames: Int64 { lastLoud < 0 ? 0 : totalFrames - 1 - lastLoud }

    /// Silenzio in testa a un buffer, in campioni.
    public static func leadingSilence(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, stride: Int = 1,
                                      frames: Int, thresholdDB: Float = -60) -> Int {
        let t = Decibels.toLinear(thresholdDB)
        var index = 0
        for i in 0..<frames {
            if max(abs(left[index]), abs(right?[index] ?? 0)) > t { return i }
            index += stride
        }
        return frames
    }

    /// Silenzio in coda a un buffer, in campioni.
    public static func trailingSilence(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, stride: Int = 1,
                                       frames: Int, thresholdDB: Float = -60) -> Int {
        let t = Decibels.toLinear(thresholdDB)
        var i = frames - 1
        while i >= 0 {
            if max(abs(left[i * stride]), abs(right?[i * stride] ?? 0)) > t { return frames - 1 - i }
            i -= 1
        }
        return frames
    }
}
