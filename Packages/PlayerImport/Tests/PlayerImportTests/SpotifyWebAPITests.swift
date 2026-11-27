import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport

@Suite struct SpotifyWebAPITests {
    let base = "https://api.spotify.com/v1"

    /// Un brano come lo scrive il servizio.
    func track(_ id: String, _ name: String, _ artists: [String], album: String = "Album", ms: Int = 200_000, isrc: String? = nil) -> String {
        let people = artists.map { "{\"id\":\"a\",\"name\":\"\($0)\",\"type\":\"artist\"}" }.joined(separator: ",")
        let ids = isrc.map { ",\"external_ids\":{\"isrc\":\"\($0)\"}" } ?? ""
        return "{\"id\":\"\(id)\",\"name\":\"\(name)\",\"type\":\"track\",\"is_local\":false,\"duration_ms\":\(ms),\"artists\":[\(people)],"
            + "\"album\":{\"id\":\"al\",\"name\":\"\(album)\"},\"external_urls\":{\"spotify\":\"https://open.spotify.com/track/\(id)\"}\(ids)}"
    }

    func api(_ http: FakeHTTP, clock: TestClock = TestClock(), tokens: FakeTokens = FakeTokens()) -> SpotifyWebAPI {
        SpotifyWebAPI(http: http, identity: testIdentity, tokens: tokens, clock: clock.clock)
    }

