import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport

@Suite struct SelectionTests {
    func bundle() -> ImportBundle {
        ImportBundle(collections: [
            ImportedCollection(name: "Liked Songs", kind: .liked, items: [ImportedTrack(title: "A", artist: "X")], origin: ImportOrigin.spotifyExport),
            ImportedCollection(name: "Road trip", kind: .playlist, items: [ImportedTrack(title: "B", artist: "Y"), ImportedTrack(title: "C", artist: "Z")],
                               origin: ImportOrigin.spotifyExport, declaredCount: 5, artworkURL: URL(string: "https://i.example/cover.jpg")),
            ImportedCollection(name: "Empty", kind: .playlist, origin: ImportOrigin.spotifyExport),
            ImportedCollection(name: "Saved Albums", kind: .albums, albums: [ImportedAlbum(title: "Discovery", artist: "Daft Punk")], origin: ImportOrigin.spotifyExport),
            ImportedCollection(name: "Followed Artists", kind: .artists, artists: [ImportedArtist(name: "Björk"), ImportedArtist(name: "Low")],
                               origin: ImportOrigin.spotifyExport),
        ], warnings: ["Road trip: 2 entries that are not songs were skipped.", "Saved Albums: 1 item was left out.", "General note."])
    }

    @Test func righeConConteggiECopertine() {
        let rows = bundle().rows
        // la raccolta vuota non si mostra
        #expect(rows.map(\.name) == ["Liked Songs", "Road trip", "Saved Albums", "Followed Artists"])
        #expect(rows.map(\.id) == ["0", "1", "3", "4"])
        #expect(rows.map(\.count) == [1, 5, 1, 2])
        #expect(rows[1].artworkURL?.absoluteString == "https://i.example/cover.jpg")
        #expect(rows.map(\.kind) == [.liked, .playlist, .albums, .artists])
    }

    @Test func sceltaTieneSoloLeRaccolteEISuoiAvvisi() {
        let chosen = bundle().selecting(["1", "4"])
        #expect(chosen.collections.map(\.name) == ["Road trip", "Followed Artists"])
        #expect(chosen.warnings == ["Road trip: 2 entries that are not songs were skipped.", "General note."])
        #expect(bundle().selecting([]).collections.isEmpty)
    }

