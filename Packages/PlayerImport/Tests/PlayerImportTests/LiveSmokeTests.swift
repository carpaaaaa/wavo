import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport

/// Una prova vera contro gli indirizzi pubblici, per vedere se le forme sono ancora quelle che i lettori si aspettano.
/// Parte solo con `LIVE=1 swift test --filter LiveSmokeTests`: poche richieste, una dopo l'altra, con una pausa in mezzo.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LIVE"] == "1"))
struct LiveSmokeTests {
    let identity = ClientIdentity(name: "music-import-smoke-test", version: "0.1")
    let http = URLSessionHTTPClient()

    func pause() async throws {
        try await Task.sleep(nanoseconds: 1_500_000_000)
    }

    func describe(_ label: String, _ bundle: ImportBundle) {
        for collection in bundle.collections {
            let first = collection.items.first
            print("LIVE \(label): \"\(collection.name)\" kind=\(collection.kind.rawValue) tracks=\(collection.items.count) albums=\(collection.albums.count)"
                + " declared=\(collection.declaredCount.map(String.init) ?? "-") completeness=\(collection.completeness.rawValue)"
                + " withArtist=\(collection.items.filter { !$0.artist.isEmpty }.count) withDuration=\(collection.items.filter { $0.durationMs != nil }.count)"
                + " withISRC=\(collection.items.filter { $0.isrc != nil }.count) withSourceID=\(collection.items.filter { $0.sourceID != nil }.count)"
                + " first=\"\(first?.title ?? "-")\" by \"\(first?.artist ?? "-")\"")
        }
        for warning in bundle.warnings { print("LIVE \(label) warning: \(warning)") }
        if bundle.collections.isEmpty, bundle.warnings.isEmpty { print("LIVE \(label): nothing") }
    }

    @Test func indirizziPubblici() async throws {
        let importer = LinkImporter(http: http, identity: identity)

        // API pubbliche di Deezer: playlist, album, brano, e un errore scritto nella risposta
        let deezer = DeezerReader(http: http, identity: identity)
        let playlist = try await deezer.playlist(id: "908622995")
        describe("deezer playlist", ImportBundle(collections: [playlist]))
        #expect(!playlist.items.isEmpty && playlist.items.allSatisfy { !$0.title.isEmpty && !$0.artist.isEmpty && $0.sourceID != nil })
        #expect(playlist.completeness == .complete)
        try await pause()

        let album = try await deezer.album(id: "302127")
        describe("deezer album", ImportBundle(collections: [album]))
        #expect(album.albums.first?.title == "Discovery" && album.albums.first?.artist == "Daft Punk" && !album.items.isEmpty)
        try await pause()

        let track = try await deezer.track(id: "3135556")
        print("LIVE deezer track: \"\(track.title)\" by \"\(track.artist)\" isrc=\(track.isrc ?? "-") ms=\(track.durationMs ?? 0)")
        #expect(track.isrc == "GBDUW0000059")
        try await pause()

        await #expect(throws: ImportError.notFound) { _ = try await deezer.playlist(id: "1") }
        print("LIVE deezer missing playlist: error envelope read as notFound")
        try await pause()

        // pagina pubblica di Spotify: una playlist corta e una più lunga di cento brani
        let short = try await importer.read("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        describe("spotify page", short)
        #expect(short.collections.first?.items.isEmpty == false)
        #expect(short.collections.first?.items.allSatisfy { !$0.artist.isEmpty && $0.durationMs != nil && $0.sourceID != nil } == true)
        try await pause()

        let long = try await importer.read("https://open.spotify.com/playlist/37i9dQZF1DX4o1oenSJRJd")
        describe("spotify page, long playlist", long)
        #expect(long.collections.first?.completeness == .partial)
        try await pause()

        // pagina pubblica di Apple Music: una playlist e un album
        let apple = try await importer.read("https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb")
        describe("apple page", apple)
        #expect(apple.collections.first?.items.isEmpty == false)
        #expect(apple.collections.first?.items.allSatisfy { !$0.artist.isEmpty && $0.durationMs != nil } == true)
        try await pause()

        let appleAlbum = try await importer.read("https://music.apple.com/us/album/random-access-memories/617154241")
        describe("apple album page", appleAlbum)
        #expect(appleAlbum.collections.first?.albums.first?.artist == "Daft Punk")
    }
}
