import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCore
import PlayerModels

/// Un catalogo finto per le anteprime.
private struct PreviewCatalog: CatalogProvider {
    let id = "catalogo"
    let idPrefix = "ct"
    var refreshed: Track?
    var hits: [Track] = []
    let asked = Counter()

    func search(_ query: String, limit: Int) async throws -> SearchResults {
        asked.hit("search \(query)")
        return SearchResults(tracks: hits)
    }
    func album(id: String) async throws -> Album { throw CatalogError.notFound }
    func artist(id: String) async throws -> Artist { throw CatalogError.notFound }
    func artistTopTracks(id: String, limit: Int) async throws -> [Track] { [] }
    func artistAlbums(id: String) async throws -> [Album] { [] }
    func refresh(_ track: Track) async throws -> Track? {
        asked.hit("refresh")
        return refreshed
    }
}

@Suite struct PreviewSourceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let lasting = URL(string: "https://audio.example.org/anteprime/luce.m4a")!
    /// Un'anteprima con la scadenza nell'indirizzo, come quelle vere.
    private func expiring(_ offset: TimeInterval) -> URL {
        URL(string: "https://anteprime.example.org/api/1/1/a/b/c/0/abc.mp3?hdnea=exp=\(Int(1_800_000_000 + offset))~acl=/api/1/1/a/b/c/0/abc.mp3*~data=user_id=0~hmac=0000")!
    }

    @Test func theTrackPreviewIsUsedAndFlagged() async throws {
        let source = PreviewSource(now: { now })
        let playable = try #require(try await source.resolve(Invented.track(preview: lasting)))
        #expect(playable.url == lasting)
        #expect(playable.isPreview)
        #expect(playable.sourceID == "preview")
        #expect(playable.durationMs == 30_000)
        #expect(playable.mime == "audio/mp4")
        #expect(source.isPreviewOnly)
        // senza anteprima e senza catalogo non c'è niente da dare
        #expect(try await source.resolve(Invented.track()) == nil)
        // e non ha un catalogo suo da cercare
        #expect(try await source.search("luce", limit: 5).isEmpty)
    }

    /// Un brano arrivato da un amico o dal server con un'anteprima che non è https: non si suona.
    @Test func aPreviewThatIsNotHttpsIsNotPlayed() async throws {
        let source = PreviewSource(now: { now })
        for indirizzo in ["file:///dev/zero", "file:///Users/someone/Music/a.m4a", "http://audio.example.org/a.m4a", "https:///a.m4a"] {
            #expect(try await source.resolve(Invented.track(preview: URL(string: indirizzo)!)) == nil, "\(indirizzo)")
        }
    }

    @Test func expiryIsReadFromTheAddress() {
        #expect(PreviewSource.isExpired(expiring(-10), at: now))
        // scade fra mezzo minuto: troppo poco per cominciare a suonarla
        #expect(PreviewSource.isExpired(expiring(30), at: now))
        #expect(!PreviewSource.isExpired(expiring(600), at: now))
        #expect(!PreviewSource.isExpired(lasting, at: now))
    }

    @Test func anExpiredPreviewIsReadAgainFromTheCatalogue() async throws {
        var fresh = Invented.track(preview: expiring(900))
        fresh.isrc = "ITABC2600001"
        let catalog = PreviewCatalog(refreshed: fresh)
        let source = PreviewSource(catalog: catalog, now: { now })
        let playable = try #require(try await source.resolve(Invented.track(preview: expiring(-3600))))
        #expect(playable.url == expiring(900))
        #expect(playable.mime == "audio/mpeg")
        #expect(catalog.asked.log == ["refresh"])
        // una ancora buona non disturba il catalogo
        _ = try await source.resolve(Invented.track(preview: expiring(600)))
        #expect(catalog.asked.value == 1)
    }

    @Test func withoutAPreviewTheCatalogueIsSearchedAndOnlyTheSameRecordingCounts() async throws {
        let live = Invented.track("Luce bianca (Live)", seconds: 131, preview: URL(string: "https://audio.example.org/live.m4a"))
        let other = Invented.track("Luce bianca", artist: "Altri", seconds: 125, preview: URL(string: "https://audio.example.org/altri.m4a"))
        let silent = Invented.track("Luce bianca", seconds: 125)
        let right = Invented.track("Luce bianca (feat. Mare)", seconds: 126, preview: lasting)
        let catalog = PreviewCatalog(hits: [live, other, silent, right])
        let playable = try await PreviewSource(catalog: catalog, now: { now }).resolve(Invented.track())
        #expect(playable?.url == lasting)
        #expect(catalog.asked.log == ["refresh", "search Luce bianca Le Onde"])
        // se c'è solo la versione dal vivo, meglio niente
        let onlyLive = PreviewCatalog(hits: [live, other])
        #expect(try await PreviewSource(catalog: onlyLive, now: { now }).resolve(Invented.track()) == nil)
    }
}

