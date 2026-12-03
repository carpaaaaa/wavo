import Testing
import Foundation
import PlayerModels
@testable import PlayerWeb

@Suite struct SourceTests {
    static let bohemian = Track(key: "isrc:GBUM71029604", title: "Bohemian Rhapsody - Remastered 2011", artists: [ArtistRef(name: "Queen")],
                                album: AlbumRef(title: "A Night At The Opera"), durationMs: 354_000, isrc: "GBUM71029604")

    @Test func ilRiscontroSceglieLaRegistrazioneGiusta() throws {
        let rows = WebSearchParser.songs(from: try Fixture.data("search-songs"))
        #expect(YouTubeMusicSource.pick(for: Self.bohemian, among: rows)?.videoID == "BSTsnWoslP4")
        // dal vivo non è lo stesso brano, e «God Save the Queen» non è i Queen
        let live = Track(key: "h:1", title: "Bohemian Rhapsody (Live)", artists: [ArtistRef(name: "Queen")], durationMs: 336_000)
        #expect(YouTubeMusicSource.pick(for: live, among: rows) == nil)
        // una durata lontana non passa anche con titolo e artista uguali
        let short = Track(key: "h:2", title: "Bohemian Rhapsody", artists: [ArtistRef(name: "Queen")], durationMs: 180_000)
        #expect(YouTubeMusicSource.pick(for: short, among: rows) == nil)
        let other = Track(key: "h:3", title: "Paranoid Android", artists: [ArtistRef(name: "Radiohead")], durationMs: 387_000)
        #expect(YouTubeMusicSource.pick(for: other, among: rows) == nil)
        #expect(YouTubeMusicSource.pick(for: Self.bohemian, among: []) == nil)
    }

    @Test func leParoleDellaRicerca() {
        #expect(YouTubeMusicSource.query(for: Self.bohemian) == "Bohemian Rhapsody Queen")
        let feat = Track(key: "h:4", title: "Get Lucky (feat. Pharrell Williams)", artists: [ArtistRef(name: "Daft Punk & Pharrell Williams")])
        #expect(YouTubeMusicSource.query(for: feat) == "Get Lucky Daft Punk")
    }

    @Test func risolveESeLoRicorda() async throws {
        let transport = FakeTransport([try Fixture.data("search-songs")])
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        let playable = try #require(try await source.resolve(Self.bohemian))
        #expect(playable.url.absoluteString == "https://music.youtube.com/watch?v=BSTsnWoslP4")
        #expect(playable.sourceID == "youtube")
        #expect(playable.durationMs == 355_000)
        #expect(playable.isPreview == false)
        #expect(source.reference(for: playable) == "BSTsnWoslP4")
        #expect(await transport.callCount == 1)
        #expect(await transport.calls.first?.query == "Bohemian Rhapsody Queen")
        #expect(await transport.calls.first?.params == WebSearchParser.knownSongsParams)
        // la seconda volta non si cerca: nemmeno da una sorgente nuova che legge lo stesso file
        _ = try await source.resolve(Self.bohemian)
        let again = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        #expect(try await again.resolve(Self.bohemian)?.url == playable.url)
        #expect(await transport.callCount == 1)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(WebResolutionCache.fileName).path))
    }

    @Test func nonTrovatoSiRicordaEDàNil() async throws {
        let transport = FakeTransport([try Fixture.data("search-songs")])
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        let other = Track(key: "h:3", title: "Paranoid Android", artists: [ArtistRef(name: "Radiohead")], durationMs: 387_000)
        #expect(try await source.resolve(other) == nil)
        // prima di dire «non c'è» si guardano anche le altre versioni; poi non si cerca più
        let calls = await transport.callCount
        #expect(calls > 1)
        #expect(try await source.resolve(other) == nil)
        #expect(await transport.callCount == calls)
        await source.forget(other)
        _ = try await source.resolve(other)
        #expect(await transport.callCount > calls)
    }

