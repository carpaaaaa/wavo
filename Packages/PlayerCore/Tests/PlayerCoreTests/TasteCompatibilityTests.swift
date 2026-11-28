import Foundation
import Testing
@testable import PlayerCore
import PlayerModels

// MARK: - La sintesi che si pubblica

@Suite struct TasteProfileTests {
    private func track(_ artist: String, album: String? = nil, key: String = UUID().uuidString) -> Track {
        Track(key: key, title: "T \(key)", artists: [ArtistRef(name: artist)], album: album.map { AlbumRef(title: $0, id: $0) })
    }

    @Test func artistsCarryTheTasteWeightsScaledToOne() {
        let now = Date()
        let plays = (0..<4).map { _ in Taste.Play(track: track("Daft Punk"), at: now) } + [Taste.Play(track: track("Justice"), at: now)]
        let summary = TasteProfile.summary(plays: plays, now: now)
        #expect(summary.topArtists.map(\.name) == ["Daft Punk", "Justice"])
        #expect(summary.topArtists[0].weight == 1)
        #expect(summary.topArtists[1].weight == 0.25)
        #expect(summary.topGenres.isEmpty)
    }

    @Test func heartsAndFollowedCountLikeInTheHome() {
        let summary = TasteProfile.summary(plays: [], hearts: [track("A"), track("A")], followed: [Artist(id: "dz:9", name: "B")],
                                           albums: [Album(id: "x", title: "X", artists: [ArtistRef(name: "C")])])
        // A: 2 + 2, B: 3, C: 1,5, come in `Taste.topArtists`
        #expect(summary.topArtists.map(\.name) == ["A", "B", "C"])
        #expect(summary.topArtists.map(\.weight) == [1, 0.75, 0.375])
    }

    @Test func genresComeFromTheAlbumsAndFadeWithTime() {
        let now = Date()
        let rock = Genre(id: 152, name: "Rock"), pop = Genre(id: 132, name: "Pop")
        let plays = [Taste.Play(track: track("A", album: "old"), at: now.addingTimeInterval(-84 * 86_400)),
                     Taste.Play(track: track("B", album: "new"), at: now)]
        let summary = TasteProfile.summary(plays: plays, albumGenres: ["old": [rock], "new": [pop], "none": []], now: now)
        #expect(summary.topGenres.map(\.name) == ["Pop", "Rock"])
        #expect(summary.topGenres[1].weight < 0.1)
    }

    @Test func respectsTheServerLimits() {
        let now = Date()
        let plays = (0..<60).map { Taste.Play(track: track("Artist \($0)", album: "a\($0)"), at: now) }
        let genres = Dictionary(uniqueKeysWithValues: (0..<60).map { ("a\($0)", [Genre(id: $0 + 1, name: "Genre \($0)")]) })
        let summary = TasteProfile.summary(plays: plays, albumGenres: genres, now: now)
        #expect(summary.topArtists.count == 20)
        #expect(summary.topGenres.count == 8)
    }
}

// MARK: - Il confronto

@Suite struct TasteCompatibilityTests {
    private func summary(_ artists: [(String, Double)], _ genres: [(String, Double)] = []) -> TasteSummary {
        TasteSummary(topArtists: artists.map { TasteSummary.Entry(name: $0.0, weight: $0.1) }, topGenres: genres.map { TasteSummary.Entry(name: $0.0, weight: $0.1) })
    }

    private let mine = [("Daft Punk", 1.0), ("Justice", 0.6), ("Moderat", 0.4), ("Bonobo", 0.2)]

    @Test func identicalTasteIsOneHundred() throws {
        let a = summary(mine, [("Electro", 1), ("Pop", 0.3)])
        let result = try #require(TasteCompatibility.compare(a, a))
        #expect(result.percent == 100)
        #expect(result.commonArtists.first == "Daft Punk")
        #expect(result.commonArtists.count == 4)
    }

    @Test func nothingInCommonIsZero() throws {
        let a = summary(mine, [("Electro", 1)])
        let b = summary([("Metallica", 1), ("Slayer", 0.5)], [("Metal", 1)])
        let result = try #require(TasteCompatibility.compare(a, b))
        #expect(result.percent == 0)
        #expect(result.commonArtists.isEmpty && result.commonGenres.isEmpty)
        #expect(result.sentence == "Different tastes. A good way to find something new.")
    }

    @Test func partialOverlapSitsInBetweenAndIsSymmetric() throws {
        let a = summary(mine, [("Electro", 1), ("Pop", 0.3)])
        let b = summary([("Justice", 1), ("Daft Punk", 0.5), ("Skrillex", 0.4), ("Zeds Dead", 0.3)], [("Electro", 1), ("Dubstep", 0.5)])
        let ab = try #require(TasteCompatibility.compare(a, b)), ba = try #require(TasteCompatibility.compare(b, a))
        #expect(ab.percent == ba.percent)
        #expect((30...90).contains(ab.percent))
        #expect(Set(ab.commonArtists) == ["Daft Punk", "Justice"])
        #expect(ab.commonGenres == ["Electro"])
    }

