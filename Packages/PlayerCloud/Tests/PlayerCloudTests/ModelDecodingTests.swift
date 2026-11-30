import Foundation
import Testing
@testable import PlayerCloud
import PlayerModels

/// Le risposte in `Fixtures` sono quelle vere di un server locale: qui si controlla che ogni forma si legga, e che
/// i campi e i valori che un server più nuovo potrebbe aggiungere non facciano cadere niente.
@Suite struct ModelDecodingTests {
    private struct UserEnvelope<U: Decodable>: Decodable { var user: U }

    // MARK: Account e profilo

    @Test func registrazioneEVerifica() throws {
        let pending = try decodeFixture("signup_ada", as: PendingSignup.self)
        #expect(pending.pending)
        #expect(pending.email == "ada19629@example.com")
        #expect(pending.devCode?.count == 6)

        let opened = try decodeFixture("verify_ada", as: OpenedSession.self)
        #expect(opened.sessionToken.hasPrefix("ses_"))
        #expect(opened.user.handle == "ada19629")
        #expect(opened.user.emailVerified)
        #expect(opened.user.hasPassword)
        #expect(opened.user.badges.map(\.id) == [.earlySupporter])
        #expect(opened.user.nameEffect == .none)
        #expect(opened.user.theme == nil)
        #expect(opened.user.language == .italian)

        #expect(try decodeFixture("forgot", as: DevCode.self).devCode?.count == 6)
        #expect(try decodeFixture("resend", as: DevCode.self).devCode == nil)
    }

    @Test func profiloPrivatoConTuttiICampi() throws {
        let me = try decodeFixture("me", as: Me.self)
        let user = me.user
        #expect(user.id == "1d414499-4411-4ee6-b64c-d0b35f17cc07")
        #expect(user.displayName == "Ada")
        #expect(user.bio == "Night listener.\nSecond line.")
        #expect(user.pronouns == "she/her")
        #expect(user.location == "Lugano")
        #expect(user.accent == "#FF8800")
        #expect(user.bannerColor == "#102030")
        #expect(user.avatar == MediaImage(url: "/v1/media/rfehmkg53hukyqmenlhqrgxbvw2tg4y7", type: "image/png", animated: false))
        #expect(user.avatar?.key == "rfehmkg53hukyqmenlhqrgxbvw2tg4y7")
        #expect(user.banner == nil)
        #expect(user.theme == ProfileTheme(colors: ["#FF0066", "#3300FF"], angle: 135))
        #expect(user.card == ProfileCard(opacity: 0.8, blur: 12))
        #expect(user.nameEffect == .glow)
        #expect(user.avatarRing == AvatarRing(color: "#FF8800", style: .solid))
        #expect(user.status == ProfileStatus(emoji: "🎧", text: "headphones on", expiresAt: nil))
        #expect(user.showcase.count == 1)
        #expect(user.showcase[0].kind == .album)
        #expect(user.showcase[0].key == "h:album1")
        #expect(user.showcase[0].title == "An album")
        #expect(user.anthem?.key == "isrc:TEST00000001")
        #expect(user.anthem?.durationMs == 180_000)
        #expect(user.links == [ProfileLink(kind: .website, url: "https://example.com/ada", label: "Site")])
        #expect(user.badges.map(\.id) == [.earlySupporter, .mover])
        #expect(user.badges[0].awardedAt.milliseconds == 1_795_769_579_284)
        #expect(user.featuredBadges == [FeaturedBadge(id: .earlySupporter)])
        #expect(user.createdAt.date == Date(timeIntervalSince1970: 1_795_769_579.265))
        #expect(user.views == 1)
        #expect(user.discord == nil)
        #expect(user.email == "ada19629@example.com")
        #expect(user.privacy == PrivacySettings())
        #expect(user.profile.compact.handle == "ada19629")
        #expect(me.counts.friends == 2)
        #expect(me.counts.mediaBytes == 138)
        #expect(me.counts.mediaAllowanceBytes == 64 * 1024 * 1024)
        #expect(me.counts.unreadNotifications == 2)
        #expect(me.counts.viewsToday == 1)
        #expect(me.handleChangesLeft == 2)
    }