    @Test func unBranoDelSitoNonSiCerca() async throws {
        let transport = FakeTransport()
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        let own = Track(key: "yt:BSTsnWoslP4", title: "Bohemian Rhapsody", artists: [ArtistRef(name: "Queen")], durationMs: 355_000, refs: ["youtube": "BSTsnWoslP4"])
        #expect(try await source.resolve(own)?.url == WebSite.watch("BSTsnWoslP4"))
        let byKey = Track(key: "yt:xQQxllqJXLc", title: "I Want To Break Free", artists: [ArtistRef(name: "Queen")])
        #expect(try await source.resolve(byKey)?.url == WebSite.watch("xQQxllqJXLc"))
        #expect(try await source.playable(reference: "xQQxllqJXLc", track: byKey)?.sourceID == "youtube")
        #expect(try await source.playable(reference: "non valido", track: byKey) == nil)
        #expect(await transport.callCount == 0)
    }

    @Test func laRicercaDàBraniConLaChiaveDelSito() async throws {
        let transport = FakeTransport([try Fixture.data("search-songs")])
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        let tracks = try await source.search("  Queen Bohemian Rhapsody ", limit: 3)
        #expect(tracks.count == 3)
        #expect(tracks.map(\.key) == ["yt:BSTsnWoslP4", "yt:xQQxllqJXLc", "yt:CbSpT4ROVu0"])
        #expect(tracks.allSatisfy { $0.refs["youtube"] != nil && $0.durationMs != nil })
        #expect(await transport.calls.first?.query == "Queen Bohemian Rhapsody")
        #expect(try await source.search("   ", limit: 3).isEmpty)
        #expect(await transport.callCount == 1)
    }

    @Test func seIlFiltroÈCambiatoSiRiprovaConQuelloNuovo() async throws {
        // una risposta senza righe che propone un altro filtro per i brani, poi quella buona
        let changed = #"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[],"header":{"chipCloudRenderer":{"chips":[{"chipCloudChipRenderer":{"navigationEndpoint":{"searchEndpoint":{"query":"x","params":"EgWKAQIIAWoNUOVO"}}}}]}}}}}}]}}}"#
        let transport = FakeTransport([Data(changed.utf8), try Fixture.data("search-songs")])
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = FakeClock()
        let throttle = WebSearchThrottle(now: { clock.now }, sleep: { clock.sleep($0) })
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory, throttle: throttle)
        let tracks = try await source.search("Queen", limit: 2)
        #expect(tracks.count == 2)
        #expect(await transport.calls.map(\.params) == [WebSearchParser.knownSongsParams, "EgWKAQIIAWoNUOVO"])
        // e da lì in poi usa quello nuovo
        _ = try await source.search("Queen", limit: 1)
        #expect(await transport.calls.last?.params == "EgWKAQIIAWoNUOVO")
    }

    @Test func gliErroriPassanoEFannoAspettare() async throws {
        let transport = FakeTransport(failure: .http(429))
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = FakeClock()
        let throttle = WebSearchThrottle(now: { clock.now }, sleep: { clock.sleep($0) })
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory, throttle: throttle)
        await #expect(throws: WebSearchError.http(429)) { _ = try await source.search("Queen", limit: 1) }
        #expect(await throttle.currentBackoff == 1)
        // un errore non si ricorda come «non c'è»
        await transport.setFailure(nil)
        await #expect(throws: Never.self) { _ = try await source.resolve(Self.bohemian) }
    }
}

@Suite struct ThrottleTests {
    @Test func dueAlSecondo() async throws {
        let clock = FakeClock()
        let throttle = WebSearchThrottle(minInterval: 0.5, now: { clock.now }, sleep: { clock.sleep($0) })
        try await throttle.turn()
        try await throttle.turn()
        try await throttle.turn()
        // la prima passa subito, le altre aspettano mezzo secondo ciascuna
        #expect(clock.slept.count == 2)
        #expect(clock.slept.allSatisfy { abs($0 - 0.5) < 1e-9 })
        clock.advance(5)
        try await throttle.turn()
        #expect(clock.slept.count == 2)
    }

