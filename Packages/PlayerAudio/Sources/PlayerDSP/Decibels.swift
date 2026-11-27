import Foundation

/// Conversioni fra decibel e ampiezza lineare.
public enum Decibels {
    /// Sotto questo valore il silenzio è silenzio: evita meno infinito nei conti e nelle interfacce.
    public static let floor: Float = -160

    @inlinable public static func toLinear(_ dB: Float) -> Float { powf(10, dB / 20) }
    @inlinable public static func toLinear(_ dB: Double) -> Double { pow(10, dB / 20) }

    @inlinable public static func fromLinear(_ value: Float) -> Float {
        value > 1e-8 ? max(20 * log10f(value), floor) : floor
    }

    @inlinable public static func fromLinear(_ value: Double) -> Double {
        value > 1e-8 ? max(20 * log10(value), Double(floor)) : Double(floor)
    }
}