    @Test func copertinaSoloHttps() throws {
        #expect(ImportArtwork.checked(URL(string: "http://i.example/a.jpg")) == nil)
        #expect(ImportArtwork.checked(URL(string: "file:///etc/passwd")) == nil)
        let collection = ImportedCollection(name: "P", kind: .playlist, origin: ImportOrigin.json, artworkURL: URL(string: "https://i.example/a.jpg"))
        let decoded = try JSONDecoder().decode(ImportedCollection.self, from: JSONEncoder().encode(collection))
        #expect(decoded.artworkURL == collection.artworkURL)
        let bad = try JSONDecoder().decode(ImportedCollection.self, from: Data(#"{"name":"P","artwork_url":"http://x.example/a.jpg"}"#.utf8))
        #expect(bad.artworkURL == nil)
    }
}

@Suite struct YouTubeTitlesTests {
    func takeout() -> ImportBundle {
        let ids = ["dQw4w9WgXcQ", "h5EofwRzit0", "u7K72X4eo_s", "zzzzzzzzzzz"]
        let items = ids.map { id -> ImportedTrack in
            var track = ImportedTrack(title: "", artist: "")
            track.sourceService = ImportService.youtube; track.sourceID = id
            return track
        }
        var library = ImportedTrack(title: "Never Gonna Give You Up", artist: "Rick Astley")
        library.sourceService = ImportService.youtube; library.sourceID = "dQw4w9WgXcQ"
        return ImportBundle(collections: [
            ImportedCollection(name: "Library Songs", kind: .liked, items: [library], origin: ImportOrigin.youtubeTakeout),
            ImportedCollection(name: "Road trip", kind: .playlist, items: items, origin: ImportOrigin.youtubeTakeout),
        ])
    }

    func oembed(_ id: String) -> String {
        "https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v%3D\(id)&format=json"
    }

    @Test func titoliDallaLibreriaEDallOEmbed() async throws {
        let http = FakeHTTP()
        http.on(oembed("h5EofwRzit0"), .json(#"{"title":"Get Lucky","author_name":"Daft Punk - Topic"}"#))
        http.on(oembed("u7K72X4eo_s"), .json(#"{"title":"Massive Attack - Teardrop (Official Video)","author_name":"MassiveAttackVEVO"}"#))
        http.on(oembed("zzzzzzzzzzz"), .json("Unauthorized", status: 401))
        let source = takeout().selecting(["1"])
        let titles = YouTubeTitles(http: http, identity: testIdentity, clock: TestClock().clock)
        let filled = try await titles.fill(source, library: YouTubeTitles.library(in: takeout()))
        let items = try #require(filled.collections.first?.items)
        #expect(items.map(\.title) == ["Never Gonna Give You Up", "Get Lucky", "Teardrop", ""])
        #expect(items.map(\.artist) == ["Rick Astley", "Daft Punk", "Massive Attack", ""])
        // la sigla resta, per il confronto e per riconoscere il brano dopo
        #expect(items.allSatisfy { $0.sourceService == ImportService.youtube && $0.sourceID != nil })
        #expect(filled.warnings == ["1 YouTube video is private or was removed, so its title couldn't be found."])
        // il brano della libreria non è stato chiesto in rete
        #expect(!http.urls.contains { $0.contains("dQw4w9WgXcQ") })
    }

    @Test func conLaChiaveCinquantaPerVolta() async throws {
        let http = FakeHTTP()
        let url = "https://www.googleapis.com/youtube/v3/videos?part=snippet,contentDetails&id=h5EofwRzit0,u7K72X4eo_s,zzzzzzzzzzz&maxResults=50&key=KEY"
        http.on(url, .json("""
        {"items":[{"id":"h5EofwRzit0","snippet":{"title":"Get Lucky","channelTitle":"Daft Punk - Topic"},"contentDetails":{"duration":"PT6M9S"}},
                  {"id":"u7K72X4eo_s","snippet":{"title":"Teardrop","channelTitle":"Massive Attack - Topic"},"contentDetails":{"duration":"PT5M31S"}}]}
        """))
        let titles = YouTubeTitles(http: http, identity: testIdentity, apiKey: "KEY", clock: TestClock().clock)
        let filled = try await titles.fill(takeout().selecting(["1"]), library: YouTubeTitles.library(in: takeout()))
        let items = try #require(filled.collections.first?.items)
        #expect(items[1].title == "Get Lucky" && items[1].durationMs == 369_000)
        #expect(http.urls.count == 1)
    }

    @Test func chiaveRifiutataSiDice() async {
        let http = FakeHTTP()
        let url = "https://www.googleapis.com/youtube/v3/videos?part=snippet,contentDetails&id=h5EofwRzit0,u7K72X4eo_s,zzzzzzzzzzz&maxResults=50&key=BAD"
        http.on(url, .json(#"{"error":{"message":"API key not valid."}}"#, status: 400))
        let titles = YouTubeTitles(http: http, identity: testIdentity, apiKey: "BAD", clock: TestClock().clock)
        await #expect(throws: ImportError.forbidden("API key not valid.")) {
            try await titles.fill(takeout().selecting(["1"]), library: YouTubeTitles.library(in: takeout()))
        }
    }

    @Test func formeDelTitolo() {
        #expect(YouTubeTitles.videoLabelsRemoved("Song (Official Music Video) [HD]") == "Song")
        #expect(YouTubeTitles.videoLabelsRemoved("Song (Live at Wembley)") == "Song (Live at Wembley)")
        #expect(YouTubeTitles.videoLabelsRemoved("Bohemian Rhapsody (Official Video Remastered)") == "Bohemian Rhapsody")
        #expect(YouTubeTitles.isoDurationMs("PT1H2M3S") == 3_723_000)
        #expect(YouTubeTitles.track(title: "Teardrop", channel: "Massive Attack - Topic")?.artist == "Massive Attack")
    }
}
