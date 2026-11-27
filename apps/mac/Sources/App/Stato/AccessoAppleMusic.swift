import Foundation
import MusicKit
import PlayerImport

/// La libreria di Apple Music sul Mac, col permesso di sistema: niente password, niente pagine. Il Mac chiede una
/// volta se Wavo può vedere la libreria; poi si leggono le playlist (anche «Favorite Songs») e i loro brani.
///
/// Serve MusicKit acceso per l'identificativo dell'app nel pannello sviluppatori Apple: senza, il sistema dà il
/// permesso ma le richieste falliscono, e lo si dice in chiaro.
actor LibreriaAppleMusic {
    struct Lista: Sendable, Hashable {
        var id: String
        var nome: String
        var quanti: Int
    }

    /// I brani già letti per la panoramica, per non rileggerli all'importazione.
    private var letti: [String: [ImportedTrack]] = [:]
    private var playlist: [String: Playlist] = [:]

    /// Chiede il permesso (se serve) e torna la libreria pronta.
    static func collega() async throws -> LibreriaAppleMusic {
        switch await MusicAuthorization.request() {
        case .authorized: return LibreriaAppleMusic()
        case .denied, .restricted:
            throw Avviso("Wavo can't see your Apple Music library. Allow it in System Settings, Privacy & Security, Media & Apple Music.")
        default:
            throw Avviso("Apple Music access wasn't granted.")
        }
    }

    static var collegata: Bool { MusicAuthorization.currentStatus == .authorized }

    /// Le playlist della libreria con il numero di brani.
    func panoramica() async throws -> [Lista] {
        var richiesta = MusicLibraryRequest<Playlist>()
        richiesta.limit = 500
        let risposta: MusicLibraryResponse<Playlist>
        do {
            risposta = try await richiesta.response()
        } catch {
            throw Avviso("Your Apple Music library couldn't be read. \(Self.spiega(error))")
        }
        var liste: [Lista] = []
        for voce in risposta.items {
            let id = voce.id.rawValue
            let brani = try await brani(di: voce)
            playlist[id] = voce
            letti[id] = brani
            liste.append(Lista(id: id, nome: voce.name, quanti: brani.count))
        }
        return liste
    }

    /// Una playlist scelta, come raccolta da importare.
    func raccolta(_ lista: Lista) async throws -> ImportBundle {
        var brani = letti[lista.id]
        if brani == nil, let voce = playlist[lista.id] { brani = try await self.brani(di: voce) }
        let collezione = ImportedCollection(name: lista.nome, kind: .playlist, items: brani ?? [], origin: ImportOrigin.appleMusicLibrary,
                                            declaredCount: lista.quanti)
        return ImportBundle(collections: [collezione])
    }

    private func brani(di voce: Playlist) async throws -> [ImportedTrack] {
        let piena = try await voce.with([.tracks])
        guard var pagina = piena.tracks else { return [] }
        var tutti = Array(pagina)
        // le playlist lunghe arrivano a pezzi
        var giri = 0
        while pagina.hasNextBatch, giri < 200, let prossima = try await pagina.nextBatch() {
            tutti += prossima
            pagina = prossima
            giri += 1
        }
        return tutti.compactMap(Self.brano)
    }

    private static func brano(_ voce: MusicKit.Track) -> ImportedTrack? {
        let titolo = voce.title.trimmingCharacters(in: .whitespaces)
        guard !titolo.isEmpty else { return nil }
        var isrc: String?
        if case .song(let canzone) = voce { isrc = canzone.isrc }
        return ImportedTrack(title: titolo, artist: voce.artistName, album: voce.albumTitle,
                             durationMs: voce.duration.map { Int(($0 * 1000).rounded()) }, isrc: isrc,
                             sourceService: ImportService.itunes)
    }

    private static func spiega(_ error: Error) -> String {
        let testo = error.localizedDescription
        if testo.localizedCaseInsensitiveContains("developer token") || testo.localizedCaseInsensitiveContains("token") {
            return "MusicKit isn't turned on for this app yet."
        }
        return testo
    }
}
