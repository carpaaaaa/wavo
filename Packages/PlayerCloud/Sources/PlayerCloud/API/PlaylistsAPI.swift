import Foundation
import PlayerModels

// Playlist: elenchi ordinati di brani, privati, col link o pubblici, anche a più mani.

extension APIClient {
    private struct CreateBody: Encodable, Sendable {
        var name: String
        var description: String?
        var visibility: PlaylistVisibility?
        var collaborative: Bool?
        var accent: String?
    }

    private struct AddItemsBody: Encodable, Sendable {
        var tracks: [Track]
        var position: PlaylistPosition

        enum CodingKeys: String, CodingKey {
            case tracks
            case afterItem = "after_item"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(tracks, forKey: .tracks)
            // Assente: in fondo. `null`: in cima. Un id: dopo quel brano.
            switch position {
            case .end: break
            case .start: try c.encodeNil(forKey: .afterItem)
            case .after(let id): try c.encode(id, forKey: .afterItem)
            }
        }
    }

    private struct RemoveItemsBody: Encodable, Sendable {
        var item_ids: [String]
    }

    private struct MoveBody: Encodable, Sendable {
        var itemID: String
        var after: String?

        enum CodingKeys: String, CodingKey {
            case itemID = "item_id"
            case afterItem = "after_item"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(itemID, forKey: .itemID)
            if let after { try c.encode(after, forKey: .afterItem) } else { try c.encodeNil(forKey: .afterItem) }
        }
    }

    private struct CopyBody: Encodable, Sendable {
        var name: String?
    }

    /// Quanti brani accetta una chiamata a `addPlaylistItems`.
    public static let playlistItemsLimit = 500