    @Test func elencoDellePlaylistAPagine() async throws {
        let http = FakeHTTP()
        // una pagina nella forma nuova (conteggio sotto `items`), una in quella di prima (sotto `tracks`)
        http.on("\(base)/me/playlists?limit=50&offset=0", .json("""
        {"items":[{"id":"37i9dQZF1DXcBWIGoYBM5M","name":"Road trip","description":"South","collaborative":false,
                   "owner":{"display_name":"someone"},"items":{"href":"x","total":120}}],
         "next":"https://api.spotify.com/v1/me/playlists?offset=50&limit=50","total":2}
        """))
        http.on("\(base)/me/playlists?offset=50&limit=50", .json("""
        {"items":[{"id":"2noRn2Aes5aoNVsU6iWThc","name":"Shared","collaborative":true,"tracks":{"href":"x","total":7}}, null, {"name":"no id"}],
         "next":null,"total":2}
        """))
        let playlists = try await api(http).playlists()
        #expect(playlists == [
            SpotifyWebAPI.PlaylistSummary(id: "37i9dQZF1DXcBWIGoYBM5M", name: "Road trip", description: "South", owner: "someone", trackCount: 120),
            SpotifyWebAPI.PlaylistSummary(id: "2noRn2Aes5aoNVsU6iWThc", name: "Shared", trackCount: 7, isCollaborative: true),
        ])
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" })
    }

    @Test func braniDiUnaPlaylistNellaFormaNuova() async throws {
        let http = FakeHTTP()
        http.on("\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0", .json("""
        {"items":[
          {"added_at":"2023-08-01T10:00:00Z","item":\(track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk", "Pharrell Williams"], album: "Random Access Memories", ms: 369626, isrc: "USQX91300108"))},
          {"added_at":"2023-08-02T10:00:00Z","item":{"id":"512ojhOuo1ktJprKbVcKyQ","name":"Episode 12","type":"episode","duration_ms":2712000}},
          {"added_at":"2023-08-03T10:00:00Z","item":null}
         ],"next":"https://api.spotify.com/v1/playlists/37i9dQZF1DXcBWIGoYBM5M/items?offset=50&limit=50"}
        """))
        http.on("\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M/items?offset=50&limit=50", .json("""
        {"items":[
          {"added_at":"2023-08-04T10:00:00Z","item":\(track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"]))},
          {"added_at":"2023-08-05T10:00:00Z","item":{"id":null,"name":"Demo","type":"track","is_local":true,"duration_ms":187000,"artists":[{"name":"Old Band"}],"album":{"name":"Garage Tapes"}}}
         ],"next":null}
        """))
        let summary = SpotifyWebAPI.PlaylistSummary(id: "37i9dQZF1DXcBWIGoYBM5M", name: "Road trip", description: "South", trackCount: 5)
        let bundle = try await api(http).playlist(summary)
        let playlist = try #require(bundle.collections.first)
        #expect(playlist.name == "Road trip" && playlist.origin == ImportOrigin.spotifyAPI && playlist.declaredCount == 5)
        #expect(playlist.items.map(\.title) == ["Get Lucky", "Teardrop", "Demo"])

        let first = playlist.items[0]
        #expect(first.artist == "Daft Punk, Pharrell Williams" && first.artistNames == ["Daft Punk", "Pharrell Williams"])
        #expect(first.album == "Random Access Memories" && first.durationMs == 369_626 && first.isrc == "USQX91300108")
        #expect(first.addedAt == ImportDates.parse("2023-08-01T10:00:00Z"))
        #expect(first.sourceService == "spotify" && first.sourceID == "69kOkLUCkxIZYexIgSG8rq")
        // senza codice ISRC resta l'identificativo; il file locale non ha nemmeno quello
        #expect(playlist.items[1].isrc == nil && playlist.items[1].sourceID == "67Hna13dNDkZvBpTXRIaOJ")
        #expect(playlist.items[2].sourceID == nil && playlist.items[2].artist == "Old Band")
        #expect(bundle.warnings == ["Road trip: 2 entries that are not songs (episodes or removed items) were skipped."])
    }

    @Test func indirizzoNuovoAssenteSiPassaAQuelloDiPrima() async throws {
        let http = FakeHTTP()
        // `/items` non esiste (404): si prova `/tracks`, con la forma di prima (`track`), e ce ne si ricorda
        http.on("\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M/tracks?limit=50&offset=0", .json("""
        {"items":[{"added_at":"2020-01-01T00:00:00Z","track":\(track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk"]))}],"next":null}
        """))
        http.on("\(base)/playlists/2noRn2Aes5aoNVsU6iWThc/tracks?limit=50&offset=0", .json("""
        {"items":[{"added_at":"2020-01-01T00:00:00Z","track":\(track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"]))}],"next":null}
        """))
        let client = api(http)
        let first = try await client.playlist(SpotifyWebAPI.PlaylistSummary(id: "37i9dQZF1DXcBWIGoYBM5M", name: "One"))
        let second = try await client.playlist(SpotifyWebAPI.PlaylistSummary(id: "2noRn2Aes5aoNVsU6iWThc", name: "Two"))
        #expect(first.collections[0].items.map(\.title) == ["Get Lucky"] && second.collections[0].items.map(\.title) == ["Teardrop"])
        #expect(http.urls == ["\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0",
                              "\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M/tracks?limit=50&offset=0",
                              "\(base)/playlists/2noRn2Aes5aoNVsU6iWThc/tracks?limit=50&offset=0"])

        // se non c'è nemmeno quello, la playlist non esiste (o non è leggibile da quest'app)
        await #expect(throws: ImportError.notFound) {
            _ = try await api(FakeHTTP()).playlist(SpotifyWebAPI.PlaylistSummary(id: "3n3Ppam7vgaVa1iaRUc9Lp", name: "Gone"))
        }
    }

    @Test func troppeRichiesteSiAspettaQuantoDettoDalServizio() async throws {
        let http = FakeHTTP()
        let clock = TestClock()
        http.on("\(base)/me/tracks?limit=50&offset=0",
                .json("{\"error\":{\"status\":429,\"message\":\"API rate limit exceeded\"}}", status: 429, headers: ["Retry-After": "7"]),
                .json("{\"items\":[{\"added_at\":\"2022-05-05T05:05:05Z\",\"track\":\(track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk"]))}],\"next\":null}"))
        let bundle = try await api(http, clock: clock).likedSongs()
        #expect(bundle.collections[0].kind == .liked && bundle.collections[0].items.map(\.title) == ["Get Lucky"])
        #expect(clock.sleeps.contains(7) && http.urls.count == 2)

        // un'attesa lunghissima non si fa: lo si dice alla persona
        let slow = FakeHTTP()
        slow.on("\(base)/me/tracks?limit=50&offset=0", .json("{}", status: 429, headers: ["Retry-After": "86400"]))
        let patient = TestClock()
        await #expect(throws: ImportError.rateLimited(retryAfter: 86_400)) { _ = try await api(slow, clock: patient).likedSongs() }
        #expect(!patient.sleeps.contains(86_400))
    }

    @Test func permessoScadutoSiRinnovaUnaVolta() async throws {
        let http = FakeHTTP()
        let tokens = FakeTokens()
        http.on("\(base)/me/albums?limit=50&offset=0",
                .json("{\"error\":{\"status\":401,\"message\":\"The access token expired\"}}", status: 401),
                .json("""
                {"items":[{"added_at":"2021-01-01T00:00:00Z","album":{"id":"2noRn2Aes5aoNVsU6iWThc","name":"Discovery","total_tracks":14,
                  "release_date":"2001-03-12","artists":[{"name":"Daft Punk"}],"external_ids":{"upc":"724384960650"}}}],"next":null}
                """))
        let bundle = try await api(http, tokens: tokens).savedAlbums()
        #expect(bundle.collections[0].albums == [ImportedAlbum(title: "Discovery", artist: "Daft Punk", trackCount: 14, releaseDate: "2001-03-12",
                                                               upc: "724384960650", addedAt: ImportDates.parse("2021-01-01T00:00:00Z"), sourceService: "spotify",
                                                               sourceID: "2noRn2Aes5aoNVsU6iWThc", sourceURL: URL(string: "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc"))])
        #expect(await tokens.refreshes == 1)
        #expect(http.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer token-1", "Bearer token-2"])

        // se anche il permesso nuovo è rifiutato, ci si ferma
        let closed = FakeHTTP()
        closed.on("\(base)/me/albums?limit=50&offset=0", .json("{}", status: 401))
        await #expect(throws: ImportError.unauthorized) { _ = try await api(closed).savedAlbums() }
    }

    @Test func artistiSeguitiColCursore() async throws {
        let http = FakeHTTP()
        http.on("\(base)/me/following?type=artist&limit=50", .json("""
        {"artists":{"items":[{"id":"4tZwfgrHOc3mvqYlEYSvVi","name":"Daft Punk","type":"artist"}],
          "next":"https://api.spotify.com/v1/me/following?type=artist&limit=50&after=4tZwfgrHOc3mvqYlEYSvVi","cursors":{"after":"4tZwfgrHOc3mvqYlEYSvVi"},"total":2}}
        """))
        http.on("\(base)/me/following?type=artist&limit=50&after=4tZwfgrHOc3mvqYlEYSvVi", .json("""
        {"artists":{"items":[{"id":"6FXMGgJwohJLUSr5nVlf9X","name":"Massive Attack","type":"artist"}],"next":null,"cursors":{"after":null},"total":2}}
        """))
        let bundle = try await api(http).followedArtists()
        #expect(bundle.collections[0].kind == .artists && bundle.collections[0].artists.map(\.name) == ["Daft Punk", "Massive Attack"])
        #expect(bundle.collections[0].artists[0].sourceID == "4tZwfgrHOc3mvqYlEYSvVi")
    }

    @Test func ilPermessoNonEsceDalServizio() async throws {
        let http = FakeHTTP()
        // una pagina che rimanda a un altro indirizzo: non la si segue, il permesso resta a casa
        http.on("\(base)/me/tracks?limit=50&offset=0", .json("{\"items\":[],\"next\":\"https://evil.example/v1/me/tracks?offset=50\"}"))
        http.on("https://evil.example/v1/me/tracks?offset=50", .json("{\"items\":[]}"))
        await #expect(throws: ImportError.shapeChanged("a page link points outside the service")) { _ = try await api(http).likedSongs() }
        #expect(http.urls == ["\(base)/me/tracks?limit=50&offset=0"])
    }

    @Test func libreriaInteraConUnPezzoCheNonSiLegge() async throws {
        let http = FakeHTTP()
        http.on("\(base)/me/tracks?limit=50&offset=0", .json("{\"items\":[{\"added_at\":\"2022-05-05T05:05:05Z\",\"track\":\(track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk"]))}],\"next\":null}"))
        http.on("\(base)/me/playlists?limit=50&offset=0", .json("""
        {"items":[{"id":"37i9dQZF1DXcBWIGoYBM5M","name":"Mine","items":{"total":1}},{"id":"2noRn2Aes5aoNVsU6iWThc","name":"Made for you","items":{"total":30}}],"next":null}
        """))
        http.on("\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0", .json("{\"items\":[{\"item\":\(track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"]))}],\"next\":null}"))
        // le playlist fatte dal servizio rispondono 403 alle app personali
        http.on("\(base)/playlists/2noRn2Aes5aoNVsU6iWThc/items?limit=50&offset=0", .json("{\"error\":{\"status\":403,\"message\":\"Forbidden\"}}", status: 403))
        http.on("\(base)/me/albums?limit=50&offset=0", .json("{\"items\":[],\"next\":null}"))
        http.on("\(base)/me/following?type=artist&limit=50", .json("{\"artists\":{\"items\":[{\"id\":\"4tZwfgrHOc3mvqYlEYSvVi\",\"name\":\"Daft Punk\"}],\"next\":null}}"))

        let bundle = try await api(http).library()
        #expect(bundle.collections.map(\.name) == ["Liked Songs", "Mine", "Followed Artists"])
        #expect(bundle.collections.map(\.kind) == [.liked, .playlist, .artists])
        #expect(bundle.warnings.count == 1 && bundle.warnings[0].hasPrefix("Made for you: could not be read"))
    }

    @Test func playlistDaUnLinkConLAppCollegata() async throws {
        let http = FakeHTTP()
        http.on("\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M?fields=id,name,description,collaborative,owner(display_name),images",
                .json("{\"id\":\"37i9dQZF1DXcBWIGoYBM5M\",\"name\":\"Road trip\",\"description\":\"South\",\"owner\":{\"display_name\":\"someone\"}}"))
        http.on("\(base)/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0", .json("{\"items\":[{\"item\":\(track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"]))}],\"next\":null}"))
        let importer = LinkImporter(http: http, identity: testIdentity, clock: TestClock().clock, spotify: api(http))
        let bundle = try await importer.read("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc")
        #expect(bundle.collections[0].name == "Road trip" && bundle.collections[0].origin == ImportOrigin.spotifyAPI)
        #expect(bundle.collections[0].completeness == .complete && bundle.collections[0].items.count == 1)
    }
}

