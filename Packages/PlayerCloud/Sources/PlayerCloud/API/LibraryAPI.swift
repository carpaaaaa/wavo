import Foundation
import PlayerModels

// Libreria: brani piaciuti, album salvati, artisti seguiti.

extension APIClient {
    private struct ImportBody: Encodable, Sendable {
        var tracks: [Track]?
        var albums: [AlbumSnapshot]?
        var artists: [ArtistSnapshot]?
    }

    /// Quante istantanee accetta in tutto una chiamata a `importLibrary`.
    public static let libraryImportLimit = 500

    /// `GET /v1/library`: una pagina della libreria, in ordine di modifica. Senza `since` c'è tutto quello che c'è;
    /// con `since` quello che è cambiato dopo, comprese le cose tolte (`removed`).
    public func library(kind: LibraryKind? = nil, since: ServerTime? = nil, cursor: String? = nil, limit: Int? = nil) async throws -> Page<LibraryEntry> {
        try await json("GET", ["library"], query: queryItems([
            "kind": kind?.rawValue, "since": since.map { String($0.milliseconds) }, "cursor": cursor, "limit": limit.map(String.init),
        ]))
    }

    /// Tutte le pagine di quello che è cambiato da `since` (o tutta la libreria, se manca), e il prossimo `since`.
    public func libraryChanges(kind: LibraryKind? = nil, since: ServerTime? = nil) async throws -> LibraryChanges {
        let entries = try await Pagination.collect { cursor in
            try await self.library(kind: kind, since: since, cursor: cursor, limit: 1000)
        }
        return LibraryChanges(entries: entries, since: entries.last?.updatedAt ?? since)
    }

    /// `PUT /v1/library/:kind/:key`: mette (o aggiorna) una cosa in libreria. La chiave dell'istantanea deve essere
    /// quella dell'indirizzo.
    @discardableResult
    public func putLibrary<S: Encodable & Sendable>(kind: LibraryKind, key: String, snapshot: S) async throws -> LibraryEntry {
        try await json("PUT", ["library", kind.rawValue, key], body: snapshot)
    }

    /// Un brano fra i preferiti.
    @discardableResult
    public func saveToLibrary(_ track: Track) async throws -> LibraryEntry {
        try await putLibrary(kind: .track, key: track.key, snapshot: Snapshot.fitting(track))
    }

    /// Un album salvato.
    @discardableResult
    public func saveToLibrary(_ album: AlbumSnapshot) async throws -> LibraryEntry {
        try await putLibrary(kind: .album, key: album.key, snapshot: album)
    }

    /// Un artista seguito.
    @discardableResult
    public func saveToLibrary(_ artist: ArtistSnapshot) async throws -> LibraryEntry {
        try await putLibrary(kind: .artist, key: artist.key, snapshot: artist)
    }

    /// `DELETE /v1/library/:kind/:key`.
    public func removeFromLibrary(kind: LibraryKind, key: String) async throws {
        try await send("DELETE", ["library", kind.rawValue, key])
    }

    /// `POST /v1/library/import`: fino a 500 istantanee in tutto, nell'ordine dato (l'ultima è la più recente).
    /// Quello che c'è già resta com'è. Restituisce quante sono nuove davvero.
    @discardableResult
    public func importLibrary(tracks: [Track] = [], albums: [AlbumSnapshot] = [], artists: [ArtistSnapshot] = []) async throws -> Int {
        let body = ImportBody(tracks: tracks.isEmpty ? nil : tracks.map(Snapshot.fitting), albums: albums.isEmpty ? nil : albums,
                              artists: artists.isEmpty ? nil : artists)
        return try await json("POST", ["library", "import"], body: body, as: ImportResult.self).added
    }

    /// Una libreria grande, a pezzi da 500 per non passare il limite di una chiamata. Restituisce quante sono nuove.
    @discardableResult
    public func importLibrary(allTracks tracks: [Track]) async throws -> Int {
        var added = 0
        var start = 0
        while start < tracks.count {
            let end = min(start + Self.libraryImportLimit, tracks.count)
            added += try await importLibrary(tracks: Array(tracks[start..<end]))
            start = end
        }
        return added
    }
}
