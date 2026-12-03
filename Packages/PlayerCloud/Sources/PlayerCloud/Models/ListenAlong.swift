import Foundation
import PlayerModels

/// Chi può seguire la mia sessione di ascolto («Listen along»): tutti, amici e chi mi segue, solo amici o nessuno.
public struct ListenAlongPolicy: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let everyone = ListenAlongPolicy(rawValue: "everyone")
    public static let friendsAndFollowers = ListenAlongPolicy(rawValue: "friends_followers")
    public static let friends = ListenAlongPolicy(rawValue: "friends")
    public static let off = ListenAlongPolicy(rawValue: "off")
}

/// A chi si mostrano i gusti condivisi: solo agli amici o a tutti. Vale solo con «Share my taste» acceso.
public struct TasteAudience: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let friends = TasteAudience(rawValue: "friends")
    public static let everyone = TasteAudience(rawValue: "everyone")
}

/// La sessione di chi sto ascoltando (`GET /v1/users/:handle/session`): cosa suona e dove è arrivato adesso. Il server
/// porta già la posizione all'istante della risposta.
public struct ListeningSession: Decodable, Hashable, Sendable {
    public var host: CompactUser
    public var track: Track
    public var playing: Bool
    public var positionMs: Int
    public var context: PresenceContext?
    public var updatedAt: ServerTime
    /// Quante persone la stanno ascoltando, io compreso.
    public var listeners: Int

    public init(host: CompactUser, track: Track, playing: Bool, positionMs: Int, context: PresenceContext? = nil,
                updatedAt: ServerTime, listeners: Int = 1) {
        self.host = host; self.track = track; self.playing = playing; self.positionMs = positionMs
        self.context = context; self.updatedAt = updatedAt; self.listeners = listeners
    }

    enum CodingKeys: String, CodingKey {
        case host, track, playing, context, listeners
        case positionMs = "position_ms"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decode(CompactUser.self, forKey: .host)
        track = try c.track(forKey: .track)
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
        positionMs = try c.decodeIfPresent(Int.self, forKey: .positionMs) ?? 0
        context = try? c.decodeIfPresent(PresenceContext.self, forKey: .context)
        updatedAt = try c.decode(ServerTime.self, forKey: .updatedAt)
        listeners = try c.decodeIfPresent(Int.self, forKey: .listeners) ?? 1
    }
}

/// Una persona che sta ascoltando la mia sessione, da quando.
public struct Listener: Decodable, Hashable, Sendable, Identifiable {
    public var user: CompactUser
    public var since: ServerTime
    public var id: String { user.id }

    public init(user: CompactUser, since: ServerTime) {
        self.user = user; self.since = since
    }
}

/// Chi mi sta ascoltando adesso: il numero vero e le prime persone (dentro `Pulse` sono al massimo 12).
public struct Listeners: Decodable, Hashable, Sendable {
    public var count: Int
    public var people: [Listener]

    public static let none = Listeners(count: 0, people: [])

    public init(count: Int, people: [Listener]) {
        self.count = count; self.people = people
    }

    enum CodingKeys: String, CodingKey { case count, people, items }

    // Nel pulse le persone stanno in `people`, in GET /v1/me/listeners in `items`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        people = try c.decodeIfPresent([Listener].self, forKey: .people) ?? c.decodeIfPresent([Listener].self, forKey: .items) ?? []
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? people.count
    }
}
