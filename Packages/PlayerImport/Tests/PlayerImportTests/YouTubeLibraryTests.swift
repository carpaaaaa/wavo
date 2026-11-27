import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport

@Suite struct YouTubeLibraryTests {
    let base = "https://www.googleapis.com/youtube/v3"

    func api(_ http: FakeHTTP) -> YouTubeLibrary {
        YouTubeLibrary(http: http, identity: testIdentity, tokens: FakeTokens(), clock: TestClock().clock)
    }

    @Test func panoramicaConPlaylistEMiPiace() async throws {
        let http = FakeHTTP()
        http.on("\(base)/channels?part=contentDetails&mine=true", .json(#"{"items":[{"contentDetails":{"relatedPlaylists":{"likes":"LL","uploads":""}}}]}"#))
        http.on("\(base)/playlistItems?part=id&playlistId=LL&maxResults=1", .json(#"{"items":[{"id":"x"}],"pageInfo":{"totalResults":812}}"#))
        http.on("\(base)/playlists?part=snippet,contentDetails&mine=true&maxResults=50", .json("""
        {"items":[{"id":"PLa","snippet":{"title":"Night drive","description":"","thumbnails":{"default":{"url":"https://i.ytimg.com/a/default.jpg"},"high":{"url":"https://i.ytimg.com/a/hq.jpg"}}},"contentDetails":{"itemCount":42}}],
         "nextPageToken":"P2"}
        """))
        http.on("\(base)/playlists?part=snippet,contentDetails&mine=true&maxResults=50&pageToken=P2", .json("""
        {"items":[{"id":"PLb","snippet":{"title":"Gym","description":"Loud"},"contentDetails":{"itemCount":7}}]}
        """))
        let overview = try await api(http).overview()
        #expect(overview.likesID == "LL" && overview.likedCount == 812)
        #expect(overview.playlists.map(\.title) == ["Night drive", "Gym"])
        #expect(overview.playlists.map(\.itemCount) == [42, 7])
        #expect(overview.playlists[0].artworkURL?.absoluteString == "https://i.ytimg.com/a/hq.jpg")
        #expect(overview.playlists[1].description == "Loud")
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" })
    }

    @Test func vociDellaPlaylist() async throws {
        let http = FakeHTTP()
        http.on("\(base)/playlistItems?part=snippet&playlistId=PLa&maxResults=50", .json("""
        {"items":[
          {"snippet":{"title":"Get Lucky","videoOwnerChannelTitle":"Daft Punk - Topic","publishedAt":"2024-01-02T10:00:00Z","resourceId":{"kind":"youtube#video","videoId":"h5EofwRzit0"}}},
          {"snippet":{"title":"Private video","resourceId":{"kind":"youtube#video","videoId":"aaaaaaaaaaa"}}},
          {"snippet":{"title":"Massive Attack - Teardrop (Official Video)","videoOwnerChannelTitle":"MassiveAttackVEVO","resourceId":{"kind":"youtube#video","videoId":"u7K72X4eo_s"}}}
        ]}
        """))
        let summary = YouTubeLibrary.PlaylistSummary(id: "PLa", title: "Night drive", itemCount: 3, artworkURL: URL(string: "https://i.ytimg.com/a/hq.jpg"))
        let bundle = try await api(http).playlist(summary)
        let playlist = try #require(bundle.collections.first)
        #expect(playlist.origin == ImportOrigin.youtubeAPI && playlist.kind == .playlist && playlist.declaredCount == 3)
        #expect(playlist.items.map(\.title) == ["Get Lucky", "Teardrop"])
        #expect(playlist.items.map(\.artist) == ["Daft Punk", "Massive Attack"])
        #expect(playlist.items[0].sourceID == "h5EofwRzit0" && playlist.items[0].addedAt != nil)
        #expect(playlist.artworkURL != nil)
        #expect(bundle.warnings == ["Night drive: 1 video is private or was removed, so it was left out."])
    }

    @Test func apiSpentaSiDiceComeAccenderla() async {
        let http = FakeHTTP()
        http.on("\(base)/channels?part=contentDetails&mine=true",
                .json(#"{"error":{"code":403,"message":"disabled","errors":[{"reason":"accessNotConfigured"}]}}"#, status: 403))
        await #expect(throws: ImportError.forbidden("Turn on YouTube Data API v3 in the Google Cloud project of your app.")) {
            try await api(http).overview()
        }
    }

    @Test func quotaFinita() async {
        let http = FakeHTTP()
        http.on("\(base)/channels?part=contentDetails&mine=true",
                .json(#"{"error":{"code":403,"message":"quota","errors":[{"reason":"quotaExceeded"}]}}"#, status: 403))
        await #expect(throws: ImportError.rateLimited(retryAfter: nil)) { try await api(http).overview() }
    }

    @Test func accessoAGoogle() async throws {
        let auth = GoogleAuth(clientID: "516013000000-abcdefghij0123456789abcdefghij01.apps.googleusercontent.com", clientSecret: "S", redirectURI: "http://127.0.0.1:5555/")
        let request = try #require(auth.makeRequest(verifier: "v".padding(toLength: 64, withPad: "v", startingAt: 0), state: "st"))
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        #expect(request.url.host == "accounts.google.com")
        #expect(value("scope") == GoogleAuth.readScope && value("code_challenge_method") == "S256" && value("redirect_uri") == "http://127.0.0.1:5555/")
        #expect(GoogleAuth.looksLikeClientID("516013000000-abcdefghij0123456789abcdefghij01.apps.googleusercontent.com") && !GoogleAuth.looksLikeClientID("abc"))

        let http = FakeHTTP()
        http.on("https://oauth2.googleapis.com/token", .json(#"{"access_token":"ya29.x","expires_in":3599,"scope":"https://www.googleapis.com/auth/youtube.readonly"}"#))
        let token = try await auth.exchange(code: "c", verifier: request.verifier, http: http, identity: testIdentity)
        #expect(token.accessToken == "ya29.x")
        let body = String(decoding: http.requests.first?.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("client_secret=S") && body.contains("code_verifier=") && body.contains("grant_type=authorization_code"))
        #expect(throws: ImportError.oauth("access was not granted")) {
            try auth.code(fromCallback: URL(string: "http://127.0.0.1:5555/?error=access_denied&state=st")!, expectedState: "st")
        }
    }
}