@Suite struct AudiusSourceTests {
    private func network(host: String = "https://api.audius.co") throws -> MockHTTP {
        let http = MockHTTP()
        http.on("https://api.audius.co", body: #"{"data":["\#(host)"],"env":"prod"}"#)
        try http.on("/v1/tracks/search?query=", fixture: "audius_search.json")
        return http
    }

    @Test func theHostIsDiscoveredOnceAndRemembered() async throws {
        let http = try network(host: "https://nodo.example.org/")
        let source = AudiusSource(http: http, identity: testIdentity)
        _ = try await source.search("lofi", limit: 3)
        _ = try await source.search("lofi", limit: 3)
        #expect(http.requests.map { $0.url?.absoluteString ?? "" } == [
            "https://api.audius.co",
            "https://nodo.example.org/v1/tracks/search?query=lofi&app_name=ProvaLettore&limit=3",
            "https://nodo.example.org/v1/tracks/search?query=lofi&app_name=ProvaLettore&limit=3",
        ])
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent })
    }

    @Test func theRealDiscoveryAnswerReads() async throws {
        let http = MockHTTP()
        try http.on("https://api.audius.co", fixture: "audius_hosts.json")
        try http.on("/v1/tracks/search?query=", fixture: "audius_search.json")
        _ = try await AudiusSource(http: http, identity: testIdentity).search("lofi", limit: 3)
        #expect(http.requests.last?.url?.host == "api.audius.co")
    }

    @Test func withoutDiscoveryItFallsBackToTheMainHost() async throws {
        let http = MockHTTP()
        http.on("https://api.audius.co", status: 500)
        try http.on("/v1/tracks/search?query=", fixture: "audius_search.json")
        let tracks = try await AudiusSource(http: http, identity: testIdentity).search("lofi", limit: 3)
        #expect(tracks.count == 2)
        #expect(http.requests.last?.url?.host == "api.audius.co")
    }

    @Test func itsOwnCatalogueMaps() async throws {
        let tracks = try await AudiusSource(http: try network(), identity: testIdentity).search("lofi", limit: 3)
        // tre risposte, ma la prima non si può sentire (il nodo dice che l'audio non c'è)
        #expect(tracks.count == 2)
        let first = tracks[0]
        #expect(first.key == "au:YmJWK")
        #expect(first.title == "kirbytape mix vol. 13 - lofi house edition")
        #expect(first.artists == [ArtistRef(name: "omgkirby", id: "au:QN9QR")])
        #expect(first.durationMs == 1_690_000)
        #expect(first.refs == ["audius": "YmJWK"])
        #expect(first.artwork?.absoluteString.hasSuffix("/1000x1000.jpg") == true)
        #expect(first.isrc == nil)
    }

    @Test func aTrackOfItsOwnResolvesWithoutSearching() async throws {
        let http = try network()
        let source = AudiusSource(http: http, identity: testIdentity)
        let own = Invented.track("kirbytape mix vol. 13 - lofi house edition", artist: "omgkirby", seconds: 1690, key: "au:YmJWK")
        let playable = try #require(try await source.resolve(own))
        #expect(playable.url.absoluteString == "https://api.audius.co/v1/tracks/YmJWK/stream?app_name=ProvaLettore")
        #expect(playable.sourceID == "audius" && !playable.isPreview)
        #expect(playable.durationMs == 1_690_000)
        #expect(http.count("/v1/tracks/search") == 0)
        // il riferimento è l'identificativo, e da quello si rifà l'indirizzo
        #expect(source.reference(for: playable) == "YmJWK")
        #expect(try await source.playable(reference: "YmJWK", track: own)?.url == playable.url)
        #expect(try await source.playable(reference: "../x", track: own) == nil)
    }

    @Test func aTrackFromElsewhereIsAcceptedOnlyIfItIsTheSameRecording() async throws {
        let source = AudiusSource(http: try network(), identity: testIdentity)
        // stesso titolo, stesso artista, stessa durata
        let same = Invented.track("kirbytape mix vol. 13 - lofi house edition", artist: "omgkirby", album: nil, seconds: 1691)
        #expect(try await source.resolve(same)?.url.absoluteString == "https://api.audius.co/v1/tracks/YmJWK/stream?app_name=ProvaLettore")
        // stesso titolo ma un'altra durata: è un'altra cosa
        let cut = Invented.track("kirbytape mix vol. 13 - lofi house edition", artist: "omgkirby", album: nil, seconds: 240)
        #expect(try await source.resolve(cut) == nil)
        #expect(try await source.resolve(Invented.track()) == nil)
        // quello che non si può sentire non si propone, anche se è lui
        let gone = Invented.track("Stars In The Sky - Lofi Beats", artist: "Lofi Beats", album: nil, seconds: 71)
        #expect(try await source.resolve(gone) == nil)
    }

    @Test func aFailedSearchForgetsTheHost() async throws {
        let http = MockHTTP()
        http.on("https://api.audius.co", body: #"{"data":["https://nodo.example.org"]}"#)
        http.on("nodo.example.org", status: 502)
        let source = AudiusSource(http: http, identity: testIdentity)
        await #expect(throws: HTTPError.status(502)) { try await source.search("lofi", limit: 3) }
        await #expect(throws: HTTPError.status(502)) { try await source.search("lofi", limit: 3) }
        // il nodo caduto non resta in memoria: alla seconda ricerca si chiede di nuovo quali ci sono
        #expect(http.requests.filter { $0.url?.absoluteString == "https://api.audius.co" }.count == 2)
    }
}

