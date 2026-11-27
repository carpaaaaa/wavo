import Foundation
import PlayerCore
import PlayerImport
import PlayerModels

// Questo file non usa tipi dell'app: lo compila anche la prova fuori dall'app, così si prova proprio questo codice.

/// Il catalogo vero dell'app visto da chi importa: brani per codice ISRC e per titolo e artista, più album e artisti
/// da salvare. Per i brani di Deezer chiede il codice ISRC alle API pubbliche di Deezer, col lettore dell'importazione.
struct CatalogoImportazione: ImportCatalog {
    let catalogo: any CatalogProvider
    /// Lo stesso lettore che legge i link: un ritmo solo per tutte le richieste a Deezer.
    let deezer: DeezerReader

    // MARK: Brani (per il confronto)

    func track(isrc: String) async throws -> Track? {
        try await catalogo.track(isrc: isrc)
    }

    func search(title: String, artist: String, limit: Int) async throws -> [Track] {
        // una domanda semplice: dietro c'è anche un secondo catalogo, che non capirebbe la sintassi a campi di Deezer
        let domanda = artist.isEmpty ? title : "\(artist) \(title)"
        return try await catalogo.searchTracks(domanda, limit: limit)
    }

    func enrich(sourceService: String, sourceID: String) async throws -> ImportedTrack? {
        guard sourceService == ImportService.deezer else { return nil }
        return try await deezer.track(id: sourceID)
    }

    // MARK: Album e artisti (il confronto dei brani non li tocca)

    /// L'album del catalogo, solo se è proprio lui: titolo e artista uguali una volta ripuliti.
    func album(_ cercato: ImportedAlbum) async throws -> Album? {
        // un album di Deezer ha già l'identificativo del catalogo
        if cercato.sourceService == ImportService.deezer, let id = cercato.sourceID,
           let diretto = try? await catalogo.album(id: "dz:\(id)") {
            return diretto
        }
        let domanda = [cercato.artist, cercato.title].filter { !$0.isEmpty }.joined(separator: " ")
        guard !domanda.isEmpty else { return nil }
        let trovati = try await catalogo.search(domanda, limit: 10).albums
        let migliore = trovati.map { ($0, Self.punteggio(cercato, $0)) }.max { $0.1 < $1.1 }
        guard let migliore, migliore.1 >= 0.85 else { return nil }
        return migliore.0
    }

    /// L'artista del catalogo con lo stesso nome, una volta ripulito; a parità vale l'ordine del catalogo.
    func artista(_ cercato: ImportedArtist) async throws -> Artist? {
        if cercato.sourceService == ImportService.deezer, let id = cercato.sourceID,
           let diretto = try? await catalogo.artist(id: "dz:\(id)") {
            return diretto
        }
        let nome = Normalize.fold(cercato.name)
        guard !nome.isEmpty else { return nil }
        let trovati = try await catalogo.search(cercato.name, limit: 10).artists
        return trovati.first { Normalize.fold($0.name) == nome }
    }

    /// Quanto un album del catalogo somiglia a quello importato, da 0 a 1. Edizioni «Deluxe» o «Remastered» contano
    /// come lo stesso disco; un disco dal vivo no.
    static func punteggio(_ cercato: ImportedAlbum, _ album: Album) -> Double {
        let titolo = somiglianza(Normalize.tokens(Normalize.cleanTitle(cercato.title)), Normalize.tokens(Normalize.cleanTitle(album.title)))
        var artista = 1.0
        if !cercato.artist.isEmpty {
            artista = max(somiglianza(Normalize.tokens(cercato.artist), Normalize.tokens(album.artistLine)),
                          somiglianza(Normalize.tokens(Normalize.firstArtist(cercato.artist)), Normalize.tokens(album.artists.first?.name ?? "")))
        }
        var totale = titolo * 0.6 + artista * 0.4
        if Normalize.versionFlags(cercato.title) != Normalize.versionFlags(album.title) { totale *= 0.6 }
        if titolo < 0.5 || artista < 0.5 { totale = min(totale, 0.5) }
        return totale
    }

    /// Parole in comune sul totale delle parole diverse; uguali anche se scritte attaccate («blink182»).
    static func somiglianza(_ a: [String], _ b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b || a.joined() == b.joined() { return 1 }
        var resto = b
        var comuni = 0
        for parola in a {
            if let posto = resto.firstIndex(of: parola) { resto.remove(at: posto); comuni += 1 }
        }
        return Double(comuni) / Double(a.count + b.count - comuni)
    }
}
