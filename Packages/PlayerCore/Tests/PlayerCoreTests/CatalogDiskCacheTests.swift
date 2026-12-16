import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCore
import PlayerModels

/// Le risposte del catalogo tenute su disco (`CatalogDiskCache`): una risposta fresca non torna in rete, senza rete si usa
/// quella vecchia, gli errori e i brani da soli non si salvano mai.
@Suite struct CatalogDiskCacheTests {
    private let genres = #"{"data":[{"id":132,"name":"Pop"},{"id":116,"name":"Rap/Hip Hop"}]}"#

    private func catalog(_ http: MockHTTP, _ cache: CatalogDiskCache) -> DeezerCatalog {
        let clock = FakeClock()
        return DeezerCatalog(http: http, identity: testIdentity, limiter: HostRateLimiter(now: clock.reader, sleep: clock.sleeper),
                             sleep: clock.sleeper, cache: cache)
    }

    /// Porta indietro la data dei file salvati, come se le risposte fossero arrivate `seconds` fa.
    private func age(_ directory: URL, by seconds: TimeInterval) throws {
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: file.path)
        }
    }

    @Test func aFreshAnswerDoesNotGoBackToTheNetwork() async throws {
        let http = MockHTTP()
        http.on("/genre", body: genres)
        let catalog = catalog(http, CatalogDiskCache(directory: temporaryDirectory()))
        let first = try await catalog.genres()
        let second = try await catalog.genres()
        #expect(first.map(\.name) == ["Pop", "Rap/Hip Hop"])
        #expect(second == first)
        #expect(http.count("/genre") == 1)
    }

    @Test func anOldAnswerIsAskedAgain() async throws {
        let directory = temporaryDirectory()
        let http = MockHTTP()
        http.on("/genre", body: genres)
        let catalog = catalog(http, CatalogDiskCache(directory: directory))
        _ = try await catalog.genres()
        // l'elenco dei generi vale una settimana: dopo otto giorni si richiede
        try age(directory, by: 8 * 86_400)
        _ = try await catalog.genres()
        #expect(http.count("/genre") == 2)
    }

    @Test func withoutNetworkAnOldAnswerStillWorks() async throws {
        let directory = temporaryDirectory()
        let http = MockHTTP()
        http.on("/genre", body: genres)
        http.fail("/genre")
        let catalog = catalog(http, CatalogDiskCache(directory: directory))
        _ = try await catalog.genres()
        try age(directory, by: 30 * 86_400)
        let offline = try await catalog.genres()
        #expect(offline.map(\.name) == ["Pop", "Rap/Hip Hop"])
    }

    @Test func withoutNetworkAndNothingSavedTheErrorStays() async throws {
        let http = MockHTTP()
        http.fail("/genre")
        let catalog = catalog(http, CatalogDiskCache(directory: temporaryDirectory()))
        await #expect(throws: (any Error).self) { try await catalog.genres() }
    }

    @Test func catalogErrorsAreNeverSaved() async throws {
        let directory = temporaryDirectory()
        let http = MockHTTP()
        // gli errori del catalogo arrivano con stato 200: non devono finire su disco come una risposta buona
        http.on("/album/1", body: #"{"error":{"type":"DataException","message":"no data","code":800}}"#)
        let catalog = catalog(http, CatalogDiskCache(directory: directory))
        await #expect(throws: CatalogError.notFound) { try await catalog.album(id: "dz:1") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func anEmptyListIsNotSaved() async throws {
        let http = MockHTTP()
        // un intoppo del catalogo («nessun genere») non deve restare per una settimana
        http.on("/genre", body: #"{"data":[]}"#)
        http.on("/genre", body: genres)
        let catalog = catalog(http, CatalogDiskCache(directory: temporaryDirectory()))
        #expect(try await catalog.genres().isEmpty)
        #expect(try await catalog.genres().map(\.name) == ["Pop", "Rap/Hip Hop"])
        #expect(http.count("/genre") == 2)
    }

    @Test func singleTracksAreAlwaysAskedAgain() async throws {
        let http = MockHTTP()
        // i brani da soli portano l'anteprima, che scade dopo un quarto d'ora: `refresh` deve averla nuova
        http.on("/track/3135556", body: #"{"id":3135556,"title":"Harder, Better, Faster, Stronger","duration":224,"artist":{"id":27,"name":"Daft Punk"}}"#)
        let catalog = catalog(http, CatalogDiskCache(directory: temporaryDirectory()))
        _ = try await catalog.track(id: "dz:3135556")
        _ = try await catalog.track(id: "dz:3135556")
        #expect(http.count("/track/3135556") == 2)
    }

    @Test func pruningKeepsTheNewestAnswers() async throws {
        let directory = temporaryDirectory()
        let cache = CatalogDiskCache(directory: directory, maxBytes: 4_000)
        for i in 0..<5 {
            await cache.write(Data(repeating: 0x41, count: 1_000), for: URL(string: "https://example.com/\(i)")!)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(TimeInterval(i - 10))],
                                                  ofItemAtPath: directory.appending(path: try FileManager.default.contentsOfDirectory(atPath: directory.path)
                                                    .first { name in (try? Data(contentsOf: directory.appending(path: name)))?.starts(with: Data("https://example.com/\(i)\n".utf8)) == true }!).path)
        }
        await cache.prune()
        #expect(await cache.read(URL(string: "https://example.com/0")!) == nil)
        #expect(await cache.read(URL(string: "https://example.com/4")!) != nil)
    }
}