    @Test func moreSharedArtistsScoreHigher() throws {
        let base = summary(mine)
        let one = summary([("Daft Punk", 1), ("X1", 0.8), ("X2", 0.6), ("X3", 0.4)])
        let three = summary([("Daft Punk", 1), ("Justice", 0.8), ("Moderat", 0.6), ("X3", 0.4)])
        let scoreOne = try #require(TasteCompatibility.compare(base, one)).percent
        let scoreThree = try #require(TasteCompatibility.compare(base, three)).percent
        #expect(scoreOne > 0 && scoreOne < scoreThree)
    }

    @Test func genresAloneCountWhenBothHaveThemAndNoArtistsMatch() throws {
        let a = summary([("A", 1)], [("Rock", 1), ("Pop", 0.5)])
        let b = summary([("B", 1)], [("Rock", 1), ("Pop", 0.5)])
        let result = try #require(TasteCompatibility.compare(a, b))
        // gli artisti sono diversi (0), i generi uguali (1): 0,35 diventa 53 %
        #expect(result.percent == Int((100 * pow(0.35, 0.6)).rounded()))
        #expect(result.sentence.hasPrefix("Some overlap.") || result.sentence.hasPrefix("Plenty of overlap."))
        #expect(result.sentence.contains("Rock and Pop"))
    }

    @Test func oneSideWithoutGenresUsesArtistsOnly() throws {
        let a = summary(mine, [("Electro", 1)])
        let b = summary(mine)
        #expect(try #require(TasteCompatibility.compare(a, b)).percent == 100)
    }

    @Test func nothingToCompareGivesNothing() {
        let a = summary(mine, [("Electro", 1)])
        #expect(TasteCompatibility.compare(a, TasteSummary()) == nil)
        #expect(TasteCompatibility.compare(TasteSummary(), a) == nil)
        #expect(TasteCompatibility.compare(TasteSummary(), TasteSummary()) == nil)
        // artisti da una parte e solo generi dall'altra: niente in comune da misurare
        #expect(TasteCompatibility.compare(summary(mine), summary([], [("Electro", 1)])) == nil)
    }

    @Test func matchesNamesIgnoringCaseAccentsAndFeaturing() throws {
        let a = summary([("Beyoncé", 1)])
        let b = summary([("BEYONCE feat. Jay-Z", 1)])
        let result = try #require(TasteCompatibility.compare(a, b))
        #expect(result.percent == 100)
        #expect(result.commonArtists == ["Beyoncé"])
    }

    @Test func sentenceReadsWell() {
        #expect(TasteCompatibility.sentence(percent: 85, artists: ["A", "B", "C", "D"], genres: []) == "Almost the same taste. You both listen to A, B and C.")
        #expect(TasteCompatibility.sentence(percent: 62, artists: ["A", "B"], genres: []) == "A lot in common. You both listen to A and B.")
        #expect(TasteCompatibility.sentence(percent: 45, artists: ["A"], genres: ["Pop"]) == "Plenty of overlap. You both listen to A.")
        #expect(TasteCompatibility.sentence(percent: 25, artists: [], genres: ["Pop", "Rock", "Jazz"]) == "Some overlap. Different artists, but you both like Pop and Rock.")
        #expect(TasteCompatibility.sentence(percent: 5, artists: [], genres: []) == "Different tastes. A good way to find something new.")
    }

    @Test func commonSongIsTheFirstOfTheirsThatIKnow() {
        func track(_ title: String, _ artist: String, key: String) -> Track { Track(key: key, title: title, artists: [ArtistRef(name: artist)]) }
        let theirs = [track("Unknown Song", "Nobody", key: "a"), track("Get Lucky (Radio Edit)", "Daft Punk", key: "b"), track("One More Time", "Daft Punk", key: "c")]
        let mineKeys: Set<String> = [SongIdentity.key(track("Get Lucky", "Daft Punk", key: "other")), SongIdentity.key(theirs[2])]
        #expect(TasteCompatibility.commonSong(theirs: theirs, mine: mineKeys)?.key == "b")
        #expect(TasteCompatibility.commonSong(theirs: theirs, mine: []) == nil)
        #expect(TasteCompatibility.commonSong(theirs: [], mine: mineKeys) == nil)
    }

    @Test func publishingAndComparingUseTheSameSummary() throws {
        // A e B ascoltano le stesse cose: la sintesi che ognuno pubblica e quella che l'altro calcola per sé coincidono
        let now = Date()
        let plays = [("Daft Punk", 5), ("Justice", 3), ("Moderat", 1)].flatMap { name, n in
            (0..<n).map { _ in Taste.Play(track: Track(key: UUID().uuidString, title: "T", artists: [ArtistRef(name: name)]), at: now) }
        }
        let published = TasteProfile.summary(plays: plays, now: now)
        let local = TasteProfile.summary(plays: plays, now: now)
        #expect(published == local)
        #expect(try #require(TasteCompatibility.compare(published, local)).percent == 100)
    }
}
