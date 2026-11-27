import Foundation

/// Un nastro ad anello con gli ultimi campioni usciti dal thread audio, da cui l'interfaccia prende fotografie
/// (livelli, spettro) senza lucchetti. Uno scrive, uno legge.
///
/// Chi scrive copia i campioni e pubblica dov'è arrivato; chi legge copia il tratto che gli serve e poi
/// controlla che nel frattempo non sia stato sovrascritto: se sì, butta via la fotografia.
public final class TapeRing: @unchecked Sendable {
    /// Dov'è arrivato chi scrive.
    public struct Head: BitwiseCopyable, Sendable {
        /// Campioni scritti in tutto dall'inizio.
        public var written: Int64
        /// La posizione nel brano subito dopo l'ultimo campione scritto.
        public var endPosition: Int64
    }

    public let capacity: Int
    public let channels: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>   // un canale dopo l'altro
    private let head: LatestValue<Head>
    private var written: Int64 = 0                      // solo chi scrive
    private var seen = Head(written: 0, endPosition: 0) // solo chi legge

    /// `minimumFrames` viene arrotondato alla potenza di due successiva.
    public init(minimumFrames: Int, channels: Int, forceFallbackAtomics: Bool = false) {
        var size = 1024
        while size < minimumFrames { size <<= 1 }
        capacity = size
        mask = size - 1
        self.channels = min(max(channels, 1), 2)
        storage = .allocate(capacity: size * self.channels)
        storage.initialize(repeating: 0, count: size * self.channels)
        head = LatestValue(Head(written: 0, endPosition: 0), forceFallback: forceFallbackAtomics)
    }

    deinit {
        storage.deallocate()
    }

    // MARK: Chi scrive (thread audio)

    /// Aggiunge campioni. `endPosition` è la posizione nel brano dopo l'ultimo di questi.
    public func write(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, stride: Int = 1, frames: Int, endPosition: Int64) {
        guard frames > 0 else { return }
        // Se arriva più di un giro intero, conta solo la fine.
        let skip = max(0, frames - capacity)
        var w = Int(truncatingIfNeeded: written + Int64(skip)) & mask
        var index = skip * stride
        for _ in skip..<frames {
            storage[w] = left[index]
            if channels == 2 { storage[capacity + w] = right?[index] ?? left[index] }
            index += stride
            w = (w + 1) & mask
        }
        written += Int64(frames)
        head.tryPublish(Head(written: written, endPosition: endPosition))
    }

    /// Segna un taglio (salto nel brano): quello che c'era prima non va più letto come continuo.
    public func markDiscontinuity(position: Int64) {
        head.tryPublish(Head(written: written, endPosition: position))
    }

    // MARK: Chi legge (interfaccia)

    /// L'ultimo punto pubblicato da chi scrive.
    public func latestHead() -> Head {
        head.take(into: &seen)
        return seen
    }

    /// Copia `frames` campioni che finiscono alla posizione `endPosition` del brano.
    /// Falso se quel tratto non c'è (troppo vecchio, non ancora scritto) o se è stato sovrascritto durante la copia.
    public func read(endingAt endPosition: Int64, frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?) -> Bool {
        let h = latestHead()
        let back = h.endPosition - endPosition          // quanti campioni prima della testa
        guard back >= 0, frames > 0 else { return false }
        let end = h.written - back
        let start = end - Int64(frames)
        guard start >= 0, h.written - start <= Int64(capacity) - 64 else { return false }
        copy(from: start, frames: frames, left: left, right: right)
        let after = latestHead()
        return after.written - start <= Int64(capacity)
    }

    /// Copia gli ultimi `frames` campioni scritti, qualunque posizione abbiano. Rende la posizione finale.
    public func readLatest(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?) -> Int64? {
        let h = latestHead()
        let start = h.written - Int64(frames)
        guard start >= 0, frames <= capacity - 64 else { return nil }
        copy(from: start, frames: frames, left: left, right: right)
        let after = latestHead()
        return after.written - start <= Int64(capacity) ? h.endPosition : nil
    }

    private func copy(from start: Int64, frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?) {
        var r = Int(truncatingIfNeeded: start) & mask
        for i in 0..<frames {
            left[i] = storage[r]
            if let right { right[i] = channels == 2 ? storage[capacity + r] : storage[r] }
            r = (r + 1) & mask
        }
    }
}
