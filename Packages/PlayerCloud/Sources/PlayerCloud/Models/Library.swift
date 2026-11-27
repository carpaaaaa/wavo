import Foundation
import PlayerModels

/// Cosa c'è nella libreria: brani piaciuti, album salvati, artisti seguiti.
public struct LibraryKind: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let track = LibraryKind(rawValue: "track")
    public static let album = LibraryKind(rawValue: "album")
    public static let artist = LibraryKind(rawValue: "artist")
}

/// Una voce della libreria. Con `since` arrivano anche le cose tolte: `removed` è vero e l'istantanea manca.
public struct LibraryEntry: Codable, Hashable, Sendable, Identifiable {
    public var kind: LibraryKind
    public var key: String
    /// L'istantanea com'è stata mandata. Per leggerla col suo tipo: `track`, `album`, `artist`.
    public var snapshot: JSONValue?
    public var removed: Bool
    public var addedAt: ServerTime?
    /// L'ultimo `updatedAt` ricevuto è il prossimo `since`.
    public var updatedAt: ServerTime

    public var id: String { "\(kind.rawValue)\n\(key)" }

    enum CodingKeys: String, CodingKey {
        case kind, key, snapshot, removed
        case addedAt = "added_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(LibraryKind.self, forKey: .kind)
        key = try c.decode(String.self, forKey: .key)
        snapshot = try c.decodeIfPresent(JSONValue.self, forKey: .snapshot)
        removed = try c.decodeIfPresent(Bool.self, forKey: .removed) ?? false
        addedAt = try c.decodeIfPresent(ServerTime.self, forKey: .addedAt)
        updatedAt = try c.decode(ServerTime.self, forKey: .updatedAt)
    }

    public var track: Track? {
        guard kind == .track, let snapshot else { return nil }
        return try? snapshot.decoded(as: TolerantTrack.self).value
    }

    public var album: AlbumSnapshot? {
        guard kind == .album, let snapshot else { return nil }
        return try? snapshot.decoded(as: AlbumSnapshot.self)
    }

    public var artist: ArtistSnapshot? {
        guard kind == .artist, let snapshot else { return nil }
        return try? snapshot.decoded(as: ArtistSnapshot.self)
    }
}

struct ImportResult: Decodable, Sendable {
    var added: Int
}

/// Tutto quello che è cambiato nella libreria da un certo momento, e da dove ripartire la volta dopo.
public struct LibraryChanges: Sendable, Equatable {
    public var entries: [LibraryEntry]
    /// Il prossimo `since`: l'ultimo `updatedAt` ricevuto, o quello di partenza se non è cambiato niente.
    public var since: ServerTime?
}
