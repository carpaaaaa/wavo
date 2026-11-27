// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/LinkParserTests.swift.
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class LinkParserTests
{
    public static TheoryData<string, MusicService, LinkKind, string, string, bool> Cases => new()
    {
        // Deezer: API pubbliche
        { "https://www.deezer.com/fr/playlist/908622995", MusicService.Deezer, LinkKind.Playlist, "908622995", "https://www.deezer.com/playlist/908622995", true },
        { "deezer.com/playlist/908622995?utm_source=x", MusicService.Deezer, LinkKind.Playlist, "908622995", "https://www.deezer.com/playlist/908622995", true },
        { "  https://www.deezer.com/us/album/302127  ", MusicService.Deezer, LinkKind.Album, "302127", "https://www.deezer.com/album/302127", true },
        { "https://www.deezer.com/en/artist/27", MusicService.Deezer, LinkKind.Artist, "27", "https://www.deezer.com/artist/27", true },
        { "http://deezer.com/track/3135556", MusicService.Deezer, LinkKind.Track, "3135556", "https://www.deezer.com/track/3135556", true },
        { "https://www.deezer.com/it/profile/1687950", MusicService.Deezer, LinkKind.User, "1687950", "https://www.deezer.com/profile/1687950", true },
        // Spotify: playlist e album dalla pagina pubblica
        { "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abcdef", MusicService.Spotify, LinkKind.Playlist, "37i9dQZF1DXcBWIGoYBM5M",
            "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", true },
        { "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M", MusicService.Spotify, LinkKind.Playlist, "37i9dQZF1DXcBWIGoYBM5M",
            "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", true },
        { "spotify:user:someone:playlist:37i9dQZF1DXcBWIGoYBM5M", MusicService.Spotify, LinkKind.Playlist, "37i9dQZF1DXcBWIGoYBM5M",
            "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", true },
        { "https://open.spotify.com/intl-it/album/2noRn2Aes5aoNVsU6iWThc", MusicService.Spotify, LinkKind.Album, "2noRn2Aes5aoNVsU6iWThc",
            "https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc", true },
        { "https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M", MusicService.Spotify, LinkKind.Playlist, "37i9dQZF1DXcBWIGoYBM5M",
            "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", true },
        { "https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq", MusicService.Spotify, LinkKind.Track, "69kOkLUCkxIZYexIgSG8rq",
            "https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq", false },
        { "spotify:artist:4tZwfgrHOc3mvqYlEYSvVi", MusicService.Spotify, LinkKind.Artist, "4tZwfgrHOc3mvqYlEYSvVi",
            "https://open.spotify.com/artist/4tZwfgrHOc3mvqYlEYSvVi", false },
        // Apple Music: playlist e album dalla pagina pubblica
        { "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb", MusicService.AppleMusic, LinkKind.Playlist,
            "pl.f4d106fed2bd41149aaacabb233eb5eb", "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb", true },
        { "music.apple.com/it/playlist/pl.u-8aAVZAqCLe5mNx", MusicService.AppleMusic, LinkKind.Playlist, "pl.u-8aAVZAqCLe5mNx",
            "https://music.apple.com/it/playlist/pl.u-8aAVZAqCLe5mNx", true },
        { "https://music.apple.com/us/album/random-access-memories/617154241", MusicService.AppleMusic, LinkKind.Album, "617154241",
            "https://music.apple.com/us/album/random-access-memories/617154241", true },
        { "https://music.apple.com/us/album/random-access-memories/617154241?i=617154366", MusicService.AppleMusic, LinkKind.Track, "617154366",
            "https://music.apple.com/us/song/617154366", false },
        { "https://music.apple.com/gb/artist/daft-punk/5468295", MusicService.AppleMusic, LinkKind.Artist, "5468295",
            "https://music.apple.com/gb/artist/daft-punk/5468295", false },
        // gli altri si riconoscono, ma non hanno una strada pulita: resta il file
        { "https://music.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI&si=x", MusicService.YouTube, LinkKind.Playlist,
            "PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", "https://music.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", false },
        { "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", MusicService.YouTube, LinkKind.Playlist,
            "PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", "https://www.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI", false },
        { "https://youtu.be/dQw4w9WgXcQ", MusicService.YouTube, LinkKind.Track, "dQw4w9WgXcQ", "https://www.youtube.com/watch?v=dQw4w9WgXcQ", false },
        { "https://m.youtube.com/watch?v=dQw4w9WgXcQ", MusicService.YouTube, LinkKind.Track, "dQw4w9WgXcQ", "https://www.youtube.com/watch?v=dQw4w9WgXcQ", false },
        { "https://tidal.com/browse/playlist/1b418bb8-90a7-4f87-901d-707993838346", MusicService.Tidal, LinkKind.Playlist,
            "1b418bb8-90a7-4f87-901d-707993838346", "https://tidal.com/browse/playlist/1b418bb8-90a7-4f87-901d-707993838346", false },
        { "https://listen.tidal.com/album/77646169", MusicService.Tidal, LinkKind.Album, "77646169", "https://tidal.com/browse/album/77646169", false },
        { "https://soundcloud.com/someone/sets/late-night", MusicService.SoundCloud, LinkKind.Playlist, "someone/sets/late-night",
            "https://soundcloud.com/someone/sets/late-night", false },
        { "https://soundcloud.com/someone/a-track", MusicService.SoundCloud, LinkKind.Track, "someone/a-track", "https://soundcloud.com/someone/a-track", false },
        { "https://music.amazon.co.uk/playlists/B07H8Q5W1D", MusicService.Amazon, LinkKind.Playlist, "B07H8Q5W1D",
            "https://music.amazon.co.uk/playlists/B07H8Q5W1D", false },
    };

    [Theory]
    [MemberData(nameof(Cases))]
    public void RiconosceEMetteInForma(string input, MusicService service, LinkKind kind, string id, string canonical, bool readable)
    {
        var link = LinkParser.Parse(input);
        Assert.NotNull(link);
        Assert.True(link.Service == service && link.Kind == kind && link.Id == id);
        Assert.Equal(canonical, link.CanonicalUrl.OriginalString);
        Assert.Equal(readable, link.IsReadable);
        // chi non si può leggere dice cosa fare al suo posto
        Assert.Equal(!readable, link.Suggestion is not null);
    }

    [Theory]
    [InlineData("")]
    [InlineData("hello")]
    [InlineData("https://example.com/playlist/1")]
    [InlineData("https://www.deezer.com/playlist/abc")]
    [InlineData("https://www.deezer.com/")]
    [InlineData("https://open.spotify.com/playlist/short")]
    [InlineData("https://open.spotify.com/show/37i9dQZF1DXcBWIGoYBM5M")]
    [InlineData("spotify:episode:512ojhOuo1ktJprKbVcKyQ")]
    [InlineData("spotify:local:Old+Band:Garage+Tapes:Demo:187")]
    [InlineData("https://music.apple.com/us/playlist/todays-hits/not-a-playlist-id")]
    [InlineData("ftp://deezer.com/playlist/1")]
    [InlineData("two words")]
    [InlineData("https://soundcloud.com/discover")]
    [InlineData("https://link.deezer.com/s/30abcDEF")]
    public void NonRiconosce(string text) => Assert.Null(LinkParser.Parse(text));

    [Fact]
    public void ModiDiLettura()
    {
        Assert.Equal(LinkSupport.PublicApi, LinkParser.Parse("https://www.deezer.com/playlist/908622995")!.Support);
        Assert.Equal(LinkSupport.PublicPage, LinkParser.Parse("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")!.Support);
        var apple = LinkParser.Parse("https://music.apple.com/it/playlist/x/pl.abc")!;
        Assert.True(apple.Support == LinkSupport.PublicPage && apple.Storefront == "it");
        var youtube = LinkParser.Parse("https://music.youtube.com/playlist?list=PL123")!;
        Assert.Contains("Google Takeout", youtube.Suggestion);
        var tidal = LinkParser.Parse("https://tidal.com/playlist/1b418bb8-90a7-4f87-901d-707993838346")!;
        Assert.Contains("Export the playlist to a file", tidal.Suggestion);
    }

    // MARK: Link accorciati

    [Fact]
    public async Task LinkAccorciatoSeguitoDalClient()
    {
        Assert.Equal("link.deezer.com", LinkParser.ShortLink("https://link.deezer.com/s/30abcDEF")?.Host);
        Assert.NotNull(LinkParser.ShortLink("https://deezer.page.link/abc"));
        Assert.Null(LinkParser.ShortLink("https://www.deezer.com/playlist/1"));

        // il client di rete segue il rimando da sé: l'indirizzo finale sta nella risposta
        var http = new FakeHttp();
        http.On("https://link.deezer.com/s/30abcDEF", new FakeHttp.Reply(FinalUrl: "https://www.deezer.com/fr/playlist/908622995?utm_campaign=share"));
        var link = await LinkParser.ResolveAsync("https://link.deezer.com/s/30abcDEF", http.Client, TestIdentity);
        Assert.True(link.Service == MusicService.Deezer && link.Kind == LinkKind.Playlist && link.Id == "908622995");
        Assert.Equal("TestPlayer/0.1 (+https://example.invalid)", http.Requests.First().Header("User-Agent"));
    }

    [Fact]
    public async Task LinkAccorciatoSeguitoAMano()
    {
        // un client che non segue: si leggono le intestazioni, un salto alla volta
        var http = new FakeHttp();
        http.On("https://deezer.page.link/abc", new FakeHttp.Reply(302, new() { ["Location"] = "https://link.deezer.com/s/xyz" }));
        http.On("https://link.deezer.com/s/xyz", new FakeHttp.Reply(301, new() { ["Location"] = "https://www.deezer.com/album/302127" }));
        var link = await LinkParser.ResolveAsync("deezer.page.link/abc", http.Client, TestIdentity);
        Assert.True(link.Kind == LinkKind.Album && link.Id == "302127");
        Assert.Equal(["https://deezer.page.link/abc", "https://link.deezer.com/s/xyz"], http.Urls);
    }

    [Fact]
    public async Task LinkAccorciatoCheNonPortaDaNessunaParte()
    {
        var http = new FakeHttp();
        http.On("https://link.deezer.com/s/dead", new FakeHttp.Reply(200, Body: Utf8("<html>gone</html>")));
        Assert.Equal(new ImportError.UnrecognizedLink("https://link.deezer.com/s/dead"),
            await ThrowsImport(() => LinkParser.ResolveAsync("https://link.deezer.com/s/dead", http.Client, TestIdentity)));
        Assert.Equal(new ImportError.UnrecognizedLink("just text"), await ThrowsImport(() => LinkParser.ResolveAsync("just text", http.Client, TestIdentity)));
        // un link diretto non fa nessuna richiesta
        await LinkParser.ResolveAsync("https://www.deezer.com/playlist/1", http.Client, TestIdentity);
        Assert.Equal(["https://link.deezer.com/s/dead"], http.Urls);
    }

    [Fact]
    public void FirmaDelClient()
    {
        Assert.Equal("My-Player/1.2-beta", new ClientIdentity("My Player", "1.2 beta").UserAgent);
        Assert.Equal("TestPlayer/0.1 (+https://example.invalid)", TestIdentity.UserAgent);
    }
}