    @Test func profiloPrivatoFaIlGiroCompleto() throws {
        // Chi lo salva e lo rilegge (l'app, fra un avvio e l'altro) ritrova lo stesso valore.
        let user = try decodeFixture("me", as: Me.self).user
        let again = try JSONDecoder().decode(PrivateUser.self, from: JSONEncoder().encode(user))
        #expect(again == user)
    }

    @Test func profiloPubblico() throws {
        let friend = try decodeFixture("user_public", as: UserEnvelope<PublicUser>.self).user
        #expect(friend.handle == "ada19629")
        #expect(friend.relation == .friend)
        #expect(friend.requestID == nil)
        #expect(friend.views == 1)
        #expect(friend.theme?.colors.count == 2)

        let asked = try decodeFixture("user_public_request", as: UserEnvelope<PublicUser>.self).user
        #expect(asked.relation == .requestReceived)
        #expect(asked.requestID == "cfcd4ed4-0f70-49fc-8fa1-bcec9c07d9a6")
        let again = try JSONDecoder().decode(PublicUser.self, from: JSONEncoder().encode(asked))
        #expect(again == asked)
    }

    @Test func sessioniEHandle() throws {
        let sessions = try decodeFixture("sessions", as: DeviceSessionList.self).sessions
        #expect(sessions.count == 2)
        #expect(sessions.filter(\.current).count == 1)
        #expect(sessions[0].device == "Cap 1.0 (macOS)")
        #expect(sessions[0].lastUsedAt >= sessions[0].createdAt)

        #expect(try decodeFixture("handle_free", as: HandleAvailability.self) == HandleAvailability(available: true, reason: nil))
        #expect(try decodeFixture("handle_taken", as: HandleAvailability.self).reason == .taken)
        #expect(try decodeFixture("handle_reserved", as: HandleAvailability.self).reason == .reserved)
        #expect(try decodeFixture("handle_invalid", as: HandleAvailability.self).reason == .invalid)
    }

    @Test func immagini() throws {
        #expect(try decodeFixture("avatar", as: [String: MediaImage].self)["avatar"]?.type == "image/png")
        #expect(try decodeFixture("cover", as: [String: MediaImage].self)["cover"]?.animated == false)
    }

    // MARK: Amici e ascolto

    @Test func amiciERichieste() throws {
        let overview = try decodeFixture("friends", as: FriendsOverview.self)
        #expect(overview.friends.count == 1)
        #expect(overview.friends[0].handle == "ben19629")
        #expect(overview.friends[0].id == "29a1e1d5-7518-4bb9-a81a-5fa1adb13613")
        #expect(overview.friends[0].since.milliseconds == 1_795_769_579_650)
        let friend = overview.friends[0]
        #expect(try JSONDecoder().decode(Friend.self, from: JSONEncoder().encode(friend)) == friend)

        let incoming = try decodeFixture("friends_incoming", as: FriendsOverview.self)
        #expect(incoming.incoming.count == 1)
        #expect(incoming.incoming[0].user.handle == "ben19629")

        guard case .pending(let request) = try decodeFixture("friend_request", as: FriendRequestOutcome.self) else {
            Issue.record("doveva restare in attesa")
            return
        }
        #expect(request.user.handle == "ada19629")
        #expect(request.user.avatar?.type == "image/png")
        guard case .friends(let now) = try decodeFixture("friend_auto", as: FriendRequestOutcome.self) else {
            Issue.record("dovevano diventare amici subito")
            return
        }
        #expect(now.handle == "cara19629")
        #expect(try decodeFixture("friend_accept", as: FriendEnvelope.self).friend.handle == "ben19629")

        let blocked = try decodeFixture("blocks", as: ItemList<BlockedUser>.self).items
        #expect(blocked.map(\.user.handle) == ["cara19629"])
        #expect(try decodeFixture("search", as: ItemList<CompactUser>.self).items.map(\.handle) == ["ada19629", "ada27278"])
    }

