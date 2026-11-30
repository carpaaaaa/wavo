import Foundation
import Testing
@testable import PlayerCore
import PlayerModels

// MARK: - Un catalogo inventato

/// Cinquanta artisti con dieci brani ciascuno. L'artista `n` è vicino ai sette dopo di lui (in giro). La radio di un
/// artista sono i brani dei suoi vicini, intrecciati.
private struct FakeCatalog: CatalogProvider {
    var id: String { "dz" }
    var idPrefix: String { "dz" }
    var artistCount = 50
    var failing = false

    func artistRef(_ n: Int) -> ArtistRef { ArtistRef(name: "Band \(n)", id: "dz:\(n)") }

    func track(artist n: Int, song j: Int) -> Track {
        Track(key: "dz:\(n * 100 + j)", title: "Song \(n)-\(j)", artists: [artistRef(n)],
              album: AlbumRef(title: "Album \(n)", id: "dz:\(n)"), refs: ["deezer": "\(n * 100 + j)"])
    }

    func neighbours(_ n: Int) -> [Int] { (1...7).map { (n + $0) % artistCount } }

    private func number(_ id: String) -> Int { Int(id.split(separator: ":").last ?? "0") ?? 0 }

    func search(_ query: String, limit: Int) async throws -> SearchResults {
        if failing { throw CatalogError.quota }
        let n = Int(query.replacingOccurrences(of: "Band ", with: ""))
        return SearchResults(artists: n.map { [Artist(id: "dz:\($0)", name: "Band \($0)")] } ?? [])
    }
    func album(id: String) async throws -> Album { throw CatalogError.notFound }
    func artist(id: String) async throws -> Artist { Artist(id: id, name: "Band \(number(id))") }
    func artistTopTracks(id: String, limit: Int) async throws -> [Track] {
        if failing { throw CatalogError.quota }
        return (0..<min(limit, 10)).map { track(artist: number(id), song: $0) }
    }
    func artistAlbums(id: String) async throws -> [Album] { [] }
    func relatedArtists(id: String) async throws -> [Artist] {
        if failing { throw CatalogError.quota }
        return neighbours(number(id)).map { Artist(id: "dz:\($0)", name: "Band \($0)") }
    }
    func artistRadio(id: String, limit: Int) async throws -> [Track] {
        if failing { throw CatalogError.quota }
        let n = number(id)
        var out: [Track] = []
        for j in 0..<10 { for neighbour in neighbours(n) { out.append(track(artist: neighbour, song: j)) } }
        return Array(out.prefix(limit))
    }
    func charts() async throws -> Charts {
        if failing { throw CatalogError.quota }
        return Charts(tracks: (0..<artistCount).map { track(artist: $0, song: 0) })
    }
    func track(isrc: String) async throws -> Track? { nil }
    func refresh(_ track: Track) async throws -> Track? { nil }
}

// MARK: - La stessa canzone

@Suite struct SongIdentityTests {
    private func song(_ title: String, _ artist: String = "Daft Punk", key: String = "x") -> Track {
        Track(key: key, title: title, artists: [ArtistRef(name: artist)])
    }

    @Test func sameSongInOtherEditionsHasTheSameIdentity() {
        let plain = SongIdentity.key(song("Get Lucky"))
        #expect(SongIdentity.key(song("Get Lucky (feat. Pharrell Williams and Nile Rodgers)")) == plain)
        #expect(SongIdentity.key(song("Get Lucky - Radio Edit")) == plain)
        #expect(SongIdentity.key(song("Get Lucky (Remastered 2013)")) == plain)
        #expect(SongIdentity.key(song("Get Lucky (Live)")) == plain)
        #expect(SongIdentity.key(song("GET LUCKY", "daft punk")) == plain)
        #expect(SongIdentity.key(song("Get Lucky [Deluxe]")) == plain)
    }

    @Test func codeDoesNotMatter() {
        #expect(SongIdentity.key(song("Dreams", "Fleetwood Mac", key: "isrc:AAA")) == SongIdentity.key(song("Dreams", "Fleetwood Mac", key: "dz:1")))
    }

