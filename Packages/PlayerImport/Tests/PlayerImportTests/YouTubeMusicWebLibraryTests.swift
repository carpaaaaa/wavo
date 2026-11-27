import Foundation
import Testing
@testable import PlayerImport

/// Un sito finto: a ogni pagina chiesta risponde col JSON scritto qui, e ricorda cosa gli è stato chiesto.
final class FakeBrowse: YouTubeMusicBrowsing, @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [String: String] = [:]
    private(set) var asked: [String] = []

    func on(browse id: String, _ json: String) { pages["b:" + id] = json }
    func on(continuation token: String, _ json: String) { pages["c:" + token] = json }

    func browseJSON(browseID: String?, continuation: String?) async throws -> Data {
        let key = browseID.map { "b:" + $0 } ?? "c:" + (continuation ?? "")
        let json = lock.withLock { asked.append(key); return pages[key] }
        guard let json else { throw ImportError.notFound }
        return Data(json.utf8)
    }
}

/// Pezzi del JSON del sito, scritti come li manda: tessere, righe, seguiti.
enum SitoFinto {
    static func card(_ title: String, browse: String?, subtitle: [String] = [], thumb: String? = nil) -> String {
        let nav = browse.map { #","navigationEndpoint":{"browseEndpoint":{"browseId":"\#($0)"}}"# } ?? ""
        let sub = subtitle.map { #"{"text":"\#($0)"}"# }.joined(separator: ",")
        let image = thumb.map { #","thumbnailRenderer":{"musicThumbnailRenderer":{"thumbnail":{"thumbnails":[{"url":"https://x/small.jpg"},{"url":"\#($0)"}]}}}"# } ?? ""
        return #"{"musicTwoRowItemRenderer":{"title":{"runs":[{"text":"\#(title)"}]},"subtitle":{"runs":[\#(sub)]}\#(nav)\#(image)}}"#
    }

    static func row(_ title: String, video: String?, artists: [(String, String?)], album: (String, String)? = nil, duration: String? = "3:45",
                    grey: Bool = false) -> String {
        let artistRuns = artists.enumerated().map { index, artist -> String in
            let link = artist.1.map { #","navigationEndpoint":{"browseEndpoint":{"browseId":"\#($0)","browseEndpointContextSupportedConfigs":{"browseEndpointContextMusicConfig":{"pageType":"MUSIC_PAGE_TYPE_ARTIST"}}}}"# } ?? ""
            let separator = index == 0 ? "" : #"{"text":" & "},"#
            return separator + #"{"text":"\#(artist.0)"\#(link)}"#
        }.joined(separator: ",")
        let albumRuns = album.map { #"[{"text":"\#($0.0)","navigationEndpoint":{"browseEndpoint":{"browseId":"\#($0.1)"}}}]"# } ?? "[]"
        let fixed = duration.map { #","fixedColumns":[{"musicResponsiveListItemFixedColumnRenderer":{"text":{"runs":[{"text":"\#($0)"}]}}}]"# } ?? ""
        let item = video.map { #","playlistItemData":{"videoId":"\#($0)"}"# } ?? ""
        let policy = grey ? #","musicItemRendererDisplayPolicy":"MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT""# : ""
        return #"""
        {"musicResponsiveListItemRenderer":{"flexColumns":[
          {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"\#(title)"}]}}},
          {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[\#(artistRuns)]}}},
          {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":\#(albumRuns)}}}]\#(fixed)\#(item)\#(policy)}}
        """#
    }

    static func newContinuation(_ token: String) -> String {
        #"{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"\#(token)","request":"CONTINUATION_REQUEST_TYPE_BROWSE"}}}}"#
    }

    /// La Libreria, con la griglia delle playlist e il seguito nuovo in fondo.
    static func library(_ cards: [String], next: String? = nil) -> String {
        let items = (cards + (next.map { [newContinuation($0)] } ?? [])).joined(separator: ",")
        return #"{"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"gridRenderer":{"items":[\#(items)]}}]}}}}]}}}"#
    }

    /// Una pagina di playlist nella forma a due colonne, con i consigli sotto e il loro seguito (da non seguire).
    static func playlist(header count: String? = nil, rows: [String], next: String? = nil) -> String {
        let header = count.map { #"{"musicResponsiveHeaderRenderer":{"title":{"runs":[{"text":"Liked music"}]},"secondSubtitle":{"runs":[{"text":"\#($0)"},{"text":" • "},{"text":"60+ ore"}]}}}"# } ?? "{}"
        let items = (rows + (next.map { [newContinuation($0)] } ?? [])).joined(separator: ",")
        return #"""
        {"contents":{"twoColumnBrowseResultsRenderer":{
          "tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[\#(header)]}}}}],
          "secondaryContents":{"sectionListRenderer":{"contents":[
            {"musicPlaylistShelfRenderer":{"playlistId":"X","contents":[\#(items)]}},
            {"musicShelfRenderer":{"title":{"runs":[{"text":"Suggestions"}]},"contents":[\#(row("Not mine", video: "zzz", artists: [("Other", "UCo")]))],
              "continuations":[{"nextContinuationData":{"continuation":"SUGGESTIONS"}}]}}]}}}}}
        """#
    }
}

@Suite struct YouTubeMusicWebLibraryTests {
    @Test func panoramicaDallaLibreria() async throws {
        let site = FakeBrowse()
        site.on(browse: "FEmusic_liked_playlists", SitoFinto.library([
            SitoFinto.card("New playlist", browse: nil),
            SitoFinto.card("Liked music", browse: "VLLM", subtitle: ["Auto playlist"]),
            SitoFinto.card("Night drive", browse: "VLPLnight", subtitle: ["Playlist", " • ", "carpa", " • ", "1.204 brani"], thumb: "//lh3.googleusercontent.com/n=w544"),
            SitoFinto.card("Episodes for later", browse: "VLSE"),
        ], next: "P2"))
        site.on(continuation: "P2", #"{"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[\#(SitoFinto.card("Gym", browse: "VLPLgym", subtitle: ["Playlist • 23 songs"]))]}}]}"#)
        site.on(browse: "VLLM", SitoFinto.playlist(header: "2.345 brani", rows: [SitoFinto.row("A", video: "a1", artists: [("X", "UCx")])]))
        let overview = try await YouTubeMusicWebLibrary(transport: site).overview()
        #expect(overview.playlists.map(\.title) == ["Night drive", "Gym"])
        #expect(overview.playlists.map(\.id) == ["PLnight", "PLgym"])
        #expect(overview.playlists.map(\.itemCount) == [1204, 23])
        #expect(overview.playlists[0].artworkURL?.absoluteString == "https://lh3.googleusercontent.com/n=w544")
        #expect(overview.likesID == "LM" && overview.likedCount == 2345 && overview.likesTitle == "Liked music")
    }

    @Test func playlistPaginaDopoPaginaSenzaIConsigli() async throws {
        let site = FakeBrowse()
        site.on(browse: "VLPLnight", SitoFinto.playlist(rows: [
            SitoFinto.row("Get Lucky", video: "v1", artists: [("Daft Punk", "UCdp"), ("Pharrell Williams", "UCpw")], album: ("Random Access Memories", "MPREb_ram"), duration: "6:09"),
            SitoFinto.row("Gone", video: "v2", artists: [("Someone", "UCs")], grey: true),
        ], next: "N1"))
        // il seguito nella forma vecchia, con un altro seguito che non porta da nessuna parte
        site.on(continuation: "N1", #"""
        {"continuationContents":{"musicPlaylistShelfContinuation":{"contents":[\#(SitoFinto.row("Instant Crush", video: "v3", artists: [("Daft Punk", "UCdp")], album: ("Random Access Memories", "MPREb_ram"), duration: "5:37"))],
          "continuations":[{"nextContinuationData":{"continuation":"N2"}}]}}}
        """#)
        site.on(continuation: "N2", #"{"continuationContents":{"musicPlaylistShelfContinuation":{"contents":[]}}}"#)
        let summary = YouTubeLibrary.PlaylistSummary(id: "PLnight", title: "Night drive", itemCount: 3)
        let bundle = try await YouTubeMusicWebLibrary(transport: site).playlist(summary)
        let items = bundle.collections[0].items
        #expect(items.map(\.title) == ["Get Lucky", "Instant Crush"])
        #expect(items[0].artistNames == ["Daft Punk", "Pharrell Williams"] && items[0].album == "Random Access Memories")
        #expect(items[0].durationMs == 369_000 && items[0].sourceID == "v1" && items[0].sourceService == "youtube")
        #expect(bundle.collections[0].origin == ImportOrigin.youtubeWeb && bundle.collections[0].kind == .playlist)
        #expect(bundle.warnings == ["Night drive: 1 song is no longer available, so it was left out."])
        #expect(!site.asked.contains("c:SUGGESTIONS"))
    }

    /// Un canale che non è la pagina di un artista: il titolo «Artista - Titolo» si separa.
    @Test func videoCaricatoDaUnCanale() {
        let row = SitoFinto.row("Daft Punk - Get Lucky (Official Audio)", video: "v9", artists: [("DaftPunkVEVO", nil)], duration: "4:08")
        let object = JSON.dict(JSON.parse(Data(row.utf8)))!
        let track = YouTubeMusicWebLibrary.track(JSON.dict(object["musicResponsiveListItemRenderer"])!)
        #expect(track?.title == "Get Lucky" && track?.artist == "Daft Punk" && track?.durationMs == 248_000)
    }

    @Test func mipiaceDiventanoPreferiti() async throws {
        let site = FakeBrowse()
        site.on(browse: "VLLM", SitoFinto.playlist(header: "2 songs", rows: [
            SitoFinto.row("One", video: "o1", artists: [("A", "UCa")], album: ("Al", "MPREa")),
            SitoFinto.row("Two", video: "o2", artists: [("B", "UCb")], album: ("Bl", "MPREb")),
        ]))
        let overview = YouTubeLibrary.Overview(likesID: "LM", likedCount: 2, playlists: [], likesTitle: "Liked music")
        let bundle = try await YouTubeMusicWebLibrary(transport: site).likes(overview)
        #expect(bundle.collections.first?.kind == .liked && bundle.collections.first?.items.count == 2)
        #expect(bundle.collections.first?.name == "Liked music")
    }

    @Test func senzaAccessoChiedeDiEntrare() async throws {
        let site = FakeBrowse()
        site.on(browse: "FEmusic_liked_playlists", #"{"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"musicNotifierShelfRenderer":{"button":{"buttonRenderer":{"navigationEndpoint":{"signInEndpoint":{"hack":true}}}}}}]}}}}]}}}"#)
        await #expect(throws: ImportError.unauthorized) { try await YouTubeMusicWebLibrary(transport: site).overview() }
    }

    @Test func numeriInOgniLingua() {
        #expect(YouTubeMusicWebLibrary.firstNumber(in: "1.234 brani") == 1234)
        #expect(YouTubeMusicWebLibrary.firstNumber(in: "1,234 songs") == 1234)
        #expect(YouTubeMusicWebLibrary.firstNumber(in: "1\u{202F}234 titres") == 1234)
        #expect(YouTubeMusicWebLibrary.lastNumber(in: "Playlist • carpa • 23 songs") == 23)
        #expect(YouTubeMusicWebLibrary.durationMs("1:02:03") == 3_723_000)
        #expect(YouTubeMusicWebLibrary.durationMs("live") == nil)
    }

    /// Le risposte vere del sito (27 nov 2026, senza accesso, una playlist pubblica da 248 brani), accorciate a
    /// cinque righe più il seguito, e tre righe nella pagina dopo.
    @Test func paginaVeraDelSito() async throws {
        let first = try Fixture.text("youtube-web/playlist.json")
        let page = JSON.dict(JSON.parse(Data(first.utf8)))!
        #expect(YouTubeMusicWebLibrary.declaredCount(in: page) == 248)
        let shelf = YouTubeMusicWebLibrary.shelf(page)
        let read = YouTubeMusicWebLibrary.tracks(in: shelf)
        #expect(read.items.count + read.hidden == 5)
        #expect(read.items.first?.title == "Bohemian Rhapsody (Digital Remaster)" && read.items.first?.artist == "Queen")
        #expect(read.items.first?.durationMs == 360_000 && read.items.first?.sourceID == "fJ9rUzIMcZQ")
        // il seguito giusto è quello dello scaffale, non quello dei consigli sotto
        let token = YouTubeMusicWebLibrary.continuation(in: shelf)
        #expect(token?.hasPrefix("4qmFsgKHARIkVkxQTDBHdnNMUWlsME") == true)

        let site = FakeBrowse()
        site.on(browse: "VLPL0GvsLQil0MmYC96KEs_7dTNsLm1PS6JX", first)
        site.on(continuation: token ?? "", try Fixture.text("youtube-web/playlist-dopo.json"))
        let summary = YouTubeLibrary.PlaylistSummary(id: "PL0GvsLQil0MmYC96KEs_7dTNsLm1PS6JX", title: "Top 500", itemCount: 248)
        let bundle = try await YouTubeMusicWebLibrary(transport: site).playlist(summary)
        let all = bundle.collections[0].items
        #expect(all.count + (bundle.warnings.isEmpty ? 0 : 1) >= 7)
        #expect(site.asked.count == 2)
        // nessuna riga resta senza artista
        #expect(all.allSatisfy { !$0.artist.isEmpty })
    }
}