    @Test func attivitàDegliAmici() throws {
        let entries = try decodeFixture("activity", as: ItemList<ActivityEntry>.self).items
        let entry = try #require(entries.first)
        #expect(entry.user.handle == "ada19629")
        #expect(entry.track.key == "isrc:TEST00000001")
        #expect(entry.track.artwork == URL(string: "https://example.com/a.jpg"))
        #expect(entry.track.refs == ["deezer": "1"])
        #expect(entry.playing)
        #expect(entry.positionMs == 44_300)
        #expect(entry.context == nil)
        // Dieci secondi dopo l'ultimo aggiornamento dovrebbe essere dieci secondi più avanti.
        #expect(entry.estimatedPositionMs(at: entry.updatedAt.date.addingTimeInterval(10)) == 54_300)
        #expect(try decodeFixture("presence", as: PresenceResult.self).shared)
    }

    // MARK: Libreria e playlist

    @Test func libreria() throws {
        let page = try decodeFixture("library", as: Page<LibraryEntry>.self)
        #expect(page.items.count == 5)
        #expect(page.nextCursor == nil)
        #expect(page.items.map(\.kind) == [.track, .album, .artist, .track, .track])
        #expect(page.items[0].track?.title == "A track")
        #expect(page.items[0].album == nil)
        #expect(page.items[1].album?.title == "An album")
        #expect(page.items[1].album?.artists.first?.name == "Someone")
        #expect(page.items[2].artist?.name == "Someone")
        #expect(page.items[0].removed == false)
        #expect(page.items[0].addedAt != nil)

        let changes = try decodeFixture("library_since", as: Page<LibraryEntry>.self)
        #expect(changes.items.count == 1)
        #expect(changes.items[0].removed)
        #expect(changes.items[0].snapshot == nil)
        #expect(changes.items[0].key == "isrc:TEST00000002")
        #expect(changes.items[0].addedAt == nil)

        #expect(try decodeFixture("library_page", as: Page<LibraryEntry>.self).nextCursor == "WzE3OTU3Njk1ODIyMDEsImFsYnVtIiwiaDphbGJ1bTEiXQ")
        #expect(try decodeFixture("library_put", as: LibraryEntry.self).track?.isrc == "TEST00000001")
        #expect(try decodeFixture("library_put_album", as: LibraryEntry.self).kind == .album)
        #expect(try decodeFixture("library_import", as: ImportResult.self).added == 3)
    }

    @Test func playlist() throws {
        let created = try decodeFixture("playlist_create", as: PlaylistEnvelope.self).playlist
        #expect(created.name == "Morning")
        #expect(created.description == "To wake up")
        #expect(created.visibility == .public)
        #expect(created.collaborative)
        #expect(created.role == .owner)
        #expect(created.owner.handle == "ada19629")
        #expect(created.collaborators == [])
        #expect(created.itemCount == 0)
        #expect(created.canEditItems)

        let whole = try decodeFixture("playlist_get", as: PlaylistPage.self)
        #expect(whole.items.count == 3)
        #expect(whole.nextCursor == nil)
        #expect(whole.playlist.collaborators?.map(\.handle) == ["ben19629"])
        #expect(whole.playlist.followers == 1)
        #expect(whole.items[0].track.durationMs == nil)
        #expect(whole.items[0].addedBy == "1d414499-4411-4ee6-b64c-d0b35f17cc07")

        let firstPage = try decodeFixture("playlist_get_page", as: PlaylistPage.self)
        #expect(firstPage.items.count == 2)
        #expect(firstPage.nextCursor == "WzEwMjQsInJvdHhiZGkyY2g2Y2F0cG1xZGNlIl0")
        #expect(firstPage.playlist.role == .collaborator)
        #expect(firstPage.playlist.pinned == false)

        let patched = try decodeFixture("playlist_patch", as: PlaylistEnvelope.self).playlist
        #expect(patched.pinned)
        #expect(patched.accent == "#00FF88")
        #expect(try decodeFixture("playlist_copy", as: PlaylistEnvelope.self).playlist.visibility == .private)

        let added = try decodeFixture("playlist_add", as: PlaylistItemsEnvelope.self).items
        #expect(added.count == 3)
        #expect(added[1].track.artists.map(\.name) == ["Someone", "Else"])

        let mine = try decodeFixture("playlists", as: Page<Playlist>.self)
        #expect(mine.items.map(\.role) == [.owner, .follower])
        // Negli elenchi i collaboratori non ci sono.
        #expect(mine.items[0].collaborators == nil)
        #expect(try decodeFixture("user_playlists", as: Page<Playlist>.self).items.first?.role == .viewer)
    }