/// Un oggetto dell'archivio fatto a mano nella forma di quelli veri: due registrazioni in più formati, nomi di file
/// difficili, un file che non si può scaricare.
private let handmadeItem = """
{"metadata":{"identifier":"prova-oggetto","title":"Tetti","creator":["Le Onde","Mare"],"mediatype":"audio"},
 "files":[
  {"name":"disco 1/01 Luce%3A bianca #1.flac","source":"original","format":"Flac","length":"215.43","title":"Luce bianca","creator":"Le Onde","album":"Tetti","track":"1"},
  {"name":"disco 1/01 Luce%3A bianca #1.mp3","source":"derivative","format":"VBR MP3","original":"disco 1/01 Luce%3A bianca #1.flac","length":"03:35","title":"Luce bianca","creator":"Le Onde","album":"Tetti"},
  {"name":"disco 1/01 Luce%3A bianca #1_64kb.mp3","source":"derivative","format":"64Kbps MP3","original":"disco 1/01 Luce%3A bianca #1.flac","length":"03:35"},
  {"name":"disco 1/01 Luce%3A bianca #1.png","source":"derivative","format":"PNG","original":"disco 1/01 Luce%3A bianca #1.flac"},
  {"name":"02 Resta ancora.ogg","source":"original","format":"Ogg Vorbis","length":"1:01:02"},
  {"name":"02 Resta ancora_128.mp3","source":"derivative","format":"128Kbps MP3","original":"02 Resta ancora.ogg"},
  {"name":"03 Segreto.mp3","source":"original","format":"VBR MP3","length":"100","private":"true"},
  {"name":"prova-oggetto_meta.xml","source":"metadata","format":"Metadata"}
 ]}
"""

