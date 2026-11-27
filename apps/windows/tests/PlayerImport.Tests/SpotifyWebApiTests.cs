// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/SpotifyWebAPITests.swift.
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class SpotifyWebApiTests
{
    const string Base = "https://api.spotify.com/v1";

    /// <summary>Un brano come lo scrive il servizio.</summary>
    static string Track(string id, string name, string[] artists, string album = "Album", int ms = 200_000, string? isrc = null)
    {
        var people = string.Join(",", artists.Select(a => $"{{\"id\":\"a\",\"name\":\"{a}\",\"type\":\"artist\"}}"));
        var ids = isrc is null ? "" : $",\"external_ids\":{{\"isrc\":\"{isrc}\"}}";
        return $"{{\"id\":\"{id}\",\"name\":\"{name}\",\"type\":\"track\",\"is_local\":false,\"duration_ms\":{ms},\"artists\":[{people}],"
            + $"\"album\":{{\"id\":\"al\",\"name\":\"{album}\"}},\"external_urls\":{{\"spotify\":\"https://open.spotify.com/track/{id}\"}}{ids}}}";
    }

    static SpotifyWebApi Api(FakeHttp http, TestClock? clock = null, FakeTokens? tokens = null) =>
        new(http.Client, TestIdentity, tokens ?? new FakeTokens(), (clock ?? new TestClock()).Clock);

    [Fact]
    public async Task ElencoDellePlaylistAPagine()
    {
        var http = new FakeHttp();
        // una pagina nella forma nuova (conteggio sotto «items»), una in quella di prima (sotto «tracks»)
        http.On($"{Base}/me/playlists?limit=50&offset=0", FakeHttp.Reply.Json("""
            {"items":[{"id":"37i9dQZF1DXcBWIGoYBM5M","name":"Road trip","description":"South","collaborative":false,
                       "owner":{"display_name":"someone"},"items":{"href":"x","total":120}}],
             "next":"https://api.spotify.com/v1/me/playlists?offset=50&limit=50","total":2}
            """));
        http.On($"{Base}/me/playlists?offset=50&limit=50", FakeHttp.Reply.Json("""
            {"items":[{"id":"2noRn2Aes5aoNVsU6iWThc","name":"Shared","collaborative":true,"tracks":{"href":"x","total":7}}, null, {"name":"no id"}],
             "next":null,"total":2}
            """));
        var playlists = await Api(http).PlaylistsAsync();
        Assert.Equal([
            new SpotifyWebApi.PlaylistSummary("37i9dQZF1DXcBWIGoYBM5M", "Road trip", "South", "someone", 120),
            new SpotifyWebApi.PlaylistSummary("2noRn2Aes5aoNVsU6iWThc", "Shared", TrackCount: 7, IsCollaborative: true),
        ], playlists);
        Assert.All(http.Requests, r => Assert.Equal("Bearer token-1", r.Header("Authorization")));
    }

    [Fact]
    public async Task BraniDiUnaPlaylistNellaFormaNuova()
    {
        var http = new FakeHttp();
        http.On($"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0", FakeHttp.Reply.Json(Fill("""
            {"items":[
              {"added_at":"2023-08-01T10:00:00Z","item":@0@},
              {"added_at":"2023-08-02T10:00:00Z","item":{"id":"512ojhOuo1ktJprKbVcKyQ","name":"Episode 12","type":"episode","duration_ms":2712000}},
              {"added_at":"2023-08-03T10:00:00Z","item":null}
             ],"next":"https://api.spotify.com/v1/playlists/37i9dQZF1DXcBWIGoYBM5M/items?offset=50&limit=50"}
            """, Track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk", "Pharrell Williams"], "Random Access Memories", 369626, "USQX91300108"))));
        http.On($"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M/items?offset=50&limit=50", FakeHttp.Reply.Json(Fill("""
            {"items":[
              {"added_at":"2023-08-04T10:00:00Z","item":@0@},
              {"added_at":"2023-08-05T10:00:00Z","item":{"id":null,"name":"Demo","type":"track","is_local":true,"duration_ms":187000,"artists":[{"name":"Old Band"}],"album":{"name":"Garage Tapes"}}}
             ],"next":null}
            """, Track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"]))));
        var summary = new SpotifyWebApi.PlaylistSummary("37i9dQZF1DXcBWIGoYBM5M", "Road trip", "South", TrackCount: 5);
        var bundle = await Api(http).PlaylistAsync(summary);
        var playlist = bundle.Collections.First();
        Assert.True(playlist.Name == "Road trip" && playlist.Origin == ImportOrigin.SpotifyApi && playlist.DeclaredCount == 5);
        Assert.Equal(["Get Lucky", "Teardrop", "Demo"], playlist.Items.Select(t => t.Title));

        var first = playlist.Items[0];
        Assert.Equal("Daft Punk, Pharrell Williams", first.Artist);
        Assert.Equal(["Daft Punk", "Pharrell Williams"], first.ArtistNames!);
        Assert.True(first.Album == "Random Access Memories" && first.DurationMs == 369_626 && first.Isrc == "USQX91300108");
        Assert.Equal(ImportDates.Parse("2023-08-01T10:00:00Z"), first.AddedAt);
        Assert.True(first.SourceService == "spotify" && first.SourceId == "69kOkLUCkxIZYexIgSG8rq");
        // senza codice ISRC resta l'identificativo; il file locale non ha nemmeno quello
        Assert.True(playlist.Items[1].Isrc is null && playlist.Items[1].SourceId == "67Hna13dNDkZvBpTXRIaOJ");
        Assert.True(playlist.Items[2].SourceId is null && playlist.Items[2].Artist == "Old Band");
        Assert.Equal(["Road trip: 2 entries that are not songs (episodes or removed items) were skipped."], bundle.Warnings);
    }

    [Fact]
    public async Task IndirizzoNuovoAssenteSiPassaAQuelloDiPrima()
    {
        var http = new FakeHttp();
        // «/items» non esiste (404): si prova «/tracks», con la forma di prima («track»), e ce ne si ricorda
        http.On($"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M/tracks?limit=50&offset=0", FakeHttp.Reply.Json(
            $"{{\"items\":[{{\"added_at\":\"2020-01-01T00:00:00Z\",\"track\":{Track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk"])}}}],\"next\":null}}"));
        http.On($"{Base}/playlists/2noRn2Aes5aoNVsU6iWThc/tracks?limit=50&offset=0", FakeHttp.Reply.Json(
            $"{{\"items\":[{{\"added_at\":\"2020-01-01T00:00:00Z\",\"track\":{Track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"])}}}],\"next\":null}}"));
        var client = Api(http);
        var first = await client.PlaylistAsync(new SpotifyWebApi.PlaylistSummary("37i9dQZF1DXcBWIGoYBM5M", "One"));
        var second = await client.PlaylistAsync(new SpotifyWebApi.PlaylistSummary("2noRn2Aes5aoNVsU6iWThc", "Two"));
        Assert.Equal(["Get Lucky"], first.Collections[0].Items.Select(t => t.Title));
        Assert.Equal(["Teardrop"], second.Collections[0].Items.Select(t => t.Title));
        Assert.Equal([$"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0",
            $"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M/tracks?limit=50&offset=0",
            $"{Base}/playlists/2noRn2Aes5aoNVsU6iWThc/tracks?limit=50&offset=0"], http.Urls);

        // se non c'è nemmeno quello, la playlist non esiste (o non è leggibile da quest'app)
        Assert.Equal(ImportError.NotFound,
            await ThrowsImport(() => Api(new FakeHttp()).PlaylistAsync(new SpotifyWebApi.PlaylistSummary("3n3Ppam7vgaVa1iaRUc9Lp", "Gone"))));
    }

    [Fact]
    public async Task TroppeRichiesteSiAspettaQuantoDettoDalServizio()
    {
        var http = new FakeHttp();
        var clock = new TestClock();
        http.On($"{Base}/me/tracks?limit=50&offset=0",
            FakeHttp.Reply.Json("{\"error\":{\"status\":429,\"message\":\"API rate limit exceeded\"}}", 429, new() { ["Retry-After"] = "7" }),
            FakeHttp.Reply.Json($"{{\"items\":[{{\"added_at\":\"2022-05-05T05:05:05Z\",\"track\":{Track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk"])}}}],\"next\":null}}"));
        var bundle = await Api(http, clock).LikedSongsAsync();
        Assert.Equal(CollectionKind.Liked, bundle.Collections[0].Kind);
        Assert.Equal(["Get Lucky"], bundle.Collections[0].Items.Select(t => t.Title));
        Assert.True(clock.Sleeps.Contains(7) && http.Urls.Count == 2);

        // un'attesa lunghissima non si fa: lo si dice alla persona
        var slow = new FakeHttp();
        slow.On($"{Base}/me/tracks?limit=50&offset=0", FakeHttp.Reply.Json("{}", 429, new() { ["Retry-After"] = "86400" }));
        var patient = new TestClock();
        Assert.Equal(new ImportError.RateLimited(86_400), await ThrowsImport(() => Api(slow, patient).LikedSongsAsync()));
        Assert.DoesNotContain(86_400, patient.Sleeps);
    }

    [Fact]
    public async Task PermessoScadutoSiRinnovaUnaVolta()
    {
        var http = new FakeHttp();
        var tokens = new FakeTokens();
        http.On($"{Base}/me/albums?limit=50&offset=0",
            FakeHttp.Reply.Json("{\"error\":{\"status\":401,\"message\":\"The access token expired\"}}", 401),
            FakeHttp.Reply.Json("""
                {"items":[{"added_at":"2021-01-01T00:00:00Z","album":{"id":"2noRn2Aes5aoNVsU6iWThc","name":"Discovery","total_tracks":14,
                  "release_date":"2001-03-12","artists":[{"name":"Daft Punk"}],"external_ids":{"upc":"724384960650"}}}],"next":null}
                """));
        var bundle = await Api(http, tokens: tokens).SavedAlbumsAsync();
        Assert.Equal([new ImportedAlbum("Discovery", "Daft Punk", 14, "2001-03-12", "724384960650", ImportDates.Parse("2021-01-01T00:00:00Z"), "spotify",
            "2noRn2Aes5aoNVsU6iWThc", new Uri("https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc"))], bundle.Collections[0].Albums);
        Assert.Equal(1, tokens.Refreshes);
        Assert.Equal(["Bearer token-1", "Bearer token-2"], http.Requests.Select(r => r.Header("Authorization")));

        // se anche il permesso nuovo è rifiutato, ci si ferma
        var closed = new FakeHttp();
        closed.On($"{Base}/me/albums?limit=50&offset=0", FakeHttp.Reply.Json("{}", 401));
        Assert.Equal(ImportError.Unauthorized, await ThrowsImport(() => Api(closed).SavedAlbumsAsync()));
    }

    [Fact]
    public async Task ArtistiSeguitiColCursore()
    {
        var http = new FakeHttp();
        http.On($"{Base}/me/following?type=artist&limit=50", FakeHttp.Reply.Json("""
            {"artists":{"items":[{"id":"4tZwfgrHOc3mvqYlEYSvVi","name":"Daft Punk","type":"artist"}],
              "next":"https://api.spotify.com/v1/me/following?type=artist&limit=50&after=4tZwfgrHOc3mvqYlEYSvVi","cursors":{"after":"4tZwfgrHOc3mvqYlEYSvVi"},"total":2}}
            """));
        http.On($"{Base}/me/following?type=artist&limit=50&after=4tZwfgrHOc3mvqYlEYSvVi", FakeHttp.Reply.Json("""
            {"artists":{"items":[{"id":"6FXMGgJwohJLUSr5nVlf9X","name":"Massive Attack","type":"artist"}],"next":null,"cursors":{"after":null},"total":2}}
            """));
        var bundle = await Api(http).FollowedArtistsAsync();
        Assert.Equal(CollectionKind.Artists, bundle.Collections[0].Kind);
        Assert.Equal(["Daft Punk", "Massive Attack"], bundle.Collections[0].Artists.Select(a => a.Name));
        Assert.Equal("4tZwfgrHOc3mvqYlEYSvVi", bundle.Collections[0].Artists[0].SourceId);
    }

    [Fact]
    public async Task IlPermessoNonEsceDalServizio()
    {
        var http = new FakeHttp();
        // una pagina che rimanda a un altro indirizzo: non la si segue, il permesso resta a casa
        http.On($"{Base}/me/tracks?limit=50&offset=0", FakeHttp.Reply.Json("{\"items\":[],\"next\":\"https://evil.example/v1/me/tracks?offset=50\"}"));
        http.On("https://evil.example/v1/me/tracks?offset=50", FakeHttp.Reply.Json("{\"items\":[]}"));
        Assert.Equal(new ImportError.ShapeChanged("a page link points outside the service"), await ThrowsImport(() => Api(http).LikedSongsAsync()));
        Assert.Equal([$"{Base}/me/tracks?limit=50&offset=0"], http.Urls);
    }

    [Fact]
    public async Task LibreriaInteraConUnPezzoCheNonSiLegge()
    {
        var http = new FakeHttp();
        http.On($"{Base}/me/tracks?limit=50&offset=0", FakeHttp.Reply.Json(
            $"{{\"items\":[{{\"added_at\":\"2022-05-05T05:05:05Z\",\"track\":{Track("69kOkLUCkxIZYexIgSG8rq", "Get Lucky", ["Daft Punk"])}}}],\"next\":null}}"));
        http.On($"{Base}/me/playlists?limit=50&offset=0", FakeHttp.Reply.Json("""
            {"items":[{"id":"37i9dQZF1DXcBWIGoYBM5M","name":"Mine","items":{"total":1}},{"id":"2noRn2Aes5aoNVsU6iWThc","name":"Made for you","items":{"total":30}}],"next":null}
            """));
        http.On($"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0", FakeHttp.Reply.Json(
            $"{{\"items\":[{{\"item\":{Track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"])}}}],\"next\":null}}"));
        // le playlist fatte dal servizio rispondono 403 alle app personali
        http.On($"{Base}/playlists/2noRn2Aes5aoNVsU6iWThc/items?limit=50&offset=0", FakeHttp.Reply.Json("{\"error\":{\"status\":403,\"message\":\"Forbidden\"}}", 403));
        http.On($"{Base}/me/albums?limit=50&offset=0", FakeHttp.Reply.Json("{\"items\":[],\"next\":null}"));
        http.On($"{Base}/me/following?type=artist&limit=50", FakeHttp.Reply.Json("{\"artists\":{\"items\":[{\"id\":\"4tZwfgrHOc3mvqYlEYSvVi\",\"name\":\"Daft Punk\"}],\"next\":null}}"));

        var bundle = await Api(http).LibraryAsync();
        Assert.Equal(["Liked Songs", "Mine", "Followed Artists"], bundle.Collections.Select(c => c.Name));
        Assert.Equal([CollectionKind.Liked, CollectionKind.Playlist, CollectionKind.Artists], bundle.Collections.Select(c => c.Kind));
        Assert.Single(bundle.Warnings);
        Assert.StartsWith("Made for you: could not be read", bundle.Warnings[0]);
    }

    [Fact]
    public async Task PlaylistDaUnLinkConLAppCollegata()
    {
        var http = new FakeHttp();
        http.On($"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M?fields=id,name,description,collaborative,owner(display_name),images",
            FakeHttp.Reply.Json("{\"id\":\"37i9dQZF1DXcBWIGoYBM5M\",\"name\":\"Road trip\",\"description\":\"South\",\"owner\":{\"display_name\":\"someone\"}}"));
        http.On($"{Base}/playlists/37i9dQZF1DXcBWIGoYBM5M/items?limit=50&offset=0", FakeHttp.Reply.Json(
            $"{{\"items\":[{{\"item\":{Track("67Hna13dNDkZvBpTXRIaOJ", "Teardrop", ["Massive Attack"])}}}],\"next\":null}}"));
        var importer = new LinkImporter(TestIdentity, http.Client, new TestClock().Clock, Api(http));
        var bundle = await importer.ReadAsync("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc");
        Assert.True(bundle.Collections[0].Name == "Road trip" && bundle.Collections[0].Origin == ImportOrigin.SpotifyApi);
        Assert.True(bundle.Collections[0].Completeness == ImportCompleteness.Complete && bundle.Collections[0].Items.Count == 1);
    }

    [Fact]
    public async Task PanoramicaSenzaLeggereIBrani()
    {
        var http = new FakeHttp();
        http.On($"{Base}/me", FakeHttp.Reply.Json("""{"id":"carpa","display_name":"carpa"}"""));
        http.On($"{Base}/me/tracks?limit=1&offset=0", FakeHttp.Reply.Json("""{"items":[],"total":412}"""));
        http.On($"{Base}/me/playlists?limit=50&offset=0", FakeHttp.Reply.Json("""
            {"items":[{"id":"aaa","name":"Mine","owner":{"id":"carpa"},"items":{"total":12},
                       "images":[{"url":"https://i.scdn.co/image/big","width":640},{"url":"https://i.scdn.co/image/small","width":60}]},
                      {"id":"bbb","name":"Someone else's","owner":{"id":"other"},"items":{"total":30},"images":[{"url":"http://insecure.example/a.jpg"}]},
                      {"id":"ccc","name":"Shared","owner":{"id":"other"},"collaborative":true,"items":{"total":4}}],"next":null}
            """));
        http.On($"{Base}/me/albums?limit=1&offset=0", FakeHttp.Reply.Json("""{"items":[],"total":38}"""));
        http.On($"{Base}/me/following?type=artist&limit=1", FakeHttp.Reply.Json("""{"artists":{"items":[],"total":17}}"""));
        var api = new SpotifyWebApi(http.Client, TestIdentity, new FakeTokens(), new TestClock().Clock);
        var overview = await api.OverviewAsync();
        Assert.True(overview.LikedCount == 412 && overview.AlbumCount == 38 && overview.ArtistCount == 17 && overview.UserId == "carpa");
        Assert.Equal([12, 30, 4], overview.Playlists.Select(p => p.TrackCount));
        Assert.Equal("https://i.scdn.co/image/big", overview.Playlists[0].ArtworkUrl?.OriginalString);
        Assert.Null(overview.Playlists[1].ArtworkUrl);
        Assert.Equal([true, false, true], overview.Playlists.Select(overview.CanReadTracks));
        // nessuna richiesta dei brani
        Assert.DoesNotContain(http.Urls, u => u.Contains("/items?") || u.Contains("/tracks?limit=50"));
    }
}