@Suite struct SpotifyOverviewTests {
    let base = "https://api.spotify.com/v1"

    @Test func panoramicaSenzaLeggereIBrani() async throws {
        let http = FakeHTTP()
        http.on("\(base)/me", .json(#"{"id":"carpa","display_name":"carpa"}"#))
        http.on("\(base)/me/tracks?limit=1&offset=0", .json(#"{"items":[],"total":412}"#))
        http.on("\(base)/me/playlists?limit=50&offset=0", .json("""
        {"items":[{"id":"aaa","name":"Mine","owner":{"id":"carpa"},"items":{"total":12},
                   "images":[{"url":"https://i.scdn.co/image/big","width":640},{"url":"https://i.scdn.co/image/small","width":60}]},
                  {"id":"bbb","name":"Someone else's","owner":{"id":"other"},"items":{"total":30},"images":[{"url":"http://insecure.example/a.jpg"}]},
                  {"id":"ccc","name":"Shared","owner":{"id":"other"},"collaborative":true,"items":{"total":4}}],"next":null}
        """))
        http.on("\(base)/me/albums?limit=1&offset=0", .json(#"{"items":[],"total":38}"#))
        http.on("\(base)/me/following?type=artist&limit=1", .json(#"{"artists":{"items":[],"total":17}}"#))
        let api = SpotifyWebAPI(http: http, identity: testIdentity, tokens: FakeTokens(), clock: TestClock().clock)
        let overview = try await api.overview()
        #expect(overview.likedCount == 412 && overview.albumCount == 38 && overview.artistCount == 17 && overview.userID == "carpa")
        #expect(overview.playlists.map(\.trackCount) == [12, 30, 4])
        #expect(overview.playlists[0].artworkURL?.absoluteString == "https://i.scdn.co/image/big")
        #expect(overview.playlists[1].artworkURL == nil)
        #expect(overview.playlists.map(overview.canReadTracks) == [true, false, true])
        // nessuna richiesta dei brani
        #expect(!http.urls.contains { $0.contains("/items?") || $0.contains("/tracks?limit=50") })
    }
}

@Suite struct DeezerArtworkTests {
    @Test func copertinaDellaPlaylist() {
        let url = DeezerReader.artwork(["picture": "https://cdn.example/p.jpg", "picture_xl": "https://cdn.example/xl.jpg"], "picture")
        #expect(url?.absoluteString == "https://cdn.example/xl.jpg")
        #expect(DeezerReader.artwork(["cover_big": "http://cdn.example/b.jpg"], "cover") == nil)
    }
}
