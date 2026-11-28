import Foundation
import Testing
@testable import PlayerModels

@Suite struct TasteSummaryTests {
    private func entry(_ name: String, _ weight: Double) -> TasteSummary.Entry { TasteSummary.Entry(name: name, weight: weight) }

    @Test func rescalesSoTheFirstIsOneAndSorts() {
        let summary = TasteSummary.normalized(artists: [entry("B", 3), entry("A", 6), entry("C", 1.5)], genres: [entry("Pop", 2)])
        #expect(summary.topArtists.map(\.name) == ["A", "B", "C"])
        #expect(summary.topArtists.map(\.weight) == [1, 0.5, 0.25])
        #expect(summary.topGenres == [entry("Pop", 1)])
    }

    @Test func mergesSameNameIgnoringCaseAccentsAndFeaturing() {
        let summary = TasteSummary.normalized(artists: [entry("Beyoncé", 2), entry("beyonce", 1), entry("Beyoncé feat. Jay-Z", 1), entry("Other", 1)],
                                              genres: [entry("Rap/Hip Hop", 1), entry("rap hip hop", 1)])
        #expect(summary.topArtists.count == 2)
        #expect(summary.topArtists[0].name == "Beyoncé")
        #expect(summary.topArtists[0].weight == 1)
        #expect(summary.topArtists[1].weight == 0.25)
        #expect(summary.topGenres.count == 1)
    }

    @Test func cutsToTheServerLimitsAndNeverGoesBelowTheMinimum() {
        let many = (0..<40).map { entry("Artist \($0)", $0 == 0 ? 1_000_000 : 0.5) }
        let summary = TasteSummary.normalized(artists: many, genres: (0..<20).map { entry("Genre \($0)", 1) })
        #expect(summary.topArtists.count == 20)
        #expect(summary.topGenres.count == 8)
        #expect(summary.topArtists.dropFirst().allSatisfy { $0.weight == 0.001 })
    }

    @Test func dropsEmptyNamesBadWeightsAndControlCharacters() {
        let summary = TasteSummary.normalized(artists: [entry("  ", 1), entry("Zero", 0), entry("Neg", -1), entry("Inf", .infinity),
                                                         entry("Ok\u{0}ay", 1)], genres: [])
        #expect(summary.topArtists == [entry("Okay", 1)])
        #expect(summary.topGenres.isEmpty)
    }

    @Test func longNamesAreCutToTheServerLimit() {
        let summary = TasteSummary.normalized(artists: [entry(String(repeating: "x", count: 200), 1)], genres: [entry(String(repeating: "g", count: 90), 1)])
        #expect(summary.topArtists[0].name.count == 80)
        #expect(summary.topGenres[0].name.count == 40)
    }

    @Test func emptyIsEmptyAndRoundTripsThroughJSON() throws {
        #expect(TasteSummary.normalized(artists: [], genres: []).isEmpty)
        let summary = TasteSummary(topArtists: [entry("A", 1)], topGenres: [entry("Pop", 0.5)], updatedAt: 1_800_000_000_123)
        let data = try JSONEncoder().encode(summary)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"top_artists\"") && text.contains("\"top_genres\"") && text.contains("\"updated_at\""))
        #expect(try JSONDecoder().decode(TasteSummary.self, from: data) == summary)
        #expect(summary.updated == Date(timeIntervalSince1970: 1_800_000_000.123))
    }

    @Test func decodesWhateverTheServerSends() throws {
        let partial = try JSONDecoder().decode(TasteSummary.self, from: Data(#"{"top_artists":[{"name":"A","weight":1}]}"#.utf8))
        #expect(partial.topArtists.count == 1 && partial.topGenres.isEmpty && partial.updatedAt == nil)
    }
}
