import Foundation
import Testing
@testable import PlayerCore
import PlayerModels

/// Una sorgente che dice di avere tutto, per vedere che non la si disturba per i brani di Wavo.
private struct Greedy: PlaybackSource {
    let id = "avida"
    let displayName = "Avida"
    let asked = Counter()

    func resolve(_ track: Track) async throws -> Playable? {
        asked.hit()
        return Playable(url: URL(string: "https://avida.example.org/altro.mp3")!, sourceID: id)
    }
}

private let server = URL(string: "https://wavo.example.org")!
private let hosted = Track(key: "wv:abcdefghij234567", title: "Caricato", artists: [ArtistRef(name: "Qualcuno")], durationMs: 141_000)

@Suite struct HostedSourceTests {
    @Test func theAudioAddressComesFromTheIdAndTheAppServer() async throws {
        let source = HostedSource(server: server)
        let playable = try #require(try await source.resolve(hosted))
        #expect(playable.url.absoluteString == "https://wavo.example.org/v1/tracks/abcdefghij234567/audio")
        #expect(playable.sourceID == "wavo")
        #expect(playable.durationMs == 141_000)
        #expect(!playable.isPreview)
    }

    @Test func aServerWithAPathKeepsIt() async throws {
        let source = HostedSource(server: URL(string: "http://127.0.0.1:8787/")!)
        let playable = try #require(try await source.resolve(hosted))
        #expect(playable.url.absoluteString == "http://127.0.0.1:8787/v1/tracks/abcdefghij234567/audio")
    }

    @Test func onlyWellFormedIdsAreAccepted() async throws {
        let source = HostedSource(server: server)
        for key in ["wv:short", "wv:ABCDEFGHIJ234567", "wv:abcdefghij23456/", "wv:abcdefghij2345678", "wv:../../../etc/pas", "isrc:ITABC2600001"] {
            var track = hosted
            track.key = key
            #expect(try await source.resolve(track) == nil, "\(key)")
        }
        // un link nascosto nella fotografia non conta: l'indirizzo è sempre quello del server
        var track = hosted
        track.refs = ["wavo": "https://altrove.example.org/brutto.mp3"]
        #expect(try await source.resolve(track)?.url.host == "wavo.example.org")
    }

    @Test func theResolverAsksOnlyWavoForItsTracksWhateverTheOrder() async {
        let greedy = Greedy()
        let resolver = SourceResolver(sources: [greedy, HostedSource(server: server)])
        let resolution = await resolver.resolve(hosted)
        #expect(resolution.sourceID == "wavo")
        #expect(resolution.attempts == [.init(sourceID: "wavo", outcome: .found)])
        #expect(greedy.asked.value == 0)
        // gli altri brani vanno come prima: la sorgente di Wavo non li vuole
        let other = await resolver.resolve(Invented.track(isrc: "ITABC2600002"))
        #expect(other.sourceID == "avida")
        #expect(other.attempts.map(\.sourceID) == ["avida"])
    }

    @Test func withWavoSwitchedOffItsTracksAreNotSearchedElsewhere() async {
        let greedy = Greedy()
        let resolver = SourceResolver(sources: [greedy, HostedSource(server: server)])
        await resolver.setEnabled(false, id: "wavo")
        let resolution = await resolver.resolve(hosted)
        #expect(resolution.playable == nil)
        #expect(resolution.attempts == [.init(sourceID: "wavo", outcome: .skipped)])
        #expect(greedy.asked.value == 0)
    }
}
