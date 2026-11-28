import Foundation
import PlayerModels

// Chi segue chi, le reazioni ai brani e il registro delle playlist a più mani.

// MARK: - Seguire

/// Chi può cominciare a seguirmi.
public struct FollowPolicy: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let everyone = FollowPolicy(rawValue: "everyone")
    public static let nobody = FollowPolicy(rawValue: "nobody")
}

/// Cosa siamo l'uno per l'altro nel seguire, visto da chi guarda un profilo.
public struct FollowState: Codable, Hashable, Sendable {
    /// Chi guarda segue questa persona.
    public var following: Bool
    /// Questa persona segue chi guarda.
    public var followsYou: Bool
    /// Chi guarda può cominciare a seguirla (falso per se stessi e per chi ha chiuso i follower).
    public var canFollow: Bool

    public init(following: Bool = false, followsYou: Bool = false, canFollow: Bool = false) {
        self.following = following; self.followsYou = followsYou; self.canFollow = canFollow
    }

    enum CodingKeys: String, CodingKey {
        case following
        case followsYou = "follows_you"
        case canFollow = "can_follow"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        following = try c.decodeIfPresent(Bool.self, forKey: .following) ?? false
        followsYou = try c.decodeIfPresent(Bool.self, forKey: .followsYou) ?? false
        canFollow = try c.decodeIfPresent(Bool.self, forKey: .canFollow) ?? false
    }
}

/// Una riga di `followers` o `following`: l'utente compatto più da quando, e se chi chiede segue quella persona.
@dynamicMemberLookup
public struct FollowEntry: Codable, Hashable, Sendable, Identifiable {
    public var user: CompactUser
    public var since: ServerTime
    /// Chi ha chiesto l'elenco segue questa persona (per disegnare «Follow» e «Following» senza altre richieste).
    public var following: Bool

    public var id: String { user.id }

    public subscript<T>(dynamicMember keyPath: KeyPath<CompactUser, T>) -> T { user[keyPath: keyPath] }

    enum CodingKeys: String, CodingKey { case since, following }

    public init(user: CompactUser, since: ServerTime, following: Bool = false) {
        self.user = user; self.since = since; self.following = following
    }

    public init(from decoder: Decoder) throws {
        // L'utente, `since` e `following` stanno nello stesso oggetto.
        user = try CompactUser(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = try c.decode(ServerTime.self, forKey: .since)
        following = try c.decodeIfPresent(Bool.self, forKey: .following) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        try user.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(since, forKey: .since)
        try c.encode(following, forKey: .following)
    }
}

// MARK: - Reazioni

/// Uno dei segni con cui si reagisce al brano di qualcuno. L'id lo decide il server; il disegno (piatto) è del client,
/// e chi non ne ha uno può mostrare `glyph`.
public struct SongReaction: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let love = SongReaction(rawValue: "love")
    public static let fire = SongReaction(rawValue: "fire")
    public static let bolt = SongReaction(rawValue: "bolt")
    public static let clap = SongReaction(rawValue: "clap")
    public static let headphones = SongReaction(rawValue: "headphones")
    /// «Sta in loop»: `repeat` è una parola riservata di Swift.
    public static let repeatSong = SongReaction(rawValue: "repeat")
    public static let drop = SongReaction(rawValue: "drop")

    /// Tutti, nell'ordine in cui si propongono.
    public static let all: [SongReaction] = [.love, .fire, .bolt, .clap, .headphones, .repeatSong, .drop]

    /// Il segno Unicode, per chi non ha un disegno suo.
    public var glyph: String {
        switch rawValue {
        case "love": "\u{2764}\u{FE0F}"
        case "fire": "\u{1F525}"
        case "bolt": "\u{26A1}"
        case "clap": "\u{1F44F}"
        case "headphones": "\u{1F3A7}"
        case "repeat": "\u{1F501}"
        case "drop": "\u{1F4A7}"
        default: "\u{2022}"
        }
    }
}

/// Chi può reagire a quello che ascolto.
public struct ReactionPolicy: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let friends = ReactionPolicy(rawValue: "friends")
    /// Gli amici, e anche chi mi segue.
    public static let followers = ReactionPolicy(rawValue: "followers")
    public static let off = ReactionPolicy(rawValue: "off")
}

