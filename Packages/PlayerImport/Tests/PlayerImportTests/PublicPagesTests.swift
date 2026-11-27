import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport

@Suite struct PublicPagesTests {
    // MARK: Pagina pubblica di Spotify

    @Test func paginaDiUnaPlaylist() throws {
        let html = try Fixture.text("pages/spotify-embed-playlist.html")
        let bundle = SpotifyPageReader.parse(html: html, kind: .playlist, id: "37i9dQZF1DXcBWIGoYBM5M")
        let playlist = try #require(bundle.collections.first)
        #expect(playlist.name == "Sunday Morning" && playlist.kind == .playlist && playlist.origin == ImportOrigin.spotifyPage)
        #expect(playlist.completeness == .bestEffort)
        #expect(playlist.sourceURL?.absoluteString == "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        // l'episodio di podcast resta fuori
        #expect(playlist.items.map(\.title) == ["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "EARFQUAKE", "Glory Box"])

        let first = playlist.items[0]
        #expect(first.artistNames == ["Daft Punk", "Pharrell Williams", "Nile Rodgers"] && first.artist == "Daft Punk, Pharrell Williams, Nile Rodgers")
        #expect(first.durationMs == 369_626 && first.sourceService == "spotify" && first.sourceID == "69kOkLUCkxIZYexIgSG8rq")
        // la virgola dentro un nome non divide
        #expect(playlist.items[2].artist == "Tyler, The Creator" && playlist.items[2].artistNames == nil)
        #expect(bundle.warnings == ["Sunday Morning: 1 entries that are not songs were skipped."])

        // i dati di sessione che la pagina porta con sé non finiscono da nessuna parte
        let written = String(decoding: try ImportBundleCodec.encode(bundle), as: UTF8.self)
        #expect(html.contains("FIXTURE-SESSION-VALUE-MUST-NOT-BE-READ") && !written.contains("FIXTURE-SESSION-VALUE"))
    }

    @Test func playlistLungaÈSegnataParziale() throws {
        // la pagina si ferma a cento brani e non dice quanti sono in tutto
        let tracks = (1...100).map { "{\"uri\":\"spotify:track:\(String(repeating: "a", count: 19))\(String($0 + 100))\",\"title\":\"Song \($0)\",\"subtitle\":\"Artist\",\"duration\":180000,\"entityType\":\"track\"}" }
        let data = "{\"props\":{\"pageProps\":{\"state\":{\"data\":{\"entity\":{\"type\":\"playlist\",\"name\":\"All Out\",\"trackList\":[\(tracks.joined(separator: ","))]}}}}}}"
        let html = "<html><body><script id=\"__NEXT_DATA__\" type=\"application/json\">\(data)</script></body></html>"
        let bundle = SpotifyPageReader.parse(html: html, kind: .playlist, id: "37i9dQZF1DX4o1oenSJRJd")
        #expect(bundle.collections[0].items.count == 100 && bundle.collections[0].completeness == .partial)
        #expect(bundle.warnings.count == 1 && bundle.warnings[0].contains("only the first 100 tracks"))
        #expect(bundle.collections[0].items[99].sourceID == String(repeating: "a", count: 19) + "200")
    }

    @Test func formaCambiataNonFaCadereNiente() throws {
        let changed = SpotifyPageReader.parse(html: try Fixture.text("pages/spotify-embed-changed.html"), kind: .playlist, id: "37i9dQZF1DXcBWIGoYBM5M")
        #expect(changed.collections.isEmpty && changed.warnings.count == 1 && changed.warnings[0].contains("shape has changed"))
        for html in ["", "<html></html>", "<script id=\"__NEXT_DATA__\">not json</script>", "<script id=\"__NEXT_DATA__\">[1,2,3]</script>",
                     "<script id=\"__NEXT_DATA__\">{\"props\":{\"pageProps\":{\"state\":{\"data\":{\"entity\":{\"trackList\":\"oops\"}}}}}}</script>"] {
            let bundle = SpotifyPageReader.parse(html: html, kind: .playlist, id: "x")
            #expect(bundle.collections.isEmpty && bundle.warnings.count == 1)
        }
        let missing = "<script id=\"__NEXT_DATA__\">{\"props\":{\"pageProps\":{\"status\":404,\"title\":\"Not found\"}}}</script>"
        #expect(SpotifyPageReader.parse(html: missing, kind: .playlist, id: "x").warnings == ["This playlist is not public or does not exist."])
    }

