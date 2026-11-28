import Foundation

/// Quando il client riprova da solo una richiesta respinta per un motivo che passa.
///
/// - «Troppe richieste» (429): si aspetta quanto dice `Retry-After` (o `defaultWait`) e si riprova qualunque richiesta,
///   perché un 429 vuol dire che il lavoro non è stato fatto. Le attese lunghe (troppi tentativi d'accesso, cambi di
///   nome) non si aspettano: l'errore va subito a chi ha chiesto.
/// - Server in difficoltà (5xx): si riprova solo quello che si può ripetere senza effetti doppi (GET, PUT, DELETE).
public struct RetryPolicy: Sendable, Equatable {
    /// Quante volte si riprova, al massimo.
    public var attempts: Int
    /// L'attesa dopo un 429 senza `Retry-After`.
    public var defaultWait: TimeInterval
    /// Oltre questa attesa non si riprova.
    public var maxWait: TimeInterval
    /// La prima attesa dopo un 5xx; raddoppia a ogni tentativo.
    public var serverBackoff: TimeInterval
    /// Al massimo `budget` richieste in `budgetWindow` secondi: le altre aspettano il loro turno invece di finire nel
    /// blocco del limite davanti al server (che costa 10 secondi fermi). 0 = nessun passo.
    public var budget: Int
    public var budgetWindow: TimeInterval

    public init(attempts: Int, defaultWait: TimeInterval, maxWait: TimeInterval, serverBackoff: TimeInterval,
                budget: Int = 0, budgetWindow: TimeInterval = 0) {
        self.attempts = attempts; self.defaultWait = defaultWait; self.maxWait = maxWait; self.serverBackoff = serverBackoff
        self.budget = budget; self.budgetWindow = budgetWindow
    }

    public static let none = RetryPolicy(attempts: 0, defaultWait: 0, maxWait: 0, serverBackoff: 0)

    /// Per l'app. Davanti al server c'è un limite per rete (60 richieste in 10 secondi, poi 10 secondi fermi), che
    /// risponde 429 senza `Retry-After`: 11 secondi bastano a uscirne.
    /// Il passo resta sotto il limite (50 in 10 secondi), con margine per le altre app dalla stessa rete.
    public static let standard = RetryPolicy(attempts: 3, defaultWait: 11, maxWait: 30, serverBackoff: 1, budget: 50, budgetWindow: 10)

    /// Codici di 429 che non passano in pochi secondi.
    static let longLimits: Set<String> = ["too_many_attempts", "handle_change_limit"]

    /// I secondi da aspettare prima del tentativo `attempt + 1`, o nullo se non si riprova.
    public func wait(after error: APIError, method: String, attempt: Int) -> TimeInterval? {
        guard attempt < attempts else { return nil }
        switch error {
        case .rateLimited(let retryAfter, let failure):
            guard !Self.longLimits.contains(failure.code) else { return nil }
            let wait = retryAfter.map { max($0, 1) } ?? defaultWait
            return wait <= maxWait ? wait : nil
        case .server, .invalidResponse:
            guard let status = error.status, (500...599).contains(status),
                  ["GET", "HEAD", "PUT", "DELETE"].contains(method.uppercased()) else { return nil }
            return serverBackoff * pow(2, Double(attempt))
        default:
            return nil
        }
    }
}
