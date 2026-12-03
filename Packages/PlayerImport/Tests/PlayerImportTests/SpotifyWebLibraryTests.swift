import Foundation
import Testing
@testable import PlayerImport

/// Il lettore web finto: per ogni operazione e scostamento risponde col JSON scritto qui, e ricorda le richieste.
final class FakePathfinder: SpotifyWebQuerying, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: String] = [:]
    private(set) var asked: [(operation: String, patch: [String: Any], teach: String?)] = []

    /// `key`: l'operazione, più `@<offset>` per una pagina precisa, più `#<uri>` per una playlist precisa.
    func on(_ key: String, _ json: String) { lock.withLock { answers[key] = json } }

    func query(operation: String, patch: String, teach: String?) async throws -> Data {
        let values = (try? JSONSerialization.jsonObject(with: Data(patch.utf8))) as? [String: Any] ?? [:]
        let offset = values["offset"] as? Int
        let uri = values["uri"] as? String
        let keys = [uri.map { "\(operation)#\($0)" }, offset.map { "\(operation)@\($0)" }, operation].compactMap { $0 }
        let answer: String? = lock.withLock {
            asked.append((operation, values, teach))
            return keys.lazy.compactMap { self.answers[$0] }.first
        }
        guard let answer else { throw ImportError.notFound }
        return Data(answer.utf8)
    }
}

enum LibreriaFinta {
    static func playlist(_ id: String, _ name: String, owner: String = "carpa") -> String {
        #"{"item":{"__typename":"PlaylistResponseWrapper","data":{"__typename":"Playlist","name":"\#(name)","uri":"spotify:playlist:\#(id)","ownerV2":{"data":{"__typename":"User","name":"\#(owner)"}},"images":{"items":[{"sources":[{"url":"https://i.scdn.co/image/small","width":60},{"url":"https://i.scdn.co/image/big","width":640}]}]}}}}"#
    }

    static let liked = #"{"item":{"__typename":"PseudoPlaylistResponseWrapper","data":{"__typename":"PseudoPlaylist","name":"Liked Songs","count":812,"uri":"spotify:user:carpa:collection"}}}"#
    static let album = #"{"item":{"__typename":"AlbumResponseWrapper","data":{"__typename":"Album","name":"Random Access Memories","uri":"spotify:album:4m2880jivSbbyEGAKfITCa","artists":{"items":[{"profile":{"name":"Daft Punk"}}]}}}}"#
    static let artist = #"{"item":{"__typename":"ArtistResponseWrapper","data":{"__typename":"Artist","uri":"spotify:artist:4tZwfgrHOc3mvqYlEYSvVi","profile":{"name":"Daft Punk"}}}}"#

    static func page(_ items: [String], total: Int) -> String {
        #"{"data":{"me":{"libraryV3":{"__typename":"LibraryPage","items":[\#(items.joined(separator: ","))],"pagingInfo":{"limit":50},"totalCount":\#(total)}}}}"#
    }

    static func count(_ total: Int) -> String {
        #"{"data":{"playlistV2":{"__typename":"Playlist","content":{"__typename":"PlaylistItemsPage","items":[],"totalCount":\#(total)}}}}"#
    }
}

@Suite struct SpotifyWebLibraryTests {
    @Test func panoramicaDallaLibreriaConIConteggi() async throws {
        let player = FakePathfinder()
        player.on("libraryV3@0", LibreriaFinta.page([LibreriaFinta.liked, LibreriaFinta.playlist("night", "Night drive"),
                                                     LibreriaFinta.album], total: 53))
        player.on("libraryV3@50", LibreriaFinta.page([LibreriaFinta.playlist("daily", "Daily Mix 1", owner: "Spotify"), LibreriaFinta.artist], total: 53))
        player.on("fetchPlaylist#spotify:playlist:night", LibreriaFinta.count(42))
        player.on("fetchPlaylist#spotify:playlist:daily", LibreriaFinta.count(50))
        let overview = try await SpotifyWebLibrary(transport: player).overview()
        #expect(overview.likedCount == 812 && overview.albumCount == 1 && overview.artistCount == 1)
        #expect(overview.playlists.map(\.name) == ["Night drive", "Daily Mix 1"])
        #expect(overview.playlists.map(\.trackCount) == [42, 50])
        #expect(overview.playlists[0].artworkURL?.absoluteString == "https://i.scdn.co/image/big")
        // anche le playlist di altri si possono scegliere
        #expect(overview.readsEveryPlaylist && overview.canReadTracks(of: overview.playlists[1]))
        // la Libreria si chiede piatta (cartelle aperte), e chi insegna è la pagina giusta
        let library = player.asked.filter { $0.operation == "libraryV3" }
        #expect(library.count == 2 && library.allSatisfy { $0.patch["flatten"] as? Bool == true && $0.teach == "/" })
        #expect(player.asked.contains { $0.operation == "fetchPlaylist" && $0.teach == "/playlist/night" && $0.patch["limit"] as? Int == 1 })
    }