@Suite struct InternetArchiveSourceTests {
    private func network() throws -> MockHTTP {
        let http = MockHTTP()
        try http.on("/advancedsearch.php", fixture: "archive_search.json")
        try http.on("/metadata/freihoch2_2017-05-21_PodcastSpezial", fixture: "archive_metadata.json")
        // un oggetto che non esiste più: l'archivio risponde con un oggetto vuoto
        http.on("/metadata/FuselabPodcast23Deef", body: "{}")
        return http
    }

    @Test func searchReadsTheItemsAndPicksTheMP3() async throws {
        let http = try network()
        let tracks = try await InternetArchiveSource(http: http, identity: testIdentity).search("kevin macleod: (live)", limit: 5)
        #expect(tracks.count == 1)
        let track = tracks[0]
        // l'archivio ha il FLAC caricato e l'MP3 ricavato: di serie si prende l'MP3
        #expect(track.key == "ia:freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3")
        #expect(track.title == "freihoch2 Podcast Spezial")
        #expect(track.artists == [ArtistRef(name: "DJ Robb")])
        #expect(track.album == AlbumRef(title: "freihoch2 - Das Magazin fuer freie Musik in 2 freien Radios", id: "ia:freihoch2_2017-05-21_PodcastSpezial"))
        // la durata dell'MP3 è scritta «61:59»
        #expect(track.durationMs == 3_719_000)
        #expect(track.artwork?.absoluteString == "https://archive.org/services/img/freihoch2_2017-05-21_PodcastSpezial")
        #expect(track.refs == ["archive": "freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3"])

        // la domanda: le parole senza i segni che per l'archivio sono comandi, solo audio, i campi che servono
        let search = try #require(http.requests.first { $0.url?.path == "/advancedsearch.php" }?.url)
        let items = URLComponents(url: search, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.first { $0.name == "q" }?.value?.hasPrefix("(kevin macleod live) AND mediatype:audio AND (licenseurl:*") == true)
        #expect(items.first { $0.name == "fl[]" }?.value == "identifier,title,creator")
        #expect(items.first { $0.name == "rows" }?.value == "3")
        #expect(items.first { $0.name == "output" }?.value == "json")
        #expect(http.count("/metadata/") == 2)
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent })
    }

    @Test func flacOnlyWhenAsked() async throws {
        let source = InternetArchiveSource(http: try network(), identity: testIdentity, settings: .init(preferFLAC: true))
        let track = try #require(try await source.search("x", limit: 5).first)
        #expect(track.key.hasSuffix(".flac"))
        // la durata del FLAC è scritta in secondi
        #expect(track.durationMs == 3_719_510)
        let playable = try #require(try await source.resolve(track))
        #expect(playable.mime == "audio/flac")
    }

    @Test func resolveAcceptsOnlyTheSameRecording() async throws {
        let http = try network()
        let source = InternetArchiveSource(http: http, identity: testIdentity)
        let wanted = Invented.track("freihoch2 Podcast Spezial", artist: "DJ Robb", album: nil, seconds: 3720)
        let playable = try #require(try await source.resolve(wanted))
        #expect(playable.url.absoluteString == "https://archive.org/download/freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3")
        #expect(playable.sourceID == "archive" && playable.mime == "audio/mpeg" && playable.durationMs == 3_719_000)
        #expect(source.reference(for: playable) == "freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3")
        // un altro brano, anche se la ricerca dà gli stessi oggetti, no
        #expect(try await source.resolve(Invented.track()) == nil)
        // un brano che viene da qui non ha bisogno di ricerche
        let before = http.requests.count
        let own = try #require(try await source.resolve(Invented.track(key: "ia:prova-oggetto/disco 1/01 Luce bianca.mp3")))
        #expect(own.url.absoluteString == "https://archive.org/download/prova-oggetto/disco%201/01%20Luce%20bianca.mp3")
        #expect(http.requests.count == before)
    }

    @Test func eachRecordingGetsItsBestFileAndHardNamesAreEncoded() throws {
        let item = try JSONDecoder().decode(InternetArchiveSource.Item.self, from: Data(handmadeItem.utf8))
        let found = InternetArchiveSource.tracks(identifier: "prova-oggetto", item: item, preferFLAC: false)
        // due registrazioni: il file che non si può scaricare e le immagini non contano
        #expect(found.count == 2)
        // la prima: fra FLAC, MP3 variabile e MP3 a 64 kbit vince l'MP3 variabile; durata «03:35»
        #expect(found[0].track.title == "Luce bianca")
        #expect(found[0].track.artists == [ArtistRef(name: "Le Onde")])
        #expect(found[0].track.album?.title == "Tetti")
        #expect(found[0].track.durationMs == 215_000)
        #expect(found[0].mime == "audio/mpeg")
        // spazi, «#» e un «%» che era già nel nome: tutto codificato, la barra della cartella no
        #expect(found[0].url.absoluteString == "https://archive.org/download/prova-oggetto/disco%201/01%20Luce%253A%20bianca%20%231.mp3")
        #expect(found[0].track.key == "ia:prova-oggetto/disco 1/01 Luce%3A bianca #1.mp3")
        let source = InternetArchiveSource(http: MockHTTP(), identity: testIdentity)
        let playable = Playable(url: found[0].url, sourceID: "archive")
        #expect(source.reference(for: playable) == "prova-oggetto/disco 1/01 Luce%3A bianca #1.mp3")
        // la seconda: l'MP3 a 128 kbit ricavato passa davanti all'Ogg caricato; titolo dal nome del file, artista
        // dall'oggetto (il primo, se sono più d'uno), durata «1:01:02» presa dal file caricato
        #expect(found[1].track.title == "02 Resta ancora")
        #expect(found[1].track.artists == [ArtistRef(name: "Le Onde")])
        #expect(found[1].track.durationMs == 3_662_000)
        #expect(found[1].url.absoluteString.hasSuffix("/02%20Resta%20ancora_128.mp3"))

        // col FLAC preferito cambia solo la prima
        let lossless = InternetArchiveSource.tracks(identifier: "prova-oggetto", item: item, preferFLAC: true)
        #expect(lossless[0].url.absoluteString.hasSuffix(".flac") && lossless[0].mime == "audio/flac")
        #expect(lossless[0].track.durationMs == 215_430)
        #expect(lossless[1].url == found[1].url)
    }

    @Test func aReferenceRoundTrips() async throws {
        let source = InternetArchiveSource(http: MockHTTP(), identity: testIdentity)
        let track = Invented.track(seconds: 215)
        let playable = try #require(try await source.playable(reference: "prova-oggetto/disco 1/01 Luce%3A bianca #1.mp3", track: track))
        #expect(playable.url.absoluteString == "https://archive.org/download/prova-oggetto/disco%201/01%20Luce%253A%20bianca%20%231.mp3")
        #expect(playable.durationMs == 215_000 && playable.mime == "audio/mpeg")
        // un identificativo che non è dell'archivio non diventa un indirizzo
        #expect(try await source.playable(reference: "../../etc/x.mp3", track: track) == nil)
        #expect(try await source.playable(reference: "senza-file", track: track) == nil)
    }

    @Test func durationsAndFormats() {
        #expect(InternetArchiveSource.seconds("215.43") == 215.43)
        #expect(InternetArchiveSource.seconds("03:35") == 215)
        #expect(InternetArchiveSource.seconds("1:01:02") == 3662)
        #expect(InternetArchiveSource.seconds("") == nil)
        #expect(InternetArchiveSource.seconds("lungo") == nil)
        #expect(InternetArchiveSource.seconds(nil) == nil)
        #expect(InternetArchiveSource.seconds("0") == nil)
        // l'ordine dei formati
        let order = ["64Kbps MP3", "Flac", "Ogg Vorbis", "VBR MP3", "128Kbps MP3"].sorted {
            (InternetArchiveSource.rank($0, preferFLAC: false) ?? 9) < (InternetArchiveSource.rank($1, preferFLAC: false) ?? 9)
        }
        #expect(order == ["VBR MP3", "128Kbps MP3", "Ogg Vorbis", "64Kbps MP3", "Flac"])
        #expect(InternetArchiveSource.rank("24bit Flac", preferFLAC: true) == 0)
        #expect(InternetArchiveSource.rank("Spectrogram", preferFLAC: false) == nil)
        #expect(InternetArchiveSource.rank("Columbia Peaks", preferFLAC: false) == nil)
        #expect(InternetArchiveSource.isIdentifier("gd77-05-08.sbd_hicks"))
        #expect(!InternetArchiveSource.isIdentifier("a/b") && !InternetArchiveSource.isIdentifier(""))
    }

    @Test func aSearchWithOnlySymbolsDoesNotLeave() async {
        let http = MockHTTP()
        await #expect(throws: HTTPError.badURL) { try await InternetArchiveSource(http: http, identity: testIdentity).search("()*", limit: 3) }
        #expect(http.requests.isEmpty)
    }
}