    @Test func datiSpostatiDiUnLivelloSiTrovanoLoStesso() {
        let html = "<script id=\"__NEXT_DATA__\">{\"props\":{\"pageProps\":{\"settings\":{\"session\":{\"trackList\":[{\"title\":\"Trap\"}]}},"
            + "\"store\":{\"playlist\":{\"name\":\"Moved\",\"trackList\":[{\"uri\":\"spotify:track:67Hna13dNDkZvBpTXRIaOJ\",\"title\":\"Teardrop\",\"subtitle\":\"Massive Attack\",\"duration\":330773}]}}}}}</script>"
        let bundle = SpotifyPageReader.parse(html: html, kind: .playlist, id: "x")
        // trovati nel posto nuovo, e senza aprire il ramo delle impostazioni
        #expect(bundle.collections[0].name == "Moved" && bundle.collections[0].items.map(\.title) == ["Teardrop"])
    }

    @Test func paginaLettaDallaRete() async throws {
        let http = FakeHTTP()
        try http.on("https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M", fixture: "pages/spotify-embed-playlist.html")
        try http.on("https://open.spotify.com/embed/album/2noRn2Aes5aoNVsU6iWThc", fixture: "pages/spotify-embed-album.html")
        let importer = LinkImporter(http: http, identity: testIdentity, clock: TestClock().clock)

        let playlist = try await importer.read("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        #expect(playlist.collections[0].items.count == 4)
        let request = try #require(http.requests.first)
        // si chiede la pagina col proprio nome, senza fingersi un browser e senza biscotti
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "TestPlayer/0.1 (+https://example.invalid)")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil && request.value(forHTTPHeaderField: "Authorization") == nil)