    @Test func braniDiUnaPlaylistVera() async throws {
        let player = FakePathfinder()
        // la risposta vera del lettore (accorciata a due brani, più un episodio aggiunto)
        player.on("fetchPlaylist", try Fixture.text("spotify_web_fetchPlaylist.json"))
        let summary = SpotifyWebAPI.PlaylistSummary(id: "37i9dQZF1DXcBWIGoYBM5M", name: "Today's Top Hits", trackCount: 3)
        let bundle = try await SpotifyWebLibrary(transport: player).playlist(summary)
        let items = bundle.collections[0].items
        #expect(items.count == 2)
        #expect(items[0].title == "Babydoll" && items[0].artist == "Jamie Miller" && items[0].album == "Babydoll")
        #expect(items[0].durationMs == 178_822 && items[0].sourceService == "spotify" && items[0].sourceID == "1o9mAOmNm3wT2NdyGV1Ard")
        #expect(bundle.warnings.first?.contains("1 entries that are not songs") == true)
        // tre voci in tutto: basta una pagina
        #expect(player.asked.count == 1 && player.asked[0].patch["uri"] as? String == "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
    }

    @Test func piaciutiAPagine() async throws {
        let player = FakePathfinder()
        func track(_ name: String) -> String {
            #"{"__typename":"UserLibraryTrackResponse","track":{"__typename":"TrackResponseWrapper","data":{"__typename":"Track","name":"\#(name)","uri":"spotify:track:\#(name)","artists":{"items":[{"profile":{"name":"A"}}]},"albumOfTrack":{"name":"Al"},"trackDuration":{"totalMilliseconds":200000}}}}"#
        }
        player.on("fetchLibraryTracks@0", #"{"data":{"me":{"library":{"tracks":{"items":[\#((0..<50).map { track("t\($0)") }.joined(separator: ","))],"totalCount":51}}}}}"#)
        player.on("fetchLibraryTracks@50", #"{"data":{"me":{"library":{"tracks":{"items":[\#(track("last"))],"totalCount":51}}}}}"#)
        let bundle = try await SpotifyWebLibrary(transport: player).likedSongs()
        #expect(bundle.collections.first?.kind == .liked && bundle.collections.first?.items.count == 51)
        #expect(player.asked.allSatisfy { $0.teach == "/collection/tracks" })
    }

    /// Una pagina vuota a metà (un intoppo del lettore) non deve chiudere la lettura: la playlist arrivava monca.
    @Test func unaPaginaVuotaAMetaNonTroncaLaPlaylist() async throws {
        let player = FakePathfinder()
        func track(_ name: String) -> String {
            #"{"__typename":"UserLibraryTrackResponse","track":{"__typename":"TrackResponseWrapper","data":{"__typename":"Track","name":"\#(name)","uri":"spotify:track:\#(name)","artists":{"items":[{"profile":{"name":"A"}}]},"albumOfTrack":{"name":"Al"},"trackDuration":{"totalMilliseconds":200000}}}}"#
        }
        func page(_ names: [String]) -> String {
            #"{"data":{"me":{"library":{"tracks":{"items":[\#(names.map(track).joined(separator: ","))],"totalCount":120}}}}}"#
        }
        player.on("fetchLibraryTracks@0", page((0..<50).map { "a\($0)" }))
        player.on("fetchLibraryTracks@50", page([]))
        player.on("fetchLibraryTracks@100", page((0..<20).map { "c\($0)" }))
        let bundle = try await SpotifyWebLibrary(transport: player).likedSongs()
        // la pagina di mezzo resta vuota anche la seconda volta: si perdono solo quei cinquanta, non gli ultimi venti
        #expect(bundle.collections.first?.items.count == 70)
        #expect(player.asked.filter { $0.patch["offset"] as? Int == 50 }.count == 2)
    }

    @Test func albumEArtistiDallaLibreria() async throws {
        let player = FakePathfinder()
        player.on("libraryV3", LibreriaFinta.page([LibreriaFinta.album, LibreriaFinta.artist], total: 2))
        let library = SpotifyWebLibrary(transport: player)
        let albums = try await library.savedAlbums()
        let artists = try await library.followedArtists()
        #expect(albums.collections.first?.albums.first?.title == "Random Access Memories")
        #expect(albums.collections.first?.albums.first?.artist == "Daft Punk")
        #expect(artists.collections.first?.artists.first?.name == "Daft Punk")
        // la Libreria si legge una volta sola
        #expect(player.asked.filter { $0.operation == "libraryV3" }.count == 1)
    }
}