    @Test func dopoGliErroriSiAspettaSemprePiù() async throws {
        let clock = FakeClock()
        let throttle = WebSearchThrottle(minInterval: 0.5, now: { clock.now }, sleep: { clock.sleep($0) })
        await throttle.failed()
        #expect(await throttle.currentBackoff == 1)
        try await throttle.turn()
        #expect(clock.slept.last == 1)
        await throttle.failed()
        await throttle.failed()
        // tre errori di fila: quattro secondi, più della pazienza. Si dice subito che è presto.
        #expect(await throttle.currentBackoff == 4)
        await #expect(throws: WebSearchError.self) { try await throttle.turn() }
        for _ in 0..<10 { await throttle.failed() }
        #expect(await throttle.currentBackoff == 60)
        await throttle.succeeded()
        #expect(await throttle.currentBackoff == 0)
    }
}

@Suite struct ResolutionCacheTests {
    @Test func scriveRileggeEScade() async {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = FakeClock(1_800_000_000)
        let cache = WebResolutionCache(directory: directory, now: { Date(timeIntervalSince1970: clock.now) })
        #expect(await cache.lookup("isrc:A") == .unknown)
        await cache.store("isrc:A", videoID: "BSTsnWoslP4", durationMs: 355_000)
        await cache.storeMissing("isrc:B")
        #expect(await cache.lookup("isrc:A") == .found(videoID: "BSTsnWoslP4", durationMs: 355_000))
        #expect(await cache.lookup("isrc:B") == .missing)

        // un'altra memoria sullo stesso file vede le stesse cose
        let reopened = WebResolutionCache(directory: directory, now: { Date(timeIntervalSince1970: clock.now) })
        #expect(await reopened.lookup("isrc:A") == .found(videoID: "BSTsnWoslP4", durationMs: 355_000))
        #expect(await reopened.count == 2)

        // «non c'è» vale una settimana, «c'è» sei mesi
        clock.advance(8 * 86_400)
        #expect(await reopened.lookup("isrc:B") == .unknown)
        #expect(await reopened.lookup("isrc:A") == .found(videoID: "BSTsnWoslP4", durationMs: 355_000))
        clock.advance(200 * 86_400)
        #expect(await reopened.lookup("isrc:A") == .unknown)

        await reopened.forget("isrc:A")
        #expect(await reopened.count == 1)
    }

    @Test func iNonCeVecchiSiRiprovanoELeVersioniScelteSiRicordano() async {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = FakeClock(WebResolutionCache.missingValidSince.timeIntervalSince1970 - 86_400)
        let cache = WebResolutionCache(directory: directory, now: { Date(timeIntervalSince1970: clock.now) })
        // un «non c'è» di quando la ricerca non provava le altre versioni non vale più: si cerca di nuovo
        await cache.storeMissing("isrc:B")
        clock.advance(2 * 86_400)
        #expect(await cache.lookup("isrc:B") == .unknown)
        await cache.storeMissing("isrc:B")
        #expect(await cache.lookup("isrc:B") == .missing)
        // una versione scelta si ricorda come tale, anche riaprendo il file; quella trovata dalla ricerca no
        await cache.store("isrc:A", videoID: "BSTsnWoslP4", durationMs: 355_000, alternate: true)
        await cache.store("isrc:C", videoID: "xG16sdjLtc0", durationMs: nil)
        #expect(await cache.isAlternate("isrc:A"))
        #expect(await cache.isAlternate("isrc:C") == false)
        let reopened = WebResolutionCache(directory: directory, now: { Date(timeIntervalSince1970: clock.now) })
        #expect(await reopened.isAlternate("isrc:A"))
        #expect(await cache.lookup("isrc:A") == .found(videoID: "BSTsnWoslP4", durationMs: 355_000))
    }

