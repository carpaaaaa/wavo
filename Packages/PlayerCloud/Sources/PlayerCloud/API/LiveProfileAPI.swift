import Foundation

// Stato scritto e nota veloce: due modifiche piccole al proprio profilo, ognuna da sola (un salvataggio del resto del
// profilo non le tocca, così le scadenze non ricominciano).

/// Dopo quanto sparisce uno stato scritto: un'ora, la fine di oggi, una settimana, mai.
public enum StatusDuration: String, CaseIterable, Sendable, Hashable {
    case hour, today, week, never

    /// Quando scade, se lo si imposta a `now`. «Oggi» è la mezzanotte di chi scrive (nel suo calendario), non quella UTC.
    public func expiresAt(from now: Date = Date(), calendar: Calendar = .current) -> ServerTime? {
        switch self {
        case .hour: return ServerTime(now.addingTimeInterval(3600))
        case .today:
            let nextMidnight = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime)
            return ServerTime(nextMidnight ?? now.addingTimeInterval(86_400))
        case .week: return ServerTime(now.addingTimeInterval(7 * 86_400))
        case .never: return nil
        }
    }

    /// La scelta che più somiglia a una scadenza già in corso (per mostrarla scelta quando si riapre l'editor):
    /// niente scadenza è «never»; entro un'ora «hour»; entro la fine di oggi «today»; il resto «week».
    public static func closest(to expiresAt: ServerTime?, now: Date = Date(), calendar: Calendar = .current) -> StatusDuration {
        guard let expiresAt else { return .never }
        let left = expiresAt.date.timeIntervalSince(now)
        if left <= 3600 { return .hour }
        if let today = StatusDuration.today.expiresAt(from: now, calendar: calendar), expiresAt <= today { return .today }
        return .week
    }
}

extension ProfileStatus {
    /// Il limite del server per il testo, in caratteri veri (un'emoji vale uno).
    public static let maxTextCharacters = 60
}

extension APIClient {
    /// `PATCH /v1/me` con il solo stato scritto: `nil` lo toglie. Il server vuole un'emoji vera e al massimo 60 caratteri
    /// di testo; uno stato con la scadenza già passata vale come nessuno.
    @discardableResult
    public func setStatus(_ status: ProfileStatus?) async throws -> Me {
        var patch = ProfilePatch()
        patch.status = status.map { .set($0) } ?? .clear
        return try await updateProfile(patch)
    }

    /// `PATCH /v1/me` con la sola nota veloce: `nil` (o un testo vuoto) la toglie. Scrive 24 ore da adesso: il server
    /// mette la scadenza, e riscrivere lo stesso testo la rimette a correre.
    @discardableResult
    public func setNote(_ text: String?) async throws -> Me {
        var patch = ProfilePatch()
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        patch.note = trimmed.isEmpty ? .clear : .set(trimmed)
        return try await updateProfile(patch)
    }
}
