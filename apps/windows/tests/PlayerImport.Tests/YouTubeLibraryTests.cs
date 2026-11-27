// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/YouTubeLibraryTests.swift.
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class YouTubeLibraryTests
{
    const string Base = "https://www.googleapis.com/youtube/v3";

    static YouTubeLibrary Api(FakeHttp http) => new(http.Client, TestIdentity, new FakeTokens(), new TestClock().Clock);

    [Fact]
    public async Task PanoramicaConPlaylistEMiPiace()
    {
        var http = new FakeHttp();
        http.On($"{Base}/channels?part=contentDetails&mine=true", FakeHttp.Reply.Json("""{"items":[{"contentDetails":{"relatedPlaylists":{"likes":"LL","uploads":""}}}]}"""));
        http.On($"{Base}/playlistItems?part=id&playlistId=LL&maxResults=1", FakeHttp.Reply.Json("""{"items":[{"id":"x"}],"pageInfo":{"totalResults":812}}"""));
        http.On($"{Base}/playlists?part=snippet,contentDetails&mine=true&maxResults=50", FakeHttp.Reply.Json("""
            {"items":[{"id":"PLa","snippet":{"title":"Night drive","description":"","thumbnails":{"default":{"url":"https://i.ytimg.com/a/default.jpg"},"high":{"url":"https://i.ytimg.com/a/hq.jpg"}}},"contentDetails":{"itemCount":42}}],
             "nextPageToken":"P2"}
            """));
        http.On($"{Base}/playlists?part=snippet,contentDetails&mine=true&maxResults=50&pageToken=P2", FakeHttp.Reply.Json("""
            {"items":[{"id":"PLb","snippet":{"title":"Gym","description":"Loud"},"contentDetails":{"itemCount":7}}]}
            """));
        var overview = await Api(http).OverviewAsync();
        Assert.True(overview.LikesId == "LL" && overview.LikedCount == 812);
        Assert.Equal(["Night drive", "Gym"], overview.Playlists.Select(p => p.Title));
        Assert.Equal([42, 7], overview.Playlists.Select(p => p.ItemCount));
        Assert.Equal("https://i.ytimg.com/a/hq.jpg", overview.Playlists[0].ArtworkUrl?.OriginalString);
        Assert.Equal("Loud", overview.Playlists[1].Description);
        Assert.All(http.Requests, r => Assert.Equal("Bearer token-1", r.Header("Authorization")));
    }

    [Fact]
    public async Task VociDellaPlaylist()
    {
        var http = new FakeHttp();
        http.On($"{Base}/playlistItems?part=snippet&playlistId=PLa&maxResults=50", FakeHttp.Reply.Json("""
            {"items":[
              {"snippet":{"title":"Get Lucky","videoOwnerChannelTitle":"Daft Punk - Topic","publishedAt":"2024-01-02T10:00:00Z","resourceId":{"kind":"youtube#video","videoId":"h5EofwRzit0"}}},
              {"snippet":{"title":"Private video","resourceId":{"kind":"youtube#video","videoId":"aaaaaaaaaaa"}}},
              {"snippet":{"title":"Massive Attack - Teardrop (Official Video)","videoOwnerChannelTitle":"MassiveAttackVEVO","resourceId":{"kind":"youtube#video","videoId":"u7K72X4eo_s"}}}
            ]}
            """));
        var summary = new YouTubeLibrary.PlaylistSummary("PLa", "Night drive", ItemCount: 3, ArtworkUrl: new Uri("https://i.ytimg.com/a/hq.jpg"));
        var bundle = await Api(http).PlaylistAsync(summary);
        var playlist = bundle.Collections.First();
        Assert.True(playlist.Origin == ImportOrigin.YouTubeApi && playlist.Kind == CollectionKind.Playlist && playlist.DeclaredCount == 3);
        Assert.Equal(["Get Lucky", "Teardrop"], playlist.Items.Select(t => t.Title));
        Assert.Equal(["Daft Punk", "Massive Attack"], playlist.Items.Select(t => t.Artist));
        Assert.True(playlist.Items[0].SourceId == "h5EofwRzit0" && playlist.Items[0].AddedAt is not null);
        Assert.NotNull(playlist.ArtworkUrl);
        Assert.Equal(["Night drive: 1 video is private or was removed, so it was left out."], bundle.Warnings);
    }

    [Fact]
    public async Task ApiSpentaSiDiceComeAccenderla()
    {
        var http = new FakeHttp();
        http.On($"{Base}/channels?part=contentDetails&mine=true",
            FakeHttp.Reply.Json("""{"error":{"code":403,"message":"disabled","errors":[{"reason":"accessNotConfigured"}]}}""", 403));
        Assert.Equal(new ImportError.Forbidden("Turn on YouTube Data API v3 in the Google Cloud project of your app."),
            await ThrowsImport(() => Api(http).OverviewAsync()));
    }

    [Fact]
    public async Task QuotaFinita()
    {
        var http = new FakeHttp();
        http.On($"{Base}/channels?part=contentDetails&mine=true",
            FakeHttp.Reply.Json("""{"error":{"code":403,"message":"quota","errors":[{"reason":"quotaExceeded"}]}}""", 403));
        Assert.Equal(new ImportError.RateLimited(null), await ThrowsImport(() => Api(http).OverviewAsync()));
    }

    [Fact]
    public async Task AccessoAGoogle()
    {
        var auth = new GoogleAuth("516013000000-abcdefghij0123456789abcdefghij01.apps.googleusercontent.com", "S", "http://127.0.0.1:5555/");
        var request = auth.MakeRequest(new string('v', 64), "st");
        Assert.NotNull(request);
        var query = Urls.QueryItems(request.Url.OriginalString);
        string? Value(string name) => query.FirstOrDefault(i => i.Name == name).Value;
        Assert.Equal("accounts.google.com", request.Url.Host);
        Assert.True(Value("scope") == GoogleAuth.ReadScope && Value("code_challenge_method") == "S256" && Value("redirect_uri") == "http://127.0.0.1:5555/");
        Assert.True(GoogleAuth.LooksLikeClientId("516013000000-abcdefghij0123456789abcdefghij01.apps.googleusercontent.com") && !GoogleAuth.LooksLikeClientId("abc"));

        var http = new FakeHttp();
        http.On("https://oauth2.googleapis.com/token",
            FakeHttp.Reply.Json("""{"access_token":"ya29.x","expires_in":3599,"scope":"https://www.googleapis.com/auth/youtube.readonly"}"""));
        var token = await auth.ExchangeAsync("c", request.Verifier, http.Client, TestIdentity);
        Assert.Equal("ya29.x", token.AccessToken);
        var body = http.Requests.First().BodyText;
        Assert.True(body.Contains("client_secret=S") && body.Contains("code_verifier=") && body.Contains("grant_type=authorization_code"));
        Assert.Equal(new ImportError.OAuth("access was not granted"),
            ThrowsImport(() => auth.Code(new Uri("http://127.0.0.1:5555/?error=access_denied&state=st"), "st")));
    }
}