    /// `GET /v1/playlists`: le mie, quelle a cui collaboro e quelle che seguo, dalla più aggiornata. A pagine.
    public func playlists(cursor: String? = nil, limit: Int? = nil) async throws -> Page<Playlist> {
        try await json("GET", ["playlists"], query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// `GET /v1/playlists/search?q=`: le playlist pubbliche per pezzo del nome o della descrizione, le più seguite prima,
    /// a pagine (20 di base, al massimo 50). Con meno di 2 caratteri l'elenco è vuoto, quindi si può chiamare a ogni tasto.
    /// Ogni voce ha `role` (per sapere se mostrare «segui») e `artwork` per quelle senza copertina.
    public func searchPlaylists(_ text: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<Playlist> {
        try await json("GET", ["playlists", "search"], query: queryItems(["q": text, "cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// `GET /v1/playlists/popular`: le playlist pubbliche più seguite degli altri, con almeno un brano. A pagine.
    public func popularPlaylists(cursor: String? = nil, limit: Int? = nil) async throws -> Page<Playlist> {
        try await json("GET", ["playlists", "popular"], query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// `POST /v1/playlists`.
    public func createPlaylist(name: String, description: String? = nil, visibility: PlaylistVisibility? = nil,
                               collaborative: Bool? = nil, accent: String? = nil) async throws -> Playlist {
        try await json("POST", ["playlists"],
                       body: CreateBody(name: name, description: description, visibility: visibility, collaborative: collaborative, accent: accent),
                       as: PlaylistEnvelope.self).playlist
    }

    /// `GET /v1/playlists/:id`: la playlist e una pagina dei suoi brani (500 di base). `.notFound` per chi non può vederla.
    public func playlist(id: String, cursor: String? = nil, limit: Int? = nil) async throws -> PlaylistPage {
        try await json("GET", ["playlists", id], query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// La playlist con tutti i suoi brani, pagina dopo pagina.
    public func fullPlaylist(id: String) async throws -> PlaylistPage {
        var page = try await playlist(id: id, limit: 1000)
        while let cursor = page.nextCursor {
            try Task.checkCancellation()
            let next = try await playlist(id: id, cursor: cursor, limit: 1000)
            page.items.append(contentsOf: next.items)
            page.nextCursor = next.nextCursor == cursor ? nil : next.nextCursor
        }
        return page
    }

    /// `PATCH /v1/playlists/:id`: solo chi la possiede.
    @discardableResult
    public func updatePlaylist(id: String, _ patch: PlaylistPatch) async throws -> Playlist {
        try await json("PATCH", ["playlists", id], body: patch, as: PlaylistEnvelope.self).playlist
    }

    /// `DELETE /v1/playlists/:id`.
    public func deletePlaylist(id: String) async throws {
        try await send("DELETE", ["playlists", id])
    }

    /// `PUT /v1/playlists/:id/cover`: un'immagine di al massimo 4 MB.
    @discardableResult
    public func uploadPlaylistCover(id: String, data: Data, contentType: String) async throws -> MediaImage {
        let (body, response) = try await perform("PUT", ["playlists", id, "cover"], body: .raw(data, contentType: contentType))
        let images = try Self.decode([String: MediaImage].self, from: body, status: response.statusCode)
        guard let image = images["cover"] else { throw APIError.invalidResponse(status: response.statusCode, reason: "missing cover") }
        return image
    }

    /// `DELETE /v1/playlists/:id/cover`.
    public func deletePlaylistCover(id: String) async throws {
        try await send("DELETE", ["playlists", id, "cover"])
    }

    /// `POST /v1/playlists/:id/items`: aggiunge fino a 500 brani in fondo, in cima o dopo un brano.
    @discardableResult
    public func addPlaylistItems(id: String, tracks: [Track], at position: PlaylistPosition = .end) async throws -> [PlaylistItem] {
        try await json("POST", ["playlists", id, "items"], body: AddItemsBody(tracks: tracks.map(Snapshot.fitting), position: position),
                       as: PlaylistItemsEnvelope.self).items
    }

    /// Tanti brani in fondo, a pezzi da 500 per non passare il limite di una chiamata.
    @discardableResult
    public func addPlaylistItems(id: String, allTracks tracks: [Track]) async throws -> [PlaylistItem] {
        var added: [PlaylistItem] = []
        var start = 0
        while start < tracks.count {
            let end = min(start + Self.playlistItemsLimit, tracks.count)
            added += try await addPlaylistItems(id: id, tracks: Array(tracks[start..<end]))
            start = end
        }
        return added
    }

    /// `DELETE /v1/playlists/:id/items`.
    public func removePlaylistItems(id: String, itemIDs: [String]) async throws {
        try await send("DELETE", ["playlists", id, "items"], body: RemoveItemsBody(item_ids: itemIDs))
    }

    /// `POST /v1/playlists/:id/items/move`: sposta un brano dopo un altro, o in cima se `after` manca.
    public func movePlaylistItem(id: String, itemID: String, after: String? = nil) async throws {
        try await send("POST", ["playlists", id, "items", "move"], body: MoveBody(itemID: itemID, after: after))
    }

    /// `PUT /v1/playlists/:id/collaborators/:user_id`: solo fra gli amici di chi la possiede (`not_friends`).
    public func addPlaylistCollaborator(id: String, userID: String) async throws {
        try await send("PUT", ["playlists", id, "collaborators", userID])
    }

    /// `DELETE /v1/playlists/:id/collaborators/:user_id`: chi la possiede toglie chi vuole; un collaboratore solo se stesso.
    public func removePlaylistCollaborator(id: String, userID: String) async throws {
        try await send("DELETE", ["playlists", id, "collaborators", userID])
    }

    /// `PUT /v1/playlists/:id/follow`: solo le playlist pubbliche degli altri (`not_public`, `own_playlist`).
    public func followPlaylist(id: String) async throws {
        try await send("PUT", ["playlists", id, "follow"])
    }

    /// `DELETE /v1/playlists/:id/follow`.
    public func unfollowPlaylist(id: String) async throws {
        try await send("DELETE", ["playlists", id, "follow"])
    }

    /// `POST /v1/playlists/:id/copy`: una copia privata, mia, di una playlist che posso vedere.
    public func copyPlaylist(id: String, name: String? = nil) async throws -> Playlist {
        try await json("POST", ["playlists", id, "copy"], body: CopyBody(name: name), as: PlaylistEnvelope.self).playlist
    }
}