    // MARK: Numeri

    @Test func tempoDiAscoltoEClassifica() throws {
        let stats = try decodeFixture("stats", as: MyStats.self)
        #expect(stats.totalSeconds == 2)
        #expect(stats.season.id == "2026-11")
        #expect(stats.season.countedSeconds == 2)
        #expect(stats.season.rank == 2)
        #expect(stats.days.count == 30)
        #expect(stats.days.last == MyStats.Day(day: "2026-11-27", seconds: 2))
        #expect(stats.streakDays == 0)

        let other = try decodeFixture("user_stats", as: UserStats.self)
        #expect(other.totalHours == 0)
        #expect(other.season.id == "2026-11")

        let board = try decodeFixture("leaderboard", as: Leaderboard.self)
        #expect(board.season.id == "2026-11")
        #expect(board.season.final == false)
        #expect(board.season.startsAt.milliseconds == 1_793_491_200_000)
        #expect(board.season.endsAt.date > board.season.startsAt.date)
        #expect(board.entries.first?.rank == 1)
        #expect(board.entries.map(\.user.handle).contains("ada19629"))
        #expect(board.me != nil)
        // Chi non ha tempo contato non ha una posizione.
        #expect(try decodeFixture("leaderboard_friends", as: Leaderboard.self).me == nil)
        #expect(try decodeFixture("seasons", as: Page<ClosedSeason>.self).items.isEmpty)
    }

    @Test func aspettoDelleVoci() throws {
        // `look` com'è nel server (src/seasons.js): un membro col banner animato, una persona senza niente, e una voce di
        // un server di prima, senza `look`.
        let json = """
        {"season":{"id":"2031-03","starts_at":1930089600000,"ends_at":1932768000000,"final":false},"me":null,"entries":[
          {"rank":1,"seconds":18000,"user":{"id":"u1","handle":"ada","display_name":"Ada","avatar":null,"accent":null},
           "look":{"avatar_ring":{"color":"#AA3355","style":"dither","decoration":"gems"},"name_effect":"shimmer",
                   "theme":{"colors":["#6E7FD8","#D07AA8"],"angle":135,"font":"serif"},"plate":{"style":"neon"},
                   "banner":{"url":"/v1/media/b1","type":"image/gif","animated":true},"member":true}},
          {"rank":2,"seconds":600,"user":{"id":"u2","handle":"bruno","display_name":"Bruno","avatar":null,"accent":null},
           "look":{"avatar_ring":null,"name_effect":"none","theme":null,"plate":null,"banner":null,"member":false}},
          {"rank":3,"seconds":60,"user":{"id":"u3","handle":"cara","display_name":"Cara","avatar":null,"accent":null}}]}
        """
        let board = try JSONDecoder().decode(Leaderboard.self, from: Data(json.utf8))
        let ada = try #require(board.entries[0].look)
        // dither, il nome di prima, si legge neon
        #expect(ada.avatarRing == AvatarRing(color: "#AA3355", style: .neon, decoration: AvatarDecoration(rawValue: "gems")))
        #expect(ada.nameEffect == .shimmer)
        #expect(ada.theme?.font == "serif")
        #expect(ada.plate?.style == .neon)
        #expect(ada.banner == MediaImage(url: "/v1/media/b1", type: "image/gif", animated: true))
        #expect(ada.member)
        #expect(board.entries[1].look == LeaderboardLook())
        #expect(board.entries[2].look == nil)
    }

