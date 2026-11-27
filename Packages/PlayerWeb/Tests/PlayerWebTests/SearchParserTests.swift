import Testing
import Foundation
import PlayerModels
@testable import PlayerWeb

@Suite struct SearchParserTests {
    @Test func righeDiUnaRispostaVera() throws {
        let rows = WebSearchParser.songs(from: try Fixture.data("search-songs"))
        #expect(rows.count == 9)
        let first = try #require(rows.first)
        #expect(first.videoID == "BSTsnWoslP4")
        #expect(first.title == "Bohemian Rhapsody")
        #expect(first.artists == [ArtistRef(name: "Queen", id: "UCEPMVbUzImPl4p8k4LkGevA")])
        #expect(first.album == AlbumRef(title: "A Night At The Opera", id: "MPREb_eEpQf8QskKl"))
        #expect(first.durationMs == 355_000)
        #expect(first.isAudioTrack)
        #expect(first.explicit == false)
        // la copertina arriva piccola e si chiede più grande
        #expect(first.artwork?.absoluteString.contains("=w544-h544") == true)
        #expect(first.artwork?.host?.hasSuffix("googleusercontent.com") == true)
    }

    @Test func artistiInPiùETargaEsplicita() throws {
        let rows = WebSearchParser.songs(from: try Fixture.data("search-songs"))
        let explicit = try #require(rows.first { $0.videoID == "_Xsu44ppnFQ" })
        #expect(explicit.explicit)
        #expect(explicit.artists.map(\.name) == ["nimphia", "klyron"])
        #expect(explicit.durationMs == 114_000)
        let orchestra = try #require(rows.first { $0.videoID == "5eerN0oN_oU" })
        #expect(orchestra.artists.count == 3)
        #expect(orchestra.album?.title == "Symphonic Queen")
        #expect(orchestra.durationMs == 379_000)
    }

    @Test func unaRigaDiventaUnBrano() throws {
        let row = try #require(WebSearchParser.songs(from: try Fixture.data("search-songs")).first)
        let track = row.track
        #expect(track.key == "yt:BSTsnWoslP4")
        #expect(track.refs["youtube"] == "BSTsnWoslP4")
        #expect(track.artistLine == "Queen")
        #expect(track.durationMs == 355_000)
        #expect(track.explicit == nil)
    }

    @Test func rispostaNonFiltrata() throws {
        let data = try Fixture.data("search-plain")
        // il filtro dei brani si legge dai tasti della risposta
        #expect(WebSearchParser.songsFilterParams(from: data) == WebSearchParser.knownSongsParams)
        let rows = WebSearchParser.songs(from: data)
        // album e artisti non hanno un video: restano fuori
        #expect(rows.allSatisfy { WebSite.isVideoID($0.videoID) })
        let song = try #require(rows.first { $0.videoID == "BSTsnWoslP4" })
        // «Song • Queen»: la prima parola è il tipo, non un album né un artista
        #expect(song.artists.map(\.name) == ["Queen"])
        #expect(song.album == nil)
        #expect(Set(rows.map(\.videoID)).count == rows.count)
    }

    @Test func durate() {
        #expect(WebSearchParser.durationMs("5:55") == 355_000)
        #expect(WebSearchParser.durationMs("0:07") == 7_000)
        #expect(WebSearchParser.durationMs("1:02:03") == 3_723_000)
        #expect(WebSearchParser.durationMs(" 12:00 ") == 720_000)
        #expect(WebSearchParser.durationMs("5:75") == nil)
        #expect(WebSearchParser.durationMs("2.7B plays") == nil)
        #expect(WebSearchParser.durationMs("1981") == nil)
        #expect(WebSearchParser.durationMs("5:5:5:5") == nil)
        #expect(WebSearchParser.durationMs(":30") == nil)
        #expect(WebSearchParser.durationMs("") == nil)
    }

    @Test func rispostaRovinataNonFaDanni() {
        #expect(WebSearchParser.songs(from: Data("non è json".utf8)).isEmpty)
        #expect(WebSearchParser.songs(from: Data("{}".utf8)).isEmpty)
        #expect(WebSearchParser.songs(from: Data(#"{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":7}}]}}}"#.utf8)).isEmpty)
        #expect(WebSearchParser.songsFilterParams(from: Data("[]".utf8)) == nil)
        // una riga senza video o senza titolo si salta, le altre restano
        let odd = #"{"contents":{"sectionListRenderer":{"contents":[{"musicShelfRenderer":{"contents":[{"musicResponsiveListItemRenderer":{"flexColumns":[]}},{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"abcdefghijk"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Titolo"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Uno & Due"},{"text":" • "},{"text":"Un album"},{"text":" • "},{"text":"3:05"}]}}}]}}]}}]}}}"#
        let rows = WebSearchParser.songs(from: Data(odd.utf8))
        #expect(rows.count == 1)
        #expect(rows.first?.artists.map(\.name) == ["Uno", "Due"])
        #expect(rows.first?.album?.title == "Un album")
        #expect(rows.first?.durationMs == 185_000)
    }

    @Test func indirizziDelSito() {
        #expect(WebSite.videoID(from: URL(string: "https://music.youtube.com/watch?v=BSTsnWoslP4")!) == "BSTsnWoslP4")
        #expect(WebSite.videoID(from: URL(string: "https://www.youtube.com/watch?v=BSTsnWoslP4&list=x")!) == "BSTsnWoslP4")
        #expect(WebSite.videoID(from: URL(string: "https://youtu.be/BSTsnWoslP4")!) == "BSTsnWoslP4")
        #expect(WebSite.videoID(from: URL(string: "https://example.com/watch?v=BSTsnWoslP4")!) == nil)
        #expect(WebSite.videoID(from: URL(string: "https://music.youtube.com/watch?v=troppo-corto")!) == nil)
        #expect(WebSite.isVideoID("BSTsnWoslP4"))
        #expect(!WebSite.isVideoID("BSTsnWoslP4'"))
        #expect(!WebSite.isVideoID("\"><script>x"))
        let playable = YouTubeMusicSource.playable(videoID: "BSTsnWoslP4", durationMs: 355_000)
        let item = WebItem(id: "isrc:GBUM71029604", playable: playable, albumID: "a")
        #expect(item?.videoID == "BSTsnWoslP4")
        #expect(item?.durationHint == 355)
        #expect(WebItem(id: "x", playable: Playable(url: URL(string: "https://example.com/a.mp3")!, sourceID: "local")) == nil)
    }
}
