import Foundation
import PlayerModels

// Il protocollo delle stanze: messaggi JSON con un campo `t`, uguali a quelli che il server legge e scrive.

/// Dove salta `skip`.
public enum JamSkipTarget: Sendable, Hashable {
    case next
    case previous
    /// Un elemento preciso della coda.
    case item(String)

    var wire: String {
        switch self {
        case .next: return "next"
        case .previous: return "prev"
        case .item(let id): return id
        }
    }
}

/// Un messaggio dal client al server.
public enum JamCommand: Sendable, Equatable, Encodable {
    /// Il server risponde `pong` con lo stesso numero e la sua ora: da qui si stima lo scarto dell'orologio.
    case ping(Int)
    /// In fondo alla coda (ma prima dei consigliati che devono ancora suonare), o subito dopo il brano in corso con
    /// `next`. Non fa mai partire la riproduzione.
    case queueAdd(tracks: [Track], next: Bool)
    /// I consigliati della riproduzione automatica, in fondo, quando la coda sta finendo. Solo chi ospita, al massimo
    /// `maxAutoplayTracks`, e solo se l'ultimo elemento della coda è ancora `after`: se nel frattempo è cambiata non
    /// entra niente (così due aggiunte non si sommano). Una stanza ferma in fondo all'ultimo brano riparte col primo.
    case queueAutoplay(tracks: [Track], after: String)
    case queueRemove(id: String)
    /// Dopo un altro elemento, o in cima se `after` manca.
    case queueMove(id: String, after: String?)
    /// Senza posizione riprende da dov'era (o fa partire il primo brano, o ricomincia un brano finito).
    case play(positionMs: Int?)
    case pause
    case seek(positionMs: Int)
    /// Il brano scelto parte da zero, in riproduzione.
    case skip(JamSkipTarget)
    case settings(guestsCanAdd: Bool?, guestsCanControl: Bool?, onlyFriendsAdd: Bool? = nil)
    /// Toglie una persona: non può più rientrare in questa stanza.
    case kick(userID: String)
    /// Passa la stanza a un'altra persona presente.
    case host(userID: String)
    case react(emoji: String)
    /// Chiude la stanza per tutti.
    case end

    /// Quanti brani accetta un solo `queue.add`.
    public static let maxTracksPerAdd = 50
    /// Quanti consigliati accetta un solo `queue.autoplay`.
    public static let maxAutoplayTracks = 10
    /// La stanza accetta i consigliati solo con meno di tanti brani davanti a quello in corso.
    public static let autoplayLowWater = 2

    enum CodingKeys: String, CodingKey {
        case t, c, tracks, next, id, after, to, emoji
        case positionMs = "position_ms"
        case guestsCanAdd = "guests_can_add"
        case guestsCanControl = "guests_can_control"
        case onlyFriendsAdd = "only_friends_add"
        case userID = "user_id"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ping(let counter):
            try c.encode("ping", forKey: .t)
            try c.encode(counter, forKey: .c)
        case .queueAdd(let tracks, let next):
            try c.encode("queue.add", forKey: .t)
            try c.encode(tracks, forKey: .tracks)
            if next { try c.encode(true, forKey: .next) }
        case .queueAutoplay(let tracks, let after):
            try c.encode("queue.autoplay", forKey: .t)
            try c.encode(tracks, forKey: .tracks)
            try c.encode(after, forKey: .after)
        case .queueRemove(let id):
            try c.encode("queue.remove", forKey: .t)
            try c.encode(id, forKey: .id)
        case .queueMove(let id, let after):
            try c.encode("queue.move", forKey: .t)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(after, forKey: .after)
        case .play(let positionMs):
            try c.encode("play", forKey: .t)
            try c.encodeIfPresent(positionMs, forKey: .positionMs)
        case .pause:
            try c.encode("pause", forKey: .t)
        case .seek(let positionMs):
            try c.encode("seek", forKey: .t)
            try c.encode(positionMs, forKey: .positionMs)
        case .skip(let target):
            try c.encode("skip", forKey: .t)
            try c.encode(target.wire, forKey: .to)
        case .settings(let guestsCanAdd, let guestsCanControl, let onlyFriendsAdd):
            try c.encode("settings", forKey: .t)
            try c.encodeIfPresent(guestsCanAdd, forKey: .guestsCanAdd)
            try c.encodeIfPresent(guestsCanControl, forKey: .guestsCanControl)
            try c.encodeIfPresent(onlyFriendsAdd, forKey: .onlyFriendsAdd)
        case .kick(let userID):
            try c.encode("kick", forKey: .t)
            try c.encode(userID, forKey: .userID)
        case .host(let userID):
            try c.encode("host", forKey: .t)
            try c.encode(userID, forKey: .userID)
        case .react(let emoji):
            try c.encode("react", forKey: .t)
            try c.encode(emoji, forKey: .emoji)
        case .end:
            try c.encode("end", forKey: .t)
        }
    }

    /// Il testo da mandare sul socket.
    public func text() throws -> String {
        String(decoding: try Coding.encoder().encode(self), as: UTF8.self)
    }
}