    @Test func differentSongsOrArtistsStayDifferent() {
        #expect(SongIdentity.key(song("Get Lucky")) != SongIdentity.key(song("Get Lucky", "Someone Else")))
        #expect(SongIdentity.key(song("One More Time")) != SongIdentity.key(song("One More Chance")))
    }

    @Test func leadingParenthesisIsKept() {
        // il titolo che comincia con una parentesi non si taglia a zero
        #expect(SongIdentity.key(song("(I Can't Get No) Satisfaction", "The Rolling Stones")).hasPrefix("icantgetnosatisfaction"))
        #expect(!SongIdentity.baseTitle("(I Can't Get No) Satisfaction").isEmpty)
    }

    @Test func compoundArtistUsesTheFirst() {
        #expect(SongIdentity.key(song("Song", "A & B")) == SongIdentity.key(song("Song", "A feat. C")))
    }
}

// MARK: - La scelta, senza catalogo

@Suite struct SelectionTests {
    private func song(_ title: String, _ artist: String) -> Track { Track(key: "k:\(title)\(artist)", title: title, artists: [ArtistRef(name: artist)]) }

    @Test func selectSkipsAvoidedAndDuplicatesInThePool() {
        let pool = [song("A", "x"), song("A (Live)", "x"), song("B", "y"), song("C", "z")]
        let out = Discovery.select(pool, avoiding: [SongIdentity.key(song("C", "z"))], recent: [], count: 10)
        #expect(out.map(\.title) == ["A", "B"])
    }

    @Test func selectPutsRecentArtistsLast() {
        let pool = [song("A", "x"), song("B", "y"), song("C", "z")]
        let out = Discovery.select(pool, avoiding: [], recent: [SongIdentity.artistKey(song("A", "x"))], count: 3)
        #expect(out.map(\.title) == ["B", "C", "A"])
    }

    @Test func spreadSeparatesSameArtist() {
        let out = Discovery.spread([song("A1", "x"), song("A2", "x"), song("B", "y"), song("C", "z")])
        for (a, b) in zip(out, out.dropFirst()) { #expect(SongIdentity.artistKey(a) != SongIdentity.artistKey(b)) }
        #expect(out.count == 4)
    }
}

// MARK: - La radio

@Suite struct DiscoveryTests {
    private func discovery(_ catalog: FakeCatalog = FakeCatalog(), seed: UInt64 = 7) -> Discovery {
        Discovery(catalog: catalog, seed: seed)
    }

    /// La prova che conta: da un brano solo, andare avanti duecento volte senza mai una canzone già suonata e senza
    /// mai restare a mani vuote.
    @Test func twoHundredStepsNeverRepeatAndNeverRunDry() async {
        let catalog = FakeCatalog()
        let discovery = discovery(catalog)
        var current = catalog.track(artist: 0, song: 0)
        var played: Set<String> = [SongIdentity.key(current)]
        var recent: [String] = [SongIdentity.artistKey(current)]
        var queue: [Track] = []
        var steps = 0
        while steps < 200 {
            if queue.isEmpty {
                let more = await discovery.more(after: current, recentArtists: Set(recent.suffix(5)), avoiding: played, count: 10)
                #expect(!more.isEmpty, "la radio è rimasta a secco al passo \(steps)")
                if more.isEmpty { return }
                queue = more
            }
            current = queue.removeFirst()
            let identity = SongIdentity.key(current)
            #expect(!played.contains(identity), "ripetuto: \(current.title)")
            played.insert(identity)
            recent.append(SongIdentity.artistKey(current))
            steps += 1
        }
        #expect(played.count == 201)
    }

