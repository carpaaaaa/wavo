import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Dal link incollato alla raccolta: riconosce il servizio e sceglie la strada pulita che c'è.
/// Dove non ce n'è nessuna lo dice, e indica il file.
public struct LinkImporter: Sendable {
    private let http: any HTTPClient
    private let identity: ClientIdentity
    /// Un lettore solo per tutti i link, così il ritmo delle richieste è uno solo. L'app lo può usare anche
    /// per chiedere il codice ISRC di un brano (`track(id:)`).
    public let deezer: DeezerReader
    /// Se la persona ha collegato la propria app, le playlist di Spotify si leggono intere da lì.
    private let spotify: SpotifyWebAPI?

    public init(http: any HTTPClient = URLSessionHTTPClient(), identity: ClientIdentity, clock: ImportClock = .system, spotify: SpotifyWebAPI? = nil) {
        self.http = http; self.identity = identity; self.spotify = spotify
        deezer = DeezerReader(http: http, identity: identity, clock: clock)
    }

    /// Legge un link scritto o incollato, seguendo anche quelli accorciati.
    public func read(_ text: String) async throws -> ImportBundle {
        try await read(try await LinkParser.resolve(text, http: http, identity: identity))
    }

    public func read(_ link: ParsedLink) async throws -> ImportBundle {
        if case .fileOnly(let suggestion) = link.support {
            throw ImportError.noHonestReader(service: link.service, suggestion: suggestion)
        }
        switch link.service {
        case .deezer: return try await deezerBundle(link)
        case .spotify: return try await spotifyBundle(link)
        case .appleMusic: return try await AppleMusicPageReader(http: http, identity: identity).read(link)
        case .youtube, .tidal, .soundcloud, .amazon: throw ImportError.unsupportedLinkKind(service: link.service, kind: link.kind)
        }
    }

    private func deezerBundle(_ link: ParsedLink) async throws -> ImportBundle {
        let collection: ImportedCollection
        switch link.kind {
        case .playlist: collection = try await deezer.playlist(id: link.id)
        case .album: collection = try await deezer.album(id: link.id)
        case .artist: collection = try await deezer.artist(id: link.id)
        case .user: return try await deezer.user(id: link.id)
        case .track:
            let track = try await deezer.track(id: link.id)
            collection = ImportedCollection(name: track.title, kind: .playlist, items: [track], origin: ImportOrigin.deezerAPI, sourceURL: link.canonicalURL)
        }
        var bundle = ImportBundle(collections: [collection])
        if collection.completeness == .partial {
            bundle.warnings.append("\(collection.name): only \(collection.items.count) of \(collection.declaredCount ?? 0) tracks could be read.")
        }
        return bundle
    }

    private func spotifyBundle(_ link: ParsedLink) async throws -> ImportBundle {
        switch link.kind {
        case .playlist:
            // l'account collegato legge intere solo le playlist della persona: per le altre resta la pagina pubblica
            if let spotify {
                do {
                    let bundle = try await spotify.playlist(id: link.id)
                    if bundle.trackCount > 0 { return bundle }
                } catch ImportError.unauthorized {
                    throw ImportError.unauthorized
                } catch is CancellationError {
                    throw CancellationError()
                } catch {}
            }
            return try await SpotifyPageReader(http: http, identity: identity).playlist(id: link.id)
        case .album:
            return try await SpotifyPageReader(http: http, identity: identity).album(id: link.id)
        case .artist, .track, .user:
            throw ImportError.unsupportedLinkKind(service: .spotify, kind: link.kind)
        }
    }
}