        let album = try await importer.read("https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc")
        let collection = try #require(album.collections.first)
        #expect(collection.kind == .albums && collection.name == "Discovery")
        #expect(collection.albums == [ImportedAlbum(title: "Discovery", artist: "Daft Punk", trackCount: 2, sourceService: "spotify",
                                                    sourceID: "2noRn2Aes5aoNVsU6iWThc", sourceURL: URL(string: "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc"))])
        #expect(collection.items.map(\.title) == ["One More Time", "Aerodynamic"] && collection.items.allSatisfy { $0.album == "Discovery" })

        // non c'è: errore chiaro; un genere di link che non si legge: lo si dice senza fare richieste
        await #expect(throws: ImportError.notFound) { _ = try await importer.read("spotify:playlist:3n3Ppam7vgaVa1iaRUc9Lp") }
        let before = http.urls.count
        await #expect(throws: ImportError.self) { _ = try await importer.read("https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq") }
        await #expect(throws: ImportError.self) { _ = try await importer.read("https://tidal.com/browse/playlist/1b418bb8-90a7-4f87-901d-707993838346") }
        #expect(http.urls.count == before)
    }

    @Test func chiNonHaUnaStradaPulitaIndicaIlFile() async throws {
        let importer = LinkImporter(http: FakeHTTP(), identity: testIdentity, clock: TestClock().clock)
        do {
            _ = try await importer.read("https://music.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI")
            Issue.record("should not be readable")
        } catch let ImportError.noHonestReader(service, suggestion) {
            #expect(service == .youtube && suggestion.contains("Google Takeout"))
        }
    }

    // MARK: Pagina pubblica di Apple Music

    @Test func paginaAppleDiUnaPlaylist() throws {
        let url = URL(string: "https://music.apple.com/us/playlist/sunday-morning/pl.f4d106fed2bd41149aaacabb233eb5eb")
        let bundle = AppleMusicPageReader.parse(html: try Fixture.text("pages/apple-playlist.html"), kind: .playlist, pageURL: url)
        let playlist = try #require(bundle.collections.first)
        #expect(playlist.name == "Sunday Morning" && playlist.kind == .playlist && playlist.origin == ImportOrigin.applePage)
        // letta da una pagina per le persone: sempre «al meglio»
        #expect(playlist.completeness == .bestEffort && playlist.declaredCount == 4 && playlist.sourceURL == url)
        #expect(playlist.items.map(\.title) == ["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "September", "Dreams"])
        #expect(playlist.items.map(\.artist) == ["Daft Punk", "Massive Attack", "Earth, Wind & Fire", "Fleetwood Mac & Friends"])
        #expect(playlist.items.map(\.album) == ["Random Access Memories", "Mezzanine", "The Best of Earth, Wind & Fire, Vol. 1", "Rumours"])
        #expect(playlist.items.map(\.durationMs) == [369_626, 330_773, 215_000, 257_800])
        #expect(playlist.items[0].sourceService == "itunes" && playlist.items[0].sourceID == "617154366")
        #expect(playlist.items[0].sourceURL?.absoluteString == "https://music.apple.com/us/album/get-lucky-feat-pharrell-williams-and-nile-rodgers/617154241?i=617154366")
        #expect(bundle.warnings.isEmpty)
    }

    @Test func paginaAppleCheMostraMenoDiQuantoDichiara() throws {
        let bundle = AppleMusicPageReader.parse(html: try Fixture.text("pages/apple-playlist-long.html"), kind: .playlist, pageURL: nil)
        #expect(bundle.collections[0].completeness == .partial && bundle.collections[0].declaredCount == 250)
        #expect(bundle.warnings == ["Sunday Morning: the public page shows 4 of 250 tracks, so this import is incomplete."])
    }

    @Test func soloIlBloccoPerIMotoriDiRicerca() throws {
        let bundle = AppleMusicPageReader.parse(html: try Fixture.text("pages/apple-playlist-ld-only.html"), kind: .playlist, pageURL: nil)
        let playlist = try #require(bundle.collections.first)
        // titoli e durate ci sono, gli artisti no: restano vuoti e lo si dice, non si inventano
        #expect(playlist.name == "Sunday Morning" && playlist.declaredCount == 4)
        #expect(playlist.items.map(\.title) == ["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "September", "Dreams"])
        #expect(playlist.items.allSatisfy { $0.artist.isEmpty })
        #expect(playlist.items.map(\.durationMs) == [370_000, 331_000, 215_000, 258_000])
        #expect(playlist.items[1].sourceService == "itunes" && playlist.items[1].sourceID == "724466660")
        #expect(bundle.warnings.count == 1 && bundle.warnings[0].contains("no artist"))
    }

    @Test func paginaAppleDiUnAlbum() throws {
        let url = URL(string: "https://music.apple.com/us/album/random-access-memories/617154241")
        let bundle = AppleMusicPageReader.parse(html: try Fixture.text("pages/apple-album.html"), kind: .album, pageURL: url)
        let album = try #require(bundle.collections.first)
        #expect(album.kind == .albums && album.name == "Random Access Memories")
        #expect(album.albums == [ImportedAlbum(title: "Random Access Memories", artist: "Daft Punk", trackCount: 3, sourceService: "itunes",
                                               sourceID: "617154241", sourceURL: url)])
        #expect(album.items.map(\.title) == ["Give Life Back to Music", "The Game of Love", "Giorgio by Moroder"])
        #expect(album.items.allSatisfy { $0.artist == "Daft Punk" && $0.album == "Random Access Memories" })

        // col solo blocco per i motori di ricerca l'artista è quello dell'album
        let fallback = AppleMusicPageReader.parse(html: try Fixture.text("pages/apple-album-ld-only.html"), kind: .album, pageURL: url)
        #expect(fallback.collections[0].items.map(\.artist) == ["Daft Punk", "Daft Punk", "Daft Punk"])
        #expect(fallback.collections[0].items.map(\.durationMs) == [274_000, 322_000, 544_000] && fallback.warnings.isEmpty)
    }

    @Test func paginaAppleIlleggibile() throws {
        for html in [try Fixture.text("pages/apple-changed.html"), "", "<script id=\"serialized-server-data\">{broken</script>",
                     "<script type=\"application/ld+json\">{\"@type\":\"MusicPlaylist\",\"name\":\"Empty\",\"track\":[]}</script>"] {
            let bundle = AppleMusicPageReader.parse(html: html, kind: .playlist, pageURL: nil)
            #expect(bundle.collections.isEmpty && bundle.warnings.count == 1)
        }
    }

    @Test func paginaAppleLettaDallaRete() async throws {
        let http = FakeHTTP()
        try http.on("https://music.apple.com/us/playlist/sunday-morning/pl.f4d106fed2bd41149aaacabb233eb5eb", fixture: "pages/apple-playlist.html")
        let importer = LinkImporter(http: http, identity: testIdentity, clock: TestClock().clock)
        let bundle = try await importer.read("https://music.apple.com/us/playlist/sunday-morning/pl.f4d106fed2bd41149aaacabb233eb5eb?l=it")
        #expect(bundle.collections[0].items.count == 4)
        #expect(http.requests[0].value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent)
        await #expect(throws: ImportError.notFound) { _ = try await importer.read("https://music.apple.com/us/playlist/gone/pl.0000") }
        await #expect(throws: ImportError.self) { _ = try await importer.read("https://music.apple.com/us/artist/daft-punk/5468295") }
    }

    // MARK: I blocchi script

    @Test func blocchiScript() {
        let html = """
        <html><head><SCRIPT src="a.js" defer></SCRIPT><script id=schema:music-playlist type="application/ld+json">{"a":1}</script>
        <script type='application/json' id='data' data-x="1>2">{"b":"</div>"}</script><scripts>no</scripts></head></html>
        """
        let scripts = HTMLScripts.all(in: html)
        #expect(scripts.count == 3)
        #expect(scripts[0].attributes == ["src": "a.js", "defer": ""] && scripts[0].body.isEmpty)
        #expect(HTMLScripts.body(id: "schema:music-playlist", in: html) == "{\"a\":1}")
        #expect(HTMLScripts.bodies(type: "application/ld+json", in: html) == ["{\"a\":1}"])
        #expect(HTMLScripts.body(id: "data", in: html) == "{\"b\":\"</div>\"}")
        #expect(HTMLScripts.body(id: "missing", in: html) == nil)
    }
}
