import Foundation
import Testing
import PlayerModels
@testable import PlayerImport

@Suite struct MatchMemoryTests {
    func mix(_ name: String, _ items: [ImportedTrack]) -> ImportedCollection {
        ImportedCollection(name: name, kind: .playlist, items: items, origin: ImportOrigin.text)
    }

    @Test func laSecondaVoltaNessunaRicerca() async throws {
        let memory = InMemoryMatchMemory()
        let tracks = [
            ImportedTrack(title: "Heroes - 2017 Remaster", artist: "David Bowie", durationMs: 371_400),
            ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_000),
            // senza artista: si riprova ogni volta, non si ricorda
            ImportedTrack(title: "Hallelujah", artist: ""),
        ]
        let first = InMemoryImportCatalog(tracks: MatcherTests.all)
        let primo = try await ImportMatcher(catalog: first, memory: memory).match(mix("A", tracks))
        #expect(primo.items[0].outcome.isMatchedTo(MatcherTests.heroes))
        #expect(await memory.count == 2)

        let second = InMemoryImportCatalog(tracks: MatcherTests.all)
        let secondo = try await ImportMatcher(catalog: second, memory: memory).match(mix("A", tracks))
        #expect(secondo.items[0].outcome.isMatchedTo(MatcherTests.heroes))
        #expect(secondo.items[1].outcome.isMatchedTo(MatcherTests.teardrop))
        // solo il brano senza artista torna al catalogo
        #expect(await second.searches == 1)
    }

    @Test func gliIncertiNonSiRicordano() async throws {
        let memory = InMemoryMatchMemory()
        let live = ImportedTrack(title: "Heroes (Live)", artist: "David Bowie", durationMs: 372_000)
        _ = try await ImportMatcher(catalog: InMemoryImportCatalog(tracks: MatcherTests.all), memory: memory).match(mix("A", [live]))
        #expect(await memory.count == 0)
    }

    @Test func laChiave() {
        let spotify = ImportedTrack(title: "X", artist: "Y", sourceService: "spotify", sourceID: "abc")
        #expect(spotify.memoryKey == "spotify:abc")
        let isrc = ImportedTrack(title: "X", artist: "Y", isrc: "gb-bks-97-00120")
        #expect(isrc.memoryKey == "isrc:GBBKS9700120")
        let a = ImportedTrack(title: "Heroes - 2017 Remaster", artist: "David Bowie", durationMs: 371_400)
        let b = ImportedTrack(title: "HEROES", artist: "david bowie, Brian Eno", durationMs: 371_900)
        #expect(a.memoryKey == b.memoryKey)
        #expect(ImportedTrack(title: "Heroes", artist: "").memoryKey == nil)
    }

    @Test func unaFinestraSolaPerTutteLeRaccolte() async throws {
        // tre playlist da un brano: con la finestra per raccolta ne lavorava uno alla volta
        let catalog = InMemoryImportCatalog(tracks: MatcherTests.all, delay: 0.05)
        var options = ImportMatcher.Options()
        options.concurrency = 3
        let lists = [MatcherTests.heroes, MatcherTests.teardrop, MatcherTests.gloryBox].enumerated().map { posto, brano in
            mix("L\(posto)", [ImportedTrack(title: brano.title, artist: brano.artistLine, durationMs: brano.durationMs)])
        }
        let result = try await ImportMatcher(catalog: catalog, options: options).match(lists)
        #expect(result.map(\.name) == ["L0", "L1", "L2"])
        #expect(result.allSatisfy { $0.items.first?.isMatched == true })
        #expect(await catalog.maxInFlight >= 2)
    }
}

private extension MatchOutcome {
    func isMatchedTo(_ track: Track) -> Bool {
        if case .matched(let found, _) = self { return found == track }
        return false
    }
}
