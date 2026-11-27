import Foundation
import PlayerCore
import PlayerModels

// I servizi veri, uno alla volta, man mano che i pezzi dietro sono pronti.

/// Il catalogo vero: ricerca, album e artisti dalle API pubbliche dei cataloghi (solo dati, niente audio).
@MainActor
final class CatalogoVero: ServizioCatalogo {
    private let catalogo: any CatalogProvider
    /// Le persone si cercano sul server dell'app, non nel catalogo.
    var cercaPersone: (@MainActor (String) async -> [Persona])?

    init(_ catalogo: any CatalogProvider) { self.catalogo = catalogo }

    func cerca(_ testo: String) async throws -> RisultatiRicerca {
        let pulito = testo.trimmingCharacters(in: .whitespaces)
        guard !pulito.isEmpty else { return RisultatiRicerca() }
        // «@nome» cerca solo persone
        if pulito.hasPrefix("@") {
            return RisultatiRicerca(persone: await cercaPersone?(String(pulito.dropFirst())) ?? [])
        }
        async let musica = catalogo.search(pulito, limit: 20)
        async let persone = cercaPersone?(pulito) ?? []
        let trovati = try await musica
        return RisultatiRicerca(brani: trovati.tracks, album: trovati.albums, artisti: trovati.artists, persone: await persone)
    }

    func album(_ id: String) async throws -> Raccolta {
        let album = try await catalogo.album(id: id)
        return Raccolta(id: album.id, tipo: .album, titolo: album.title, sottotitolo: album.artistLine, copertina: album.artwork,
                        visibilita: .pubblica, artistaID: album.artists.first?.id,
                        voci: (album.tracks ?? []).map { VoceRaccolta(id: $0.key, brano: $0) })
    }

    func artista(_ id: String) async throws -> PaginaArtista {
        async let artista = catalogo.artist(id: id)
        async let brani = catalogo.artistTopTracks(id: id, limit: 10)
        async let dischi = catalogo.artistAlbums(id: id)
        async let vicini = catalogo.relatedArtists(id: id)
        return PaginaArtista(artista: try await artista, brani: (try? await brani) ?? [], album: (try? await dischi) ?? [],
                             simili: (try? await vicini) ?? [])
    }
}
