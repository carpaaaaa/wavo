import Foundation

/// La forma di una dissolvenza.
public enum FadeCurve: String, Codable, Sendable, CaseIterable {
    /// Il guadagno cambia in linea retta: va bene per abbassare o alzare un brano solo.
    case linear
    /// La potenza cambia in linea retta: due brani che si incrociano tengono insieme lo stesso volume.
    case equalPower

    /// Il guadagno a `progress` (da 0 a 1) andando da `from` a `to`.
    public func gain(from: Double, to: Double, progress: Double) -> Double {
        let p = min(1, max(0, progress.isFinite ? progress : 1))
        switch self {
        case .linear:
            return from + (to - from) * p
        case .equalPower:
            // si interpola la potenza: da uno a zero esce il coseno, da zero a uno il seno, e i due quadrati fanno sempre uno
            let s = sin(p * .pi / 2)
            let weight = s * s
            return (from * from * (1 - weight) + to * to * weight).squareRoot()
        }
    }
}

/// Una dissolvenza in corso su una piastra: da dove, verso dove, in quanto tempo, e quanto ne è già passato.
/// Il tempo avanza solo quando glielo si dice, così una pausa la ferma dov'è.
public struct GainRamp: Sendable, Equatable {
    public var from: Double
    public var to: Double
    public var duration: Double
    public var curve: FadeCurve
    public private(set) var elapsed: Double = 0

    public init(from: Double, to: Double, duration: Double, curve: FadeCurve) {
        self.from = min(1, max(0, from)); self.to = min(1, max(0, to))
        self.duration = max(0, duration); self.curve = curve
    }

    public var isDone: Bool { elapsed >= duration }
    public var progress: Double { duration <= 0 ? 1 : min(1, elapsed / duration) }
    public var value: Double { curve.gain(from: from, to: to, progress: progress) }

    /// Fa passare `seconds` e dice il guadagno a quel punto.
    public mutating func advance(by seconds: Double) -> Double {
        elapsed = min(duration, elapsed + max(0, seconds))
        return value
    }
}