    @Test func stagioneChiusa() throws {
        // Un server appena nato non ha stagioni chiuse: questa è scritta a mano con la forma di `listSeasons`.
        let json = """
        {"items":[{"id":"2026-10","starts_at":1790812800000,"ends_at":1793491200000,"final":true,"closed_at":1793491212345,
          "champion":{"rank":1,"user":{"id":"u1","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"seconds":18000},
          "top":[{"rank":1,"user":{"id":"u1","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"seconds":18000},
                 {"rank":3,"user":{"id":"u3","handle":"cara","display_name":"Cara","avatar":null,"accent":"#112233"},"seconds":600}]}],
         "next_cursor":"WyIyMDI2LTEwIl0"}
        """
        let page = try JSONDecoder().decode(Page<ClosedSeason>.self, from: Data(json.utf8))
        let season = try #require(page.items.first)
        #expect(season.final)
        #expect(season.champion?.user.handle == "ada")
        #expect(season.top.map(\.rank) == [1, 3])
        #expect(season.closedAt.milliseconds == 1_793_491_212_345)
        #expect(page.nextCursor == "WyIyMDI2LTEwIl0")
    }

    // MARK: Notifiche e stanze

    @Test func notifiche() throws {
        let page = try decodeFixture("notifications", as: NotificationsPage.self)
        #expect(page.unread == 3)
        #expect(page.nextCursor == nil)
        #expect(page.items.map(\.kind) == [.playlistInvite, .friendAccepted, .badge])
        #expect(page.items[0].payload == .playlistInvite(playlistID: "93120675-78b7-438c-b64d-b6d3089a6871", name: "Morning"))
        #expect(page.items[0].from?.handle == "ada19629")
        #expect(page.items[1].payload == .friendAccepted)
        #expect(page.items[2].payload == .badge(id: .earlySupporter, season: nil, rank: nil, tier: nil))
        #expect(page.items[2].from == nil)
        #expect(page.items[0].read == false)

        let invite = try decodeFixture("notifications_jam", as: NotificationsPage.self)
        #expect(invite.items[0].payload == .jamInvite(code: "T9UKK8"))
        #expect(invite.nextCursor != nil)
        #expect(try decodeFixture("notifications_a", as: NotificationsPage.self).items.first?.payload == .badge(id: .mover, season: nil, rank: nil, tier: nil))
    }

    @Test func stanzeParteHTTP() throws {
        let created = try decodeFixture("jam_create", as: JamCreated.self)
        #expect(created.code == "T9UKK8")
        #expect(created.host.handle == "ada19629")
        #expect(created.settings == JamSettings(guestsCanAdd: true, guestsCanControl: false))

        let empty = try decodeFixture("jam_get", as: JamInfo.self)
        #expect(empty.people.isEmpty)
        #expect(empty.track == nil)
        #expect(empty.playing == false)

        let full = try decodeFixture("jam_get_people", as: JamInfo.self)
        #expect(full.people.map(\.handle) == ["ada19629", "ben19629"])
        #expect(full.people[0].joinedAt < full.people[1].joinedAt)
        #expect(full.track?.title == "A track")
        #expect(full.host?.id == full.people[0].userID)

        let ticket = try decodeFixture("jam_ticket", as: JamTicket.self)
        #expect(ticket.ticket.hasPrefix("tkt_"))
        #expect(ticket.expiresAt.milliseconds == 1_795_769_612_478)
        #expect(try decodeFixture("jam_invite", as: JamInvited.self).invited == ["29a1e1d5-7518-4bb9-a81a-5fa1adb13613"])
    }

