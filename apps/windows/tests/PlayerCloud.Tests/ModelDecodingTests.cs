// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/ModelDecodingTests.swift.
// Le risposte in Fixtures sono quelle vere di un server locale: qui si controlla che ogni forma si legga, e che i campi
// e i valori che un server più nuovo potrebbe aggiungere non facciano cadere niente.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class ModelDecodingTests
{
    sealed record UserEnvelope<U>
    {
        [JsonPropertyName("user")] public required U User { get; init; }
    }

    // Account e profilo

    [Fact]
    public void RegistrazioneEVerifica()
    {
        var pending = DecodeFixture<PendingSignup>("signup_ada");
        Assert.True(pending.Pending);
        Assert.Equal("ada19629@example.com", pending.Email);
        Assert.Equal(6, pending.DevCode?.Length);

        var opened = DecodeFixture<OpenedSession>("verify_ada");
        Assert.StartsWith("ses_", opened.SessionToken);
        Assert.Equal("ada19629", opened.User.Handle);
        Assert.True(opened.User.EmailVerified);
        Assert.True(opened.User.HasPassword);
        Assert.Equal([BadgeId.EarlySupporter], opened.User.Badges.Select(b => b.Id));
        Assert.Equal(NameEffect.None, opened.User.NameEffect);
        Assert.Null(opened.User.Theme);
        Assert.Equal(AccountLanguage.Italian, opened.User.Language);

        Assert.Equal(6, DecodeFixture<DevCode>("forgot").Code?.Length);
        Assert.Null(DecodeFixture<DevCode>("resend").Code);
    }

    [Fact]
    public void ProfiloPrivatoConTuttiICampi()
    {
        var me = DecodeFixture<Me>("me");
        var user = me.User;
        Assert.Equal("1d414499-4411-4ee6-b64c-d0b35f17cc07", user.Id);
        Assert.Equal("Ada", user.DisplayName);
        Assert.Equal("Night listener.\nSecond line.", user.Bio);
        Assert.Equal("she/her", user.Pronouns);
        Assert.Equal("Lugano", user.Location);
        Assert.Equal("#FF8800", user.Accent);
        Assert.Equal("#102030", user.BannerColor);
        Assert.Equal(new MediaImage("/v1/media/rfehmkg53hukyqmenlhqrgxbvw2tg4y7", "image/png", false), user.Avatar);
        Assert.Equal("rfehmkg53hukyqmenlhqrgxbvw2tg4y7", user.Avatar?.Key);
        Assert.Null(user.Banner);
        Assert.Equal(new ProfileTheme(["#FF0066", "#3300FF"], 135), user.Theme);
        Assert.Equal(new ProfileCard(0.8, 12), user.Card);
        Assert.Equal(NameEffect.Glow, user.NameEffect);
        Assert.Equal(new AvatarRing("#FF8800", RingStyle.Solid), user.AvatarRing);
        Assert.Equal(new ProfileStatus("🎧", "headphones on", null), user.Status);
        Assert.Single(user.Showcase);
        Assert.Equal(ShowcaseKind.Album, user.Showcase[0].Kind);
        Assert.Equal("h:album1", user.Showcase[0].Key);
        Assert.Equal("An album", user.Showcase[0].Title);
        Assert.Equal("isrc:TEST00000001", user.Anthem?.Key);
        Assert.Equal(180_000, user.Anthem?.DurationMs);
        Assert.Equal([new ProfileLink(LinkKind.Website, "https://example.com/ada", "Site")], user.Links);
        Assert.Equal([BadgeId.EarlySupporter, BadgeId.Mover], user.Badges.Select(b => b.Id));
        Assert.Equal(1_795_769_579_284, user.Badges[0].AwardedAt.Milliseconds);
        Assert.Equal([new FeaturedBadge(BadgeId.EarlySupporter)], user.FeaturedBadges);
        Assert.Equal(At(1_795_769_579.265), user.CreatedAt.Date);
        Assert.Equal(1, user.Views);
        Assert.Null(user.Discord);
        Assert.Equal("ada19629@example.com", user.Email);
        Assert.Equal(new PrivacySettings(), user.Privacy);
        Assert.Equal("ada19629", user.Profile.Compact.Handle);
        Assert.Equal(2, me.Counts.Friends);
        Assert.Equal(138, me.Counts.MediaBytes);
        Assert.Equal(64L * 1024 * 1024, me.Counts.MediaAllowanceBytes);
        Assert.Equal(2, me.Counts.UnreadNotifications);
        Assert.Equal(1, me.Counts.ViewsToday);
        Assert.Equal(2, me.HandleChangesLeft);
    }

    [Fact]
    public void ProfiloPrivatoFaIlGiroCompleto()
    {
        // Chi lo salva e lo rilegge (l'app, fra un avvio e l'altro) ritrova lo stesso valore.
        var user = DecodeFixture<Me>("me").User;
        var again = Decode<PrivateUser>(Encode(user));
        Assert.Equal(user, again);
    }

    [Fact]
    public void ProfiloPubblico()
    {
        var friend = DecodeFixture<UserEnvelope<PublicUser>>("user_public").User;
        Assert.Equal("ada19629", friend.Handle);
        Assert.Equal(Relation.Friend, friend.Relation);
        Assert.Null(friend.RequestId);
        Assert.Equal(1, friend.Views);
        Assert.Equal(2, friend.Theme?.Colors.Count);

        var asked = DecodeFixture<UserEnvelope<PublicUser>>("user_public_request").User;
        Assert.Equal(Relation.RequestReceived, asked.Relation);
        Assert.Equal("cfcd4ed4-0f70-49fc-8fa1-bcec9c07d9a6", asked.RequestId);
        var again = Decode<PublicUser>(Encode(asked));
        Assert.Equal(asked, again);
    }

    [Fact]
    public void SessioniEHandle()
    {
        var sessions = DecodeFixture<DeviceSessionList>("sessions").Sessions;
        Assert.Equal(2, sessions.Count);
        Assert.Single(sessions, s => s.Current);
        Assert.Equal("Cap 1.0 (macOS)", sessions[0].Device);
        Assert.True(sessions[0].LastUsedAt >= sessions[0].CreatedAt);

        Assert.Equal(new HandleAvailability(true, null), DecodeFixture<HandleAvailability>("handle_free"));
        Assert.Equal(HandleProblem.Taken, DecodeFixture<HandleAvailability>("handle_taken").Reason);
        Assert.Equal(HandleProblem.Reserved, DecodeFixture<HandleAvailability>("handle_reserved").Reason);
        Assert.Equal(HandleProblem.Invalid, DecodeFixture<HandleAvailability>("handle_invalid").Reason);
    }

    [Fact]
    public void Immagini()
    {
        Assert.Equal("image/png", DecodeFixture<ValueMap<MediaImage>>("avatar")["avatar"].Type);
        Assert.False(DecodeFixture<ValueMap<MediaImage>>("cover")["cover"].Animated);
    }

    // Amici e ascolto

    [Fact]
    public void AmiciERichieste()
    {
        var overview = DecodeFixture<FriendsOverview>("friends");
        Assert.Single(overview.Friends);
        Assert.Equal("ben19629", overview.Friends[0].Handle);
        Assert.Equal("29a1e1d5-7518-4bb9-a81a-5fa1adb13613", overview.Friends[0].Id);
        Assert.Equal(1_795_769_579_650, overview.Friends[0].Since.Milliseconds);
        var friend = overview.Friends[0];
        Assert.Equal(friend, Decode<Friend>(Encode(friend)));

        var incoming = DecodeFixture<FriendsOverview>("friends_incoming");
        Assert.Single(incoming.Incoming);
        Assert.Equal("ben19629", incoming.Incoming[0].User.Handle);

        var request = Assert.IsType<FriendRequestOutcome.Pending>(DecodeFixture<FriendRequestOutcome>("friend_request")).Request;
        Assert.Equal("ada19629", request.User.Handle);
        Assert.Equal("image/png", request.User.Avatar?.Type);
        var now = Assert.IsType<FriendRequestOutcome.Friends>(DecodeFixture<FriendRequestOutcome>("friend_auto")).Friend;
        Assert.Equal("cara19629", now.Handle);
        Assert.Equal("ben19629", DecodeFixture<FriendEnvelope>("friend_accept").Friend.Handle);

        var blocked = DecodeFixture<ItemList<BlockedUser>>("blocks").Items;
        Assert.Equal(["cara19629"], blocked.Select(b => b.User.Handle));
        Assert.Equal(["ada19629", "ada27278"], DecodeFixture<ItemList<CompactUser>>("search").Items.Select(u => u.Handle));
    }

    [Fact]
    public void AttivitaDegliAmici()
    {
        var entries = DecodeFixture<ItemList<ActivityEntry>>("activity").Items;
        var entry = Assert.IsType<ActivityEntry>(entries.FirstOrDefault());
        Assert.Equal("ada19629", entry.User.Handle);
        Assert.Equal("isrc:TEST00000001", entry.Track.Key);
        Assert.Equal(new Uri("https://example.com/a.jpg"), entry.Track.Artwork);
        Assert.True(Collections.SameMap(new Dictionary<string, string> { ["deezer"] = "1" }, entry.Track.Refs));
        Assert.True(entry.Playing);
        Assert.Equal(44_300, entry.PositionMs);
        Assert.Null(entry.Context);
        // Dieci secondi dopo l'ultimo aggiornamento dovrebbe essere dieci secondi più avanti.
        Assert.Equal(54_300, entry.EstimatedPositionMs(entry.UpdatedAt.Date.AddSeconds(10)));
        Assert.True(DecodeFixture<PresenceResult>("presence").Shared);
    }

    // Libreria e playlist

    [Fact]
    public void Libreria()
    {
        var page = DecodeFixture<Page<LibraryEntry>>("library");
        Assert.Equal(5, page.Items.Count);
        Assert.Null(page.NextCursor);
        Assert.Equal([LibraryKind.Track, LibraryKind.Album, LibraryKind.Artist, LibraryKind.Track, LibraryKind.Track], page.Items.Select(i => i.Kind));
        Assert.Equal("A track", page.Items[0].Track?.Title);
        Assert.Null(page.Items[0].Album);
        Assert.Equal("An album", page.Items[1].Album?.Title);
        Assert.Equal("Someone", page.Items[1].Album?.Artists.FirstOrDefault()?.Name);
        Assert.Equal("Someone", page.Items[2].Artist?.Name);
        Assert.False(page.Items[0].Removed);
        Assert.NotNull(page.Items[0].AddedAt);

        var changes = DecodeFixture<Page<LibraryEntry>>("library_since");
        Assert.Single(changes.Items);
        Assert.True(changes.Items[0].Removed);
        Assert.Null(changes.Items[0].Snapshot);
        Assert.Equal("isrc:TEST00000002", changes.Items[0].Key);
        Assert.Null(changes.Items[0].AddedAt);

        Assert.Equal("WzE3OTU3Njk1ODIyMDEsImFsYnVtIiwiaDphbGJ1bTEiXQ", DecodeFixture<Page<LibraryEntry>>("library_page").NextCursor);
        Assert.Equal("TEST00000001", DecodeFixture<LibraryEntry>("library_put").Track?.Isrc);
        Assert.Equal(LibraryKind.Album, DecodeFixture<LibraryEntry>("library_put_album").Kind);
        Assert.Equal(3, DecodeFixture<ImportResult>("library_import").Added);
    }

    [Fact]
    public void Playlist()
    {
        var created = DecodeFixture<PlaylistEnvelope>("playlist_create").Playlist;
        Assert.Equal("Morning", created.Name);
        Assert.Equal("To wake up", created.Description);
        Assert.Equal(PlaylistVisibility.Public, created.Visibility);
        Assert.True(created.Collaborative);
        Assert.Equal(PlaylistRole.Owner, created.Role);
        Assert.Equal("ada19629", created.Owner.Handle);
        Assert.Equal(ValueList<CompactUser>.Empty, created.Collaborators);
        Assert.Equal(0, created.ItemCount);
        Assert.True(created.CanEditItems);

        var whole = DecodeFixture<PlaylistPage>("playlist_get");
        Assert.Equal(3, whole.Items.Count);
        Assert.Null(whole.NextCursor);
        Assert.Equal(["ben19629"], whole.Playlist.Collaborators?.Select(c => c.Handle) ?? []);
        Assert.Equal(1, whole.Playlist.Followers);
        Assert.Null(whole.Items[0].Track.DurationMs);
        Assert.Equal("1d414499-4411-4ee6-b64c-d0b35f17cc07", whole.Items[0].AddedBy);

        var firstPage = DecodeFixture<PlaylistPage>("playlist_get_page");
        Assert.Equal(2, firstPage.Items.Count);
        Assert.Equal("WzEwMjQsInJvdHhiZGkyY2g2Y2F0cG1xZGNlIl0", firstPage.NextCursor);
        Assert.Equal(PlaylistRole.Collaborator, firstPage.Playlist.Role);
        Assert.False(firstPage.Playlist.Pinned);

        var patched = DecodeFixture<PlaylistEnvelope>("playlist_patch").Playlist;
        Assert.True(patched.Pinned);
        Assert.Equal("#00FF88", patched.Accent);
        Assert.Equal(PlaylistVisibility.Private, DecodeFixture<PlaylistEnvelope>("playlist_copy").Playlist.Visibility);

        var added = DecodeFixture<PlaylistItemsEnvelope>("playlist_add").Items;
        Assert.Equal(3, added.Count);
        Assert.Equal(["Someone", "Else"], added[1].Track.Artists.Select(a => a.Name));

        var mine = DecodeFixture<Page<Playlist>>("playlists");
        Assert.Equal([PlaylistRole.Owner, PlaylistRole.Follower], mine.Items.Select(p => p.Role));
        // Negli elenchi i collaboratori non ci sono.
        Assert.Null(mine.Items[0].Collaborators);
        Assert.Equal(PlaylistRole.Viewer, DecodeFixture<Page<Playlist>>("user_playlists").Items.FirstOrDefault()?.Role);
    }

    // Numeri

    [Fact]
    public void TempoDiAscoltoEClassifica()
    {
        var stats = DecodeFixture<MyStats>("stats");
        Assert.Equal(2, stats.TotalSeconds);
        Assert.Equal("2026-11", stats.Season.Id);
        Assert.Equal(2, stats.Season.CountedSeconds);
        Assert.Equal(2, stats.Season.Rank);
        Assert.Equal(30, stats.Days.Count);
        Assert.Equal(new MyStats.Day("2026-11-27", 2), stats.Days[^1]);
        Assert.Equal(0, stats.StreakDays);

        var other = DecodeFixture<UserStats>("user_stats");
        Assert.Equal(0, other.TotalHours);
        Assert.Equal("2026-11", other.Season.Id);

        var board = DecodeFixture<Leaderboard>("leaderboard");
        Assert.Equal("2026-11", board.Season.Id);
        Assert.False(board.Season.Final);
        Assert.Equal(1_793_491_200_000, board.Season.StartsAt.Milliseconds);
        Assert.True(board.Season.EndsAt.Date > board.Season.StartsAt.Date);
        Assert.Equal(1, board.Entries.FirstOrDefault()?.Rank);
        Assert.Contains("ada19629", board.Entries.Select(e => e.User.Handle));
        Assert.NotNull(board.Me);
        // Chi non ha tempo contato non ha una posizione.
        Assert.Null(DecodeFixture<Leaderboard>("leaderboard_friends").Me);
        Assert.Empty(DecodeFixture<Page<ClosedSeason>>("seasons").Items);
    }

    [Fact]
    public void StagioneChiusa()
    {
        // Un server appena nato non ha stagioni chiuse: questa è scritta a mano con la forma di `listSeasons`.
        const string json = """
        {"items":[{"id":"2026-10","starts_at":1790812800000,"ends_at":1793491200000,"final":true,"closed_at":1793491212345,
          "champion":{"rank":1,"user":{"id":"u1","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"seconds":18000},
          "top":[{"rank":1,"user":{"id":"u1","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"seconds":18000},
                 {"rank":3,"user":{"id":"u3","handle":"cara","display_name":"Cara","avatar":null,"accent":"#112233"},"seconds":600}]}],
         "next_cursor":"WyIyMDI2LTEwIl0"}
        """;
        var page = Decode<Page<ClosedSeason>>(json);
        var season = Assert.IsType<ClosedSeason>(page.Items.FirstOrDefault());
        Assert.True(season.Final);
        Assert.Equal("ada", season.Champion?.User.Handle);
        Assert.Equal([1, 3], season.Top.Select(e => e.Rank));
        Assert.Equal(1_793_491_212_345, season.ClosedAt.Milliseconds);
        Assert.Equal("WyIyMDI2LTEwIl0", page.NextCursor);
    }

    [Fact]
    public void ClassificaConLAspettoDiOgniVoce()
    {
        // La forma di docs/API.md: ogni voce ha `look`, come la persona veste il profilo (anello, effetto, tinte, bordo, banner).
        const string json = """
        {"season":{"id":"2031-03","starts_at":1930089600000,"ends_at":1932768000000,"final":false},
         "entries":[
          {"rank":1,"user":{"id":"u1","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"seconds":18000,
           "look":{"avatar_ring":{"color":"#AA3355","style":"neon","decoration":"gems"},"name_effect":"shimmer",
                   "theme":{"colors":["#6E7FD8","#D07AA8"],"angle":135,"font":"serif"},"plate":{"style":"neon"},
                   "banner":{"url":"/v1/media/banners/98aabc53.jpg","type":"image/jpeg","animated":false},"member":true}},
          {"rank":2,"user":{"id":"u2","handle":"bruno","display_name":"Bruno","avatar":null,"accent":null},"seconds":14400,
           "look":{"avatar_ring":null,"name_effect":"none","theme":null,"plate":null,"banner":null,"member":false}},
          {"rank":3,"user":{"id":"u3","handle":"cara","display_name":"Cara","avatar":null,"accent":null},"seconds":600}],
         "me":{"rank":4,"seconds":3600}}
        """;
        var board = Decode<Leaderboard>(json);
        var ada = board.Entries[0].Look;
        Assert.NotNull(ada);
        Assert.True(ada.Member);
        Assert.Equal("neon", ada.Plate?.Style);
        Assert.Equal("/v1/media/banners/98aabc53.jpg", ada.Banner?.Url);
        Assert.Equal("serif", ada.Theme?.Font);
        Assert.Equal("#AA3355", ada.AvatarRing?.Color);
        Assert.Equal("shimmer", ada.NameEffect.RawValue);
        // senza i bonus il server manda bordo e banner nulli
        var bruno = board.Entries[1].Look;
        Assert.NotNull(bruno);
        Assert.False(bruno.Member);
        Assert.Null(bruno.Plate);
        Assert.Null(bruno.Banner);
        // un server di prima non manda l'aspetto: la voce resta com'era
        Assert.Null(board.Entries[2].Look);
    }

    // Notifiche e stanze

    [Fact]
    public void Notifiche()
    {
        var page = DecodeFixture<NotificationsPage>("notifications");
        Assert.Equal(3, page.Unread);
        Assert.Null(page.NextCursor);
        Assert.Equal([NotificationKind.PlaylistInvite, NotificationKind.FriendAccepted, NotificationKind.Badge], page.Items.Select(i => i.Kind));
        Assert.Equal(new NotificationPayload.PlaylistInvite("93120675-78b7-438c-b64d-b6d3089a6871", "Morning"), page.Items[0].Payload);
        Assert.Equal("ada19629", page.Items[0].From?.Handle);
        Assert.Equal(new NotificationPayload.FriendAccepted(), page.Items[1].Payload);
        Assert.Equal(new NotificationPayload.Badge(BadgeId.EarlySupporter, null, null, null), page.Items[2].Payload);
        Assert.Null(page.Items[2].From);
        Assert.False(page.Items[0].Read);

        var invite = DecodeFixture<NotificationsPage>("notifications_jam");
        Assert.Equal(new NotificationPayload.JamInvite("T9UKK8"), invite.Items[0].Payload);
        Assert.NotNull(invite.NextCursor);
        Assert.Equal(new NotificationPayload.Badge(BadgeId.Mover, null, null, null), DecodeFixture<NotificationsPage>("notifications_a").Items.FirstOrDefault()?.Payload);
    }

    [Fact]
    public void StanzeParteHttp()
    {
        var created = DecodeFixture<JamCreated>("jam_create");
        Assert.Equal("T9UKK8", created.Code);
        Assert.Equal("ada19629", created.Host.Handle);
        Assert.Equal(new JamSettings(true, false), created.Settings);

        var empty = DecodeFixture<JamInfo>("jam_get");
        Assert.Empty(empty.People);
        Assert.Null(empty.Track);
        Assert.False(empty.Playing);

        var full = DecodeFixture<JamInfo>("jam_get_people");
        Assert.Equal(["ada19629", "ben19629"], full.People.Select(p => p.Handle));
        Assert.True(full.People[0].JoinedAt < full.People[1].JoinedAt);
        Assert.Equal("A track", full.Track?.Title);
        Assert.Equal(full.People[0].UserId, full.Host?.Id);

        var ticket = DecodeFixture<JamTicket>("jam_ticket");
        Assert.StartsWith("tkt_", ticket.Ticket);
        Assert.Equal(1_795_769_612_478, ticket.ExpiresAt.Milliseconds);
        Assert.Equal(["29a1e1d5-7518-4bb9-a81a-5fa1adb13613"], DecodeFixture<JamInvited>("jam_invite").Invited);
    }

    // Quello che non si conosce ancora

    [Fact]
    public void CampiSconosciutiNonDannoFastidio()
    {
        const string json = """
        {"id":"u1","handle":"ada","display_name":"Ada","avatar":{"url":"/v1/media/k","type":"image/avif","animated":false,"blurhash":"abc"},
         "accent":null,"verified_artist":true,"nuovo":{"a":[1,2,3]}}
        """;
        var user = Decode<CompactUser>(json);
        Assert.Equal("ada", user.Handle);
        Assert.Equal("image/avif", user.Avatar?.Type);
    }

    [Fact]
    public void ValoriNuoviDegliElenchiRestanoComeSonoScritti()
    {
        const string json = """
        {"id":"u1","handle":"ada","display_name":"Ada","created_at":1795769579265,"name_effect":"rainbow",
         "avatar_ring":{"color":"#FFFFFF","style":"pulse"},
         "links":[{"kind":"mastodon","url":"https://example.social/@ada"}],
         "showcase":[{"kind":"podcast","id":"p1","titolo":"x"}],
         "badges":[{"id":"beta_tester","awarded_at":1795769579265,"level":4},{"id":"season_podium","season":"2026-10","rank":2,"awarded_at":1793491200000},{"id":"member","tier":2,"awarded_at":1}],
         "featured_badges":[{"id":"beta_tester"}],
         "views":null,"discord":{"username":"ada#0","id":"99"},"relation":"following","request_id":null}
        """;
        var user = Decode<PublicUser>(json);
        Assert.Equal(NameEffect.Create("rainbow"), user.NameEffect);
        Assert.Equal("pulse", user.AvatarRing?.Style.RawValue);
        Assert.Equal("mastodon", user.Links[0].Kind.RawValue);
        Assert.Equal("podcast", user.Showcase[0].Kind.RawValue);
        Assert.Equal(S("x"), user.Showcase[0].Fields["titolo"]);
        Assert.Equal(["beta_tester", "season_podium", "member"], user.Badges.Select(b => b.Id.RawValue));
        Assert.False(user.Badges[0].Id.IsKnown);
        Assert.True(user.Badges[1].Id.IsSeasonal);
        Assert.Equal("2026-10", user.Badges[1].Season);
        Assert.Equal(2, user.Badges[1].Rank);
        Assert.Equal(2, user.Badges[2].Tier);
        Assert.Equal("following", user.Relation.RawValue);
        Assert.Null(user.Views);
        Assert.Equal("ada#0", user.Discord?.Username);
        // Quello che mancava vale come le impostazioni di base.
        Assert.Equal("", user.Bio);
        Assert.Null(user.Status);
        Assert.Equal(20, BadgeId.Catalogue.Count);
    }

    [Fact]
    public void NotificaDiUnTipoNuovo()
    {
        const string json = """
        {"items":[{"id":"n1","kind":"playlist_comment","from":null,"data":{"playlist_id":"p","text":"ciao"},"created_at":5,"read":true},
                  {"id":"n2","kind":"badge","from":null,"data":{"badge_id":"season_champion","season":"2026-10","rank":1},"created_at":4,"read":false},
                  {"id":"n3","kind":"badge","from":null,"data":{"badge_id":"member","tier":3},"created_at":3,"read":false},
                  {"id":"n4","kind":"friend_request","from":null,"data":{},"created_at":2,"read":false},
                  {"id":"n5","kind":"friend_request","from":null,"data":{"request_id":"r1"},"created_at":1}],
         "next_cursor":null,"unread":4,"muted":false}
        """;
        var page = Decode<NotificationsPage>(json);
        Assert.Equal(5, page.Items.Count);
        Assert.Equal("playlist_comment", page.Items[0].Kind.RawValue);
        Assert.Equal(new NotificationPayload.Unknown(), page.Items[0].Payload);
        Assert.Equal(S("ciao"), page.Items[0].Data["text"]);
        Assert.Equal(new NotificationPayload.Badge(BadgeId.SeasonChampion, "2026-10", 1, null), page.Items[1].Payload);
        Assert.Equal(new NotificationPayload.Badge(BadgeId.Member, null, null, 3), page.Items[2].Payload);
        // Il tipo è noto ma i dati non hanno la forma attesa: non si inventa niente.
        Assert.Equal(new NotificationPayload.Unknown(), page.Items[3].Payload);
        Assert.Equal(new NotificationPayload.FriendRequest("r1"), page.Items[4].Payload);
        Assert.False(page.Items[4].Read);
    }

    [Fact]
    public void IstantaneaScrittaMaleNonFaCadereLElenco()
    {
        // Un altro client ha salvato una copertina che non è un indirizzo e una durata con la virgola.
        const string json = """
        {"items":[{"id":"i1","track":{"key":"k1","title":"Uno","artwork":"","artists":[{"name":"A"},{"nome":"B"}],"album":{"title":"Disco"},"duration_ms":1234.6},"added_by":null,"added_at":1},
                  {"id":"i2","track":{"key":"k2","title":"Due"},"added_by":"u","added_at":2.4}]}
        """;
        var items = Decode<PlaylistItemsEnvelope>(json).Items;
        Assert.Equal(2, items.Count);
        Assert.Equal("k1", items[0].Track.Key);
        Assert.Equal("Uno", items[0].Track.Title);
        Assert.Equal(["A"], items[0].Track.Artists.Select(a => a.Name));
        Assert.Equal("Disco", items[0].Track.Album?.Title);
        Assert.Equal(1235, items[0].Track.DurationMs);
        Assert.Null(items[0].Track.Artwork);
        Assert.Null(items[0].AddedBy);
        Assert.Equal(2, items[1].AddedAt.Milliseconds);
    }

    [Fact]
    public void TempoDelServerEValoriGenerici()
    {
        var time = Decode<ServerTime>("1795769579265");
        Assert.Equal(1_795_769_579_265, time.Milliseconds);
        Assert.Equal(time, new ServerTime(time.Date));
        Assert.Equal("1795769579265", Encode(time));
        Assert.True(new ServerTime(1) < new ServerTime(2));

        var value = Parse("""{"a":[1,2.5,"x",true,null],"b":{"c":180000}}""");
        Assert.Equal(5, value["a"]?.ArrayValue?.Count);
        Assert.Equal(1, value["a"]?.ArrayValue?[0].IntValue);
        Assert.Null(value["a"]?.ArrayValue?[1].IntValue);
        Assert.True(value["a"]?.ArrayValue?[3].BoolValue);
        Assert.True(value["a"]?.ArrayValue?[4].IsNull);
        Assert.Equal(180_000, value["b"]?["c"]?.IntValue);
        // I numeri interi escono senza virgola.
        Assert.Equal("""{"c":180000}""", Encode(value["b"]));
    }

    [Fact]
    public void VetrinaDaUnBrano()
    {
        var entry = new ShowcaseEntry(MakeTrack(7));
        Assert.Equal(ShowcaseKind.Track, entry.Kind);
        Assert.Equal("isrc:TEST00000007", entry.Track?.Key);
        var json = JsonValue.Encoding(entry);
        Assert.Equal(S("track"), json["kind"]);
        Assert.Equal(180_000, json["duration_ms"]?.IntValue);
        Assert.Equal(entry, Decode<ShowcaseEntry>(Encode(entry)));
        Assert.Equal("Mattina", new ShowcaseEntry(playlistId: "p1", name: "Mattina").Title);
    }

    [Fact]
    public void IstantaneaTroppoGrandeSiAlleggerisce()
    {
        var fat = MakeTrack(1) with
        {
            Preview = new Uri("https://example.com/" + new string('p', 1500)),
            Refs = new Dictionary<string, string> { ["deezer"] = new string('9', 700) },
            Artwork = new Uri("https://example.com/" + new string('a', 400)),
        };
        Assert.True(Snapshot.ByteCount(fat) > Snapshot.MaxBytes);
        var slim = Snapshot.Fitting(fat);
        Assert.True(Snapshot.ByteCount(slim) <= Snapshot.MaxBytes);
        // Via prima l'anteprima; il resto resta finché ci sta.
        Assert.Null(slim.Preview);
        Assert.True(Collections.SameMap(fat.Refs, slim.Refs));
        Assert.Equal(fat.Key, slim.Key);
        // Un brano normale non si tocca.
        Assert.Equal(MakeTrack(2), Snapshot.Fitting(MakeTrack(2)));
    }

    [Fact]
    public void RegoleDegliHandle()
    {
        Assert.Equal("ada.lovelace", HandleRules.Normalize("  @Ada.Lovelace "));
        Assert.True(HandleRules.IsWellFormed("ada_99"));
        Assert.True(HandleRules.IsWellFormed("a.b"));
        Assert.True(HandleRules.IsWellFormed("ab"));
        Assert.True(HandleRules.IsWellFormed("q"));
        Assert.False(HandleRules.IsWellFormed(""));
        Assert.False(HandleRules.IsWellFormed(".ada"));
        Assert.False(HandleRules.IsWellFormed("ada."));
        Assert.False(HandleRules.IsWellFormed("a..b"));
        Assert.False(HandleRules.IsWellFormed("Ada"));
        Assert.False(HandleRules.IsWellFormed(new string('a', 25)));
    }

    // Aspetto della scheda

    [Fact]
    public void TemaConCarattereEValoriNuovi()
    {
        var tema = Decode<ProfileTheme>("""{"colors":["#6E7FD8","#D07AA8"],"angle":180,"font":"serif"}""");
        Assert.Equal(new ProfileTheme(["#6E7FD8", "#D07AA8"], 180, "serif"), tema);
        // senza carattere il campo manca anche quando si riscrive
        var vecchio = Decode<ProfileTheme>("""{"colors":["#000000"],"angle":135}""");
        Assert.Null(vecchio.Font);
        Assert.DoesNotContain("font", Encode(vecchio));
        Assert.Equal(NameEffect.Wave, Decode<NameEffect>("\"wave\""));
        Assert.Equal(RingStyle.Double, Decode<RingStyle>("\"double\""));
    }

    [Fact]
    public void CanzoniDelProfilo()
    {
        var brani = Enumerable.Range(1, 4).Select(n => new Track { Key = $"isrc:T{n}", Title = $"Song {n}", Artists = [] }).ToValueList();
        var scritto = JsonValue.Encoding(new ProfilePatch { Anthems = brani });
        // al server ne vanno al massimo 3
        Assert.Equal(3, scritto["anthems"]?.ArrayValue?.Count);
        var vuoto = JsonValue.Encoding(new ProfilePatch { Anthems = [] });
        Assert.Equal(0, vuoto["anthems"]?.ArrayValue?.Count);
        var fermo = JsonValue.Encoding(new ProfilePatch { Anthems = null });
        Assert.Null(fermo["anthems"]);
    }

    [Fact]
    public void StatisticheConAvanzamento()
    {
        var nuove = Decode<MyStats>("""{"total_seconds":889200,"season":{"id":"2026-11","seconds":1,"counted_seconds":1,"rank":3},"streak_days":41,"best_streak_days":41,"rooms_hosted":12,"top_playlist_followers":64,"days":[]}""");
        Assert.Equal(12, nuove.RoomsHosted);
        Assert.Equal(64, nuove.TopPlaylistFollowers);
        // un server più vecchio non li manda: restano nulli, non zero
        var vecchie = Decode<MyStats>("""{"total_seconds":0,"season":{"id":"2026-11","seconds":0,"counted_seconds":0,"rank":null},"streak_days":0,"best_streak_days":0,"days":[]}""");
        Assert.Null(vecchie.RoomsHosted);
        Assert.Null(vecchie.TopPlaylistFollowers);
    }
}
