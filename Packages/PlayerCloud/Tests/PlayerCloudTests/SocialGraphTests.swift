import Foundation
import Testing
@testable import PlayerCloud
import PlayerModels

/// Chi segue chi, le reazioni ai brani e il registro delle playlist a più mani. Le risposte in `Fixtures` sono
/// quelle vere di un server locale (`followers`, `following`, `user_public_follow`, `me_social`, `activity_social`,
/// `notifications_social`, `pulse_social`, `playlist_activity`, `reaction_put`).
@Suite struct SocialGraphTests {
    private let http = FakeTransport()

    // MARK: Seguire

    @Test func seguireSmetterePiuListe() async throws {
        http.on("PUT", "/v1/users/cara/follow", status: 204, json: "")
        http.on("DELETE", "/v1/users/cara/follow", status: 204, json: "")
        try http.on("GET", "/v1/users/ada/followers", fixture: "followers")
        try http.on("GET", "/v1/users/ada/following", fixture: "following")
        http.on("DELETE", "/v1/me/followers/u-9", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        try await client.follow(handle: "@Cara")
        try await client.unfollow(handle: "cara")
        let followers = try await client.followers(handle: "ada", cursor: "c_-1", limit: 20)
        #expect(FakeTransport.query(of: try #require(http.requests("GET", "/v1/users/ada/followers").first)) == ["cursor": "c_-1", "limit": "20"])
        #expect(followers.items.map(\.handle) == ["ben", "cara"])
        #expect(followers.items.map(\.following) == [false, true], "Ada segue Cara e non Ben")
        #expect(followers.nextCursor == nil)
        #expect(try await client.following(handle: "ada").items.map(\.handle) == ["cara"])
        try await client.removeFollower(userID: "u-9")
        #expect(http.requests.map { "\($0.httpMethod ?? "") \(FakeTransport.path(of: $0))" } == [
            "PUT /v1/users/cara/follow", "DELETE /v1/users/cara/follow", "GET /v1/users/ada/followers", "GET /v1/users/ada/following",
            "DELETE /v1/me/followers/u-9",
        ])
        #expect(try #require(http.requests("PUT", "/v1/users/cara/follow").first).httpBody == nil)
    }

    @Test func unaRigaDiElencoHaUtenteDaQuandoEChiGuardaLaSegue() throws {
        let page = try decodeFixture("followers", as: Page<FollowEntry>.self)
        let first = try #require(page.items.first)
        #expect(first.since.date > Date(timeIntervalSince1970: 1_000_000_000))
        #expect(first.id == first.user.id)
        #expect(first.displayName == first.user.displayName, "i campi dell'utente si leggono diretti")
        // Le due forme dello stesso oggetto: l'utente compatto più `since` e `following`.
        let raw = #"{"id":"u1","handle":"ben","display_name":"Ben","avatar":null,"accent":null,"since":1000}"#
        let entry = try JSONDecoder().decode(FollowEntry.self, from: Data(raw.utf8))
        #expect(entry.following == false, "senza il campo vale falso")
        #expect(entry.since.milliseconds == 1000)
    }

    @Test func ilProfiloPubblicoDiceCosaSiamoEPortaINumeri() throws {
        let user = try decodeFixture("user_public_follow", as: UserEnvelope.self).user
        #expect(user.follow == FollowState(following: true, followsYou: true, canFollow: true), "Ada e Cara si seguono")
        #expect(user.followers == 1)
        #expect(user.following == 1)
        // Un server di prima non manda niente di tutto questo.
        let old = try decodeFixture("user_public", as: UserEnvelope.self).user
        #expect(old.follow == nil, "un server di prima non manda il campo")
        #expect(old.followers == nil)
        #expect(old.following == nil)
    }

    @Test func ilMioProfiloHaIContiELeNuoveImpostazioni() throws {
        let me = try decodeFixture("me_social", as: Me.self)
        #expect(me.counts.followers == 2)
        #expect(me.counts.following == 1)
        #expect(me.user.privacy.followPolicy == .everyone)
        #expect(me.user.privacy.showFollowCounts)
        #expect(me.user.privacy.songReactions == .friends)
        let old = try decodeFixture("me", as: Me.self)
        #expect(old.counts.followers == 0)
        #expect(old.user.privacy.followPolicy == .everyone, "senza il campo valgono quelle di base")
        #expect(old.user.privacy.songReactions == .friends)
    }

    @Test func leNuoveImpostazioniPartonoSoloSeCambiano() async throws {
        let patch = ProfilePatch(privacy: PrivacyPatch(followPolicy: .nobody, showFollowCounts: false, songReactions: .followers))
        let value = try JSONDecoder().decode(JSONValue.self, from: Coding.encoder().encode(patch))
        #expect(value == .object(["privacy": .object([
            "follow_policy": .string("nobody"), "show_follow_counts": .bool(false), "song_reactions": .string("followers"),
        ])]))
        let empty = try JSONDecoder().decode(JSONValue.self, from: Coding.encoder().encode(PrivacyPatch()))
        #expect(empty == .object([:]))
    }

    // MARK: Reazioni

    @Test func reagireETogliere() async throws {
        try http.on("PUT", "/v1/users/ben/reactions/isrc%3ATEST00000001", fixture: "reaction_put")
        http.on("DELETE", "/v1/users/ben/reactions/isrc%3ATEST00000001", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        let done = try await client.react(handle: "@Ben", trackKey: "isrc:TEST00000001", with: .fire)
        #expect(done == .fire)
        #expect(try body(try #require(http.last)) == .object(["emoji": .string("fire")]))
        try await client.removeReaction(handle: "ben", trackKey: "isrc:TEST00000001")
        #expect(http.requests.map { "\($0.httpMethod ?? "") \(FakeTransport.path(of: $0))" } == [
            "PUT /v1/users/ben/reactions/isrc%3ATEST00000001", "DELETE /v1/users/ben/reactions/isrc%3ATEST00000001",
        ])
    }

    @Test func nonPermessoEUnNotFound() async throws {
        http.on("PUT", "/v1/users/ben/reactions/x", status: 404, json: #"{"error":"not_found","message":"Not found."}"#)
        let client = makeClient(http, token: testToken)
        do {
            try await client.react(handle: "ben", trackKey: "x", with: .love)
            Issue.record("doveva fallire")
        } catch let error as APIError {
            guard case .notFound = error else { Issue.record("doveva essere un notFound"); return }
            #expect(error.code == "not_found")
        }
    }

    @Test func iSettePrimiSegniEIlGlifoDiScorta() {
        #expect(SongReaction.all.map(\.rawValue) == ["love", "fire", "bolt", "clap", "headphones", "repeat", "drop"])
        #expect(SongReaction.all.allSatisfy { !$0.glyph.isEmpty && $0.glyph != "\u{2022}" })
        let unknown = SongReaction(rawValue: "comet")
        #expect(unknown.rawValue == "comet", "un segno nuovo resta com'è")
        #expect(unknown.glyph == "\u{2022}")
    }

    @Test func leVociDegliAmiciPortanoLaMiaReazioneESeSiPuoReagire() throws {
        let page = try decodeFixture("activity_social", as: ActivityEnvelope.self)
        let ben = try #require(page.items.first { $0.user.handle == "ben" })
        #expect(ben.myReaction == .fire)
        #expect(ben.canReact)
        // Una voce di un server di prima: nessuna reazione, e si può provare.
        let old = try decodeFixture("activity", as: ActivityEnvelope.self)
        #expect(old.items.allSatisfy { $0.myReaction == nil && $0.canReact })
    }

    @Test func leNotificheSommanoPiuPersone() throws {
        let page = try decodeFixture("notifications_social", as: NotificationsPage.self)
        let reaction = try #require(page.items.first { $0.kind == .songReaction })
        guard case .songReaction(let key, let title, let artist, let count, let tally) = reaction.payload else {
            Issue.record("doveva essere una reazione")
            return
        }
        #expect(key == "isrc:TEST00000002")
        #expect(title == "Brano 2")
        #expect(artist == "Artista di prova")
        #expect(count == 2)
        #expect(tally == [.fire: 1, .love: 1])
        #expect(reaction.from?.handle == "ben")
        let follow = try #require(page.items.first { $0.kind == .follow })
        #expect(follow.payload == .follow(count: 2))
        // Dati che non hanno la forma attesa non fanno cadere l'elenco.
        let broken = #"{"id":"n","kind":"song_reaction","from":null,"data":{"count":2},"created_at":1,"read":false}"#
        #expect(try JSONDecoder().decode(AppNotification.self, from: Data(broken.utf8)).payload == .unknown)
        let thin = #"{"id":"n","kind":"follow","from":null,"data":{},"created_at":1,"read":false}"#
        #expect(try JSONDecoder().decode(AppNotification.self, from: Data(thin.utf8)).payload == .follow(count: 1))
    }

    @Test func ilPulsePortaLeReazioniRicevuteSulBranoDiAdesso() async throws {
        try http.on("GET", "/v1/me/pulse", fixture: "pulse_social")
        let pulse = try await makeClient(http, token: testToken).pulse()
        let reactions = try #require(pulse.reactions)
        #expect(reactions.trackKey == "isrc:TEST00000002")
        #expect(reactions.counts == [.fire: 1, .love: 1])
        #expect(reactions.total == 2)
        #expect(reactions.ranked.map { $0.reaction } == [.love, .fire], "a pari merito, nell'ordine in cui si propongono")
        #expect(pulse.pulseSeconds == 120)
        #expect(pulse.supportsSocial)
        // Senza il campo (server di prima, o niente in ascolto) è nullo.
        http.on("GET", "/v1/me/pulse", json: #"{"notifications":{"items":[],"next_cursor":null,"unread":0},"activity":{"items":[]},"reactions":null}"#)
        let quiet = try await makeClient(http, token: testToken).pulse()
        #expect(quiet.reactions == nil)
        #expect(quiet.supportsSocial, "il campo c'è anche se è nullo")
        http.on("GET", "/v1/me/pulse", json: #"{"notifications":{"items":[],"next_cursor":null,"unread":0},"activity":{"items":[]}}"#)
        #expect(try await makeClient(http, token: testToken).pulse().supportsSocial == false, "un server di prima non lo manda")
    }

    @Test func iSegniPiuDatiVannoPrima() {
        let reactions = ReceivedReactions(trackKey: "k", counts: [.fire: 3, .love: 1, .drop: 3], total: 7)
        #expect(reactions.ranked.map { $0.reaction } == [.fire, .drop, .love])
        #expect(reactions.ranked.map { $0.count } == [3, 3, 1])
    }

    // MARK: Registro

    @Test func ilRegistroDiUnaPlaylist() async throws {
        try http.on("GET", "/v1/playlists/p-1/activity", fixture: "playlist_activity")
        let client = makeClient(http, token: testToken)
        let page = try await client.playlistActivity(id: "p-1", cursor: "9", limit: 50)
        #expect(FakeTransport.query(of: try #require(http.last)) == ["cursor": "9", "limit": "50"])
        #expect(page.items.map(\.kind) == [.remove, .add, .join])
        #expect(page.items.map(\.id) == [3, 2, 1])
        let add = page.items[1]
        #expect(add.user?.handle == "ben")
        #expect(add.count == 3)
        #expect(add.tracks.map(\.title) == ["Brano 1", "Brano 2", "Brano 3"])
        #expect(add.target == nil)
        let join = page.items[2]
        #expect(join.target?.handle == "ben")
        #expect(join.user?.handle == "ada")
        #expect(page.nextCursor == nil)
        // L'autore di una riga può non esserci più.
        let raw = #"{"id":4,"kind":"add","user":null,"target":null,"count":1,"tracks":[],"created_at":1,"updated_at":2}"#
        let gone = try JSONDecoder().decode(PlaylistActivity.self, from: Data(raw.utf8))
        #expect(gone.user == nil)
        #expect(PlaylistActivityKind(rawValue: "rename").rawValue == "rename", "un tipo nuovo resta com'è")
    }

    private struct UserEnvelope: Decodable { var user: PublicUser }
    private struct ActivityEnvelope: Decodable { var items: [ActivityEntry] }
}
