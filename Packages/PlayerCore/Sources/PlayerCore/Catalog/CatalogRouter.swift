import Foundation
import PlayerModels

/// Due cataloghi in fila: si chiede al primo e, se non riesce, al secondo.
///
/// Per le domande che partono da un identificativo conta di chi è: `dz:…` lo conosce solo il primo catalogo, `it:…`
/// solo il secondo, e chiederlo all'altro non servirebbe. Senza prefisso si prova il primo e poi il secondo.
public struct CatalogRouter: CatalogProvider {
    public let primary: any CatalogProvider
    public let secondary: (any CatalogProvider)?

    public var id: String { primary.id }
    public var idPrefix: String { primary.idPrefix }

    public init(primary: any CatalogProvider, secondary: (any CatalogProvider)? = nil) {
        self.primary = primary; self.secondary = secondary
    }

    /// I cataloghi a cui chiedere, nell'ordine giusto per quell'identificativo.
    private func owners(of id: String?) -> [any CatalogProvider] {
        let all = [primary] + (secondary.map { [$0] } ?? [])
        guard let id, let colon = id.firstIndex(of: ":") else { return all }
        let prefix = String(id[..<colon])
        let owners = all.filter { $0.idPrefix == prefix }
        return owners.isEmpty ? all : owners
    }

    /// Prova i cataloghi uno dopo l'altro; se falliscono tutti torna l'errore del primo, che è quello che conta.
    private func attempt<T: Sendable>(_ providers: [any CatalogProvider], _ work: (any CatalogProvider) async throws -> T) async throws -> T {
        var first: (any Error)?
        for provider in providers {
            do { return try await work(provider) } catch {
                if error is CancellationError { throw error }
                if first == nil { first = error }
            }
        }
        throw first ?? CatalogError.notFound
    }

    public func search(_ query: String, limit: Int) async throws -> SearchResults {
        try await attempt(owners(of: nil)) { try await $0.search(query, limit: limit) }
    }

    public func searchTracks(_ query: String, limit: Int) async throws -> [Track] {
        try await attempt(owners(of: nil)) { try await $0.searchTracks(query, limit: limit) }
    }

    public func album(id: String) async throws -> Album {
        try await attempt(owners(of: id)) { try await $0.album(id: id) }
    }

    public func artist(id: String) async throws -> Artist {
        try await attempt(owners(of: id)) { try await $0.artist(id: id) }
    }

    public func artistTopTracks(id: String, limit: Int) async throws -> [Track] {
        try await attempt(owners(of: id)) { try await $0.artistTopTracks(id: id, limit: limit) }
    }

    public func artistAlbums(id: String) async throws -> [Album] {
        try await attempt(owners(of: id)) { try await $0.artistAlbums(id: id) }
    }

    public func track(isrc: String) async throws -> Track? {
        try await attempt(owners(of: nil)) { try await $0.track(isrc: isrc) }
    }

    public func charts() async throws -> Charts {
        try await attempt(owners(of: nil)) { try await $0.charts() }
    }

    public func relatedArtists(id: String) async throws -> [Artist] {
        try await attempt(owners(of: id)) { try await $0.relatedArtists(id: id) }
    }

    // Questi hanno una risposta di serie nel protocollo: senza un inoltro scritto qui, il router risponderebbe quella
    // e non chiederebbe mai al catalogo vero.
    public func genres() async throws -> [Genre] {
        try await attempt(owners(of: nil)) { try await $0.genres() }
    }

    public func genreCharts(id: Int, limit: Int) async throws -> Charts {
        try await attempt(owners(of: nil)) { try await $0.genreCharts(id: id, limit: limit) }
    }

    public func genres(ofAlbum id: String) async throws -> [Genre] {
        try await attempt(owners(of: id)) { try await $0.genres(ofAlbum: id) }
    }

    public func artistRadio(id: String, limit: Int) async throws -> [Track] {
        try await attempt(owners(of: id)) { try await $0.artistRadio(id: id, limit: limit) }
    }

    /// Le stazioni hanno i numeri del catalogo da cui vengono (oggi quello con prefisso `dz`).
    public func stationTracks(id: Int, limit: Int) async throws -> [Track] {
        try await attempt(owners(of: "dz:\(id)")) { try await $0.stationTracks(id: id, limit: limit) }
    }

    /// Il brano riletto da chi lo conosce: prima il catalogo di cui porta il riferimento, poi gli altri.
    public func refresh(_ track: Track) async throws -> Track? {
        let all = owners(of: nil)
        let known = all.filter { track.refs[$0.id] != nil }
        let rest = all.filter { track.refs[$0.id] == nil }
        var first: (any Error)?
        for provider in known + rest {
            do {
                if let fresh = try await provider.refresh(track) { return fresh }
            } catch {
                if error is CancellationError { throw error }
                if first == nil { first = error }
            }
        }
        if let first { throw first }
        return nil
    }
}