    @Test func unFileRovinatoRiparteDaVuoto() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("{ rotto".utf8).write(to: directory.appendingPathComponent(WebResolutionCache.fileName))
        let cache = WebResolutionCache(directory: directory)
        #expect(await cache.lookup("x") == .unknown)
        await cache.store("x", videoID: "BSTsnWoslP4", durationMs: nil)
        #expect(await cache.lookup("x") == .found(videoID: "BSTsnWoslP4", durationMs: nil))
        let text = try String(contentsOf: directory.appendingPathComponent(WebResolutionCache.fileName), encoding: .utf8)
        #expect(text.contains("\"videoID\":\"BSTsnWoslP4\""))
    }

    // MARK: Altre versioni

    private func row(_ id: String, _ title: String, _ artist: String, kind: String, ms: Int? = nil) -> WebSongRow {
        WebSongRow(videoID: id, title: title, artists: [ArtistRef(name: artist)], album: nil, durationMs: ms, artwork: nil, explicit: false, kind: kind)
    }

    private static let gold = Track(key: "isrc:QZES51841180", title: "Gxldchainnn", artists: [ArtistRef(name: "Radical")], durationMs: 132_000)

    @Test func leVersioniMostranoLeUploadEScartanoQuelloCheNonCentra() {
        let rows = [
            row("AAAAAAAAAAA", "Radical - Gxldchainnn {slowed + reverb}", "Frank", kind: "MUSIC_VIDEO_TYPE_UGC"),
            row("BBBBBBBBBBB", "*radical - gxldchain*", "Cxps Trxsh", kind: "MUSIC_VIDEO_TYPE_UGC"),
            row("CCCCCCCCCCC", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_UGC"),
            row("DDDDDDDDDDD", "YOUNG RADICAL - GXLDCHAINNN [INSTRUMENTAL]", "prometazina", kind: "MUSIC_VIDEO_TYPE_UGC"),
            row("EEEEEEEEEEE", "Gold Chain", "HideNF", kind: "MUSIC_VIDEO_TYPE_ATV"),
            row("FFFFFFFFFFF", "Gxldchainnn", "Altro Artista", kind: "MUSIC_VIDEO_TYPE_ATV"),
            row("GGGGGGGGGGG", "Gxldchainnn (10 HOURS)", "Radical", kind: "MUSIC_VIDEO_TYPE_UGC", ms: 36_000_000),
        ]
        let found = YouTubeMusicSource.rankVersions(rows, for: Self.gold, limit: 8)
        // quella senza parole di un'altra versione prima; poi la rallentata (è la stessa canzone cambiata) e per ultima la
        // strumentale (senza la voce non è più quella canzone); il resto fuori
        #expect(found.map(\.videoID) == ["CCCCCCCCCCC", "AAAAAAAAAAA", "DDDDDDDDDDD"])
        #expect(found.allSatisfy { !$0.isOfficial })
    }

    @Test func leUfficialiVannoPrimaDelleUpload() {
        let rows = [
            row("AAAAAAAAAAA", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_UGC"),
            row("BBBBBBBBBBB", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC", ms: 133_000),
            row("AAAAAAAAAAA", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_ATV"),
        ]
        let found = YouTubeMusicSource.rankVersions(rows, for: Self.gold, limit: 8)
        // lo stesso video non compare due volte, e l'ufficiale è il primo
        #expect(found.map(\.videoID) == ["BBBBBBBBBBB", "AAAAAAAAAAA"])
        #expect(found.first?.isOfficial == true)
        #expect(YouTubeMusicSource.rankVersions(rows, for: Self.gold, limit: 1).count == 1)
    }

    @Test func righeSenzaTipoNonSonoVersioni() {
        // un podcast o una recensione non ha il tipo del video: non è una versione del brano
        let rows = [WebSongRow(videoID: "AAAAAAAAAAA", title: "Gxldchainnn recensione", artists: [ArtistRef(name: "Radical")], album: nil,
                               durationMs: nil, artwork: nil, explicit: false, kind: nil)]
        #expect(YouTubeMusicSource.rankVersions(rows, for: Self.gold, limit: 8).isEmpty)
    }

    @Test func siSuonaDaSolaSoloUnaVersioneQuasiCertamenteQuella() {
        // né un caricamento senza durata, né una versione ritoccata, né una durata lontana: meglio far scegliere
        let dubbie = [
            row("AAAAAAAAAAA", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_UGC"),
            row("BBBBBBBBBBB", "Gxldchainnn (slowed)", "Radical", kind: "MUSIC_VIDEO_TYPE_ATV", ms: 132_000),
            row("CCCCCCCCCCC", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_UGC", ms: 180_000),
            row("DDDDDDDDDDD", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_ATV", ms: 160_000),
        ]
        #expect(YouTubeMusicSource.pickAlternate(dubbie, for: Self.gold) == nil)
        // un caricamento con la durata quasi identica sì
        let upload = dubbie + [row("EEEEEEEEEEE", "Radical - Gxldchainnn", "Qualcuno", kind: "MUSIC_VIDEO_TYPE_UGC", ms: 130_500)]
        #expect(YouTubeMusicSource.pickAlternate(upload, for: Self.gold)?.videoID == "EEEEEEEEEEE")
        // e un'ufficiale con la durata vicina viene prima di tutte
        let ufficiale = upload + [row("FFFFFFFFFFF", "Gxldchainnn", "Radical", kind: "MUSIC_VIDEO_TYPE_OMV", ms: 141_000)]
        #expect(YouTubeMusicSource.pickAlternate(ufficiale, for: Self.gold)?.videoID == "FFFFFFFFFFF")
    }

    @Test func seLaRicercaStrettaNonTrovaSuonaLaVersioneIntera() async throws {
        // la ricerca dei brani non ha niente; quella senza filtro ha la traccia ufficiale: suona quella, non l'anteprima
        let transport = FakeTransport([Data("{}".utf8), try Fixture.data("search-plain")])
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        let playable = try await source.resolve(SourceTests.bohemian)
        #expect(playable?.url.absoluteString == "https://music.youtube.com/watch?v=BSTsnWoslP4")
        #expect(await transport.calls.contains { $0.params == "" })
        // si ricorda come versione scelta: la barra offre di cambiarla
        #expect(await source.isAlternate(SourceTests.bohemian))
    }

    @Test func cercaLeVersioniSenzaFiltroEDaLeUploadDelSito() async throws {
        // la risposta non filtrata ha anche i video caricati da altri, quella dei brani no
        let transport = FakeTransport([try Fixture.data("search-songs"), try Fixture.data("search-plain")])
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        let found = try await source.versions(of: SourceTests.bohemian)
        #expect(await transport.calls.contains { $0.params == "" })
        #expect(await transport.calls.contains { $0.params == WebSearchParser.knownSongsParams })
        // le due upload di «Bohemian Rhapsody» arrivano dalla risposta non filtrata
        #expect(found.contains { $0.videoID == "xG16sdjLtc0" && !$0.isOfficial })
        #expect(found.first?.isOfficial == true)
    }

    @Test func laVersioneSceltaVieneDataSenzaCercare() async throws {
        let transport = FakeTransport([Data("{}".utf8)])
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        // prima il brano non si trova: «non trovato» si ricorda
        #expect(try await source.resolve(Self.gold) == nil)
        let version = WebVersion(videoID: "CCCCCCCCCCC", title: "Gxldchainnn", artistLine: "Radical", durationMs: 130_000, isOfficial: false)
        await source.choose(version, for: Self.gold)
        let calls = await transport.callCount
        let playable = try #require(try await source.resolve(Self.gold))
        #expect(playable.url.absoluteString == "https://music.youtube.com/watch?v=CCCCCCCCCCC")
        #expect(playable.durationMs == 130_000)
        // la scelta vale anche dopo un riavvio (la cache sta su disco) e non costa ricerche
        let again = YouTubeMusicSource(transport: transport, cacheDirectory: directory)
        #expect(try await again.resolve(Self.gold)?.url == playable.url)
        #expect(await transport.callCount == calls)
    }
}
