import Foundation

/// L'ora e l'attesa, da fuori: chi manda l'ascolto, le stanze e le notifiche aspettano e misurano il tempo solo
/// attraverso questo, così le prove usano un orologio finto e non aspettano davvero.
public protocol CloudClock: Sendable {
    func now() -> Date
    /// Aspetta `seconds` secondi. Lancia `CancellationError` se il lavoro viene annullato.
    func sleep(for seconds: TimeInterval) async throws
}

/// L'orologio vero.
public struct SystemCloudClock: CloudClock {
    public init() {}

    public func now() -> Date { Date() }

    public func sleep(for seconds: TimeInterval) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Quanto aspettare dopo `failures` errori di fila: raddoppia ogni volta, fino a un tetto.
public struct Backoff: Sendable, Equatable {
    public var base: TimeInterval
    public var maximum: TimeInterval

    public init(base: TimeInterval, maximum: TimeInterval) {
        self.base = base; self.maximum = maximum
    }

    /// `failures` parte da 1 (il primo errore aspetta `base`).
    public func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        // Oltre 30 raddoppi il numero non ha più senso: vale il tetto.
        let factor = pow(2, Double(min(failures - 1, 30)))
        return min(maximum, base * factor)
    }
}
