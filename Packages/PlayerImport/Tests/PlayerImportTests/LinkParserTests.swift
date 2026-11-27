import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport

@Suite struct LinkParserTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var input: String
        var service: MusicService
        var kind: LinkKind
        var id: String
        var canonical: String
        var readable: Bool
        var testDescription: String { input }
    }

    static let cases: [Case] = [
        // Deezer: API pubbliche
        Case(input: "https://www.deezer.com/fr/playlist/908622995", service: .deezer, kind: .playlist, id: "908622995",
             canonical: "https://www.deezer.com/playlist/908622995", readable: true),
        Case(input: "deezer.com/playlist/908622995?utm_source=x", service: .deezer, kind: .playlist, id: "908622995",
             canonical: "https://www.deezer.com/playlist/908622995", readable: true),
        Case(input: "  https://www.deezer.com/us/album/302127  ", service: .deezer, kind: .album, id: "302127",
             canonical: "https://www.deezer.com/album/302127", readable: true),
        Case(input: "https://www.deezer.com/en/artist/27", service: .deezer, kind: .artist, id: "27",
             canonical: "https://www.deezer.com/artist/27", readable: true),
        Case(input: "http://deezer.com/track/3135556", service: .deezer, kind: .track, id: "3135556",
             canonical: "https://www.deezer.com/track/3135556", readable: true),
        Case(input: "https://www.deezer.com/it/profile/1687950", service: .deezer, kind: .user, id: "1687950",
             canonical: "https://www.deezer.com/profile/1687950", readable: true),
        // Spotify: playlist e album dalla pagina pubblica
        Case(input: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abcdef", service: .spotify, kind: .playlist,
             id: "37i9dQZF1DXcBWIGoYBM5M", canonical: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", readable: true),
        Case(input: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M", service: .spotify, kind: .playlist,
             id: "37i9dQZF1DXcBWIGoYBM5M", canonical: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", readable: true),
        Case(input: "spotify:user:someone:playlist:37i9dQZF1DXcBWIGoYBM5M", service: .spotify, kind: .playlist,
             id: "37i9dQZF1DXcBWIGoYBM5M", canonical: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", readable: true),
        Case(input: "https://open.spotify.com/intl-it/album/2noRn2Aes5aoNVsU6iWThc", service: .spotify, kind: .album,
             id: "2noRn2Aes5aoNVsU6iWThc", canonical: "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc", readable: true),
        Case(input: "https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M", service: .spotify, kind: .playlist,
             id: "37i9dQZF1DXcBWIGoYBM5M", canonical: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", readable: true),
        Case(input: "https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq", service: .spotify, kind: .track,
             id: "69kOkLUCkxIZYexIgSG8rq", canonical: "https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq", readable: false),
        Case(input: "spotify:artist:4tZwfgrHOc3mvqYlEYSvVi", service: .spotify, kind: .artist,
             id: "4tZwfgrHOc3mvqYlEYSvVi", canonical: "https://open.spotify.com/artist/4tZwfgrHOc3mvqYlEYSvVi", readable: false),
        // Apple Music: playlist e album dalla pagina pubblica
        Case(input: "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb", service: .appleMusic, kind: .playlist,
             id: "pl.f4d106fed2bd41149aaacabb233eb5eb",
             canonical: "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb", readable: true),
        Case(input: "music.apple.com/it/playlist/pl.u-8aAVZAqCLe5mNx", service: .appleMusic, kind: .playlist, id: "pl.u-8aAVZAqCLe5mNx",
             canonical: "https://music.apple.com/it/playlist/pl.u-8aAVZAqCLe5mNx", readable: true),
        Case(input: "https://music.apple.com/us/album/random-access-memories/617154241", service: .appleMusic, kind: .album, id: "617154241",
             canonical: "https://music.apple.com/us/album/random-access-memories/617154241", readable: true),
        Case(input: "https://music.apple.com/us/album/random-access-memories/617154241?i=617154366", service: .appleMusic, kind: .track,
             id: "617154366", canonical: "https://music.apple.com/us/song/617154366", readable: false),
        Case(input: "https://music.apple.com/gb/artist/daft-punk/5468295", service: .appleMusic, kind: .artist, id: "5468295",
             canonical: "https://music.apple.com/gb/artist/daft-punk/5468295", readable: false),
        // gli altri si riconoscono, ma non hanno una strada pulita: resta il file
        Case(input: "https://music.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI&si=x", service: .youtube, kind: .playlist,
             id: "PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", canonical: "https://music.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", readable: false),
        Case(input: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", service: .youtube, kind: .playlist,
             id: "PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", canonical: "https://www.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", readable: false),
        Case(input: "https://youtu.be/dQw4w9WgXcQ", service: .youtube, kind: .track, id: "dQw4w9WgXcQ",
             canonical: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", readable: false),
        Case(input: "https://m.youtube.com/watch?v=dQw4w9WgXcQ", service: .youtube, kind: .track, id: "dQw4w9WgXcQ",
             canonical: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", readable: false),
        Case(input: "https://tidal.com/browse/playlist/1b418bb8-90a7-4f87-901d-707993838346", service: .tidal, kind: .playlist,
             id: "1b418bb8-90a7-4f87-901d-707993838346", canonical: "https://tidal.com/browse/playlist/1b418bb8-90a7-4f87-901d-707993838346", readable: false),
        Case(input: "https://listen.tidal.com/album/77646169", service: .tidal, kind: .album, id: "77646169",
             canonical: "https://tidal.com/browse/album/77646169", readable: false),
        Case(input: "https://soundcloud.com/someone/sets/late-night", service: .soundcloud, kind: .playlist, id: "someone/sets/late-night",
             canonical: "https://soundcloud.com/someone/sets/late-night", readable: false),
        Case(input: "https://soundcloud.com/someone/a-track", service: .soundcloud, kind: .track, id: "someone/a-track",
             canonical: "https://soundcloud.com/someone/a-track", readable: false),
        Case(input: "https://music.amazon.co.uk/playlists/B07H8Q5W1D", service: .amazon, kind: .playlist, id: "B07H8Q5W1D",
             canonical: "https://music.amazon.co.uk/playlists/B07H8Q5W1D", readable: false),
    ]

    @Test(arguments: cases)
    func riconosceEMetteInForma(_ c: Case) throws {
        let link = try #require(LinkParser.parse(c.input))
        #expect(link.service == c.service && link.kind == c.kind && link.id == c.id)
        #expect(link.canonicalURL.absoluteString == c.canonical)
        #expect(link.isReadable == c.readable)
        // chi non si può leggere dice cosa fare al suo posto
        #expect((link.suggestion != nil) == !c.readable)
    }

    @Test(arguments: [
        "", "hello", "https://example.com/playlist/1", "https://www.deezer.com/playlist/abc", "https://www.deezer.com/",
        "https://open.spotify.com/playlist/short", "https://open.spotify.com/show/37i9dQZF1DXcBWIGoYBM5M", "spotify:episode:512ojhOuo1ktJprKbVcKyQ",
        "spotify:local:Old+Band:Garage+Tapes:Demo:187", "https://music.apple.com/us/playlist/todays-hits/not-a-playlist-id",
        "ftp://deezer.com/playlist/1", "two words", "https://soundcloud.com/discover", "https://link.deezer.com/s/30abcDEF",
    ])
    func nonRiconosce(_ text: String) {
        #expect(LinkParser.parse(text) == nil)
    }

    @Test func modiDiLettura() throws {
        #expect(try #require(LinkParser.parse("https://www.deezer.com/playlist/908622995")).support == .publicAPI)
        #expect(try #require(LinkParser.parse("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")).support == .publicPage)
        let apple = try #require(LinkParser.parse("https://music.apple.com/it/playlist/x/pl.abc"))
        #expect(apple.support == .publicPage && apple.storefront == "it")
        let youtube = try #require(LinkParser.parse("https://music.youtube.com/playlist?list=PL123"))
        #expect(youtube.suggestion?.contains("Google Takeout") == true)
        let tidal = try #require(LinkParser.parse("https://tidal.com/playlist/1b418bb8-90a7-4f87-901d-707993838346"))
        #expect(tidal.suggestion?.contains("Export the playlist to a file") == true)
    }

    // MARK: Link accorciati

    @Test func linkAccorciatoSeguitoDalClient() async throws {
        #expect(LinkParser.shortLink("https://link.deezer.com/s/30abcDEF")?.host == "link.deezer.com")
        #expect(LinkParser.shortLink("https://deezer.page.link/abc") != nil)
        #expect(LinkParser.shortLink("https://www.deezer.com/playlist/1") == nil)

        // il client di rete segue il rimando da sé: l'indirizzo finale sta nella risposta
        let http = FakeHTTP()
        http.on("https://link.deezer.com/s/30abcDEF", FakeHTTP.Reply(finalURL: URL(string: "https://www.deezer.com/fr/playlist/908622995?utm_campaign=share")))
        let link = try await LinkParser.resolve("https://link.deezer.com/s/30abcDEF", http: http, identity: testIdentity)
        #expect(link.service == .deezer && link.kind == .playlist && link.id == "908622995")
        #expect(http.requests.first?.value(forHTTPHeaderField: "User-Agent") == "TestPlayer/0.1 (+https://example.invalid)")
    }

    @Test func linkAccorciatoSeguitoAMano() async throws {
        // un client che non segue: si leggono le intestazioni, un salto alla volta
        let http = FakeHTTP()
        http.on("https://deezer.page.link/abc", FakeHTTP.Reply(status: 302, headers: ["Location": "https://link.deezer.com/s/xyz"]))
        http.on("https://link.deezer.com/s/xyz", FakeHTTP.Reply(status: 301, headers: ["Location": "https://www.deezer.com/album/302127"]))
        let link = try await LinkParser.resolve("deezer.page.link/abc", http: http, identity: testIdentity)
        #expect(link.kind == .album && link.id == "302127")
        #expect(http.urls == ["https://deezer.page.link/abc", "https://link.deezer.com/s/xyz"])
    }

    @Test func linkAccorciatoCheNonPortaDaNessunaParte() async throws {
        let http = FakeHTTP()
        http.on("https://link.deezer.com/s/dead", FakeHTTP.Reply(status: 200, body: Data("<html>gone</html>".utf8)))
        await #expect(throws: ImportError.unrecognizedLink("https://link.deezer.com/s/dead")) {
            _ = try await LinkParser.resolve("https://link.deezer.com/s/dead", http: http, identity: testIdentity)
        }
        await #expect(throws: ImportError.unrecognizedLink("just text")) {
            _ = try await LinkParser.resolve("just text", http: http, identity: testIdentity)
        }
        // un link diretto non fa nessuna richiesta
        _ = try await LinkParser.resolve("https://www.deezer.com/playlist/1", http: http, identity: testIdentity)
        #expect(http.urls == ["https://link.deezer.com/s/dead"])
    }

    @Test func firmaDelClient() {
        #expect(ClientIdentity(name: "My Player", version: "1.2 beta").userAgent == "My-Player/1.2-beta")
        #expect(testIdentity.userAgent == "TestPlayer/0.1 (+https://example.invalid)")
    }
}
