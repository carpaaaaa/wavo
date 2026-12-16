import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// I brani in evidenza: rotta senza token, la risposta del server com'è, i brani che non sono di Wavo scartati.
@Suite struct FeaturedTests {
    private let http = FakeTransport()

    @Test func rottaSenzaTokenEBraniComeLiMandaIlServer() async throws {
        http.on("GET", "/v1/featured", json: #"""
        {"tracks":[
          {"key":"wv:abcdefghij234567","title":"Caricato","artists":[{"name":"Uno"},{"name":"Due"}],"duration_ms":141014,
           "explicit":true,"refs":{"wavo":"abcdefghij234567"},"artwork":"https://media.example.org/cccccccccccccccccccccccccccccccc"},
          {"key":"isrc:ITABC2600001","title":"Non di Wavo","artists":[{"name":"Altro"}]},
          {"key":"wv:bbbbbbbbbbbbbbbb","title":"","artists":[]}
        ]}
        """#)
        let client = makeClient(http, token: testToken)
        let tracks = try await client.featuredTracks()
        let request = try #require(http.last)
        #expect(request.httpMethod == "GET")
        #expect(FakeTransport.path(of: request) == "/v1/featured")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(tracks.map(\.key) == ["wv:abcdefghij234567"])
        let primo = try #require(tracks.first)
        #expect(primo.artistLine == "Uno, Due")
        #expect(primo.durationMs == 141_014)
        #expect(primo.explicit == true)
        #expect(primo.artwork?.host == "media.example.org")
        #expect(primo.refs["wavo"] == "abcdefghij234567")
    }

    @Test func listaVuota() async throws {
        http.on("GET", "/v1/featured", json: #"{"tracks":[]}"#)
        let tracks = try await makeClient(http).featuredTracks()
        #expect(tracks.isEmpty)
    }
}