private let subsonicSearch = """
{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.53.3","openSubsonic":true,
 "searchResult3":{"song":[
  {"id":"a1b2c3","parent":"al-1","isDir":false,"title":"Luce bianca","album":"Tetti","artist":"Le Onde","track":1,"year":2026,
   "coverArt":"mf-a1b2c3_66f0","size":8123456,"contentType":"audio/flac","suffix":"flac","duration":125,"bitRate":912,
   "path":"Le Onde/Tetti/01 - Luce bianca.flac","created":"2026-10-01T10:00:00Z","albumId":"al-1","artistId":"ar-1","type":"music",
   "isrc":["ITABC2600001"],"replayGain":{"trackGain":-7.2,"albumGain":-6.9}},
  {"id":42,"title":"Luce bianca (Live)","album":"Dal vivo","artist":"Le Onde","duration":131,"contentType":"audio/mpeg","suffix":"mp3"}
 ]}}}
"""

@Suite struct SubsonicSourceTests {
    private func source(_ http: MockHTTP, base: String = "https://musica.example.org") -> SubsonicSource {
        SubsonicSource(config: .init(baseURL: URL(string: base)!, username: "ada", password: "sesame"), http: http, identity: testIdentity,
                       salt: { "c19b2d" })
    }

    @Test func everyRequestCarriesTheSaltedToken() async throws {
        let http = MockHTTP()
        http.on("/rest/ping.view", body: #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.53.3","openSubsonic":true}}"#)
        #expect(try await source(http).ping())
        // la password non viaggia: viaggiano il sale e md5(password + sale)
        #expect(http.requests.first?.url?.absoluteString
                == "https://musica.example.org/rest/ping.view?u=ada&t=26719a1196d2a940705a59634eb18eab&s=c19b2d&v=1.16.1&c=ProvaLettore&f=json")
        #expect(http.requests.first?.url?.absoluteString.contains("sesame") == false)
    }

