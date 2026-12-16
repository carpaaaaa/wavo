import Foundation
import PlayerModels

/// Quello che torna da una ricerca: brani, album, artisti.
public struct SearchResults: Sendable, Equatable {
    public var tracks: [Track]
    public var albums: [Album]
    public var artists: [Artist]

    public init(tracks: [Track] = [], albums: [Album] = [], artists: [Artist] = []) {
        self.tracks = tracks; self.albums = albums; self.artists = artists
    }

    public var isEmpty: Bool { tracks.isEmpty && albums.isEmpty && artists.isEmpty }
}

/// Le classifiche del momento.
public struct Charts: Sendable, Equatable {
    public var tracks: [Track]
    public var albums: [Album]
    public var artists: [Artist]

    public init(tracks: [Track] = [], albums: [Album] = [], artists: [Artist] = []) {
        self.tracks = tracks; self.albums = albums; self.artists = artists
    }
}

/// Un genere musicale del catalogo (Pop, Rock, Jazz…).
public struct Genre: Sendable, Equatable, Hashable, Identifiable, Codable {
    public var id: Int
    public var name: String

    public init(id: Int, name: String) {
        self.id = id; self.name = name
    }
}

public enum CatalogError: Error, Sendable, Equatable {
    /// Il catalogo non conosce quell'identificativo.
    case notFound
    /// Il catalogo non sa fare quella domanda (le classifiche, per esempio).
    case unsupported
    /// Troppe richieste: il catalogo chiede di rallentare.
    case quota
    /// Un errore detto dal catalogo, col suo codice.
    case provider(code: Int, message: String)
    /// Una risposta che non si è riusciti a leggere.
    case badResponse
}

/// Un catalogo: solo dati (titoli, copertine, anteprime), niente audio intero. Solo API pubbliche, senza chiavi.
///
/// Gli identificativi di album e artisti portano il prefisso del catalogo (`dz:302127`, `it:617154241`), così chi li
/// riceve sa a chi chiederli di nuovo; ogni catalogo accetta i suoi anche senza prefisso.
public protocol CatalogProvider: Sendable {
    /// Il nome del catalogo, uguale alla chiave che mette in `Track.refs`.
    var id: String { get }
    /// Il prefisso dei suoi identificativi.
    var idPrefix: String { get }

    func search(_ query: String, limit: Int) async throws -> SearchResults
    /// Solo i brani: costa una richiesta invece di tre.
    func searchTracks(_ query: String, limit: Int) async throws -> [Track]
    /// L'album coi suoi brani.
    func album(id: String) async throws -> Album
    func artist(id: String) async throws -> Artist
    func artistTopTracks(id: String, limit: Int) async throws -> [Track]
    func artistAlbums(id: String) async throws -> [Album]
    /// Il brano con quel codice ISRC; `nil` se il catalogo non lo ha (o non conosce i codici).
    func track(isrc: String) async throws -> Track?
    func charts() async throws -> Charts
    /// Gli artisti vicini; vuoto dove il catalogo non lo sa.
    func relatedArtists(id: String) async throws -> [Artist]
    /// Lo stesso brano riletto dal catalogo: codice ISRC e anteprima fresca (le anteprime scadono). `nil` se il
    /// catalogo non lo riconosce.
    func refresh(_ track: Track) async throws -> Track?
    /// I generi del catalogo, senza «tutti».
    func genres() async throws -> [Genre]
    /// Le classifiche di un genere: brani, album e artisti più ascoltati adesso.
    func genreCharts(id: Int, limit: Int) async throws -> Charts
    /// I generi di un album (di solito uno solo). Vuoto dove il catalogo non lo sa.
    func genres(ofAlbum id: String) async throws -> [Genre]
    /// La «radio» di un artista: brani suoi e di artisti vicini, già mescolati. Vuoto dove il catalogo non la ha.
    func artistRadio(id: String, limit: Int) async throws -> [Track]
    /// I brani di una stazione del catalogo (una radio a tema, un mood): a ogni domanda una scelta diversa.
    func stationTracks(id: Int, limit: Int) async throws -> [Track]
}

extension CatalogProvider {
    public func search(_ query: String) async throws -> SearchResults { try await search(query, limit: 25) }
    public func searchTracks(_ query: String, limit: Int) async throws -> [Track] { try await search(query, limit: limit).tracks }
    public func artistTopTracks(id: String) async throws -> [Track] { try await artistTopTracks(id: id, limit: 10) }
    public func track(isrc: String) async throws -> Track? { nil }
    public func charts() async throws -> Charts { throw CatalogError.unsupported }
    public func relatedArtists(id: String) async throws -> [Artist] { [] }
    public func refresh(_ track: Track) async throws -> Track? { nil }
    public func genres() async throws -> [Genre] { [] }
    public func genreCharts(id: Int, limit: Int) async throws -> Charts { throw CatalogError.unsupported }
    public func genres(ofAlbum id: String) async throws -> [Genre] { [] }
    public func artistRadio(id: String, limit: Int) async throws -> [Track] { [] }
    public func stationTracks(id: Int, limit: Int) async throws -> [Track] { [] }

    /// Completa un brano che non ha il codice ISRC (le ricerche non sempre lo danno): se il catalogo lo riconosce
    /// torna quello riletto, se no quello di prima.
    public func enrich(_ track: Track) async throws -> Track {
        if let isrc = track.isrc, isrc.count >= 12 { return track }
        return try await refresh(track) ?? track
    }

    /// L'identificativo senza il prefisso del catalogo.
    func bare(_ id: String) -> String {
        id.hasPrefix(idPrefix + ":") ? String(id.dropFirst(idPrefix.count + 1)) : id
    }

    func prefixed(_ id: String) -> String { "\(idPrefix):\(id)" }
}
