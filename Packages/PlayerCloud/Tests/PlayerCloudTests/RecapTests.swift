import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud

/// «Year in music» condiviso: cosa parte (solo le parti accese, mai i campi di risposta) e cosa torna.
@Suite struct RecapTests {
    private let http = FakeTransport()

    @Test func onlyTheCardPartsThatAreOnLeave() async throws {
        http.on("PUT", "/v1/me/recap", json: #"{"recap":{"period":"year","year":2026,"top_artists":["Bonobo"],"visibility":"friends","updated_at":5,"public_url":null,"image":null},"told_friends":true}"#)
        let client = makeClient(http, token: testToken)
        var card = Recap(period: .year, year: 2026, topArtists: ["Bonobo"])
        // i campi che arrivano solo in risposta non partono mai
        card.publicURL = "https://example.com"
        card.visibility = .everyone
        let shared = try await client.shareRecap(card, visibility: .friends, tellFriends: true)
        #expect(shared.toldFriends)
        #expect(shared.recap.visibility == .friends)
        #expect(shared.recap.topArtists == ["Bonobo"])
        let sent = try body(#require(http.last))
        #expect(sent == .object([
            "recap": .object(["period": .string("year"), "year": .number(2026), "top_artists": .array([.string("Bonobo")])]),
            "visibility": .string("friends"),
            "tell_friends": .bool(true),
        ]))
    }

    @Test func readsMineAndSomeoneElsesOrNothing() async throws {
        http.on("GET", "/v1/me/recap", json: #"{"recap":null}"#)
        http.on("GET", "/v1/users/ada/recap", json: #"{"recap":{"period":"all_time","listener":"night-owl","top_songs":[{"title":"Dracula","artist":"Tame Impala"}],"visibility":"everyone","updated_at":7}}"#)
        let client = makeClient(http, token: testToken)
        #expect(try await client.myRecap() == nil)
        let ada = try #require(try await client.recap(of: "@Ada"))
        #expect(ada.period == .allTime)
        #expect(ada.listener == "night-owl")
        #expect(ada.topSongs == [RecapSong(title: "Dracula", artist: "Tame Impala")])
        #expect(ada.totalSeconds == nil)
        #expect(ada.publicURL == nil)
    }

    @Test func anUnknownPeriodStillShowsTheCard() throws {
        let recap = try JSONDecoder().decode(Recap.self, from: Data(#"{"period":"decade","top_artists":["A"]}"#.utf8))
        #expect(recap.period == .allTime)
        #expect(recap.topArtists == ["A"])
    }

    @Test func removeAndImageUseTheirRoutes() async throws {
        http.on("DELETE", "/v1/me/recap", status: 204, json: "")
        http.on("PUT", "/v1/me/recap/image", json: #"{"image":{"url":"/v1/media/abc","type":"image/png","animated":false}}"#)
        let client = makeClient(http, token: testToken)
        try await client.removeRecap()
        let image = try await client.uploadRecapImage(png: Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(image.url == "/v1/media/abc")
        let request = try #require(http.last)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/png")
    }

    @Test func theNotificationKindIsKnown() throws {
        let json = #"{"id":"n1","kind":"recap_shared","from":{"id":"u1","handle":"ada","display_name":"Ada"},"data":{},"created_at":1,"read":false}"#
        let notification = try JSONDecoder().decode(AppNotification.self, from: Data(json.utf8))
        #expect(notification.kind == .recapShared)
        #expect(notification.payload == .recapShared)
    }
}
