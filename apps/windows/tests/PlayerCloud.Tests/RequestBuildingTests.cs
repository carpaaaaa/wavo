// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/RequestBuildingTests.swift.
// Per ogni area una rotta o due: metodo, percorso, parametri, intestazioni e corpo devono essere quelli del contratto.
using PlayerModels;
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class RequestBuildingTests
{
    readonly FakeTransport http = new();

    RecordedRequest Last() => Assert.IsType<RecordedRequest>(http.Last);

    static Dictionary<string, string> Q(params (string, string)[] pairs) => pairs.ToDictionary(p => p.Item1, p => p.Item2);

    // Intestazioni e indirizzi

    [Fact]
    public async Task IntestazioniDiUnaRichiestaConSessione()
    {
        http.On("GET", "/v1/me", fixture: "me");
        var client = MakeClient(http, TestToken);
        await client.MeAsync();
        var request = Last();
        Assert.Equal("GET", request.Method);
        Assert.Equal("https://server.test/v1/me", request.Url.AbsoluteUri);
        Assert.Equal($"Bearer {TestToken}", request.Header("Authorization"));
        Assert.Equal($"ProvaLettore/1.2 ({ClientIdentity.Platform})", request.Header("User-Agent"));
        Assert.Equal("application/json", request.Header("Accept"));
        Assert.Null(request.Header("Content-Type"));
        Assert.Null(request.Body);
    }

    [Fact]
    public async Task LeRottePubblicheNonPortanoIlToken()
    {
        http.On("GET", "/v1/handles/check", fixture: "handle_taken");
        var client = MakeClient(http, TestToken);
        var answer = await client.CheckHandleAsync("Ada 99+x");
        Assert.Equal(HandleProblem.Taken, answer.Reason);
        var request = Last();
        Assert.Null(request.Header("Authorization"));
        // Spazi e più codificati: il server legge i parametri come un modulo, dove «+» vuol dire spazio.
        Assert.Equal("handle=Ada%2099%2Bx", request.Query);
    }

    [Fact]
    public async Task SenzaSessioneNonParteNiente()
    {
        var client = MakeClient(http);
        Assert.Equal(ApiError.NotSignedIn, await Assert.ThrowsAsync<ApiError>(() => client.MeAsync()));
        Assert.Empty(http.Requests);
    }

    [Fact]
    public async Task BaseConPercorsoEChiaviCodificate()
    {
        var client = new ApiClient(new Uri("https://example.org/musica/"), TestIdentity, new HttpClient(http, disposeHandler: false),
                                   new InMemorySessionStore(TestToken));
        http.On("DELETE", "/musica/v1/library/track/isrc%3AAB%2F12%20%3F%23", status: 204, json: "");
        await client.RemoveFromLibraryAsync(LibraryKind.Track, "isrc:AB/12 ?#");
        Assert.Equal("https://example.org/musica/v1/library/track/isrc%3AAB%2F12%20%3F%23", Last().Url.AbsoluteUri);
        Assert.Equal("%2E%2E", ApiClient.EncodeSegment(".."));
        // .NET non riapre i punti codificati: il pezzo resta un pezzo, il percorso non risale.
        Assert.Equal("https://example.org/musica/v1/library/track/%2E%2E", ApiClient.Url(new Uri("https://example.org/musica/"), ["library", "track", ".."]).AbsoluteUri);
        Assert.Equal("https://example.org/musica/v1/media/abc", client.MediaUrl(new MediaImage("/v1/media/abc", "image/png")).AbsoluteUri);
        Assert.Equal("wss://example.org/musica/v1/jams/AB2CD3/ws?ticket=tkt_x", client.JamSocketUrl("ab2cd3", "tkt_x").AbsoluteUri);
    }

    [Fact]
    public void IdentitaDelClient()
    {
        Assert.Equal($"ProvaLettore 1.2 ({ClientIdentity.Platform})", TestIdentity.Device);
        Assert.Equal($"Nome-Lungo/2-3 ({ClientIdentity.Platform})", new ClientIdentity("Nome Lungo", "2/3\n").UserAgent);
        Assert.Equal("Il Mac di casa", new ClientIdentity("N", "1", "  Il Mac di casa\n").Device);
        Assert.Equal(100, new ClientIdentity("N", "1", new string('x', 300)).Device.Length);
    }

    // Account

    [Fact]
    public async Task Registrazione()
    {
        http.On("POST", "/v1/auth/signup", status: 202, fixture: "signup_ada");
        var client = MakeClient(http);
        var pending = await client.SignUpAsync("ada@example.com", "password-lunga", "ada", "Ada", AccountLanguage.Italian);
        Assert.NotNull(pending.DevCode);
        var request = Last();
        Assert.Equal("POST", request.Method);
        Assert.Equal("application/json", request.Header("Content-Type"));
        Assert.Null(request.Header("Authorization"));
        Assert.Equal(O(("email", S("ada@example.com")), ("password", S("password-lunga")), ("handle", S("ada")),
                       ("display_name", S("Ada")), ("language", S("it"))), request.Json());
    }

    [Fact]
    public async Task RegistrazioneSenzaIFacoltativi()
    {
        http.On("POST", "/v1/auth/signup", status: 202, fixture: "signup_ada");
        await MakeClient(http).SignUpAsync("a@example.com", "password-lunga", "ada");
        Assert.Equal(["email", "handle", "password"], Last().Json().ObjectValue!.Keys.Order(StringComparer.Ordinal));
    }

    [Fact]
    public async Task PasswordDimenticataESessioni()
    {
        http.On("POST", "/v1/auth/password/forgot", status: 202, fixture: "forgot");
        http.On("POST", "/v1/auth/password/reset", status: 204, json: "");
        http.On("GET", "/v1/auth/sessions", fixture: "sessions");
        http.On("DELETE", "/v1/auth/sessions/08ed4790", status: 204, json: "");
        var client = MakeClient(http, TestToken);
        Assert.Equal(6, (await client.ForgotPasswordAsync("ada@example.com"))?.Length);
        Assert.Equal(2, (await client.SessionsAsync()).Count);
        await client.RevokeSessionAsync("08ed4790");
        Assert.Equal("DELETE", Last().Method);
        await client.ResetPasswordAsync("ada@example.com", "123456", "nuova-password");
        Assert.Equal(O(("email", S("ada@example.com")), ("code", S("123456")), ("password", S("nuova-password"))), Last().Json());
        // Il server ha chiuso tutte le sessioni: anche qui non c'è più.
        Assert.False(client.IsSignedIn);
    }

    [Fact]
    public async Task EliminazioneDellAccount()
    {
        http.On("DELETE", "/v1/me", status: 204, json: "");
        var client = MakeClient(http, TestToken);
        await client.DeleteAccountAsync("password-lunga");
        Assert.Equal(O(("password", S("password-lunga"))), Last().Json());
        Assert.False(client.IsSignedIn);

        var other = MakeClient(http, TestToken);
        await other.DeleteAccountConfirmingHandleAsync("ada");
        Assert.Equal(O(("handle", S("ada"))), Last().Json());
    }

    // Profilo e immagini

    [Fact]
    public async Task ModificaDelProfilo()
    {
        http.On("PATCH", "/v1/me", fixture: "me");
        var client = MakeClient(http, TestToken);
        var patch = new ProfilePatch
        {
            Bio = "",
            Accent = Field<string>.Set("#ff8800"),
            BannerColor = Field<string>.Clear,
            Theme = Field<ProfileTheme>.Set(new ProfileTheme(["#FF0066", "#3300FF"], 90)),
            Card = Field<ProfileCard>.Set(new ProfileCard(0.8, 12)),
            NameEffect = NameEffect.Glow,
            AvatarRing = Field<AvatarRing>.Clear,
            Status = Field<ProfileStatus>.Set(new ProfileStatus("🎧", "cuffie", new ServerTime(1_800_000_000_000))),
            Showcase = [new ShowcaseEntry(ShowcaseKind.Album, ValueMap.Of(("key", S("h:album1")), ("title", S("Un album"))))],
            Anthem = Field<Track>.Set(MakeTrack(1)),
            Links = [new ProfileLink(LinkKind.Website, "https://example.com/ada", "Sito")],
            FeaturedBadges = [new FeaturedBadge(BadgeId.SeasonPodium, "2026-10"), new FeaturedBadge(BadgeId.Member)],
            Handle = "ada.nuova",
            Privacy = new PrivacyPatch { ShareListening = ShareListening.Off, PrivateUntil = Field<DateTimeOffset>.Clear, Leaderboard = false },
        };
        var me = await client.UpdateProfileAsync(patch);
        Assert.Equal("ada19629", me.User.Handle);
        Assert.Equal("ada19629", client.CurrentUser?.Handle);

        var sent = Last().Json();
        Assert.Equal("PATCH", Last().Method);
        Assert.Equal(S(""), sent["bio"]);
        Assert.Equal(S("#ff8800"), sent["accent"]);
        Assert.Equal(JsonValue.Null, sent["banner_color"]);
        Assert.Equal(O(("colors", A(S("#FF0066"), S("#3300FF"))), ("angle", N(90))), sent["theme"]);
        Assert.Equal(O(("opacity", N(0.8)), ("blur", N(12))), sent["card"]);
        Assert.Equal(S("glow"), sent["name_effect"]);
        Assert.Equal(JsonValue.Null, sent["avatar_ring"]);
        Assert.Equal(O(("emoji", S("🎧")), ("text", S("cuffie")), ("expires_at", N(1_800_000_000_000))), sent["status"]);
        Assert.Equal(A(O(("kind", S("album")), ("key", S("h:album1")), ("title", S("Un album")))), sent["showcase"]);
        Assert.Equal(S("isrc:TEST00000001"), sent["anthem"]?["key"]);
        Assert.Equal(N(180_000), sent["anthem"]?["duration_ms"]);
        Assert.Equal(A(O(("kind", S("website")), ("url", S("https://example.com/ada")), ("label", S("Sito")))), sent["links"]);
        Assert.Equal(A(O(("id", S("season_podium")), ("season", S("2026-10"))), O(("id", S("member")))), sent["featured_badges"]);
        Assert.Equal(S("ada.nuova"), sent["handle"]);
        Assert.Equal(O(("share_listening", S("off")), ("private_until", JsonValue.Null), ("leaderboard", B(false))), sent["privacy"]);
        // Quello che non è stato toccato non parte.
        Assert.Null(sent["display_name"]);
        Assert.Null(sent["pronouns"]);
        Assert.Null(sent["language"]);
    }

    [Fact]
    public void ModificaVuotaMandaUnOggettoVuoto()
    {
        Assert.Equal("{}", Encode(new ProfilePatch()));
        Assert.Equal("{}", Encode(new PlaylistPatch()));
        var until = At(1_800_000_000);
        Assert.Equal("""{"private_until":1800000000000}""", Encode(new PrivacyPatch { PrivateUntil = Field<DateTimeOffset>.Set(until) }));
    }

    [Fact]
    public async Task CaricamentoDiUnImmagine()
    {
        http.On("PUT", "/v1/me/avatar", fixture: "avatar");
        var client = MakeClient(http, TestToken);
        byte[] bytes = [0x89, 0x50, 0x4E, 0x47, 1, 2, 3];
        var image = await client.UploadProfileImageAsync(ProfileImageSlot.Avatar, bytes, "image/png");
        Assert.Equal("image/png", image.Type);
        var request = Last();
        Assert.Equal("PUT", request.Method);
        Assert.Equal("image/png", request.Header("Content-Type"));
        Assert.Equal($"Bearer {TestToken}", request.Header("Authorization"));
        Assert.Equal(bytes, request.Body);

        http.On("DELETE", "/v1/me/background", status: 204, json: "");
        await client.DeleteProfileImageAsync(ProfileImageSlot.Background);
        Assert.Equal("/v1/me/background", Last().Path);
        Assert.Equal(4 * 1024 * 1024, ProfileImageSlot.Avatar.MaxBytes());
        Assert.Equal(8 * 1024 * 1024, ProfileImageSlot.Banner.MaxBytes());
    }

    [Fact]
    public async Task ScaricamentoDiUnImmagine()
    {
        http.OnData("GET", "/v1/media/rfehmkg53hukyqmenlhqrgxbvw2tg4y7", [1, 2, 3], "image/gif");
        var client = MakeClient(http);
        var (data, type) = await client.MediaAsync(new MediaImage("/v1/media/rfehmkg53hukyqmenlhqrgxbvw2tg4y7", "image/png"));
        Assert.Equal([1, 2, 3], data);
        Assert.Equal("image/gif", type);
        Assert.Null(Last().Header("Authorization"));
    }

    // Utenti e ricerca

    [Fact]
    public async Task ProfiloDiUnAltroERicerca()
    {
        http.On("GET", "/v1/users/ada19629", fixture: "user_public");
        http.On("GET", "/v1/users/search", fixture: "search");
        http.On("GET", "/v1/users/ada19629/playlists", fixture: "user_playlists");
        http.On("GET", "/v1/users/ada19629/stats", fixture: "user_stats");
        var client = MakeClient(http, TestToken);
        Assert.Equal(Relation.Friend, (await client.UserAsync("@Ada19629")).Relation);
        Assert.Equal(2, (await client.SearchUsersAsync("ad é")).Count);
        Assert.Equal("q=ad%20%C3%A9", Last().Query);
        await client.UserPlaylistsAsync("ada19629", "abc_-", 20);
        Assert.Equal(Q(("cursor", "abc_-"), ("limit", "20")), FakeTransport.QueryOf(Last()));
        Assert.Equal(0, (await client.UserStatsAsync("ada19629")).TotalHours);
    }

    // Amici e blocchi

    [Fact]
    public async Task Amicizie()
    {
        http.On("POST", "/v1/friends/requests", status: 201, fixture: "friend_request");
        http.On("POST", "/v1/friends/requests/r-1/accept", fixture: "friend_accept");
        http.On("POST", "/v1/friends/requests/r-1/decline", status: 204, json: "");
        http.On("DELETE", "/v1/friends/requests/r-1", status: 204, json: "");
        http.On("DELETE", "/v1/friends/u-2", status: 204, json: "");
        http.On("POST", "/v1/blocks", status: 204, json: "");
        http.On("DELETE", "/v1/blocks/u-2", status: 204, json: "");
        var client = MakeClient(http, TestToken);

        Assert.IsType<FriendRequestOutcome.Pending>(await client.RequestFriendAsync("ada19629"));
        Assert.Equal(O(("handle", S("ada19629"))), Last().Json());
        Assert.Equal("ben19629", (await client.AcceptFriendRequestAsync("r-1")).Handle);
        Assert.Null(Last().Body);
        await client.DeclineFriendRequestAsync("r-1");
        await client.WithdrawFriendRequestAsync("r-1");
        await client.RemoveFriendAsync("u-2");
        await client.BlockAsync("u-2");
        Assert.Equal(O(("user_id", S("u-2"))), Last().Json());
        await client.UnblockAsync("u-2");
        Assert.Equal([
            "POST /v1/friends/requests", "POST /v1/friends/requests/r-1/accept", "POST /v1/friends/requests/r-1/decline",
            "DELETE /v1/friends/requests/r-1", "DELETE /v1/friends/u-2", "POST /v1/blocks", "DELETE /v1/blocks/u-2",
        ], http.Requests.Select(r => $"{r.Method} {r.Path}"));
    }

    // Ascolto

    [Fact]
    public async Task Presenza()
    {
        http.On("PUT", "/v1/me/presence", fixture: "presence");
        http.On("DELETE", "/v1/me/presence", status: 204, json: "");
        http.On("GET", "/v1/friends/activity", fixture: "activity");
        var client = MakeClient(http, TestToken);
        var result = await client.PutPresenceAsync(MakeTrack(3), 42_000, true, new PresenceContext(ContextKind.Playlist, "p1", "Mattina"));
        Assert.True(result.Shared);
        var sent = Last().Json();
        Assert.Equal(S("isrc:TEST00000003"), sent["track"]?["key"]);
        Assert.Equal(S("Brano 3"), sent["track"]?["title"]);
        Assert.Equal(A(O(("name", S("Artista di prova")))), sent["track"]?["artists"]);
        Assert.Equal(N(42_000), sent["position_ms"]);
        Assert.Equal(B(true), sent["playing"]);
        Assert.Equal(O(("kind", S("playlist")), ("id", S("p1")), ("name", S("Mattina"))), sent["context"]);

        await client.PutPresenceAsync(MakeTrack(3), -5, false);
        var paused = Last().Json();
        Assert.Equal(N(0), paused["position_ms"]);
        Assert.Null(paused["context"]);
        await client.ClearPresenceAsync();
        Assert.Equal("DELETE", Last().Method);
        Assert.Single(await client.FriendsActivityAsync());
    }

    // Libreria

    [Fact]
    public async Task Libreria()
    {
        http.On("GET", "/v1/library", fixture: "library_since");
        http.On("PUT", "/v1/library/track/isrc%3ATEST00000001", fixture: "library_put");
        http.On("PUT", "/v1/library/album/h%3Aalbum1", fixture: "library_put_album");
        http.On("POST", "/v1/library/import", fixture: "library_import");
        var client = MakeClient(http, TestToken);

        await client.LibraryAsync(LibraryKind.Track, new ServerTime(1_795_769_564_097), "c", 2);
        Assert.Equal(Q(("kind", "track"), ("since", "1795769564097"), ("cursor", "c"), ("limit", "2")), FakeTransport.QueryOf(Last()));
        await client.LibraryAsync();
        Assert.Null(Last().Query);

        var entry = await client.SaveToLibraryAsync(MakeTrack(1));
        Assert.Equal(LibraryKind.Track, entry.Kind);
        Assert.Equal(S("isrc:TEST00000001"), Last().Json()["key"]);
        await client.SaveToLibraryAsync(new AlbumSnapshot("h:album1", "Un album", [new ArtistRef("Qualcuno")]));
        Assert.Equal(S("Un album"), Last().Json()["title"]);

        var added = await client.ImportLibraryAsync(tracks: [MakeTrack(2), MakeTrack(3)], artists: [new ArtistSnapshot("h:artist1", "Qualcuno")]);
        Assert.Equal(3, added);
        var imported = Last().Json();
        Assert.Equal(2, imported["tracks"]?.ArrayValue?.Count);
        Assert.Equal(S("Qualcuno"), imported["artists"]?.ArrayValue?[0]["name"]);
        // Un elenco vuoto non parte nemmeno.
        Assert.Null(imported["albums"]);
    }

    [Fact]
    public async Task ImportazioneGrandeAPezzi()
    {
        http.On("POST", "/v1/library/import", json: """{"added":500}""");
        http.On("POST", "/v1/library/import", json: """{"added":500}""");
        http.On("POST", "/v1/library/import", json: """{"added":7}""");
        var client = MakeClient(http, TestToken);
        var added = await client.ImportAllLibraryAsync(Enumerable.Range(0, 1007).Select(n => MakeTrack(n)).ToList());
        Assert.Equal(1007, added);
        Assert.Equal([500, 500, 7], http.Requests.Select(r => r.Json()["tracks"]?.ArrayValue?.Count ?? 0));
    }

    // Playlist

    [Fact]
    public async Task Playlist()
    {
        http.On("POST", "/v1/playlists", status: 201, fixture: "playlist_create");
        http.On("POST", "/v1/playlists/p1/items", status: 201, fixture: "playlist_add");
        http.On("POST", "/v1/playlists/p1/items/move", status: 204, json: "");
        http.On("DELETE", "/v1/playlists/p1/items", status: 204, json: "");
        http.On("PUT", "/v1/playlists/p1/collaborators/u-2", status: 204, json: "");
        http.On("DELETE", "/v1/playlists/p1/collaborators/u-2", status: 204, json: "");
        http.On("PUT", "/v1/playlists/p1/follow", status: 204, json: "");
        http.On("DELETE", "/v1/playlists/p1/follow", status: 204, json: "");
        http.On("POST", "/v1/playlists/p1/copy", status: 201, fixture: "playlist_copy");
        http.On("PATCH", "/v1/playlists/p1", fixture: "playlist_patch");
        http.On("PUT", "/v1/playlists/p1/cover", fixture: "cover");
        http.On("DELETE", "/v1/playlists/p1/cover", status: 204, json: "");
        http.On("DELETE", "/v1/playlists/p1", status: 204, json: "");
        var client = MakeClient(http, TestToken);

        await client.CreatePlaylistAsync("Mattina", "Per svegliarsi", PlaylistVisibility.Public, true);
        Assert.Equal(O(("name", S("Mattina")), ("description", S("Per svegliarsi")), ("visibility", S("public")), ("collaborative", B(true))), Last().Json());

        // In fondo: `after_item` non c'è. In cima: è nullo. Dopo un brano: è il suo id.
        await client.AddPlaylistItemsAsync("p1", [MakeTrack(1)]);
        Assert.Null(Last().Json()["after_item"]);
        Assert.Equal(1, Last().Json()["tracks"]?.ArrayValue?.Count);
        await client.AddPlaylistItemsAsync("p1", [MakeTrack(1)], new PlaylistPosition.Start());
        Assert.Equal(JsonValue.Null, Last().Json()["after_item"]);
        await client.AddPlaylistItemsAsync("p1", [MakeTrack(1)], new PlaylistPosition.After("i-9"));
        Assert.Equal(S("i-9"), Last().Json()["after_item"]);

        await client.MovePlaylistItemAsync("p1", "i-3");
        Assert.Equal(O(("item_id", S("i-3")), ("after_item", JsonValue.Null)), Last().Json());
        await client.MovePlaylistItemAsync("p1", "i-3", "i-1");
        Assert.Equal(O(("item_id", S("i-3")), ("after_item", S("i-1"))), Last().Json());

        await client.RemovePlaylistItemsAsync("p1", ["i-1", "i-2"]);
        Assert.Equal("DELETE", Last().Method);
        Assert.Equal(O(("item_ids", A(S("i-1"), S("i-2")))), Last().Json());

        await client.AddPlaylistCollaboratorAsync("p1", "u-2");
        Assert.Equal("PUT", Last().Method);
        await client.RemovePlaylistCollaboratorAsync("p1", "u-2");
        await client.FollowPlaylistAsync("p1");
        Assert.Equal("/v1/playlists/p1/follow", Last().Path);
        await client.UnfollowPlaylistAsync("p1");
        Assert.Equal(PlaylistVisibility.Private, (await client.CopyPlaylistAsync("p1", "Copia")).Visibility);
        Assert.Equal(O(("name", S("Copia"))), Last().Json());
        await client.CopyPlaylistAsync("p1");
        Assert.Equal(O(), Last().Json());

        var patched = await client.UpdatePlaylistAsync("p1", new PlaylistPatch { Visibility = PlaylistVisibility.Link, Accent = Field<string>.Clear, Pinned = true });
        Assert.True(patched.Pinned);
        Assert.Equal(O(("visibility", S("link")), ("accent", JsonValue.Null), ("pinned", B(true))), Last().Json());

        await client.UploadPlaylistCoverAsync("p1", [0xFF, 0xD8, 0xFF, 0xE0], "image/jpeg");
        Assert.Equal("image/jpeg", Last().Header("Content-Type"));
        await client.DeletePlaylistCoverAsync("p1");
        await client.DeletePlaylistAsync("p1");
        Assert.Equal("DELETE", Last().Method);
        Assert.Equal("/v1/playlists/p1", Last().Path);
    }

    // Notifiche, numeri, badge

    [Fact]
    public async Task Notifiche()
    {
        http.On("GET", "/v1/notifications", fixture: "notifications");
        http.On("POST", "/v1/notifications/read", status: 204, json: "");
        var client = MakeClient(http, TestToken);
        var page = await client.NotificationsAsync(new ServerTime(1_795_769_564_000), limit: 10);
        Assert.Equal(3, page.Unread);
        Assert.Equal(Q(("since", "1795769564000"), ("limit", "10")), FakeTransport.QueryOf(Last()));
        await client.MarkNotificationsReadAsync();
        Assert.Equal(O(), Last().Json());
        await client.MarkNotificationsReadAsync(new ServerTime(1_795_769_564_444));
        Assert.Equal(O(("up_to", N(1_795_769_564_444))), Last().Json());
    }

    [Fact]
    public async Task ClassificaEStagioni()
    {
        http.On("GET", "/v1/leaderboard", fixture: "leaderboard");
        http.On("GET", "/v1/seasons", fixture: "seasons");
        http.On("GET", "/v1/me/stats", fixture: "stats");
        var client = MakeClient(http, TestToken);
        await client.LeaderboardAsync();
        Assert.Equal(Q(("season", "current"), ("scope", "global")), FakeTransport.QueryOf(Last()));
        await client.LeaderboardAsync("2026-10", LeaderboardScope.Friends, 100);
        Assert.Equal(Q(("season", "2026-10"), ("scope", "friends"), ("limit", "100")), FakeTransport.QueryOf(Last()));
        await client.SeasonsAsync("WyIyMDI2LTEwIl0", 5);
        Assert.Equal(Q(("cursor", "WyIyMDI2LTEwIl0"), ("limit", "5")), FakeTransport.QueryOf(Last()));
        Assert.Equal(30, (await client.MyStatsAsync()).Days.Count);
    }

    [Fact]
    public async Task BadgeDatiAMano()
    {
        http.On("POST", "/v1/admin/badges", status: 201, json: """{"badges":[{"id":"member","tier":2,"awarded_at":1795769010413}]}""");
        http.On("DELETE", "/v1/admin/badges", status: 204, json: "");
        var client = MakeClient(http, TestToken);
        var badges = await client.GrantBadgeAsync("ben", BadgeId.Member, 2);
        Assert.Equal([new Badge(BadgeId.Member, new ServerTime(1_795_769_010_413), Tier: 2)], badges);
        Assert.Equal(O(("handle", S("ben")), ("badge", S("member")), ("tier", N(2))), Last().Json());
        await client.RevokeBadgeAsync("ben", BadgeId.Founder);
        Assert.Equal("DELETE", Last().Method);
        Assert.Equal(O(("handle", S("ben")), ("badge", S("founder"))), Last().Json());
    }

    // Stanze, parte HTTP

    [Fact]
    public async Task Stanze()
    {
        http.On("POST", "/v1/jams", status: 201, fixture: "jam_create");
        http.On("GET", "/v1/jams/T9UKK8", fixture: "jam_get_people");
        http.On("POST", "/v1/jams/T9UKK8/invite", fixture: "jam_invite");
        http.On("POST", "/v1/jams/T9UKK8/ticket", fixture: "jam_ticket");
        var client = MakeClient(http, TestToken);
        Assert.Equal("T9UKK8", (await client.CreateJamAsync(guestsCanControl: true)).Code);
        Assert.Equal(O(("guests_can_control", B(true))), Last().Json());
        // Il codice si può scrivere anche in minuscolo: parte maiuscolo.
        Assert.Equal(2, (await client.JamAsync(" t9ukk8 ")).People.Count);
        Assert.Equal(["29a1e1d5-7518-4bb9-a81a-5fa1adb13613"], await client.InviteToJamAsync("T9UKK8", ["u-2"]));
        Assert.Equal(O(("user_ids", A(S("u-2")))), Last().Json());
        Assert.Equal("tkt_ewbhnyukkdi4i4vcthdbdd76hgbbeenj", (await client.JamTicketAsync("T9UKK8")).Ticket);
        Assert.Equal("wss://server.test/v1/jams/T9UKK8/ws?ticket=tkt_abc", client.JamSocketUrl("T9UKK8", "tkt_abc").AbsoluteUri);
        var local = new ApiClient(new Uri("http://127.0.0.1:8787"), TestIdentity, new HttpClient(http, disposeHandler: false));
        Assert.Equal("ws://127.0.0.1:8787/v1/jams/T9UKK8/ws?ticket=tkt_abc", local.JamSocketUrl("T9UKK8", "tkt_abc").AbsoluteUri);
    }

    [Fact]
    public async Task Salute()
    {
        http.On("GET", "/v1/health", fixture: "health");
        Assert.True(await MakeClient(http).HealthAsync());
    }
}
