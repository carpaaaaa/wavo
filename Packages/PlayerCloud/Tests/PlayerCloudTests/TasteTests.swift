import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// I gusti condivisi: l'impostazione, la sintesi che parte e quella che arriva.
@Suite struct TasteTests {
    private let http = FakeTransport()

    private var sample: TasteSummary {
        TasteSummary(topArtists: [.init(name: "Daft Punk", weight: 1), .init(name: "Justice", weight: 0.6)],
                     topGenres: [.init(name: "Electro", weight: 1)], updatedAt: 1_800_000_000_000)
    }

    // MARK: Modelli

    @Test func theSettingIsOffByDefaultAndReadsFromTheServer() throws {
        #expect(PrivacySettings().shareTaste == false)
        #expect(PrivacySettings(shareTaste: true) != PrivacySettings())
        let on = try JSONDecoder().decode(PrivacySettings.self, from: Data(#"{"share_taste":true}"#.utf8))
        #expect(on.shareTaste)
        // un server più vecchio non la manda: vale spenta
        #expect(try JSONDecoder().decode(PrivacySettings.self, from: Data("{}".utf8)).shareTaste == false)
    }

    @Test func profilesCarryTheTasteWhenThereIsOne() throws {
        let json = """
        {"id":"u1","handle":"ada","display_name":"Ada","created_at":1795769010369,"relation":"friend","views":null,"discord":null,
         "taste":{"top_artists":[{"name":"Daft Punk","weight":1}],"top_genres":[{"name":"Electro","weight":0.5}],"updated_at":1795769010447}}
        """
        let user = try JSONDecoder().decode(PublicUser.self, from: Data(json.utf8))
        #expect(user.taste?.topArtists.first?.name == "Daft Punk")
        #expect(user.taste?.topGenres.first?.weight == 0.5)
        #expect(user.taste?.updatedAt == 1_795_769_010_447)
        let without = try JSONDecoder().decode(PublicUser.self, from: Data(#"{"id":"u2","handle":"ben","created_at":1,"taste":null}"#.utf8))
        #expect(without.taste == nil)
        let missing = try JSONDecoder().decode(PublicUser.self, from: Data(#"{"id":"u2","handle":"ben","created_at":1}"#.utf8))
        #expect(missing.taste == nil)
    }

    // MARK: Cosa parte

    @Test func turningItOnCanPublishInTheSameRequest() async throws {
        try http.on("PATCH", "/v1/me", fixture: "me")
        let client = makeClient(http, token: testToken)
        _ = try await client.setSharingTaste(true, publishing: sample)
        let request = try #require(http.last)
        #expect(request.httpMethod == "PATCH")
        let sent = try body(request)
        #expect(sent["privacy"] == .object(["share_taste": .bool(true)]))
        // il server mette l'ora: dal client non parte
        #expect(sent["taste"] == .object([
            "top_artists": .array([.object(["name": .string("Daft Punk"), "weight": .number(1)]), .object(["name": .string("Justice"), "weight": .number(0.6)])]),
            "top_genres": .array([.object(["name": .string("Electro"), "weight": .number(1)])]),
        ]))
    }

    @Test func turningItOffSendsOnlyTheSetting() async throws {
        try http.on("PATCH", "/v1/me", fixture: "me")
        let client = makeClient(http, token: testToken)
        // anche se si passa una sintesi, spegnendo non parte: il server la cancella
        _ = try await client.setSharingTaste(false, publishing: sample)
        #expect(try body(#require(http.last)) == .object(["privacy": .object(["share_taste": .bool(false)])]))
    }

    @Test func publishingAndClearingSendOnlyTheTasteField() async throws {
        try http.on("PATCH", "/v1/me", fixture: "me")
        let client = makeClient(http, token: testToken)
        _ = try await client.publishTaste(sample)
        #expect(try body(#require(http.last)).objectValue?.keys.sorted() == ["taste"])
        _ = try await client.updateProfile(ProfilePatch(taste: .clear))
        #expect(try body(#require(http.last)) == .object(["taste": .null]))
        #expect(String(decoding: try Coding.encoder().encode(ProfilePatch()), as: UTF8.self) == "{}")
    }

    // MARK: Gli amici

    @Test func friendsTasteFollowsThePages() async throws {
        let one = #"{"items":[{"user_id":"u1","taste":{"top_artists":[{"name":"A","weight":1}],"top_genres":[],"updated_at":5}}],"next_cursor":"c2"}"#
        let two = #"{"items":[{"user_id":"u2","taste":{"top_artists":[{"name":"B","weight":1}]}}],"next_cursor":null}"#
        http.on("GET", "/v1/friends/taste", json: one)
        http.on("GET", "/v1/friends/taste", json: two)
        let client = makeClient(http, token: testToken)
        let all = try await client.allFriendsTaste()
        #expect(all.map(\.userID) == ["u1", "u2"])
        #expect(all[0].taste.topArtists.first?.name == "A")
        let requests = http.requests("GET", "/v1/friends/taste")
        #expect(requests.count == 2)
        #expect(FakeTransport.query(of: requests[0])["limit"] == "100")
        #expect(FakeTransport.query(of: requests[0])["cursor"] == nil)
        #expect(FakeTransport.query(of: requests[1])["cursor"] == "c2")
    }
}