/// Le reazioni arrivate al brano che sto ascoltando adesso (dentro `Pulse`): quante per segno.
public struct ReceivedReactions: Codable, Hashable, Sendable {
    public var trackKey: String
    public var counts: [SongReaction: Int]
    public var total: Int

    public init(trackKey: String, counts: [SongReaction: Int] = [:], total: Int = 0) {
        self.trackKey = trackKey; self.counts = counts; self.total = total
    }

    enum CodingKeys: String, CodingKey {
        case counts, total
        case trackKey = "track_key"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackKey = try c.decode(String.self, forKey: .trackKey)
        let raw = try c.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
        counts = Dictionary(uniqueKeysWithValues: raw.compactMap { $0.value > 0 ? (SongReaction(rawValue: $0.key), $0.value) : nil })
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? counts.values.reduce(0, +)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(trackKey, forKey: .trackKey)
        try c.encode(Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) }), forKey: .counts)
        try c.encode(total, forKey: .total)
    }

    /// I segni con almeno una reazione, i più dati prima (a pari merito nell'ordine in cui si propongono).
    public var ranked: [(reaction: SongReaction, count: Int)] {
        let order = SongReaction.all
        return counts
            .map { (reaction: $0.key, count: $0.value) }
            .sorted {
                if $0.count != $1.count { return $0.count > $1.count }
                return (order.firstIndex(of: $0.reaction) ?? order.count) < (order.firstIndex(of: $1.reaction) ?? order.count)
            }
    }
}

struct ReactionAnswer: Decodable, Sendable {
    var emoji: SongReaction
}

// MARK: - Registro delle playlist

public struct PlaylistActivityKind: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let add = PlaylistActivityKind(rawValue: "add")
    public static let remove = PlaylistActivityKind(rawValue: "remove")
    public static let move = PlaylistActivityKind(rawValue: "move")
    /// Un collaboratore è stato aggiunto: `target` è chi.
    public static let join = PlaylistActivityKind(rawValue: "join")
    /// Un collaboratore è stato tolto o è uscito: `target` è chi, `user` chi l'ha fatto.
    public static let leave = PlaylistActivityKind(rawValue: "leave")
}

/// Un brano nominato in una riga del registro: abbastanza per scrivere «Ben added “Title”».
public struct ActivityTrack: Codable, Hashable, Sendable {
    public var key: String
    public var title: String
    public var artist: String

    public init(key: String, title: String, artist: String = "") {
        self.key = key; self.title = title; self.artist = artist
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
    }

    enum CodingKeys: String, CodingKey { case key, title, artist }
}

/// Una riga del registro di una playlist a più mani (`GET /v1/playlists/:id/activity`), dalla più recente.
public struct PlaylistActivity: Codable, Hashable, Sendable, Identifiable {
    /// Cresce di uno a ogni riga di quella playlist.
    public var id: Int
    public var kind: PlaylistActivityKind
    /// Chi l'ha fatto; nullo se quell'account non c'è più.
    public var user: CompactUser?
    /// Per `join` e `leave`: chi è entrato o uscito.
    public var target: CompactUser?
    /// Quanti brani (per `add`, `remove` e `move`; più azioni uguali di fila stanno in una riga).
    public var count: Int
    /// Fino a tre brani, i primi della riga.
    public var tracks: [ActivityTrack]
    public var createdAt: ServerTime
    /// Quando è successa l'ultima azione della riga.
    public var updatedAt: ServerTime

    enum CodingKeys: String, CodingKey {
        case id, kind, user, target, count, tracks
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        kind = try c.decode(PlaylistActivityKind.self, forKey: .kind)
        user = try c.decodeIfPresent(CompactUser.self, forKey: .user)
        target = try c.decodeIfPresent(CompactUser.self, forKey: .target)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        tracks = try c.decodeIfPresent([ActivityTrack].self, forKey: .tracks) ?? []
        createdAt = try c.decode(ServerTime.self, forKey: .createdAt)
        updatedAt = try c.decode(ServerTime.self, forKey: .updatedAt)
    }
}