    @Test func wrongCredentialsAreAnErrorInsideASuccessfulAnswer() async {
        let http = MockHTTP()
        http.on("/rest/", body: #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Wrong username or password"}}}"#)
        await #expect(throws: SubsonicSource.Failure.server(code: 40, message: "Wrong username or password")) { try await source(http).ping() }
        await #expect(throws: SubsonicSource.Failure.server(code: 40, message: "Wrong username or password")) { try await source(http).search("x", limit: 3) }
        let down = MockHTTP()
        down.on("/rest/", status: 502)
        await #expect(throws: HTTPError.status(502)) { try await source(down).ping() }
        let odd = MockHTTP()
        odd.on("/rest/", body: "<html>non è il server</html>")
        await #expect(throws: SubsonicSource.Failure.badResponse) { try await source(odd).ping() }
    }

    @Test func searchMapsSongs() async throws {
        let http = MockHTTP()
        http.on("/rest/search3.view", body: subsonicSearch)
        let tracks = try await source(http).search("luce bianca", limit: 7)
        #expect(tracks.count == 2)
        // col codice ISRC la chiave è il codice; l'identificativo del server sta nei riferimenti
        #expect(tracks[0].key == "isrc:ITABC2600001")
        #expect(tracks[0].title == "Luce bianca" && tracks[0].artistLine == "Le Onde" && tracks[0].album?.title == "Tetti")
        #expect(tracks[0].durationMs == 125_000)
        #expect(tracks[0].refs == ["subsonic": "a1b2c3", "subsonic.cover": "mf-a1b2c3_66f0"])
        // la copertina non sta nel brano: il suo indirizzo porterebbe le credenziali in giro
        #expect(tracks[0].artwork == nil)
        // senza codice: l'impronta di titolo, artista e durata (gli identificativi a numero si leggono lo stesso)
        #expect(tracks[1].key.hasPrefix("h:"))
        #expect(tracks[1].refs["subsonic"] == "42")
        let query = URLComponents(url: try #require(http.requests.first?.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "query" }?.value == "luce bianca")
        #expect(query.first { $0.name == "songCount" }?.value == "7")
        #expect(query.first { $0.name == "albumCount" }?.value == "0" && query.first { $0.name == "artistCount" }?.value == "0")
    }

    @Test func resolveStreamsTheSameRecording() async throws {
        let http = MockHTTP()
        http.on("/rest/search3.view", body: subsonicSearch)
        let subsonic = source(http)
        let playable = try #require(try await subsonic.resolve(Invented.track()))
        // fra lo studio e il dal vivo, quello chiesto
        #expect(playable.url.absoluteString
                == "https://musica.example.org/rest/stream.view?u=ada&t=26719a1196d2a940705a59634eb18eab&s=c19b2d&v=1.16.1&c=ProvaLettore&f=json&id=a1b2c3")
        #expect(playable.sourceID == "subsonic" && playable.mime == "audio/flac" && playable.durationMs == 125_000 && !playable.isPreview)
        #expect(subsonic.reference(for: playable) == "a1b2c3")
        // un brano che il server non ha
        #expect(try await subsonic.resolve(Invented.track("Mare d'inverno")) == nil)
        // un brano già trovato lì si chiede col suo identificativo, senza cercare
        let before = http.requests.count
        let known = Invented.track(refs: ["subsonic": "a1b2c3"])
        #expect(try await subsonic.resolve(known)?.url == playable.url)
        #expect(try await subsonic.playable(reference: "a1b2c3", track: known)?.url == playable.url)
        #expect(http.requests.count == before)
    }

    @Test func addressesFollowTheServerRoot() {
        let nested = source(MockHTTP(), base: "https://casa.example.org/musica/")
        #expect(nested.coverArtURL(id: "mf-a1b2c3_66f0", size: 600)?.absoluteString
                == "https://casa.example.org/musica/rest/getCoverArt.view?u=ada&t=26719a1196d2a940705a59634eb18eab&s=c19b2d&v=1.16.1&c=ProvaLettore&f=json&id=mf-a1b2c3_66f0&size=600")
    }

