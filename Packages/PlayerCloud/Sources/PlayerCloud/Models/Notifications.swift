import Foundation

/// Il tipo di una notifica. Uno nuovo, che questo client non conosce ancora, resta com'è scritto.
public struct NotificationKind: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let friendRequest = NotificationKind(rawValue: "friend_request")
    public static let friendAccepted = NotificationKind(rawValue: "friend_accepted")
    public static let jamInvite = NotificationKind(rawValue: "jam_invite")
    public static let playlistInvite = NotificationKind(rawValue: "playlist_invite")
    public static let badge = NotificationKind(rawValue: "badge")
    /// Una o più persone hanno cominciato a seguirmi (una notifica sola finché non si legge).
    public static let follow = NotificationKind(rawValue: "follow")
    /// Una o più persone hanno reagito al brano che ascoltavo (una per brano).
    public static let songReaction = NotificationKind(rawValue: "song_reaction")
}

/// I dettagli di una notifica, letti col loro tipo.
public enum NotificationPayload: Sendable, Hashable {
    case friendRequest(requestID: String)
    case friendAccepted
    case jamInvite(code: String)
    case playlistInvite(playlistID: String, name: String)
    case badge(id: BadgeID, season: String?, rank: Int?, tier: Int?)
    /// `count` persone seguono da quando è nata la notifica; l'ultima è `from`.
    case follow(count: Int)
    /// `count` persone hanno reagito a un brano, con questi segni; l'ultima è `from`.
    case songReaction(trackKey: String, title: String, artist: String, count: Int, reactions: [SongReaction: Int])
    /// Un amico (`from`) ha condiviso il suo Year in music: la scheda si legge dal suo profilo.
    case recapShared
    /// Un tipo che questo client non conosce, o dati che non hanno la forma attesa: restano in `data`.
    case unknown
}

public struct AppNotification: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: NotificationKind
    /// Chi l'ha fatta nascere; nullo per i badge.
    public var from: CompactUser?
    public var data: [String: JSONValue]
    public var createdAt: ServerTime
    public var read: Bool

    enum CodingKeys: String, CodingKey {
        case id, kind, from, data, read
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(NotificationKind.self, forKey: .kind)
        from = try c.decodeIfPresent(CompactUser.self, forKey: .from)
        data = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .data)) ?? [:]
        createdAt = try c.decode(ServerTime.self, forKey: .createdAt)
        read = try c.decodeIfPresent(Bool.self, forKey: .read) ?? false
    }

    public var payload: NotificationPayload {
        switch kind {
        case .friendRequest:
            guard let id = data["request_id"]?.stringValue else { return .unknown }
            return .friendRequest(requestID: id)
        case .friendAccepted:
            return .friendAccepted
        case .jamInvite:
            guard let code = data["code"]?.stringValue else { return .unknown }
            return .jamInvite(code: code)
        case .playlistInvite:
            guard let id = data["playlist_id"]?.stringValue else { return .unknown }
            return .playlistInvite(playlistID: id, name: data["name"]?.stringValue ?? "")
        case .badge:
            guard let id = data["badge_id"]?.stringValue else { return .unknown }
            return .badge(id: BadgeID(rawValue: id), season: data["season"]?.stringValue, rank: data["rank"]?.intValue, tier: data["tier"]?.intValue)
        case .follow:
            return .follow(count: max(1, data["count"]?.intValue ?? 1))
        case .songReaction:
            guard let key = data["track_key"]?.stringValue else { return .unknown }
            var tally: [SongReaction: Int] = [:]
            for (name, value) in data["emojis"]?.objectValue ?? [:] {
                if let n = value.intValue, n > 0 { tally[SongReaction(rawValue: name)] = n }
            }
            return .songReaction(trackKey: key, title: data["title"]?.stringValue ?? "", artist: data["artist"]?.stringValue ?? "",
                                 count: max(1, data["count"]?.intValue ?? 1), reactions: tally)
        case .recapShared:
            return .recapShared
        default:
            return .unknown
        }
    }
}

/// `GET /v1/notifications`: le più recenti per prime, e quante sono ancora da leggere.
public struct NotificationsPage: Decodable, Hashable, Sendable {
    public var items: [AppNotification]
    public var nextCursor: String?
    public var unread: Int

    enum CodingKeys: String, CodingKey {
        case items, unread
        case nextCursor = "next_cursor"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([AppNotification].self, forKey: .items) ?? []
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        unread = try c.decodeIfPresent(Int.self, forKey: .unread) ?? 0
    }
}
