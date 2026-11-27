import Foundation
import PlayerModels

/// Cosa possono fare gli ospiti di una stanza. Chi la ospita può sempre tutto.
public struct JamSettings: Codable, Hashable, Sendable {
    /// Gli ospiti possono proporre brani (di base sì).
    public var guestsCanAdd: Bool
    /// Gli ospiti possono comandare la riproduzione (di base no).
    public var guestsCanControl: Bool

    public init(guestsCanAdd: Bool = true, guestsCanControl: Bool = false) {
        self.guestsCanAdd = guestsCanAdd; self.guestsCanControl = guestsCanControl
    }

    enum CodingKeys: String, CodingKey {
        case guestsCanAdd = "guests_can_add"
        case guestsCanControl = "guests_can_control"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guestsCanAdd = try c.decodeIfPresent(Bool.self, forKey: .guestsCanAdd) ?? true
        guestsCanControl = try c.decodeIfPresent(Bool.self, forKey: .guestsCanControl) ?? false
    }
}

/// `POST /v1/jams`: la stanza appena aperta.
public struct JamCreated: Codable, Hashable, Sendable {
    /// 6 caratteri senza quelli che si confondono; si accetta anche in minuscolo.
    public var code: String
    public var host: CompactUser
    public var settings: JamSettings
}

/// Una persona presente in una stanza.
public struct JamPerson: Codable, Hashable, Sendable, Identifiable {
    public var userID: String
    public var handle: String
    public var displayName: String
    public var avatar: MediaImage?
    public var accent: String?
    public var joinedAt: ServerTime

    public var id: String { userID }

    enum CodingKeys: String, CodingKey {
        case handle, avatar, accent
        case userID = "user_id"
        case displayName = "display_name"
        case joinedAt = "joined_at"
    }

    public var compact: CompactUser {
        CompactUser(id: userID, handle: handle, displayName: displayName, avatar: avatar, accent: accent)
    }
}

/// `GET /v1/jams/:code`: chi ospita, chi c'è e cosa suona. Basta avere il codice.
public struct JamInfo: Codable, Hashable, Sendable {
    public var code: String
    public var host: CompactUser?
    public var settings: JamSettings
    public var people: [JamPerson]
    public var track: Track?
    public var playing: Bool

    enum CodingKeys: String, CodingKey { case code, host, settings, people, track, playing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decode(String.self, forKey: .code)
        host = try c.decodeIfPresent(CompactUser.self, forKey: .host)
        settings = try c.decodeIfPresent(JamSettings.self, forKey: .settings) ?? JamSettings()
        people = try c.decodeIfPresent([JamPerson].self, forKey: .people) ?? []
        track = try c.trackIfPresent(forKey: .track)
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
    }
}

/// Il biglietto monouso che apre il WebSocket di una stanza: vale 30 secondi.
public struct JamTicket: Codable, Hashable, Sendable {
    public var ticket: String
    public var expiresAt: ServerTime

    enum CodingKeys: String, CodingKey {
        case ticket
        case expiresAt = "expires_at"
    }
}

struct JamInvited: Decodable, Sendable {
    var invited: [String]
}

/// Il tempo di una stanza: la posizione era `positionMs` all'istante `at` del server.
public struct JamCurrent: Codable, Hashable, Sendable {
    public var itemID: String
    public var positionMs: Int
    public var at: ServerTime
    public var playing: Bool

    public init(itemID: String, positionMs: Int, at: ServerTime, playing: Bool) {
        self.itemID = itemID; self.positionMs = positionMs; self.at = at; self.playing = playing
    }

    enum CodingKeys: String, CodingKey {
        case at, playing
        case itemID = "item_id"
        case positionMs = "position_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(String.self, forKey: .itemID)
        // La posizione può arrivare con la virgola (la fine esatta di un brano): qui vale al millisecondo.
        positionMs = Int(try c.decode(Double.self, forKey: .positionMs).rounded())
        at = try c.decode(ServerTime.self, forKey: .at)
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
    }
}

/// Lo stato intero di una stanza: il server lo manda a tutti a ogni cambiamento, con una revisione più alta.
public struct JamState: Codable, Hashable, Sendable {
    public var rev: Int
    public var serverTime: ServerTime
    public var hostID: String
    public var settings: JamSettings
    /// Da chi è nella stanza da più tempo.
    public var people: [JamPerson]
    public var queue: [PlaylistItem]
    /// Nullo finché non è partito niente.
    public var current: JamCurrent?

    public init(rev: Int, serverTime: ServerTime, hostID: String, settings: JamSettings, people: [JamPerson], queue: [PlaylistItem], current: JamCurrent?) {
        self.rev = rev; self.serverTime = serverTime; self.hostID = hostID; self.settings = settings
        self.people = people; self.queue = queue; self.current = current
    }

    enum CodingKeys: String, CodingKey {
        case rev, settings, people, queue, current
        case serverTime = "server_time"
        case hostID = "host_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rev = try c.decode(Int.self, forKey: .rev)
        serverTime = try c.decode(ServerTime.self, forKey: .serverTime)
        hostID = try c.decode(String.self, forKey: .hostID)
        settings = try c.decodeIfPresent(JamSettings.self, forKey: .settings) ?? JamSettings()
        people = try c.decodeIfPresent([JamPerson].self, forKey: .people) ?? []
        queue = try c.decodeIfPresent([PlaylistItem].self, forKey: .queue) ?? []
        current = try c.decodeIfPresent(JamCurrent.self, forKey: .current)
    }

    /// L'elemento della coda che sta suonando (o è fermo), se c'è.
    public var currentItem: PlaylistItem? {
        guard let current else { return nil }
        return queue.first { $0.id == current.itemID }
    }

    public func isHost(_ userID: String) -> Bool { hostID == userID }

    /// Vero se questa persona può comandare la riproduzione.
    public func canControl(_ userID: String) -> Bool { isHost(userID) || settings.guestsCanControl }

    /// Vero se questa persona può aggiungere brani.
    public func canAdd(_ userID: String) -> Bool { isHost(userID) || settings.guestsCanAdd }
}