/// Perché il server ha rifiutato un messaggio. Un codice nuovo resta com'è scritto.
public struct JamErrorCode: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let forbidden = JamErrorCode(rawValue: "forbidden")
    public static let notFound = JamErrorCode(rawValue: "not_found")
    public static let badMessage = JamErrorCode(rawValue: "bad_message")
    public static let unknownType = JamErrorCode(rawValue: "unknown_type")
    public static let invalidTracks = JamErrorCode(rawValue: "invalid_tracks")
    public static let invalidTrack = JamErrorCode(rawValue: "invalid_track")
    public static let snapshotTooLarge = JamErrorCode(rawValue: "snapshot_too_large")
    public static let queueFull = JamErrorCode(rawValue: "queue_full")
    public static let emptyQueue = JamErrorCode(rawValue: "empty_queue")
    public static let nothingPlaying = JamErrorCode(rawValue: "nothing_playing")
    public static let endOfQueue = JamErrorCode(rawValue: "end_of_queue")
    public static let invalidPosition = JamErrorCode(rawValue: "invalid_position")
    public static let invalidSettings = JamErrorCode(rawValue: "invalid_settings")
    public static let invalidEmoji = JamErrorCode(rawValue: "invalid_emoji")
    /// Tolto dalla stanza da chi la ospita: subito dopo il socket si chiude (codice 4003).
    public static let kicked = JamErrorCode(rawValue: "kicked")
    /// L'account è stato eliminato: subito dopo il socket si chiude (codice 4004).
    public static let accountDeleted = JamErrorCode(rawValue: "account_deleted")
    /// Un `queue.autoplay` non entrato perché la coda è cambiata in fondo nel frattempo.
    public static let autoplayStale = JamErrorCode(rawValue: "autoplay_stale")

    /// Vero per i rifiuti di `queue.autoplay` (`autoplay_not_host`, `autoplay_stale`, `autoplay_not_needed`,
    /// `autoplay_invalid`, `autoplay_duplicates`): non li ha causati una persona, non si mostrano.
    public var isAutoplay: Bool { rawValue.hasPrefix("autoplay_") }
}

/// Un messaggio dal server al client.
public enum JamMessage: Sendable, Equatable, Decodable {
    /// `c`: il numero del ping a cui risponde (nullo se il server non l'ha riconosciuto). `serverTime`: l'ora del server.
    case pong(c: Int?, serverTime: ServerTime)
    case state(JamState)
    /// Arriva a tutti, anche a chi l'ha mandata.
    case reaction(userID: String, emoji: String)
    case error(JamErrorCode)
    /// La stanza è finita: subito dopo il socket si chiude (codice 4000).
    case ended
    /// Un tipo che questo client non conosce ancora: si ignora.
    case unknown(String)

    enum CodingKeys: String, CodingKey {
        case t, c, s, code, emoji
        case userID = "user_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .t)
        switch type {
        case "pong":
            self = .pong(c: try? c.decodeIfPresent(Int.self, forKey: .c), serverTime: try c.decode(ServerTime.self, forKey: .s))
        case "state":
            self = .state(try JamState(from: decoder))
        case "reaction":
            self = .reaction(userID: try c.decode(String.self, forKey: .userID), emoji: try c.decode(String.self, forKey: .emoji))
        case "error":
            self = .error(try c.decode(JamErrorCode.self, forKey: .code))
        case "ended":
            self = .ended
        default:
            self = .unknown(type)
        }
    }

    /// Un messaggio arrivato sul socket.
    public init(text: String) throws {
        self = try Coding.decoder().decode(JamMessage.self, from: Data(text.utf8))
    }
}

/// I codici con cui il server chiude il socket di una stanza.
public enum JamCloseCode {
    /// La stanza è finita.
    public static let ended = 4000
    /// Tolto da chi la ospita.
    public static let kicked = 4003
    /// L'account non c'è più.
    public static let removed = 4004
}
