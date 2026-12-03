import Foundation

/// Il controllo periodico dell'app (`GET /v1/me/pulse`): le notifiche, gli amici in ascolto e i tempi decisi dal
/// server. Una richiesta sola al posto di due, e i tempi si possono allungare dal server senza un'app nuova.
public struct Pulse: Decodable, Sendable {
    public var notifications: NotificationsPage
    public var activity: [ActivityEntry]
    /// Le reazioni arrivate al brano che sto ascoltando adesso; nullo se non ne condivido uno (o per i server di prima).
    public var reactions: ReceivedReactions?
    /// Vero se il server manda il campo delle reazioni (anche vuoto): sa di follower e reazioni. Falso per i server di prima.
    public var supportsSocial: Bool
    /// Chi sta seguendo la mia sessione adesso; vuoto anche per i server di prima.
    public var listeners: Listeners
    /// Ogni quanti secondi rifare questo controllo, con la finestra davanti.
    public var pulseSeconds: Int
    /// Ogni quanti secondi, mentre suona e non cambia niente, ripetere la presenza.
    public var presenceSeconds: Int

    private enum CodingKeys: String, CodingKey {
        case notifications, activity, reactions, listeners
        case pulseSeconds = "pulse_seconds"
        case presenceSeconds = "presence_seconds"
    }

    private struct Items: Decodable { var items: [ActivityEntry] }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notifications = try c.decode(NotificationsPage.self, forKey: .notifications)
        activity = try c.decode(Items.self, forKey: .activity).items
        reactions = try c.decodeIfPresent(ReceivedReactions.self, forKey: .reactions)
        supportsSocial = c.contains(.reactions)
        listeners = (try? c.decodeIfPresent(Listeners.self, forKey: .listeners)) ?? .none
        pulseSeconds = try c.decodeIfPresent(Int.self, forKey: .pulseSeconds) ?? 120
        presenceSeconds = try c.decodeIfPresent(Int.self, forKey: .presenceSeconds) ?? 300
    }
}

extension APIClient {
    /// `GET /v1/me/pulse`: notifiche (fino a `limit`), amici in ascolto e tempi.
    public func pulse(limit: Int = 20) async throws -> Pulse {
        try await json("GET", ["me", "pulse"], query: [URLQueryItem(name: "limit", value: String(limit))])
    }
}
