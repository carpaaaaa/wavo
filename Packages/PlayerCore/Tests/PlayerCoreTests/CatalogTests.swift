import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCore
import PlayerModels

/// Le risposte sono quelle vere del 27 novembre 2026, accorciate (`Fixtures`).
@Suite struct DeezerCatalogTests {
    private func catalog(_ http: MockHTTP, clock: FakeClock = FakeClock()) -> DeezerCatalog {
        DeezerCatalog(http: http, identity: testIdentity, limiter: HostRateLimiter(now: clock.reader, sleep: clock.sleeper), sleep: clock.sleeper)
    }

    @Test func searchMapsTracksAlbumsAndArtists() async throws {
        let http = MockHTTP()
        try http.on("/search?q=", fixture: "deezer_search.json")
        try http.on("/search/album?q=", fixture: "deezer_search_album.json")
        try http.on("/search/artist?q=", fixture: "deezer_search_artist.json")
        let results = try await catalog(http).search("daft punk get lucky", limit: 2)

        #expect(results.tracks.count == 2)
        let first = results.tracks[0]
        // col codice ISRC la chiave è il codice
        #expect(first.key == "isrc:USQX91300809")
        #expect(first.isrc == "USQX91300809")
        #expect(first.title == "Get Lucky (Radio Edit - feat. Pharrell Williams and Nile Rodgers)")
        #expect(first.artists == [ArtistRef(name: "Daft Punk", id: "dz:27")])
        #expect(first.album == AlbumRef(title: "Get Lucky (Radio Edit - feat. Pharrell Williams and Nile Rodgers)", id: "dz:6516139"))
        #expect(first.durationMs == 248_000)
        #expect(first.explicit == false)
        #expect(first.refs == ["deezer": "66609426"])
        // la copertina più grande che c'è
        #expect(first.artwork?.absoluteString.contains("1000x1000") == true)
        #expect(first.preview?.host == "cdnt-preview.dzcdn.net")
        // senza codice la chiave è quella del catalogo
        let second = results.tracks[1]
        #expect(second.key == "dz:67238735")
        #expect(second.isrc == nil)

        #expect(results.albums.first?.id == "dz:6575789")
        #expect(results.albums.first?.title == "Random Access Memories")
        #expect(results.albums.first?.artists == [ArtistRef(name: "Daft Punk", id: "dz:27")])
        #expect(results.albums.first?.trackCount == 13)
        #expect(results.albums.first?.kind == "album")
        #expect(results.albums.first?.tracks == nil)
        #expect(results.artists.first == Artist(id: "dz:27", name: "Daft Punk",
                                                image: URL(string: "https://cdn-images.dzcdn.net/images/artist/638e69b9caaf9f9f3f8826febea7b543/1000x1000-000000-80-0-0.jpg"),
                                                fans: 5_245_187, refs: ["deezer": "27"]))

        // tre domande, col limite e le parole giuste, e ognuna si presenta
        #expect(http.requests.count == 3)
        #expect(http.requests.allSatisfy { $0.url?.host == "api.deezer.com" })
        #expect(http.requests.allSatisfy { $0.url?.query?.contains("q=daft%20punk%20get%20lucky") == true && $0.url?.query?.contains("limit=2") == true })
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent })
    }

    @Test func anAlbumComesWithItsTracks() async throws {
        let http = MockHTTP()
        try http.on("/album/6575789", fixture: "deezer_album.json")
        // l'identificativo si accetta col prefisso o senza
        for id in ["dz:6575789", "6575789"] {
            let album = try await catalog(http).album(id: id)
            #expect(album.id == "dz:6575789")
            #expect(album.title == "Random Access Memories")
            #expect(album.year == 2013)
            #expect(album.trackCount == 13)
            #expect(album.kind == "album")
            #expect(album.artists == [ArtistRef(name: "Daft Punk", id: "dz:27")])
            #expect(album.refs == ["deezer": "6575789"])
            let tracks = try #require(album.tracks)
            #expect(tracks.count == 3)
            #expect(tracks[0].title == "Give Life Back to Music")
            #expect(tracks[0].key == "dz:67238728")
            #expect(tracks[0].durationMs == 274_000)
            // il terzo brano non ripete l'album: prende titolo e copertina da quello che lo contiene
            #expect(tracks[2].album == AlbumRef(title: "Random Access Memories", id: "dz:6575789"))
            #expect(tracks[2].artwork == album.artwork)
            #expect(tracks[2].artwork != nil)
        }
        #expect(http.requests.last?.url?.absoluteString == "https://api.deezer.com/album/6575789")
    }

    @Test func artistPagesMap() async throws {
        let http = MockHTTP()
        try http.on("/artist/27", fixture: "deezer_artist.json")
        try http.on("/artist/27/top", fixture: "deezer_top.json")
        try http.on("/artist/27/albums", fixture: "deezer_artist_albums.json")
        try http.on("/artist/27/related", fixture: "deezer_related.json")
        let deezer = catalog(http)

        let artist = try await deezer.artist(id: "dz:27")
        #expect(artist.name == "Daft Punk" && artist.fans == 5_245_187 && artist.id == "dz:27")

        let top = try await deezer.artistTopTracks(id: "dz:27", limit: 2)
        #expect(top.count == 2)
        #expect(top[0].title == "Instant Crush (feat. Julian Casablancas)")
        // qui il catalogo dice tutti quelli che hanno contribuito, non solo il primo artista
        #expect(top[0].artists.first == ArtistRef(name: "Daft Punk", id: "dz:27"))
        #expect(top[0].artists.count >= 1)
        #expect(http.requests.last?.url?.absoluteString == "https://api.deezer.com/artist/27/top?limit=2")

        let albums = try await deezer.artistAlbums(id: "27")
        #expect(albums.count == 2)
        #expect(albums[0].id == "dz:494309801" && albums[0].year == 2023 && albums[0].kind == "album")

        let related = try await deezer.relatedArtists(id: "dz:27")
        #expect(related.first?.name == "Justice" && related.first?.id == "dz:6404")
    }

    @Test func aTrackByISRCAndTheChart() async throws {
        let http = MockHTTP()
        try http.on("/track/isrc:USQX91300108", fixture: "deezer_track.json")
        try http.on("/chart", fixture: "deezer_chart.json")
        let deezer = catalog(http)

        // il codice si pulisce prima di finire nell'indirizzo
        let track = try #require(try await deezer.track(isrc: "us-qx9-13-00108"))
        #expect(track.key == "isrc:USQX91300108")
        #expect(track.title == "Get Lucky (feat. Pharrell Williams and Nile Rodgers)")
        #expect(track.durationMs == 367_000)
        #expect(track.album?.title == "Random Access Memories")
        #expect(track.artists.map(\.name).contains("Daft Punk"))
        #expect(track.artists.count > 1)
        #expect(http.requests.last?.url?.absoluteString == "https://api.deezer.com/track/isrc:USQX91300108")
        // un codice che non è un ISRC non parte nemmeno
        #expect(try await deezer.track(isrc: "../chart") == nil)
        #expect(http.requests.count == 1)

        let charts = try await deezer.charts()
        #expect(charts.tracks.count == 2 && charts.albums.count == 2 && charts.artists.count == 2)
        #expect(charts.tracks[0].explicit == true)
        #expect(charts.albums[0].artists.first?.name == "Pomme")
    }

    @Test func errorsHideInsideASuccessfulAnswer() async throws {
        let http = MockHTTP()
        try http.on("api.deezer.com", fixture: "deezer_error.json")
        let deezer = catalog(http)
        // «no data» con stato 200: per un album è «non trovato», per un codice ISRC è «non c'è»
        await #expect(throws: CatalogError.notFound) { try await deezer.album(id: "dz:1") }
        #expect(try await deezer.track(isrc: "ITABC2600001") == nil)
        #expect(try await deezer.track(id: "dz:0") == nil)
        // un identificativo che non è un numero non diventa un indirizzo
        await #expect(throws: CatalogError.notFound) { try await deezer.album(id: "dz:../chart") }

        let other = MockHTTP()
        other.on("api.deezer.com", body: #"{"error":{"type":"OAuthException","message":"Invalid OAuth access token.","code":300}}"#)
        await #expect(throws: CatalogError.provider(code: 300, message: "Invalid OAuth access token.")) { try await catalog(other).charts() }

        let down = MockHTTP()
        down.on("api.deezer.com", status: 503)
        await #expect(throws: HTTPError.status(503)) { try await catalog(down).charts() }
    }

    @Test func theQuotaErrorWaitsAndRetriesOnce() async throws {
        let quota = #"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#
        let http = MockHTTP()
        http.on("/artist/27", body: quota)
        try http.on("/artist/27", fixture: "deezer_artist.json")
        let clock = FakeClock()
        let artist = try await catalog(http, clock: clock).artist(id: "27")
        #expect(artist.name == "Daft Punk")
        #expect(http.requests.count == 2)
        // ha aspettato almeno il tempo detto, più un po' a caso
        #expect(clock.slept.count == 1)
        #expect(clock.slept[0] >= 1.5 && clock.slept[0] <= 2.0)

        // se il servizio insiste, una volta sola: poi l'errore torna a chi ha chiesto
        let stubborn = MockHTTP()
        stubborn.on("/artist/27", body: quota)
        await #expect(throws: CatalogError.quota) { try await catalog(stubborn).artist(id: "27") }
        #expect(stubborn.requests.count == 2)
    }

    @Test func itKeepsToFortyFiveRequestsInFiveSeconds() async throws {
        let http = MockHTTP()
        try http.on("/artist/27", fixture: "deezer_artist.json")
        let clock = FakeClock()
        let deezer = catalog(http, clock: clock)
        for _ in 0..<91 { _ = try await deezer.artist(id: "27") }
        // 45 subito, 45 dopo cinque secondi, la novantunesima dopo dieci: sotto le 50 ogni 5 secondi di Deezer
        #expect(abs(clock.slept.reduce(0, +) - 10) < 1e-9)
    }

    @Test func recordTypesUseTheSharedNames() throws {
        #expect(DeezerCatalog.kind("compile") == "compilation")
        #expect(DeezerCatalog.kind("single") == "single" && DeezerCatalog.kind("ep") == "ep" && DeezerCatalog.kind(nil) == nil)
        let raw = try JSONDecoder().decode(DeezerCatalog.DZAlbum.self, from: Data(#"{"id":"12","title":"Il meglio","record_type":"compile","nb_tracks":20}"#.utf8))
        // gli identificativi scritti come testo si leggono come quelli scritti come numero
        #expect(DeezerCatalog.album(raw) == Album(id: "dz:12", title: "Il meglio", artists: [], trackCount: 20, kind: "compilation", refs: ["deezer": "12"]))
    }

    @Test func enrichFetchesTheCodeWhenTheSearchDidNotGiveIt() async throws {
        let http = MockHTTP()
        try http.on("/search?q=", fixture: "deezer_search.json")
        try http.on("/track/67238735", fixture: "deezer_track.json")
        let deezer = catalog(http)
        let found = try await deezer.searchTracks("get lucky", limit: 2)
        #expect(http.requests.count == 1)
        // chi ha già il codice resta com'è, senza altre richieste
        #expect(try await deezer.enrich(found[0]) == found[0])
        #expect(http.requests.count == 1)
        // chi non lo ha viene riletto: arriva il codice, e la chiave diventa quella buona
        let enriched = try await deezer.enrich(found[1])
        #expect(enriched.isrc == "USQX91300108")
        #expect(enriched.key == "isrc:USQX91300108")
        #expect(enriched.refs["deezer"] == "67238735")
        #expect(http.requests.last?.url?.absoluteString == "https://api.deezer.com/track/67238735")
        // un brano che il catalogo non conosce torna com'è
        let stranger = Invented.track()
        #expect(try await deezer.enrich(stranger) == stranger)
    }
}

@Suite struct ITunesCatalogTests {
    private func catalog(_ http: MockHTTP, clock: FakeClock = FakeClock()) -> ITunesCatalog {
        ITunesCatalog(http: http, identity: testIdentity, country: "US", limiter: HostRateLimiter(now: clock.reader, sleep: clock.sleeper), sleep: clock.sleeper)
    }

    @Test func searchMapsSongsAlbumsAndArtists() async throws {
        let http = MockHTTP()
        try http.on("entity=song", fixture: "itunes_search_song.json")
        try http.on("entity=album", fixture: "itunes_search_album.json")
        try http.on("entity=musicArtist", fixture: "itunes_search_artist.json")
        let results = try await catalog(http).search("daft punk get lucky", limit: 2)

        let song = try #require(results.tracks.first)
        // qui non ci sono codici ISRC: la chiave è quella del catalogo
        #expect(song.key == "it:617154366")
        #expect(song.isrc == nil)
        #expect(song.title == "Get Lucky")
        #expect(song.artists == [ArtistRef(name: "Daft Punk, Pharrell Williams & Nile Rodgers", id: "it:5468295")])
        #expect(song.album == AlbumRef(title: "Random Access Memories", id: "it:617154241"))
        #expect(song.durationMs == 369_629)
        #expect(song.explicit == false)
        #expect(song.refs == ["itunes": "617154366"])
        #expect(song.preview?.pathExtension == "m4a")
        // la copertina da 100 punti diventa da 600
        #expect(song.artwork?.absoluteString.hasSuffix("/600x600bb.jpg") == true)
        #expect(song.artwork?.absoluteString.contains("100x100") == false)

        let album = try #require(results.albums.first)
        #expect(album.id == "it:617154241" && album.title == "Random Access Memories" && album.year == 2013)
        #expect(album.trackCount == 14 && album.kind == "album")
        #expect(album.artwork?.absoluteString.hasSuffix("/600x600bb.jpg") == true)
        #expect(results.artists.first == Artist(id: "it:5468295", name: "Daft Punk", refs: ["itunes": "5468295"]))

        #expect(http.requests.count == 3)
        let address = http.requests[0].url?.absoluteString ?? ""
        #expect(address.hasPrefix("https://itunes.apple.com/search?"))
        #expect(address.contains("term=daft%20punk%20get%20lucky") && address.contains("media=music") && address.contains("limit=2") && address.contains("country=US"))
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent })
    }

    @Test func lookupsGiveAlbumsWithTracksAndArtistPages() async throws {
        let http = MockHTTP()
        try http.on("id=617154241", fixture: "itunes_lookup_album.json")
        try http.on("id=5468295", fixture: "itunes_lookup_artist.json")
        let itunes = catalog(http)

        let album = try await itunes.album(id: "it:617154241")
        #expect(album.title == "Random Access Memories")
        let tracks = try #require(album.tracks)
        #expect(tracks.count == 3)
        #expect(tracks[0].title == "Give Life Back to Music" && tracks[0].key == "it:617154353")
        #expect(http.requests.last?.url?.absoluteString.contains("/lookup?id=617154241&media=music&entity=song") == true)

        let artist = try await itunes.artist(id: "5468295")
        #expect(artist == Artist(id: "it:5468295", name: "Daft Punk", refs: ["itunes": "5468295"]))
        let albums = try await itunes.artistAlbums(id: "it:5468295")
        #expect(albums.count == 2)
        #expect(albums.allSatisfy { $0.id.hasPrefix("it:") && !$0.title.isEmpty })
    }

    @Test func whatItCannotDoItSays() async throws {
        let http = MockHTTP()
        http.on("itunes.apple.com", body: #"{"resultCount":0,"results":[]}"#)
        let itunes = catalog(http)
        await #expect(throws: CatalogError.unsupported) { try await itunes.charts() }
        #expect(try await itunes.track(isrc: "USQX91300108") == nil)
        #expect(try await itunes.relatedArtists(id: "it:5468295").isEmpty)
        // niente richieste per le cose che non sa fare
        #expect(http.requests.isEmpty)
        // una scheda vuota è «non trovato»
        await #expect(throws: CatalogError.notFound) { try await itunes.album(id: "it:1") }
        await #expect(throws: CatalogError.notFound) { try await itunes.album(id: "it:abc") }
        // e una ricerca vuota è solo vuota
        #expect(try await itunes.searchTracks("niente", limit: 5).isEmpty)
    }

    @Test func refusalsAreAQuotaError() async {
        let http = MockHTTP()
        http.on("itunes.apple.com", status: 403)
        await #expect(throws: CatalogError.quota) { try await catalog(http).searchTracks("x", limit: 1) }
    }

    @Test func itKeepsToFifteenRequestsAMinute() async throws {
        let http = MockHTTP()
        http.on("itunes.apple.com", body: #"{"resultCount":0,"results":[]}"#)
        let clock = FakeClock()
        let itunes = catalog(http, clock: clock)
        for _ in 0..<16 { _ = try await itunes.searchTracks("x", limit: 1) }
        // quindici subito, la sedicesima un minuto dopo la prima
        #expect(clock.slept.count == 1)
        #expect(abs(clock.slept[0] - 60) < 1e-9)
    }

    @Test func refreshRereadsATrack() async throws {
        let http = MockHTTP()
        try http.on("id=617154366", fixture: "itunes_search_song.json")
        let old = Invented.track("Get Lucky", artist: "Daft Punk", key: "it:617154366", refs: ["itunes": "617154366"])
        let fresh = try #require(try await catalog(http).refresh(old))
        #expect(fresh.preview != nil)
        #expect(fresh.key == "it:617154366")
        #expect(try await catalog(http).refresh(Invented.track()) == nil)
    }
}

/// Un catalogo finto: risponde con quello che gli si dà, o fallisce.
private struct StubCatalog: CatalogProvider {
    let id: String
    let idPrefix: String
    var fails = false
    var tracks: [Track] = []
    var supportsCharts = true
    let asked = Counter()

    private func check(_ what: String) throws {
        asked.hit(what)
        if fails { throw HTTPError.status(503) }
    }

    func search(_ query: String, limit: Int) async throws -> SearchResults {
        try check("search")
        return SearchResults(tracks: tracks)
    }

    func album(id albumID: String) async throws -> Album {
        try check("album \(albumID)")
        return Album(id: prefixed(bare(albumID)), title: "Album di \(id)", artists: [])
    }

    func artist(id artistID: String) async throws -> Artist {
        try check("artist \(artistID)")
        return Artist(id: prefixed(bare(artistID)), name: "Artista di \(id)")
    }

    func artistTopTracks(id artistID: String, limit: Int) async throws -> [Track] {
        try check("top")
        return tracks
    }

    func artistAlbums(id artistID: String) async throws -> [Album] {
        try check("albums")
        return []
    }

    func charts() async throws -> Charts {
        try check("charts")
        if !supportsCharts { throw CatalogError.unsupported }
        return Charts(tracks: tracks)
    }

    func refresh(_ track: Track) async throws -> Track? {
        try check("refresh")
        guard track.refs[id] != nil else { return nil }
        var fresh = track
        fresh.isrc = "ITABC2600001"
        return fresh
    }
}

@Suite struct CatalogRouterTests {
    private let one = Invented.track("Uno"), two = Invented.track("Due")

    @Test func thePrimaryAnswersWhenItCan() async throws {
        let primary = StubCatalog(id: "primo", idPrefix: "dz", tracks: [one]), secondary = StubCatalog(id: "secondo", idPrefix: "it", tracks: [two])
        let router = CatalogRouter(primary: primary, secondary: secondary)
        #expect(try await router.search("x", limit: 5).tracks == [one])
        #expect(try await router.charts().tracks == [one])
        #expect(secondary.asked.value == 0)
        #expect(router.id == "primo" && router.idPrefix == "dz")
    }

    @Test func theSecondaryTakesOverOnFailure() async throws {
        let primary = StubCatalog(id: "primo", idPrefix: "dz", fails: true, tracks: [one]), secondary = StubCatalog(id: "secondo", idPrefix: "it", tracks: [two])
        let router = CatalogRouter(primary: primary, secondary: secondary)
        #expect(try await router.search("x", limit: 5).tracks == [two])
        #expect(try await router.searchTracks("x", limit: 5) == [two])
        #expect(try await router.artistTopTracks(id: "27", limit: 3) == [two])
        #expect(primary.asked.value == 3 && secondary.asked.value == 3)
    }

    @Test func whenBothFailTheFirstErrorComesBack() async {
        let primary = StubCatalog(id: "primo", idPrefix: "dz", fails: true), secondary = StubCatalog(id: "secondo", idPrefix: "it", supportsCharts: false)
        let router = CatalogRouter(primary: primary, secondary: secondary)
        await #expect(throws: HTTPError.status(503)) { try await router.charts() }
        // senza un secondo catalogo, l'errore del primo
        await #expect(throws: HTTPError.status(503)) { try await CatalogRouter(primary: primary).search("x", limit: 1) }
    }

    @Test func anIdentifierGoesToTheCatalogThatOwnsIt() async throws {
        let primary = StubCatalog(id: "primo", idPrefix: "dz"), secondary = StubCatalog(id: "secondo", idPrefix: "it")
        let router = CatalogRouter(primary: primary, secondary: secondary)
        // un identificativo del secondo catalogo non passa dal primo
        #expect(try await router.album(id: "it:617154241").id == "it:617154241")
        #expect(primary.asked.value == 0)
        #expect(try await router.artist(id: "dz:27").id == "dz:27")
        #expect(secondary.asked.log == ["album it:617154241"])
        // e se il suo catalogo non risponde, chiederlo all'altro non servirebbe: torna l'errore
        let broken = CatalogRouter(primary: StubCatalog(id: "primo", idPrefix: "dz", fails: true), secondary: secondary)
        await #expect(throws: HTTPError.status(503)) { try await broken.album(id: "dz:1") }
        #expect(secondary.asked.value == 1)
        // senza prefisso si prova il primo e poi il secondo
        #expect(try await broken.album(id: "42").id == "it:42")
    }

    @Test func refreshAsksWhoKnowsTheTrack() async throws {
        let primary = StubCatalog(id: "primo", idPrefix: "dz"), secondary = StubCatalog(id: "secondo", idPrefix: "it")
        let router = CatalogRouter(primary: primary, secondary: secondary)
        let known = Invented.track(refs: ["secondo": "9"])
        #expect(try await router.refresh(known)?.isrc == "ITABC2600001")
        // prima chi ne porta il riferimento
        #expect(secondary.asked.log == ["refresh"] && primary.asked.value == 0)
        #expect(try await router.refresh(Invented.track()) == nil)
        // `enrich` passa da lì
        #expect(try await router.enrich(known).isrc == "ITABC2600001")
    }
}
