import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport

@Suite struct DeezerTests {
    let base = "https://api.deezer.com"

    @Test func playlistConPagine() async throws {
        let http = FakeHTTP()
        // la scheda dichiara cinque brani ma ne porta due: gli altri arrivano a pagine, seguendo `next`
        try http.on("\(base)/playlist/908622995", fixture: "deezer/playlist.json")
        try http.on("\(base)/playlist/908622995/tracks?index=0&limit=2", fixture: "deezer/tracks-page1.json")
        try http.on("\(base)/playlist/908622995/tracks?limit=2&index=2", fixture: "deezer/tracks-page2.json")
        try http.on("\(base)/playlist/908622995/tracks?limit=2&index=4", fixture: "deezer/tracks-page3.json")
        let reader = DeezerReader(http: http, identity: testIdentity, clock: TestClock().clock, pageSize: 2)

        let playlist = try await reader.playlist(id: "908622995")
        #expect(playlist.name == "En mode 60" && playlist.kind == .playlist && playlist.origin == ImportOrigin.deezerAPI)
        #expect(playlist.description == "Les meilleurs hits des années 60 sont dans cette playlist.")
        #expect(playlist.declaredCount == 5 && playlist.completeness == .complete)
        #expect(playlist.sourceURL?.absoluteString == "https://www.deezer.com/playlist/908622995")
        #expect(playlist.items.map(\.title) == ["Hey Jude (Remastered 2015)", "(I Can't Get No) Satisfaction", "Respect", "Good Vibrations", "Space Oddity"])

        let first = playlist.items[0]
        #expect(first.artist == "The Beatles" && first.album == "1 (Remastered 2015)" && first.durationMs == 429_000)
        #expect(first.isrc == "GBUM71505902" && first.sourceService == "deezer" && first.sourceID == "116348632")
        #expect(first.sourceURL?.absoluteString == "https://www.deezer.com/track/116348632")
        #expect(first.addedAt == Date(timeIntervalSince1970: 1_703_151_038))
        // un brano senza codice ISRC tiene l'identificativo, così lo si può chiedere dopo
        #expect(playlist.items[3].isrc == nil && playlist.items[3].sourceID == "540954")

        #expect(http.urls == ["\(base)/playlist/908622995", "\(base)/playlist/908622995/tracks?index=0&limit=2",
                              "\(base)/playlist/908622995/tracks?limit=2&index=2", "\(base)/playlist/908622995/tracks?limit=2&index=4"])
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent })
    }

    @Test func playlistInteraInUnaRisposta() async throws {
        let http = FakeHTTP()
        try http.on("\(base)/playlist/908622995", fixture: "deezer/playlist-whole.json")
        let playlist = try await DeezerReader(http: http, identity: testIdentity, clock: TestClock().clock).playlist(id: "908622995")
        // tutti i brani sono già nella scheda: una richiesta sola
        #expect(playlist.items.count == 5 && http.urls.count == 1)
    }

    @Test func playlistTroncataÈParziale() async throws {
        let http = FakeHTTP()
        try http.on("\(base)/playlist/908622995", fixture: "deezer/playlist.json")
        try http.on("\(base)/playlist/908622995/tracks?index=0&limit=100", fixture: "deezer/tracks-page3.json")
        let bundle = try await LinkImporter(http: http, identity: testIdentity, clock: TestClock().clock).read("https://www.deezer.com/fr/playlist/908622995")
        #expect(bundle.collections[0].completeness == .partial && bundle.collections[0].items.count == 1)
        #expect(bundle.warnings == ["En mode 60: only 1 of 5 tracks could be read."])
    }

    @Test func erroreScrittoDentroUnaRisposta200() async throws {
        let http = FakeHTTP()
        try http.on("\(base)/playlist/1", fixture: "deezer/error-not-found.json")
        try http.on("\(base)/playlist/2", fixture: "deezer/error-private.json")
        http.on("\(base)/playlist/3", .json("{\"error\":{\"type\":\"ParameterException\",\"message\":\"Wrong parameter\",\"code\":500}}"))
        http.on("\(base)/playlist/4", .json("<html>maintenance</html>"))
        http.on("\(base)/playlist/5", .json("", status: 503))
        let reader = DeezerReader(http: http, identity: testIdentity, clock: TestClock().clock)
        await #expect(throws: ImportError.notFound) { _ = try await reader.playlist(id: "1") }
        // privata: si dice, e non si cerca un altro modo
        await #expect(throws: ImportError.notPublic) { _ = try await reader.playlist(id: "2") }
        await #expect(throws: ImportError.service(name: "Deezer", code: 500, message: "Wrong parameter")) { _ = try await reader.playlist(id: "3") }
        await #expect(throws: ImportError.shapeChanged("the answer is not a JSON object")) { _ = try await reader.playlist(id: "4") }
        await #expect(throws: ImportError.http(status: 503, url: "\(base)/playlist/5")) { _ = try await reader.playlist(id: "5") }
        await #expect(throws: ImportError.invalidID("12/../3")) { _ = try await reader.playlist(id: "12/../3") }
    }

    @Test func quotaFinitaSiAspettaESiRiprovaUnaVolta() async throws {
        let http = FakeHTTP()
        let clock = TestClock()
        let quota = FakeHTTP.Reply(body: try Fixture.data("deezer/error-quota.json"))
        http.on("\(base)/playlist/908622995", quota, FakeHTTP.Reply(body: try Fixture.data("deezer/playlist-whole.json")))
        let reader = DeezerReader(http: http, identity: testIdentity, clock: clock.clock)
        let playlist = try await reader.playlist(id: "908622995")
        #expect(playlist.items.count == 5)
        #expect(clock.sleeps.contains(5) && http.urls.count == 2)

        // se la quota resta finita anche dopo l'attesa, ci si ferma
        let stuck = FakeHTTP()
        stuck.on("\(base)/playlist/908622995", quota)
        let waiting = TestClock()
        await #expect(throws: ImportError.rateLimited(retryAfter: 5)) {
            _ = try await DeezerReader(http: stuck, identity: testIdentity, clock: waiting.clock).playlist(id: "908622995")
        }
        #expect(stuck.urls.count == 2 && waiting.sleeps.filter { $0 == 5 }.count == 1)
    }

    @Test func nonPiùDiOttoRichiesteAlSecondo() async throws {
        let http = FakeHTTP()
        let clock = TestClock()
        try http.on("\(base)/track/3135556", fixture: "deezer/track.json")
        let reader = DeezerReader(http: http, identity: testIdentity, clock: clock.clock)
        let start = clock.now
        for _ in 0..<17 { _ = try await reader.track(id: "3135556") }
        // diciassette richieste: sedici intervalli da un ottavo di secondo
        #expect(abs((clock.now - start) - 2.0) < 0.0001)
        #expect(clock.sleeps.allSatisfy { $0 <= 0.125 + 0.0001 })

        // anche partendo tutte insieme restano distanziate
        let burst = TestClock()
        let parallel = DeezerReader(http: http, identity: testIdentity, clock: burst.clock)
        let begin = burst.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<9 { group.addTask { _ = try await parallel.track(id: "3135556") } }
            try await group.waitForAll()
        }
        #expect(burst.now - begin >= 1.0 - 0.0001)
    }

    @Test func albumArtistaEBrano() async throws {
        let http = FakeHTTP()
        try http.on("\(base)/album/302127", fixture: "deezer/album.json")
        try http.on("\(base)/artist/27", fixture: "deezer/artist.json")
        try http.on("\(base)/track/3135556", fixture: "deezer/track.json")
        let reader = DeezerReader(http: http, identity: testIdentity, clock: TestClock().clock)

        let album = try await reader.album(id: "302127")
        #expect(album.kind == .albums && album.name == "Discovery" && album.count == 1)
        #expect(album.albums == [ImportedAlbum(title: "Discovery", artist: "Daft Punk", trackCount: 3, releaseDate: "2001-03-07", upc: "724384960650",
                                               sourceService: "deezer", sourceID: "302127", sourceURL: URL(string: "https://www.deezer.com/album/302127"))])
        #expect(album.items.map(\.title) == ["One More Time", "Aerodynamic", "Harder, Better, Faster, Stronger"])
        // i brani di un album non portano il codice ISRC: resta l'identificativo
        #expect(album.items.allSatisfy { $0.album == "Discovery" && $0.isrc == nil && $0.sourceID != nil })

        let artist = try await reader.artist(id: "27")
        #expect(artist.kind == .artists && artist.artists.map(\.name) == ["Daft Punk"] && artist.artists[0].sourceID == "27")

        let track = try await reader.track(id: "3135556")
        #expect(track.title == "Harder, Better, Faster, Stronger" && track.isrc == "GBDUW0000059" && track.durationMs == 226_000)
    }

    @Test func profiloPubblico() async throws {
        let http = FakeHTTP()
        try http.on("\(base)/user/1687950/playlists?index=0&limit=100", fixture: "deezer/user-playlists.json")
        try http.on("\(base)/playlist/908622995", fixture: "deezer/playlist-whole.json")
        try http.on("\(base)/playlist/1111111111", fixture: "deezer/playlist-loved-empty.json")
        try http.on("\(base)/playlist/2222222222", fixture: "deezer/error-private.json")
        let importer = LinkImporter(http: http, identity: testIdentity, clock: TestClock().clock)

        let bundle = try await importer.read("https://www.deezer.com/it/profile/1687950")
        #expect(bundle.collections.map(\.name) == ["En mode 60", "Loved Tracks"])
        #expect(bundle.collections.map(\.kind) == [.playlist, .liked])
        // la playlist privata non ferma le altre: diventa un avviso
        #expect(bundle.warnings.count == 1 && bundle.warnings[0].hasPrefix("Hidden: could not be read"))
    }

    @Test func linkDiUnBranoEDiUnAlbum() async throws {
        let http = FakeHTTP()
        try http.on("\(base)/track/3135556", fixture: "deezer/track.json")
        try http.on("\(base)/album/302127", fixture: "deezer/album.json")
        let importer = LinkImporter(http: http, identity: testIdentity, clock: TestClock().clock)
        let single = try await importer.read("https://www.deezer.com/track/3135556")
        #expect(single.collections[0].items.count == 1 && single.collections[0].name == "Harder, Better, Faster, Stronger")
        let album = try await importer.read("deezer.com/us/album/302127")
        #expect(album.collections[0].kind == .albums && album.warnings.isEmpty)
    }
}
