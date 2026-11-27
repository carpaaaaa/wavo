import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// Per ogni area una rotta o due: metodo, percorso, parametri, intestazioni e corpo devono essere quelli del contratto.
@Suite struct RequestBuildingTests {
    private let http = FakeTransport()

    private func last() throws -> URLRequest { try #require(http.last) }

    // MARK: Intestazioni e indirizzi

    @Test func intestazioniDiUnaRichiestaConSessione() async throws {
        try http.on("GET", "/v1/me", fixture: "me")
        let client = makeClient(http, token: testToken)
        _ = try await client.me()
        let request = try last()
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://server.test/v1/me")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "ProvaLettore/1.2 (\(ClientIdentity.platform))")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
        #expect(request.httpBody == nil)
    }

    @Test func leRottePubblicheNonPortanoIlToken() async throws {
        try http.on("GET", "/v1/handles/check", fixture: "handle_taken")
        let client = makeClient(http, token: testToken)
        let answer = try await client.checkHandle("Ada 99+x")
        #expect(answer.reason == .taken)
        let request = try last()
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        // Spazi e più codificati: il server legge i parametri come un modulo, dove «+» vuol dire spazio.
        #expect(request.url?.query == "handle=Ada%2099%2Bx")
    }

    @Test func senzaSessioneNonParteNiente() async throws {
        let client = makeClient(http)
        await #expect(throws: APIError.notSignedIn) { _ = try await client.me() }
        #expect(http.requests.isEmpty)
    }

    @Test func baseConPercorsoEChiaviCodificate() async throws {
        let client = APIClient(baseURL: URL(string: "https://example.org/musica/")!, identity: testIdentity, transport: http,
                               store: InMemorySessionStore(token: testToken))
        http.on("DELETE", "/musica/v1/library/track/isrc%3AAB%2F12%20%3F%23", status: 204, json: "")
        try await client.removeFromLibrary(kind: .track, key: "isrc:AB/12 ?#")
        #expect(try last().url?.absoluteString == "https://example.org/musica/v1/library/track/isrc%3AAB%2F12%20%3F%23")
        #expect(APIClient.encodeSegment("..") == "%2E%2E")
        #expect(client.mediaURL(MediaImage(url: "/v1/media/abc", type: "image/png")).absoluteString == "https://example.org/musica/v1/media/abc")
        #expect(client.jamSocketURL(code: "ab2cd3", ticket: "tkt_x").absoluteString == "wss://example.org/musica/v1/jams/AB2CD3/ws?ticket=tkt_x")
    }

    @Test func identitàDelClient() {
        #expect(testIdentity.device == "ProvaLettore 1.2 (\(ClientIdentity.platform))")
        #expect(ClientIdentity(name: "Nome Lungo", version: "2/3\n").userAgent == "Nome-Lungo/2-3 (\(ClientIdentity.platform))")
        #expect(ClientIdentity(name: "N", version: "1", deviceName: "  Il Mac di casa\n").device == "Il Mac di casa")
        #expect(ClientIdentity(name: "N", version: "1", deviceName: String(repeating: "x", count: 300)).device.count == 100)
    }

    // MARK: Account

    @Test func registrazione() async throws {
        try http.on("POST", "/v1/auth/signup", status: 202, fixture: "signup_ada")
        let client = makeClient(http)
        let pending = try await client.signUp(email: "ada@example.com", password: "password-lunga", handle: "ada", displayName: "Ada", language: .italian)
        #expect(pending.devCode != nil)
        let request = try last()
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(try body(request) == .object(["email": .string("ada@example.com"), "password": .string("password-lunga"), "handle": .string("ada"),
                                              "display_name": .string("Ada"), "language": .string("it")]))
    }

    @Test func registrazioneSenzaIFacoltativi() async throws {
        try http.on("POST", "/v1/auth/signup", status: 202, fixture: "signup_ada")
        _ = try await makeClient(http).signUp(email: "a@example.com", password: "password-lunga", handle: "ada")
        #expect(try body(last()).objectValue?.keys.sorted() == ["email", "handle", "password"])
    }

    @Test func passwordDimenticataESessioni() async throws {
        try http.on("POST", "/v1/auth/password/forgot", status: 202, fixture: "forgot")
        http.on("POST", "/v1/auth/password/reset", status: 204, json: "")
        try http.on("GET", "/v1/auth/sessions", fixture: "sessions")
        http.on("DELETE", "/v1/auth/sessions/08ed4790", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        #expect(try await client.forgotPassword(email: "ada@example.com")?.count == 6)
        #expect(try await client.sessions().count == 2)
        try await client.revokeSession(id: "08ed4790")
        #expect(try last().httpMethod == "DELETE")
        try await client.resetPassword(email: "ada@example.com", code: "123456", newPassword: "nuova-password")
        #expect(try body(last()) == .object(["email": .string("ada@example.com"), "code": .string("123456"), "password": .string("nuova-password")]))
        // Il server ha chiuso tutte le sessioni: anche qui non c'è più.
        #expect(await client.isSignedIn == false)
    }

    @Test func eliminazioneDellAccount() async throws {
        http.on("DELETE", "/v1/me", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        try await client.deleteAccount(password: "password-lunga")
        #expect(try body(last()) == .object(["password": .string("password-lunga")]))
        #expect(await client.isSignedIn == false)

        let other = makeClient(http, token: testToken)
        try await other.deleteAccount(confirmingHandle: "ada")
        #expect(try body(last()) == .object(["handle": .string("ada")]))
    }

    // MARK: Profilo e immagini

    @Test func modificaDelProfilo() async throws {
        try http.on("PATCH", "/v1/me", fixture: "me")
        let client = makeClient(http, token: testToken)
        let patch = ProfilePatch(
            bio: "", accent: .set("#ff8800"), bannerColor: .clear, theme: .set(ProfileTheme(colors: ["#FF0066", "#3300FF"], angle: 90)),
            card: .set(ProfileCard(opacity: 0.8, blur: 12)), nameEffect: .glow, avatarRing: .clear,
            status: .set(ProfileStatus(emoji: "🎧", text: "cuffie", expiresAt: ServerTime(milliseconds: 1_800_000_000_000))),
            showcase: [ShowcaseEntry(kind: .album, fields: ["key": .string("h:album1"), "title": .string("Un album")])],
            anthem: .set(track(1)), links: [ProfileLink(kind: .website, url: "https://example.com/ada", label: "Sito")],
            featuredBadges: [FeaturedBadge(id: .seasonPodium, season: "2026-10"), FeaturedBadge(id: .member)],
            handle: "ada.nuova", privacy: PrivacyPatch(shareListening: .off, privateUntil: .clear, leaderboard: false))
        let me = try await client.updateProfile(patch)
        #expect(me.user.handle == "ada19629")
        #expect(await client.currentUser?.handle == "ada19629")

        let sent = try body(last())
        #expect(try last().httpMethod == "PATCH")
        #expect(sent["bio"] == .string(""))
        #expect(sent["accent"] == .string("#ff8800"))
        #expect(sent["banner_color"] == .null)
        #expect(sent["theme"] == .object(["colors": .array([.string("#FF0066"), .string("#3300FF")]), "angle": .number(90)]))
        #expect(sent["card"] == .object(["opacity": .number(0.8), "blur": .number(12)]))
        #expect(sent["name_effect"] == .string("glow"))
        #expect(sent["avatar_ring"] == .null)
        #expect(sent["status"] == .object(["emoji": .string("🎧"), "text": .string("cuffie"), "expires_at": .number(1_800_000_000_000)]))
        #expect(sent["showcase"] == .array([.object(["kind": .string("album"), "key": .string("h:album1"), "title": .string("Un album")])]))
        #expect(sent["anthem"]?["key"] == .string("isrc:TEST00000001"))
        #expect(sent["anthem"]?["duration_ms"] == .number(180_000))
        #expect(sent["links"] == .array([.object(["kind": .string("website"), "url": .string("https://example.com/ada"), "label": .string("Sito")])]))
        #expect(sent["featured_badges"] == .array([.object(["id": .string("season_podium"), "season": .string("2026-10")]), .object(["id": .string("member")])]))
        #expect(sent["handle"] == .string("ada.nuova"))
        #expect(sent["privacy"] == .object(["share_listening": .string("off"), "private_until": .null, "leaderboard": .bool(false)]))
        // Quello che non è stato toccato non parte.
        #expect(sent["display_name"] == nil)
        #expect(sent["pronouns"] == nil)
        #expect(sent["language"] == nil)
    }

    @Test func modificaVuotaMandaUnOggettoVuoto() throws {
        #expect(String(decoding: try Coding.encoder().encode(ProfilePatch()), as: UTF8.self) == "{}")
        #expect(String(decoding: try Coding.encoder().encode(PlaylistPatch()), as: UTF8.self) == "{}")
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(String(decoding: try Coding.encoder().encode(PrivacyPatch(privateUntil: .set(until))), as: UTF8.self) == #"{"private_until":1800000000000}"#)
    }

    @Test func caricamentoDiUnImmagine() async throws {
        try http.on("PUT", "/v1/me/avatar", fixture: "avatar")
        let client = makeClient(http, token: testToken)
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let image = try await client.uploadProfileImage(.avatar, data: bytes, contentType: "image/png")
        #expect(image.type == "image/png")
        let request = try last()
        #expect(request.httpMethod == "PUT")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/png")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")
        #expect(request.httpBody == bytes)

        http.on("DELETE", "/v1/me/background", status: 204, json: "")
        try await client.deleteProfileImage(.background)
        #expect(FakeTransport.path(of: try last()) == "/v1/me/background")
        #expect(ProfileImageSlot.avatar.maxBytes == 4 * 1024 * 1024)
        #expect(ProfileImageSlot.banner.maxBytes == 8 * 1024 * 1024)
    }

    @Test func scaricamentoDiUnImmagine() async throws {
        http.on("GET", "/v1/media/rfehmkg53hukyqmenlhqrgxbvw2tg4y7", data: Data([1, 2, 3]), contentType: "image/gif")
        let client = makeClient(http)
        let (data, type) = try await client.media(MediaImage(url: "/v1/media/rfehmkg53hukyqmenlhqrgxbvw2tg4y7", type: "image/png"))
        #expect(data == Data([1, 2, 3]))
        #expect(type == "image/gif")
        #expect(try last().value(forHTTPHeaderField: "Authorization") == nil)
    }

    // MARK: Utenti e ricerca

    @Test func profiloDiUnAltroERicerca() async throws {
        try http.on("GET", "/v1/users/ada19629", fixture: "user_public")
        try http.on("GET", "/v1/users/search", fixture: "search")
        try http.on("GET", "/v1/users/ada19629/playlists", fixture: "user_playlists")
        try http.on("GET", "/v1/users/ada19629/stats", fixture: "user_stats")
        let client = makeClient(http, token: testToken)
        #expect(try await client.user(handle: "@Ada19629").relation == .friend)
        #expect(try await client.searchUsers("ad é").count == 2)
        #expect(try last().url?.query == "q=ad%20%C3%A9")
        _ = try await client.userPlaylists(handle: "ada19629", cursor: "abc_-", limit: 20)
        #expect(FakeTransport.query(of: try last()) == ["cursor": "abc_-", "limit": "20"])
        #expect(try await client.userStats(handle: "ada19629").totalHours == 0)
    }

    // MARK: Amici e blocchi

    @Test func amicizie() async throws {
        try http.on("POST", "/v1/friends/requests", status: 201, fixture: "friend_request")
        try http.on("POST", "/v1/friends/requests/r-1/accept", fixture: "friend_accept")
        http.on("POST", "/v1/friends/requests/r-1/decline", status: 204, json: "")
        http.on("DELETE", "/v1/friends/requests/r-1", status: 204, json: "")
        http.on("DELETE", "/v1/friends/u-2", status: 204, json: "")
        http.on("POST", "/v1/blocks", status: 204, json: "")
        http.on("DELETE", "/v1/blocks/u-2", status: 204, json: "")
        let client = makeClient(http, token: testToken)

        guard case .pending = try await client.requestFriend(handle: "ada19629") else {
            Issue.record("doveva restare in attesa")
            return
        }
        #expect(try body(last()) == .object(["handle": .string("ada19629")]))
        #expect(try await client.acceptFriendRequest(id: "r-1").handle == "ben19629")
        #expect(try last().httpBody == nil)
        try await client.declineFriendRequest(id: "r-1")
        try await client.withdrawFriendRequest(id: "r-1")
        try await client.removeFriend(userID: "u-2")
        try await client.block(userID: "u-2")
        #expect(try body(last()) == .object(["user_id": .string("u-2")]))
        try await client.unblock(userID: "u-2")
        #expect(http.requests.map { "\($0.httpMethod ?? "") \(FakeTransport.path(of: $0))" } == [
            "POST /v1/friends/requests", "POST /v1/friends/requests/r-1/accept", "POST /v1/friends/requests/r-1/decline",
            "DELETE /v1/friends/requests/r-1", "DELETE /v1/friends/u-2", "POST /v1/blocks", "DELETE /v1/blocks/u-2",
        ])
    }

    // MARK: Ascolto

    @Test func presenza() async throws {
        try http.on("PUT", "/v1/me/presence", fixture: "presence")
        http.on("DELETE", "/v1/me/presence", status: 204, json: "")
        try http.on("GET", "/v1/friends/activity", fixture: "activity")
        let client = makeClient(http, token: testToken)
        let result = try await client.putPresence(track: track(3), positionMs: 42_000, playing: true,
                                                  context: PresenceContext(kind: .playlist, id: "p1", name: "Mattina"))
        #expect(result.shared)
        let sent = try body(last())
        #expect(sent["track"]?["key"] == .string("isrc:TEST00000003"))
        #expect(sent["track"]?["title"] == .string("Brano 3"))
        #expect(sent["track"]?["artists"] == .array([.object(["name": .string("Artista di prova")])]))
        #expect(sent["position_ms"] == .number(42_000))
        #expect(sent["playing"] == .bool(true))
        #expect(sent["context"] == .object(["kind": .string("playlist"), "id": .string("p1"), "name": .string("Mattina")]))

        _ = try await client.putPresence(track: track(3), positionMs: -5, playing: false)
        let paused = try body(last())
        #expect(paused["position_ms"] == .number(0))
        #expect(paused["context"] == nil)
        try await client.clearPresence()
        #expect(try last().httpMethod == "DELETE")
        #expect(try await client.friendsActivity().count == 1)
    }

    // MARK: Libreria

    @Test func libreria() async throws {
        try http.on("GET", "/v1/library", fixture: "library_since")
        try http.on("PUT", "/v1/library/track/isrc%3ATEST00000001", fixture: "library_put")
        try http.on("PUT", "/v1/library/album/h%3Aalbum1", fixture: "library_put_album")
        try http.on("POST", "/v1/library/import", fixture: "library_import")
        let client = makeClient(http, token: testToken)

        _ = try await client.library(kind: .track, since: ServerTime(milliseconds: 1_795_769_564_097), cursor: "c", limit: 2)
        #expect(FakeTransport.query(of: try last()) == ["kind": "track", "since": "1795769564097", "cursor": "c", "limit": "2"])
        _ = try await client.library()
        #expect(try last().url?.query == nil)

        let entry = try await client.saveToLibrary(track(1))
        #expect(entry.kind == .track)
        #expect(try body(last())["key"] == .string("isrc:TEST00000001"))
        _ = try await client.saveToLibrary(AlbumSnapshot(key: "h:album1", title: "Un album", artists: [ArtistRef(name: "Qualcuno")]))
        #expect(try body(last())["title"] == .string("Un album"))

        let added = try await client.importLibrary(tracks: [track(2), track(3)], artists: [ArtistSnapshot(key: "h:artist1", name: "Qualcuno")])
        #expect(added == 3)
        let imported = try body(last())
        #expect(imported["tracks"]?.arrayValue?.count == 2)
        #expect(imported["artists"]?.arrayValue?.first?["name"] == .string("Qualcuno"))
        // Un elenco vuoto non parte nemmeno.
        #expect(imported["albums"] == nil)
    }

    @Test func importazioneGrandeAPezzi() async throws {
        http.on("POST", "/v1/library/import", json: #"{"added":500}"#)
        http.on("POST", "/v1/library/import", json: #"{"added":500}"#)
        http.on("POST", "/v1/library/import", json: #"{"added":7}"#)
        let client = makeClient(http, token: testToken)
        let added = try await client.importLibrary(allTracks: (0..<1007).map { track($0) })
        #expect(added == 1007)
        let sizes = try http.requests.map { try body($0)["tracks"]?.arrayValue?.count ?? 0 }
        #expect(sizes == [500, 500, 7])
    }

    // MARK: Playlist

    @Test func playlist() async throws {
        try http.on("POST", "/v1/playlists", status: 201, fixture: "playlist_create")
        try http.on("POST", "/v1/playlists/p1/items", status: 201, fixture: "playlist_add")
        http.on("POST", "/v1/playlists/p1/items/move", status: 204, json: "")
        http.on("DELETE", "/v1/playlists/p1/items", status: 204, json: "")
        http.on("PUT", "/v1/playlists/p1/collaborators/u-2", status: 204, json: "")
        http.on("DELETE", "/v1/playlists/p1/collaborators/u-2", status: 204, json: "")
        http.on("PUT", "/v1/playlists/p1/follow", status: 204, json: "")
        http.on("DELETE", "/v1/playlists/p1/follow", status: 204, json: "")
        try http.on("POST", "/v1/playlists/p1/copy", status: 201, fixture: "playlist_copy")
        try http.on("PATCH", "/v1/playlists/p1", fixture: "playlist_patch")
        try http.on("PUT", "/v1/playlists/p1/cover", fixture: "cover")
        http.on("DELETE", "/v1/playlists/p1/cover", status: 204, json: "")
        http.on("DELETE", "/v1/playlists/p1", status: 204, json: "")
        let client = makeClient(http, token: testToken)

        _ = try await client.createPlaylist(name: "Mattina", description: "Per svegliarsi", visibility: .public, collaborative: true)
        #expect(try body(last()) == .object(["name": .string("Mattina"), "description": .string("Per svegliarsi"), "visibility": .string("public"),
                                             "collaborative": .bool(true)]))

        // In fondo: `after_item` non c'è. In cima: è nullo. Dopo un brano: è il suo id.
        _ = try await client.addPlaylistItems(id: "p1", tracks: [track(1)])
        #expect(try body(last())["after_item"] == nil)
        #expect(try body(last())["tracks"]?.arrayValue?.count == 1)
        _ = try await client.addPlaylistItems(id: "p1", tracks: [track(1)], at: .start)
        #expect(try body(last())["after_item"] == .null)
        _ = try await client.addPlaylistItems(id: "p1", tracks: [track(1)], at: .after("i-9"))
        #expect(try body(last())["after_item"] == .string("i-9"))

        try await client.movePlaylistItem(id: "p1", itemID: "i-3")
        #expect(try body(last()) == .object(["item_id": .string("i-3"), "after_item": .null]))
        try await client.movePlaylistItem(id: "p1", itemID: "i-3", after: "i-1")
        #expect(try body(last()) == .object(["item_id": .string("i-3"), "after_item": .string("i-1")]))

        try await client.removePlaylistItems(id: "p1", itemIDs: ["i-1", "i-2"])
        #expect(try last().httpMethod == "DELETE")
        #expect(try body(last()) == .object(["item_ids": .array([.string("i-1"), .string("i-2")])]))

        try await client.addPlaylistCollaborator(id: "p1", userID: "u-2")
        #expect(try last().httpMethod == "PUT")
        try await client.removePlaylistCollaborator(id: "p1", userID: "u-2")
        try await client.followPlaylist(id: "p1")
        #expect(FakeTransport.path(of: try last()) == "/v1/playlists/p1/follow")
        try await client.unfollowPlaylist(id: "p1")
        #expect(try await client.copyPlaylist(id: "p1", name: "Copia").visibility == .private)
        #expect(try body(last()) == .object(["name": .string("Copia")]))
        _ = try await client.copyPlaylist(id: "p1")
        #expect(try body(last()) == .object([:]))

        let patched = try await client.updatePlaylist(id: "p1", PlaylistPatch(visibility: .link, accent: .clear, pinned: true))
        #expect(patched.pinned)
        #expect(try body(last()) == .object(["visibility": .string("link"), "accent": .null, "pinned": .bool(true)]))

        _ = try await client.uploadPlaylistCover(id: "p1", data: Data([0xFF, 0xD8, 0xFF, 0xE0]), contentType: "image/jpeg")
        #expect(try last().value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
        try await client.deletePlaylistCover(id: "p1")
        try await client.deletePlaylist(id: "p1")
        #expect(try last().httpMethod == "DELETE")
        #expect(FakeTransport.path(of: try last()) == "/v1/playlists/p1")
    }

    // MARK: Notifiche, numeri, badge

    @Test func notifiche() async throws {
        try http.on("GET", "/v1/notifications", fixture: "notifications")
        http.on("POST", "/v1/notifications/read", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        let page = try await client.notifications(since: ServerTime(milliseconds: 1_795_769_564_000), limit: 10)
        #expect(page.unread == 3)
        #expect(FakeTransport.query(of: try last()) == ["since": "1795769564000", "limit": "10"])
        try await client.markNotificationsRead()
        #expect(try body(last()) == .object([:]))
        try await client.markNotificationsRead(upTo: ServerTime(milliseconds: 1_795_769_564_444))
        #expect(try body(last()) == .object(["up_to": .number(1_795_769_564_444)]))
    }

    @Test func classificaEStagioni() async throws {
        try http.on("GET", "/v1/leaderboard", fixture: "leaderboard")
        try http.on("GET", "/v1/seasons", fixture: "seasons")
        try http.on("GET", "/v1/me/stats", fixture: "stats")
        let client = makeClient(http, token: testToken)
        _ = try await client.leaderboard()
        #expect(FakeTransport.query(of: try last()) == ["season": "current", "scope": "global"])
        _ = try await client.leaderboard(season: "2026-10", scope: .friends, limit: 100)
        #expect(FakeTransport.query(of: try last()) == ["season": "2026-10", "scope": "friends", "limit": "100"])
        _ = try await client.seasons(cursor: "WyIyMDI2LTEwIl0", limit: 5)
        #expect(FakeTransport.query(of: try last()) == ["cursor": "WyIyMDI2LTEwIl0", "limit": "5"])
        #expect(try await client.myStats().days.count == 30)
    }

    @Test func badgeDatiAMano() async throws {
        http.on("POST", "/v1/admin/badges", status: 201, json: #"{"badges":[{"id":"member","tier":2,"awarded_at":1795769010413}]}"#)
        http.on("DELETE", "/v1/admin/badges", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        let badges = try await client.grantBadge(handle: "ben", badge: .member, tier: 2)
        #expect(badges == [Badge(id: .member, awardedAt: ServerTime(milliseconds: 1_795_769_010_413), tier: 2)])
        #expect(try body(last()) == .object(["handle": .string("ben"), "badge": .string("member"), "tier": .number(2)]))
        try await client.revokeBadge(handle: "ben", badge: .founder)
        #expect(try last().httpMethod == "DELETE")
        #expect(try body(last()) == .object(["handle": .string("ben"), "badge": .string("founder")]))
    }

    // MARK: Stanze, parte HTTP

    @Test func stanze() async throws {
        try http.on("POST", "/v1/jams", status: 201, fixture: "jam_create")
        try http.on("GET", "/v1/jams/T9UKK8", fixture: "jam_get_people")
        try http.on("POST", "/v1/jams/T9UKK8/invite", fixture: "jam_invite")
        try http.on("POST", "/v1/jams/T9UKK8/ticket", fixture: "jam_ticket")
        let client = makeClient(http, token: testToken)
        #expect(try await client.createJam(guestsCanControl: true).code == "T9UKK8")
        #expect(try body(last()) == .object(["guests_can_control": .bool(true)]))
        // Il codice si può scrivere anche in minuscolo: parte maiuscolo.
        #expect(try await client.jam(code: " t9ukk8 ").people.count == 2)
        #expect(try await client.inviteToJam(code: "T9UKK8", userIDs: ["u-2"]) == ["29a1e1d5-7518-4bb9-a81a-5fa1adb13613"])
        #expect(try body(last()) == .object(["user_ids": .array([.string("u-2")])]))
        #expect(try await client.jamTicket(code: "T9UKK8").ticket == "tkt_ewbhnyukkdi4i4vcthdbdd76hgbbeenj")
        #expect(client.jamSocketURL(code: "T9UKK8", ticket: "tkt_abc").absoluteString == "wss://server.test/v1/jams/T9UKK8/ws?ticket=tkt_abc")
        let local = APIClient(baseURL: URL(string: "http://127.0.0.1:8787")!, identity: testIdentity, transport: http)
        #expect(local.jamSocketURL(code: "T9UKK8", ticket: "tkt_abc").absoluteString == "ws://127.0.0.1:8787/v1/jams/T9UKK8/ws?ticket=tkt_abc")
    }

    @Test func salute() async throws {
        try http.on("GET", "/v1/health", fixture: "health")
        #expect(try await makeClient(http).health())
    }
}
