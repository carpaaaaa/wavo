import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// La scoperta delle playlist pubbliche: ricerca e più seguite. Rotte, parametri, la risposta vera del server
/// (presa da un server locale) e la figura del primo brano.
@Suite struct DiscoveryTests {
    private let http = FakeTransport()

    private func last() throws -> URLRequest { try #require(http.last) }

    private func playlistPage(_ names: [String], next: String?) -> String {
        let items = names.map { name in
            #"{"id":"\#(name)","name":"\#(name)","description":"","visibility":"public","collaborative":false,"accent":null,"cover":null,"owner":{"id":"u","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"item_count":1,"followers":0,"role":"viewer","pinned":false,"created_at":1,"updated_at":2}"#
        }.joined(separator: ",")
        return #"{"items":[\#(items)],"next_cursor":\#(next.map { "\"\($0)\"" } ?? "null")}"#
    }

    @Test func ricercaRottaEParametri() async throws {
        try http.on("GET", "/v1/playlists/search", fixture: "playlists_search")
        let client = makeClient(http, token: testToken)
        let page = try await client.searchPlaylists("late é+night")
        #expect(page.items.count == 1)
        let request = try last()
        #expect(request.httpMethod == "GET")
        #expect(FakeTransport.path(of: request) == "/v1/playlists/search")
        // Spazi, accenti e «+» codificati: il server legge i parametri come un modulo.
        #expect(request.url?.query == "q=late%20%C3%A9%2Bnight")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")

        try http.on("GET", "/v1/playlists/search", fixture: "playlists_search")
        _ = try await client.searchPlaylists("night", cursor: "abc_-", limit: 30)
        #expect(FakeTransport.query(of: try last()) == ["q": "night", "cursor": "abc_-", "limit": "30"])
    }

    @Test func piuSeguiteRottaEParametri() async throws {
        http.on("GET", "/v1/playlists/popular", json: #"{"items":[],"next_cursor":null}"#)
        http.on("GET", "/v1/playlists/popular", json: #"{"items":[],"next_cursor":null}"#)
        let client = makeClient(http, token: testToken)
        let empty = try await client.popularPlaylists()
        #expect(empty.items.isEmpty && empty.nextCursor == nil)
        #expect(try last().url?.query == nil)
        _ = try await client.popularPlaylists(cursor: "c1", limit: 12)
        #expect(FakeTransport.query(of: try last()) == ["cursor": "c1", "limit": "12"])
    }

    @Test func senzaSessioneNonParte() async throws {
        let client = makeClient(http)
        await #expect(throws: APIError.notSignedIn) { _ = try await client.searchPlaylists("night") }
        await #expect(throws: APIError.notSignedIn) { _ = try await client.popularPlaylists() }
        #expect(http.requests.isEmpty)
    }

    @Test func laRispostaVeraDelServer() throws {
        let page = try decodeFixture("playlists_search", as: Page<Playlist>.self)
        let list = try #require(page.items.first)
        #expect(list.name == "Late night drives")
        #expect(list.description == "For the empty road home.")
        #expect(list.visibility == .public)
        #expect(list.owner.handle == "ada")
        #expect(list.owner.displayName == "Ada")
        #expect(list.followers == 1)
        #expect(list.itemCount == 2)
        #expect(list.role == .follower)
        #expect(list.cover == nil)
        #expect(list.artwork == URL(string: "https://cdn.example.com/a.jpg"))
        #expect(list.canEditItems == false)
        #expect(page.nextCursor?.isEmpty == false)
    }

    @Test func figuraAssenteOScrittaMaleNonRompeLElenco() throws {
        // Gli altri elenchi non hanno artwork; un indirizzo scritto male o di un altro tipo vale nessuna figura.
        let without = try decodeFixture("user_playlists", as: Page<Playlist>.self)
        #expect(without.items.first?.artwork == nil)
        for value in [#""""#, "null", "42", #"{"url":"x"}"#] {
            let json = playlistPage(["a"], next: nil).replacingOccurrences(of: #""role":"#, with: #""artwork":\#(value),"role":"#)
            #expect(json.contains("artwork"))
            let page = try JSONDecoder().decode(Page<Playlist>.self, from: Data(json.utf8))
            #expect(page.items.first?.artwork == nil, "artwork \(value)")
        }
    }

    @Test func tutteLePagineDellaRicerca() async throws {
        http.on("GET", "/v1/playlists/search", json: playlistPage(["a", "b"], next: "c1"))
        http.on("GET", "/v1/playlists/search", json: playlistPage(["c"], next: nil))
        let client = makeClient(http, token: testToken)
        let all = try await Pagination.collect { cursor in try await client.searchPlaylists("ab", cursor: cursor, limit: 2) }
        #expect(all.map(\.id) == ["a", "b", "c"])
        #expect(http.requests.map { FakeTransport.query(of: $0)["cursor"] } == [nil, "c1"])
        #expect(http.requests.allSatisfy { FakeTransport.query(of: $0)["q"] == "ab" })
    }
}
