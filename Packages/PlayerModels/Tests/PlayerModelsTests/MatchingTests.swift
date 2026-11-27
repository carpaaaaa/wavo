import Testing
import Foundation
@testable import PlayerModels

@Suite struct MatchingTests {
    typealias C = TrackMatcher.Candidate

    @Test func stessoBranoConCodeDiverse() {
        let a = C(title: "Get Lucky (feat. Pharrell Williams and Nile Rodgers)", artist: "Daft Punk, Pharrell Williams, Nile Rodgers", durationMs: 369_000)
        let b = C(title: "Get Lucky", artist: "Daft Punk", durationMs: 369_500)
        #expect(TrackMatcher.verdict(a, b) == .same)
    }

    @Test func rimasterizzatoÈLoStesso() {
        let a = C(title: "Heroes - 2017 Remaster", artist: "David Bowie", durationMs: 371_000)
        let b = C(title: "Heroes", artist: "David Bowie", durationMs: 370_000)
        #expect(TrackMatcher.verdict(a, b) == .same)
    }

    @Test func dalVivoNonÈLoStesso() {
        let a = C(title: "Heroes (Live)", artist: "David Bowie", durationMs: 371_000)
        let b = C(title: "Heroes", artist: "David Bowie", durationMs: 371_000)
        #expect(TrackMatcher.verdict(a, b) != .same)
    }

    @Test func remixNonÈLoStesso() {
        let a = C(title: "Blinding Lights", artist: "The Weeknd", durationMs: 200_000)
        let b = C(title: "Blinding Lights (Remix)", artist: "The Weeknd", durationMs: 200_000)
        #expect(TrackMatcher.verdict(a, b) != .same)
    }

    @Test func artistaDiversoStessoTitolo() {
        let a = C(title: "Hallelujah", artist: "Jeff Buckley", durationMs: 414_000)
        let b = C(title: "Hallelujah", artist: "Leonard Cohen", durationMs: 278_000)
        #expect(TrackMatcher.verdict(a, b) == .different)
    }

    @Test func isrcVince() {
        let a = C(title: "Titolo A", artist: "X", isrc: "GBUM71029604")
        let b = C(title: "Tutt'altro", artist: "Y", isrc: "gbum71029604")
        #expect(TrackMatcher.score(a, b) == 1)
    }

    @Test func durataMoltoDiversaAbbassa() {
        let a = C(title: "Get Lucky", artist: "Daft Punk", durationMs: 369_000)
        let b = C(title: "Get Lucky", artist: "Daft Punk", durationMs: 249_000)
        #expect(TrackMatcher.verdict(a, b) != .same)
    }

    @Test func migliorCandidato() {
        let wanted = C(title: "Get Lucky", artist: "Daft Punk", durationMs: 369_000)
        let list = [C(title: "Get Lucky (Radio Edit)", artist: "Daft Punk", durationMs: 249_000),
                    C(title: "Get Lucky", artist: "Daft Punk feat. Pharrell Williams", durationMs: 368_000),
                    C(title: "Lucky", artist: "Britney Spears", durationMs: 206_000)]
        let best = TrackMatcher.best(for: wanted, among: list) { $0 }
        #expect(best?.item.durationMs == 368_000)
    }

    @Test func chiavi() {
        #expect(TrackKey.isrc("gb-um7-10-29604") == "isrc:GBUM71029604")
        #expect(TrackKey.hashed(title: "Heroes - 2017 Remaster", artist: "David Bowie", durationMs: 371_200)
                == TrackKey.hashed(title: "heroes", artist: "DAVID BOWIE", durationMs: 370_900))
        #expect(Normalize.firstArtist("Duckwrth & Shaboozey") == "Duckwrth")
        #expect(Normalize.key("Beyoncé") == "beyonce")
    }

    @Test func fotografiaJSON() throws {
        let json = #"{"key":"isrc:GBUM71029604","title":"T","artists":[{"name":"A"}],"duration_ms":215000}"#
        let track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
        #expect(track.durationMs == 215_000 && track.refs.isEmpty && track.artistLine == "A")
        let back = try JSONEncoder().encode(track)
        #expect(String(decoding: back, as: UTF8.self).contains("\"duration_ms\":215000"))
    }
}

@Suite struct NomiDArteTests {
    typealias C = TrackMatcher.Candidate

    @Test func segniComeLettere() {
        #expect(Normalize.key("Ke$ha") == Normalize.key("Kesha"))
        #expect(Normalize.key("P!nk") == Normalize.key("Pink"))
        #expect(Normalize.key("A$AP Rocky") == Normalize.key("ASAP Rocky"))
        // fuori dalle parole il segno resta un segno
        #expect(Normalize.tokens("$100 Bill") == ["100", "bill"])
        #expect(Normalize.tokens("Help!") == ["help"])
    }

    @Test func keshaTrovaKeDollaroHa() {
        let a = C(title: "TiK ToK", artist: "Kesha", durationMs: 199_000)
        let b = C(title: "TiK ToK", artist: "Ke$ha", durationMs: 200_000)
        #expect(TrackMatcher.verdict(a, b) == .same)
    }
}