    @Test func neverSameArtistTwiceInARow() async {
        let catalog = FakeCatalog()
        let more = await discovery(catalog).more(after: catalog.track(artist: 3, song: 0), avoiding: [], count: 20)
        #expect(more.count == 20)
        for (a, b) in zip(more, more.dropFirst()) { #expect(SongIdentity.artistKey(a) != SongIdentity.artistKey(b)) }
    }

    @Test func doesNotReturnTheSeedOrAvoidedSongs() async {
        let catalog = FakeCatalog()
        let seed = catalog.track(artist: 5, song: 0)
        // tutto quello che la radio di Band 5 offrirebbe per primo è già suonato
        let avoided = Set((0..<3).flatMap { j in catalog.neighbours(5).map { SongIdentity.key(catalog.track(artist: $0, song: j)) } })
        let more = await discovery(catalog).more(after: seed, avoiding: avoided, count: 15)
        #expect(more.count == 15)
        for track in more {
            #expect(!avoided.contains(SongIdentity.key(track)))
            #expect(SongIdentity.key(track) != SongIdentity.key(seed))
        }
    }

    @Test func sameSongInAnotherEditionIsNotRepeated() async {
        let catalog = FakeCatalog()
        let seed = catalog.track(artist: 0, song: 0)
        let first = await discovery(catalog).more(after: seed, avoiding: [], count: 5)
        // la stessa canzone con un'altra edizione già suonata: non deve tornare
        var edition = first[0]
        edition.title += " (Remastered 2011)"
        edition.key = "isrc:OTHER"
        // senza il «già suonato» la stessa canzone tornerebbe (stesso seme, stessa radio)
        let without = await discovery(catalog, seed: 99).more(after: seed, avoiding: [], count: 30)
        #expect(without.contains { SongIdentity.key($0) == SongIdentity.key(first[0]) })
        let again = await discovery(catalog, seed: 99).more(after: seed, avoiding: [SongIdentity.key(edition)], count: 30)
        #expect(!again.contains { SongIdentity.key($0) == SongIdentity.key(first[0]) })
    }

    @Test func recentArtistsComeLastNotNever() async {
        let catalog = FakeCatalog()
        let seed = catalog.track(artist: 0, song: 0)
        // con tutti gli artisti vicini «recenti» la radio dà comunque brani (allargando)
        let recent = Set((0..<50).map { SongIdentity.artistKey(catalog.track(artist: $0, song: 0)) })
        let more = await discovery(catalog).more(after: seed, recentArtists: recent, avoiding: [], count: 8)
        #expect(more.count == 8)
    }

    @Test func tasteArtistsAreMixedIn() async {
        let catalog = FakeCatalog()
        let seed = catalog.track(artist: 0, song: 0)
        // pochi brani, così le classifiche non servono mai. Gli artisti 31...37 (i vicini di 30) non sono vicini di 0:
        // se compaiono, vengono dai gusti
        func lontani(_ tracks: [Track]) -> Int {
            tracks.filter { catalog.neighbours(30).contains(Int($0.artists[0].id!.dropFirst(3))!) }.count
        }
        let senza = await discovery(catalog).more(after: seed, avoiding: [], count: 12)
        let con = await discovery(catalog).more(after: seed, taste: [catalog.artistRef(30)], avoiding: [], count: 12)
        #expect(lontani(senza) == 0)
        #expect(lontani(con) > 0)
    }

    @Test func offlineCatalogGivesNothingInsteadOfLooping() async {
        var catalog = FakeCatalog()
        catalog.failing = true
        let more = await discovery(catalog).more(after: catalog.track(artist: 0, song: 0), avoiding: [], count: 10)
        #expect(more.isEmpty)
    }

    @Test func unknownArtistIdIsSearchedByName() async {
        let catalog = FakeCatalog()
        // un brano che arriva da un altro catalogo: l'artista si cerca per nome nel catalogo principale
        let seed = Track(key: "it:1", title: "Cover", artists: [ArtistRef(name: "Band 4", id: "it:99")])
        let more = await discovery(catalog).more(after: seed, avoiding: [], count: 6)
        #expect(more.count == 6)
        // i brani vengono dai vicini di Band 4 (5...11), non dalle classifiche
        let vicini = Set(catalog.neighbours(4))
        for track in more { #expect(vicini.contains(Int(track.artists[0].id!.dropFirst(3))!)) }
    }

    @Test func becauseYouListenNeverReturnsTheArtistsOwnSongs() async {
        let catalog = FakeCatalog()
        let tracks = await discovery(catalog).becauseYouListen(to: catalog.artistRef(10), count: 12)
        #expect(tracks.count == 12)
        #expect(!tracks.contains { $0.artists[0].name == "Band 10" })
    }

    @Test func similarArtistsSkipWhatYouAlreadyHave() async {
        let catalog = FakeCatalog()
        let similar = await discovery(catalog).similarArtists(to: [catalog.artistRef(10), catalog.artistRef(20)],
                                                              excluding: ["dz:11", "band12"], count: 8)
        #expect(similar.count == 8)
        #expect(!similar.contains { $0.id == "dz:11" || $0.name == "Band 12" })
        #expect(Set(similar.map(\.id)).count == similar.count)
    }

    @Test func mixInterleavesTasteArtists() async {
        let catalog = FakeCatalog()
        let mix = await discovery(catalog).mix(taste: [catalog.artistRef(0), catalog.artistRef(25)], count: 12)
        #expect(mix.count == 12)
        #expect(Set(mix.map(SongIdentity.key)).count == 12)
    }
}

// MARK: - I gusti

@Suite struct TasteTests {
    private func track(_ artist: String, id: String? = nil) -> Track {
        Track(key: UUID().uuidString, title: "T", artists: [ArtistRef(name: artist, id: id)])
    }

    @Test func recentPlaysWeighMoreThanOldOnes() {
        let now = Date()
        let plays = [Taste.Play(track: track("Old"), at: now.addingTimeInterval(-90 * 86_400)),
                     Taste.Play(track: track("New"), at: now.addingTimeInterval(-1 * 86_400))]
        let top = Taste.topArtists(plays: plays, now: now)
        #expect(top.map(\.artist.name) == ["New", "Old"])
    }

    @Test func heartsFollowsAndAlbumsAddUp() {
        let top = Taste.topArtists(plays: [], hearts: [track("A"), track("A")], followed: [Artist(id: "dz:9", name: "B")],
                                   albums: [Album(id: "x", title: "X", artists: [ArtistRef(name: "C")])])
        // A: 2+2, B: 3, C: 1,5
        #expect(top.map(\.artist.name) == ["A", "B", "C"])
        #expect(top[1].artist.id == "dz:9")
    }

    @Test func sameArtistMergesAndKeepsTheId() {
        let top = Taste.topArtists(plays: [Taste.Play(track: track("daft punk"), at: Date())], hearts: [track("Daft Punk", id: "dz:27")])
        #expect(top.count == 1)
        #expect(top[0].artist.id == "dz:27")
    }

    @Test func topGenresSumWeights() {
        let pop = Genre(id: 132, name: "Pop"), rock = Genre(id: 152, name: "Rock")
        let top = Taste.topGenres([(1, [pop]), (1, [rock]), (1.5, [pop]), (0.2, [])], limit: 2)
        #expect(top == [pop, rock])
    }

    @Test func affinityReadsTheFirstArtistWithoutCaseOrAccents() {
        let taste = Taste.topArtists(plays: [], hearts: [track("Beyoncé"), track("Beyoncé")], followed: [Artist(id: "dz:1", name: "M83")])
        #expect(Taste.affinity(artist: "M83", taste: taste) == 3)
        #expect(Taste.affinity(artist: "beyonce & JAY-Z", taste: taste) == 4)
        #expect(Taste.affinity(artist: "Someone else", taste: taste) == 0)
        #expect(Taste.affinity(artist: "", taste: taste) == 0)
    }

    @Test func roomsPlayingArtistsYouListenToComeFirst() {
        struct Room { let code: String; let artist: String? }
        // nell'ordine del server: le più piene prima
        let rooms = [Room(code: "full", artist: "Nobody I know"), Room(code: "silent", artist: nil),
                     Room(code: "m83", artist: "M83"), Room(code: "daft", artist: "Daft Punk feat. Pharrell"), Room(code: "m83-2", artist: "m83")]
        let taste = Taste.topArtists(plays: [], hearts: [track("Daft Punk")], followed: [Artist(id: "dz:1", name: "M83")])
        let ranked = Taste.rankedByTaste(rooms, artist: \.artist, taste: taste).map(\.code)
        // M83 pesa 3, Daft Punk 2; a pari peso resta l'ordine del server; chi non c'entra dopo, sempre nel suo ordine
        #expect(ranked == ["m83", "m83-2", "daft", "full", "silent"])
        // senza gusti resta l'ordine di partenza
        #expect(Taste.rankedByTaste(rooms, artist: \.artist, taste: []).map(\.code) == rooms.map(\.code))
    }
}

// MARK: - Deezer: generi e radio

@Suite struct DeezerGenreTests {
    private func catalog(_ http: MockHTTP) -> DeezerCatalog {
        let clock = FakeClock()
        return DeezerCatalog(http: http, identity: testIdentity, limiter: HostRateLimiter(now: clock.reader, sleep: clock.sleeper), sleep: clock.sleeper)
    }

    @Test func genresDropsAll() async throws {
        let http = MockHTTP()
        http.on("/genre", body: #"{"data":[{"id":0,"name":"All"},{"id":132,"name":"Pop"},{"id":116,"name":"Rap/Hip Hop"}]}"#)
        let genres = try await catalog(http).genres()
        #expect(genres == [Genre(id: 132, name: "Pop"), Genre(id: 116, name: "Rap/Hip Hop")])
    }

    @Test func genreChartsAsksForTheGenreAndTheLimit() async throws {
        let http = MockHTTP()
        http.on("/chart/132", body: #"{"tracks":{"data":[{"id":1,"title":"A","duration":100,"artist":{"id":2,"name":"X"},"album":{"id":3,"title":"Al"}}]},"albums":{"data":[{"id":3,"title":"Al","artist":{"id":2,"name":"X"}}]},"artists":{"data":[{"id":2,"name":"X"}]}}"#)
        let charts = try await catalog(http).genreCharts(id: 132, limit: 500)
        #expect(charts.tracks.count == 1 && charts.albums.count == 1 && charts.artists.count == 1)
        let url = http.requests.last?.url?.absoluteString ?? ""
        #expect(url.contains("/chart/132") && url.contains("limit=100"))
    }

    @Test func albumGenresComeFromTheAlbumAnswer() async throws {
        let http = MockHTTP()
        http.on("/album/302127", body: #"{"id":302127,"title":"Discovery","genre_id":113,"genres":{"data":[{"id":113,"name":"Dance"},{"id":-1,"name":"x"}]}}"#)
        let genres = try await catalog(http).genres(ofAlbum: "dz:302127")
        #expect(genres == [Genre(id: 113, name: "Dance")])
    }

    @Test func artistRadioMapsTracks() async throws {
        let http = MockHTTP()
        http.on("/artist/27/radio", body: #"{"data":[{"id":9,"title":"Technologic","duration":200,"artist":{"id":27,"name":"Daft Punk"},"album":{"id":1,"title":"Human After All"}}]}"#)
        let tracks = try await catalog(http).artistRadio(id: "dz:27", limit: 25)
        #expect(tracks.map(\.title) == ["Technologic"])
        #expect(http.requests.last?.url?.absoluteString.contains("limit=25") == true)
    }

    @Test func routerReallyForwardsTheNewQuestions() async throws {
        // senza un inoltro scritto nel router, risponderebbe la risposta di serie (vuota) senza chiedere a nessuno
        let http = MockHTTP()
        http.on("/genre", body: #"{"data":[{"id":132,"name":"Pop"}]}"#)
        http.on("/artist/27/radio", body: #"{"data":[{"id":9,"title":"T","duration":200,"artist":{"id":27,"name":"D"}}]}"#)
        http.on("/album/1", body: #"{"id":1,"title":"A","genres":{"data":[{"id":132,"name":"Pop"}]}}"#)
        http.on("/chart/132", body: #"{"tracks":{"data":[]},"albums":{"data":[]},"artists":{"data":[]}}"#)
        let router = CatalogRouter(primary: catalog(http))
        #expect(try await router.genres().count == 1)
        #expect(try await router.artistRadio(id: "dz:27", limit: 10).count == 1)
        #expect(try await router.genres(ofAlbum: "dz:1").count == 1)
        _ = try await router.genreCharts(id: 132, limit: 10)
    }
}