    @Test func theSaltIsFreshEachTime() {
        let a = SubsonicSource.randomSalt(), b = SubsonicSource.randomSalt()
        #expect(a.count == 12 && a.allSatisfy { $0.isHexDigit })
        #expect(a != b)
    }
}

@Suite struct ArchiveSafetyTests {
    @Test func namesThatLeaveTheItemAreRefused() {
        #expect(!InternetArchiveSource.isIdentifier(".."))
        #expect(!InternetArchiveSource.isIdentifier("-x"))
        #expect(InternetArchiveSource.isFileName("disco 1/01 Luce.mp3"))
        #expect(!InternetArchiveSource.isFileName("../x.mp3"))
        #expect(!InternetArchiveSource.isFileName("a//b.mp3"))
        #expect(!InternetArchiveSource.isFileName(""))
    }
}


@Suite struct ArchivioLiberoTests {
    @Test func diSerieSoloMusicaLibera() {
        let url = InternetArchiveSource.searchURL("karol g bby wow", rows: 3, onlyOpenLicence: true)!
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "q" }!.value!
        #expect(q.hasPrefix("(karol g bby wow) AND mediatype:audio AND (licenseurl:* OR collection:etree"))
        #expect(InternetArchiveSource.Settings().onlyOpenLicence)
    }
}