    // MARK: Quello che non si conosce ancora

    @Test func campiSconosciutiNonDannoFastidio() throws {
        let json = """
        {"id":"u1","handle":"ada","display_name":"Ada","avatar":{"url":"/v1/media/k","type":"image/avif","animated":false,"blurhash":"abc"},
         "accent":null,"verified_artist":true,"nuovo":{"a":[1,2,3]}}
        """
        let user = try JSONDecoder().decode(CompactUser.self, from: Data(json.utf8))
        #expect(user.handle == "ada")
        #expect(user.avatar?.type == "image/avif")
    }

    @Test func valoriNuoviDegliElenchiRestanoComeSonoScritti() throws {
        let json = """
        {"id":"u1","handle":"ada","display_name":"Ada","created_at":1795769579265,"name_effect":"rainbow",
         "avatar_ring":{"color":"#FFFFFF","style":"pulse"},
         "links":[{"kind":"mastodon","url":"https://example.social/@ada"}],
         "showcase":[{"kind":"podcast","id":"p1","titolo":"x"}],
         "badges":[{"id":"beta_tester","awarded_at":1795769579265,"level":4},{"id":"season_podium","season":"2026-10","rank":2,"awarded_at":1793491200000},{"id":"member","tier":2,"awarded_at":1}],
         "featured_badges":[{"id":"beta_tester"}],
         "views":null,"discord":{"username":"ada#0","id":"99"},"relation":"following","request_id":null}
        """
        let user = try JSONDecoder().decode(PublicUser.self, from: Data(json.utf8))
        #expect(user.nameEffect == NameEffect(rawValue: "rainbow"))
        #expect(user.avatarRing?.style.rawValue == "pulse")
        #expect(user.links[0].kind.rawValue == "mastodon")
        #expect(user.showcase[0].kind.rawValue == "podcast")
        #expect(user.showcase[0].fields["titolo"] == .string("x"))
        #expect(user.badges.map(\.id.rawValue) == ["beta_tester", "season_podium", "member"])
        #expect(user.badges[0].id.isKnown == false)
        #expect(user.badges[1].id.isSeasonal)
        #expect(user.badges[1].season == "2026-10")
        #expect(user.badges[1].rank == 2)
        #expect(user.badges[2].tier == 2)
        #expect(user.relation.rawValue == "following")
        #expect(user.views == nil)
        #expect(user.discord?.username == "ada#0")
        // Quello che mancava vale come le impostazioni di base.
        #expect(user.bio == "")
        #expect(user.status == nil)
        #expect(BadgeID.catalogue.count == 20)
    }

    @Test func notificaDiUnTipoNuovo() throws {
        let json = """
        {"items":[{"id":"n1","kind":"playlist_comment","from":null,"data":{"playlist_id":"p","text":"ciao"},"created_at":5,"read":true},
                  {"id":"n2","kind":"badge","from":null,"data":{"badge_id":"season_champion","season":"2026-10","rank":1},"created_at":4,"read":false},
                  {"id":"n3","kind":"badge","from":null,"data":{"badge_id":"member","tier":3},"created_at":3,"read":false},
                  {"id":"n4","kind":"friend_request","from":null,"data":{},"created_at":2,"read":false},
                  {"id":"n5","kind":"friend_request","from":null,"data":{"request_id":"r1"},"created_at":1}],
         "next_cursor":null,"unread":4,"muted":false}
        """
        let page = try JSONDecoder().decode(NotificationsPage.self, from: Data(json.utf8))
        #expect(page.items.count == 5)
        #expect(page.items[0].kind.rawValue == "playlist_comment")
        #expect(page.items[0].payload == .unknown)
        #expect(page.items[0].data["text"] == .string("ciao"))
        #expect(page.items[1].payload == .badge(id: .seasonChampion, season: "2026-10", rank: 1, tier: nil))
        #expect(page.items[2].payload == .badge(id: .member, season: nil, rank: nil, tier: 3))
        // Il tipo è noto ma i dati non hanno la forma attesa: non si inventa niente.
        #expect(page.items[3].payload == .unknown)
        #expect(page.items[4].payload == .friendRequest(requestID: "r1"))
        #expect(page.items[4].read == false)
    }

