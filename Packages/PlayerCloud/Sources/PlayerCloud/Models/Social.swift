import Foundation
import PlayerModels

/// Un amico: un utente compatto più da quando lo è.
@dynamicMemberLookup
public struct Friend: Codable, Hashable, Sendable, Identifiable {
    public var user: CompactUser
    public var since: ServerTime
    /// Lo stato scritto dell'amico e la sua nota veloce (`GET /v1/friends`); nulli se non ci sono o sono scaduti.
    public var status: ProfileStatus?
    public var note: ProfileNote?

    public var id: String { user.id }

    public subscript<T>(dynamicMember keyPath: KeyPath<CompactUser, T>) -> T { user[keyPath: keyPath] }

    enum CodingKeys: String, CodingKey { case since, status, note }

    public init(user: CompactUser, since: ServerTime, status: ProfileStatus? = nil, note: ProfileNote? = nil) {
        self.user = user; self.since = since; self.status = status; self.note = note
    }

    public init(from decoder: Decoder) throws {
        // L'utente, `since`, lo stato e la nota stanno nello stesso oggetto.
        user = try CompactUser(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = try c.decode(ServerTime.self, forKey: .since)
        status = try c.decodeIfPresent(ProfileStatus.self, forKey: .status)
        note = try c.decodeIfPresent(ProfileNote.self, forKey: .note)
    }

    public func encode(to encoder: Encoder) throws {
        try user.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(since, forKey: .since)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(note, forKey: .note)
    }
}

/// Una richiesta di amicizia aperta. `user` è l'altra persona.
public struct FriendRequest: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var user: CompactUser
    public var createdAt: ServerTime

    enum CodingKeys: String, CodingKey {
        case id, user
        case createdAt = "created_at"
    }
}

/// `GET /v1/friends`: gli amici, le richieste ricevute e quelle mandate.
public struct FriendsOverview: Codable, Hashable, Sendable {
    public var friends: [Friend]
    public var incoming: [FriendRequest]
    public var outgoing: [FriendRequest]

    enum CodingKeys: String, CodingKey { case friends, incoming, outgoing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        friends = try c.decodeIfPresent([Friend].self, forKey: .friends) ?? []
        incoming = try c.decodeIfPresent([FriendRequest].self, forKey: .incoming) ?? []
        outgoing = try c.decodeIfPresent([FriendRequest].self, forKey: .outgoing) ?? []
    }
}

/// Cosa è successo chiedendo l'amicizia: la richiesta aspetta, oppure l'altro aveva già chiesto e ora si è amici.
public enum FriendRequestOutcome: Decodable, Hashable, Sendable {
    case pending(FriendRequest)
    case friends(Friend)

    enum CodingKeys: String, CodingKey { case status, request, friend }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let friend = try c.decodeIfPresent(Friend.self, forKey: .friend) {
            self = .friends(friend)
        } else {
            self = .pending(try c.decode(FriendRequest.self, forKey: .request))
        }
    }
}

struct FriendEnvelope: Decodable, Sendable {
    var friend: Friend
}

/// Un account bloccato.
public struct BlockedUser: Codable, Hashable, Sendable, Identifiable {
    public var user: CompactUser
    public var createdAt: ServerTime

    public var id: String { user.id }

    enum CodingKeys: String, CodingKey {
        case user
        case createdAt = "created_at"
    }
}

// MARK: - Ascolto

public struct ContextKind: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let playlist = ContextKind(rawValue: "playlist")
    public static let album = ContextKind(rawValue: "album")
    public static let artist = ContextKind(rawValue: "artist")
    public static let jam = ContextKind(rawValue: "jam")
    public static let library = ContextKind(rawValue: "library")
}

/// Da dove viene quello che suona: una playlist, un album, un artista, una stanza, la libreria.
public struct PresenceContext: Codable, Hashable, Sendable {
    public var kind: ContextKind
    public var id: String?
    public var name: String?

    public init(kind: ContextKind, id: String? = nil, name: String? = nil) {
        self.kind = kind; self.id = id; self.name = name
    }
}

/// Cosa ascolta (o ha ascoltato per ultimo) un amico. Oltre i 2 minuti senza aggiornamenti `playing` è falso.
public struct ActivityEntry: Codable, Hashable, Sendable, Identifiable {
    public var user: CompactUser
    public var track: Track
    public var playing: Bool
    public var positionMs: Int
    public var context: PresenceContext?
    public var updatedAt: ServerTime
    /// Lo stato scritto e la nota veloce di chi ascolta; nulli se non ci sono o sono scaduti.
    public var status: ProfileStatus?
    public var note: ProfileNote?
    /// La mia reazione a questo brano, se ne ho data una (sparisce dopo 24 ore).
    public var myReaction: SongReaction?
    /// Falso quando la persona ha spento le reazioni.
    public var canReact: Bool

    public var id: String { user.id }

    enum CodingKeys: String, CodingKey {
        case user, track, playing, context, status, note
        case positionMs = "position_ms"
        case updatedAt = "updated_at"
        case myReaction = "my_reaction"
        case canReact = "can_react"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try c.decode(CompactUser.self, forKey: .user)
        track = try c.track(forKey: .track)
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
        positionMs = try c.decodeIfPresent(Int.self, forKey: .positionMs) ?? 0
        context = try? c.decodeIfPresent(PresenceContext.self, forKey: .context)
        updatedAt = try c.decode(ServerTime.self, forKey: .updatedAt)
        status = try c.decodeIfPresent(ProfileStatus.self, forKey: .status)
        note = try c.decodeIfPresent(ProfileNote.self, forKey: .note)
        myReaction = try c.decodeIfPresent(SongReaction.self, forKey: .myReaction)
        canReact = try c.decodeIfPresent(Bool.self, forKey: .canReact) ?? true
    }

    /// Dove dovrebbe essere arrivato adesso, se sta suonando: la posizione mandata più il tempo passato da allora.
    public func estimatedPositionMs(at now: Date = Date()) -> Int {
        PlaybackEstimate.positionMs(positionMs: positionMs, playing: playing, updatedAt: updatedAt, durationMs: track.durationMs, now: now)
    }

    /// Lo stesso ascolto nella forma del profilo (senza l'utente).
    public var nowPlaying: NowPlaying {
        NowPlaying(track: track, playing: playing, positionMs: positionMs, context: context, updatedAt: updatedAt)
    }
}

/// La risposta di `PUT /v1/me/presence`: falso quando la condivisione è spenta o c'è una sessione privata (il tempo
/// di ascolto si conta lo stesso).
public struct PresenceResult: Codable, Hashable, Sendable {
    public var shared: Bool
    /// Ogni quanti secondi ripetere la presenza mentre suona, deciso dal server (nullo dai server di prima).
    public var presenceSeconds: Int?

    enum CodingKeys: String, CodingKey {
        case shared
        case presenceSeconds = "presence_seconds"
    }

    public init(shared: Bool, presenceSeconds: Int? = nil) {
        self.shared = shared
        self.presenceSeconds = presenceSeconds
    }
}