    @Test func istantaneaScrittaMaleNonFaCadereLElenco() throws {
        // Un altro client ha salvato una copertina che non è un indirizzo e una durata con la virgola.
        let json = """
        {"items":[{"id":"i1","track":{"key":"k1","title":"Uno","artwork":"","artists":[{"name":"A"},{"nome":"B"}],"album":{"title":"Disco"},"duration_ms":1234.6},"added_by":null,"added_at":1},
                  {"id":"i2","track":{"key":"k2","title":"Due"},"added_by":"u","added_at":2.4}]}
        """
        let items = try JSONDecoder().decode(PlaylistItemsEnvelope.self, from: Data(json.utf8)).items
        #expect(items.count == 2)
        #expect(items[0].track.key == "k1")
        #expect(items[0].track.title == "Uno")
        #expect(items[0].track.artists.map(\.name) == ["A"])
        #expect(items[0].track.album?.title == "Disco")
        #expect(items[0].track.durationMs == 1235)
        #expect(items[0].track.artwork == nil)
        #expect(items[0].addedBy == nil)
        #expect(items[1].addedAt.milliseconds == 2)
    }

    @Test func tempoDelServerEValoriGenerici() throws {
        let time = try JSONDecoder().decode(ServerTime.self, from: Data("1795769579265".utf8))
        #expect(time.milliseconds == 1_795_769_579_265)
        #expect(ServerTime(time.date) == time)
        #expect(String(decoding: try JSONEncoder().encode(time), as: UTF8.self) == "1795769579265")
        #expect(ServerTime(milliseconds: 1) < ServerTime(milliseconds: 2))

        let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"a":[1,2.5,"x",true,null],"b":{"c":180000}}"#.utf8))
        #expect(value["a"]?.arrayValue?.count == 5)
        #expect(value["a"]?.arrayValue?[0].intValue == 1)
        #expect(value["a"]?.arrayValue?[1].intValue == nil)
        #expect(value["a"]?.arrayValue?[3].boolValue == true)
        #expect(value["a"]?.arrayValue?[4].isNull == true)
        #expect(value["b"]?["c"]?.intValue == 180_000)
        // I numeri interi escono senza virgola.
        #expect(String(decoding: try Coding.encoder().encode(value["b"]), as: UTF8.self) == #"{"c":180000}"#)
    }

    @Test func vetrinaDaUnBrano() throws {
        let entry = ShowcaseEntry(track: track(7))
        #expect(entry.kind == .track)
        #expect(entry.track?.key == "isrc:TEST00000007")
        let json = try JSONValue(encoding: entry)
        #expect(json["kind"] == .string("track"))
        #expect(json["duration_ms"]?.intValue == 180_000)
        #expect(try JSONDecoder().decode(ShowcaseEntry.self, from: JSONEncoder().encode(entry)) == entry)
        #expect(ShowcaseEntry(playlistID: "p1", name: "Mattina").title == "Mattina")
    }

    @Test func istantaneaTroppoGrandeSiAlleggerisce() {
        var fat = track(1)
        fat.preview = URL(string: "https://example.com/" + String(repeating: "p", count: 1500))
        fat.refs = ["deezer": String(repeating: "9", count: 700)]
        fat.artwork = URL(string: "https://example.com/" + String(repeating: "a", count: 400))
        #expect(Snapshot.byteCount(fat) > Snapshot.maxBytes)
        let slim = Snapshot.fitting(fat)
        #expect(Snapshot.byteCount(slim) <= Snapshot.maxBytes)
        // Via prima l'anteprima; il resto resta finché ci sta.
        #expect(slim.preview == nil)
        #expect(slim.refs == fat.refs)
        #expect(slim.key == fat.key)
        // Un brano normale non si tocca.
        #expect(Snapshot.fitting(track(2)) == track(2))
    }

    @Test func regoleDegliHandle() {
        #expect(HandleRules.normalize("  @Ada.Lovelace ") == "ada.lovelace")
        #expect(HandleRules.isWellFormed("ada_99"))
        #expect(HandleRules.isWellFormed("a.b"))
        #expect(HandleRules.isWellFormed("ab"))
        #expect(HandleRules.isWellFormed("q"))
        #expect(!HandleRules.isWellFormed(""))
        #expect(!HandleRules.isWellFormed(".ada"))
        #expect(!HandleRules.isWellFormed("ada."))
        #expect(!HandleRules.isWellFormed("a..b"))
        #expect(!HandleRules.isWellFormed("Ada"))
        #expect(!HandleRules.isWellFormed(String(repeating: "a", count: 25)))
    }

    // MARK: Aspetto della scheda

    @Test func temaConCarattereEValoriNuovi() throws {
        let tema = try JSONDecoder().decode(ProfileTheme.self, from: Data(##"{"colors":["#6E7FD8","#D07AA8"],"angle":180,"font":"serif"}"##.utf8))
        #expect(tema == ProfileTheme(colors: ["#6E7FD8", "#D07AA8"], angle: 180, font: "serif"))
        // senza carattere il campo manca anche quando si riscrive
        let vecchio = try JSONDecoder().decode(ProfileTheme.self, from: Data(##"{"colors":["#000000"],"angle":135}"##.utf8))
        #expect(vecchio.font == nil)
        let scritto = String(decoding: try JSONEncoder().encode(vecchio), as: UTF8.self)
        #expect(!scritto.contains("font"))
        #expect(try JSONDecoder().decode(NameEffect.self, from: Data(#""wave""#.utf8)) == .wave)
        #expect(try JSONDecoder().decode(RingStyle.self, from: Data(#""double""#.utf8)) == .double)
    }

    @Test func canzoniDelProfilo() throws {
        var patch = ProfilePatch()
        let brani = (1...4).map { Track(key: "isrc:T\($0)", title: "Song \($0)", artists: []) }
        patch.anthems = brani
        let scritto = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(patch)) as? [String: Any]
        #expect((scritto?["anthems"] as? [Any])?.count == 3, "al server ne vanno al massimo 3")
        patch.anthems = []
        let vuoto = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(patch)) as? [String: Any]
        #expect((vuoto?["anthems"] as? [Any])?.isEmpty == true)
        patch.anthems = nil
        let fermo = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(patch)) as? [String: Any]
        #expect(fermo?["anthems"] == nil)
    }

    @Test func statisticheConAvanzamento() throws {
        let nuove = try JSONDecoder().decode(MyStats.self, from: Data(##"{"total_seconds":889200,"season":{"id":"2026-11","seconds":1,"counted_seconds":1,"rank":3},"streak_days":41,"best_streak_days":41,"rooms_hosted":12,"top_playlist_followers":64,"days":[]}"##.utf8))
        #expect(nuove.roomsHosted == 12)
        #expect(nuove.topPlaylistFollowers == 64)
        // un server più vecchio non li manda: restano nulli, non zero
        let vecchie = try JSONDecoder().decode(MyStats.self, from: Data(##"{"total_seconds":0,"season":{"id":"2026-11","seconds":0,"counted_seconds":0,"rank":null},"streak_days":0,"best_streak_days":0,"days":[]}"##.utf8))
        #expect(vecchie.roomsHosted == nil)
        #expect(vecchie.topPlaylistFollowers == nil)
    }
}
