// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/PublicPagesTests.swift.
using System.Text;
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class PublicPagesTests
{
    // MARK: Pagina pubblica di Spotify

    [Fact]
    public void PaginaDiUnaPlaylist()
    {
        var html = Fixture.Text("pages/spotify-embed-playlist.html");
        var bundle = SpotifyPageReader.Parse(html, LinkKind.Playlist, "37i9dQZF1DXcBWIGoYBM5M");
        var playlist = bundle.Collections.First();
        Assert.True(playlist.Name == "Sunday Morning" && playlist.Kind == CollectionKind.Playlist && playlist.Origin == ImportOrigin.SpotifyPage);
        Assert.Equal(ImportCompleteness.BestEffort, playlist.Completeness);
        Assert.Equal("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", playlist.SourceUrl?.OriginalString);
        // l'episodio di podcast resta fuori
        Assert.Equal(["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "EARFQUAKE", "Glory Box"], playlist.Items.Select(t => t.Title));

        var first = playlist.Items[0];
        Assert.Equal(["Daft Punk", "Pharrell Williams", "Nile Rodgers"], first.ArtistNames!);
        Assert.Equal("Daft Punk, Pharrell Williams, Nile Rodgers", first.Artist);
        Assert.True(first.DurationMs == 369_626 && first.SourceService == "spotify" && first.SourceId == "69kOkLUCkxIZYexIgSG8rq");
        // la virgola dentro un nome non divide
        Assert.True(playlist.Items[2].Artist == "Tyler, The Creator" && playlist.Items[2].ArtistNames is null);
        Assert.Equal(["Sunday Morning: 1 entries that are not songs were skipped."], bundle.Warnings);

        // i dati di sessione che la pagina porta con sé non finiscono da nessuna parte
        var written = Encoding.UTF8.GetString(ImportBundleCodec.Encode(bundle));
        Assert.Contains("FIXTURE-SESSION-VALUE-MUST-NOT-BE-READ", html);
        Assert.DoesNotContain("FIXTURE-SESSION-VALUE", written);
    }

    [Fact]
    public void PlaylistLungaÈSegnataParziale()
    {
        // la pagina si ferma a cento brani e non dice quanti sono in tutto
        var tracks = Enumerable.Range(1, 100).Select(i =>
            $"{{\"uri\":\"spotify:track:{new string('a', 19)}{i + 100}\",\"title\":\"Song {i}\",\"subtitle\":\"Artist\",\"duration\":180000,\"entityType\":\"track\"}}");
        var data = $"{{\"props\":{{\"pageProps\":{{\"state\":{{\"data\":{{\"entity\":{{\"type\":\"playlist\",\"name\":\"All Out\",\"trackList\":[{string.Join(",", tracks)}]}}}}}}}}}}}}";
        var html = $"<html><body><script id=\"__NEXT_DATA__\" type=\"application/json\">{data}</script></body></html>";
        var bundle = SpotifyPageReader.Parse(html, LinkKind.Playlist, "37i9dQZF1DX4o1oenSJRJd");
        Assert.True(bundle.Collections[0].Items.Count == 100 && bundle.Collections[0].Completeness == ImportCompleteness.Partial);
        Assert.Single(bundle.Warnings);
        Assert.Contains("only the first 100 tracks", bundle.Warnings[0]);
        Assert.Equal(new string('a', 19) + "200", bundle.Collections[0].Items[99].SourceId);
    }

    [Fact]
    public void FormaCambiataNonFaCadereNiente()
    {
        var changed = SpotifyPageReader.Parse(Fixture.Text("pages/spotify-embed-changed.html"), LinkKind.Playlist, "37i9dQZF1DXcBWIGoYBM5M");
        Assert.Empty(changed.Collections);
        Assert.Single(changed.Warnings);
        Assert.Contains("shape has changed", changed.Warnings[0]);
        foreach (var html in new[] { "", "<html></html>", "<script id=\"__NEXT_DATA__\">not json</script>", "<script id=\"__NEXT_DATA__\">[1,2,3]</script>",
                     "<script id=\"__NEXT_DATA__\">{\"props\":{\"pageProps\":{\"state\":{\"data\":{\"entity\":{\"trackList\":\"oops\"}}}}}}</script>" })
        {
            var bundle = SpotifyPageReader.Parse(html, LinkKind.Playlist, "x");
            Assert.Empty(bundle.Collections);
            Assert.Single(bundle.Warnings);
        }
        var missing = "<script id=\"__NEXT_DATA__\">{\"props\":{\"pageProps\":{\"status\":404,\"title\":\"Not found\"}}}</script>";
        Assert.Equal(["This playlist is not public or does not exist."], SpotifyPageReader.Parse(missing, LinkKind.Playlist, "x").Warnings);
    }

    [Fact]
    public void DatiSpostatiDiUnLivelloSiTrovanoLoStesso()
    {
        var html = "<script id=\"__NEXT_DATA__\">{\"props\":{\"pageProps\":{\"settings\":{\"session\":{\"trackList\":[{\"title\":\"Trap\"}]}},"
            + "\"store\":{\"playlist\":{\"name\":\"Moved\",\"trackList\":[{\"uri\":\"spotify:track:67Hna13dNDkZvBpTXRIaOJ\",\"title\":\"Teardrop\",\"subtitle\":\"Massive Attack\",\"duration\":330773}]}}}}}</script>";
        var bundle = SpotifyPageReader.Parse(html, LinkKind.Playlist, "x");
        // trovati nel posto nuovo, e senza aprire il ramo delle impostazioni
        Assert.Equal("Moved", bundle.Collections[0].Name);
        Assert.Equal(["Teardrop"], bundle.Collections[0].Items.Select(t => t.Title));
    }

    [Fact]
    public async Task PaginaLettaDallaRete()
    {
        var http = new FakeHttp();
        http.OnFixture("https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M", "pages/spotify-embed-playlist.html");
        http.OnFixture("https://open.spotify.com/embed/album/2noRn2Aes5aoNVsU6iWThc", "pages/spotify-embed-album.html");
        var importer = new LinkImporter(TestIdentity, http.Client, new TestClock().Clock);

        var playlist = await importer.ReadAsync("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M");
        Assert.Equal(4, playlist.Collections[0].Items.Count);
        var request = http.Requests.First();
        // si chiede la pagina col proprio nome, senza fingersi un browser e senza biscotti
        Assert.Equal("TestPlayer/0.1 (+https://example.invalid)", request.Header("User-Agent"));
        Assert.True(request.Header("Cookie") is null && request.Header("Authorization") is null);

        var album = await importer.ReadAsync("https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc");
        var collection = album.Collections.First();
        Assert.True(collection.Kind == CollectionKind.Albums && collection.Name == "Discovery");
        Assert.Equal([new ImportedAlbum("Discovery", "Daft Punk", 2, SourceService: "spotify", SourceId: "2noRn2Aes5aoNVsU6iWThc",
            SourceUrl: new Uri("https://open.spotify.com/album/2noRn2Aes5aoNVsU6iWThc"))], collection.Albums);
        Assert.Equal(["One More Time", "Aerodynamic"], collection.Items.Select(t => t.Title));
        Assert.All(collection.Items, t => Assert.Equal("Discovery", t.Album));

        // non c'è: errore chiaro; un genere di link che non si legge: lo si dice senza fare richieste
        Assert.Equal(ImportError.NotFound, await ThrowsImport(() => importer.ReadAsync("spotify:playlist:3n3Ppam7vgaVa1iaRUc9Lp")));
        var before = http.Urls.Count;
        await ThrowsImport(() => importer.ReadAsync("https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq"));
        await ThrowsImport(() => importer.ReadAsync("https://tidal.com/browse/playlist/1b418bb8-90a7-4f87-901d-707993838346"));
        Assert.Equal(before, http.Urls.Count);
    }

    [Fact]
    public async Task ChiNonHaUnaStradaPulitaIndicaIlFile()
    {
        var importer = new LinkImporter(TestIdentity, new FakeHttp().Client, new TestClock().Clock);
        var error = await ThrowsImport(() => importer.ReadAsync("https://music.youtube.com/playlist?list=PLFgquLnL59alCl_2TQvOiD5Vgm1hCaGSI"));
        var noReader = Assert.IsType<ImportError.NoHonestReader>(error);
        Assert.Equal(MusicService.YouTube, noReader.Service);
        Assert.Contains("Google Takeout", noReader.Suggestion);
    }

    // MARK: Pagina pubblica di Apple Music

    [Fact]
    public void PaginaAppleDiUnaPlaylist()
    {
        var url = new Uri("https://music.apple.com/us/playlist/sunday-morning/pl.f4d106fed2bd41149aaacabb233eb5eb");
        var bundle = AppleMusicPageReader.Parse(Fixture.Text("pages/apple-playlist.html"), LinkKind.Playlist, url);
        var playlist = bundle.Collections.First();
        Assert.True(playlist.Name == "Sunday Morning" && playlist.Kind == CollectionKind.Playlist && playlist.Origin == ImportOrigin.ApplePage);
        // letta da una pagina per le persone: sempre «al meglio»
        Assert.True(playlist.Completeness == ImportCompleteness.BestEffort && playlist.DeclaredCount == 4 && playlist.SourceUrl == url);
        Assert.Equal(["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "September", "Dreams"], playlist.Items.Select(t => t.Title));
        Assert.Equal(["Daft Punk", "Massive Attack", "Earth, Wind & Fire", "Fleetwood Mac & Friends"], playlist.Items.Select(t => t.Artist));
        Assert.Equal(["Random Access Memories", "Mezzanine", "The Best of Earth, Wind & Fire, Vol. 1", "Rumours"], playlist.Items.Select(t => t.Album));
        Assert.Equal([369_626, 330_773, 215_000, 257_800], playlist.Items.Select(t => t.DurationMs));
        Assert.True(playlist.Items[0].SourceService == "itunes" && playlist.Items[0].SourceId == "617154366");
        Assert.Equal("https://music.apple.com/us/album/get-lucky-feat-pharrell-williams-and-nile-rodgers/617154241?i=617154366",
            playlist.Items[0].SourceUrl?.OriginalString);
        Assert.Empty(bundle.Warnings);
    }

    [Fact]
    public void PaginaAppleCheMostraMenoDiQuantoDichiara()
    {
        var bundle = AppleMusicPageReader.Parse(Fixture.Text("pages/apple-playlist-long.html"), LinkKind.Playlist, null);
        Assert.True(bundle.Collections[0].Completeness == ImportCompleteness.Partial && bundle.Collections[0].DeclaredCount == 250);
        Assert.Equal(["Sunday Morning: the public page shows 4 of 250 tracks, so this import is incomplete."], bundle.Warnings);
    }

    [Fact]
    public void SoloIlBloccoPerIMotoriDiRicerca()
    {
        var bundle = AppleMusicPageReader.Parse(Fixture.Text("pages/apple-playlist-ld-only.html"), LinkKind.Playlist, null);
        var playlist = bundle.Collections.First();
        // titoli e durate ci sono, gli artisti no: restano vuoti e lo si dice, non si inventano
        Assert.True(playlist.Name == "Sunday Morning" && playlist.DeclaredCount == 4);
        Assert.Equal(["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "September", "Dreams"], playlist.Items.Select(t => t.Title));
        Assert.All(playlist.Items, t => Assert.Empty(t.Artist));
        Assert.Equal([370_000, 331_000, 215_000, 258_000], playlist.Items.Select(t => t.DurationMs));
        Assert.True(playlist.Items[1].SourceService == "itunes" && playlist.Items[1].SourceId == "724466660");
        Assert.Single(bundle.Warnings);
        Assert.Contains("no artist", bundle.Warnings[0]);
    }

    [Fact]
    public void PaginaAppleDiUnAlbum()
    {
        var url = new Uri("https://music.apple.com/us/album/random-access-memories/617154241");
        var bundle = AppleMusicPageReader.Parse(Fixture.Text("pages/apple-album.html"), LinkKind.Album, url);
        var album = bundle.Collections.First();
        Assert.True(album.Kind == CollectionKind.Albums && album.Name == "Random Access Memories");
        Assert.Equal([new ImportedAlbum("Random Access Memories", "Daft Punk", 3, SourceService: "itunes", SourceId: "617154241", SourceUrl: url)], album.Albums);
        Assert.Equal(["Give Life Back to Music", "The Game of Love", "Giorgio by Moroder"], album.Items.Select(t => t.Title));
        Assert.All(album.Items, t => Assert.True(t.Artist == "Daft Punk" && t.Album == "Random Access Memories"));

        // col solo blocco per i motori di ricerca l'artista è quello dell'album
        var fallback = AppleMusicPageReader.Parse(Fixture.Text("pages/apple-album-ld-only.html"), LinkKind.Album, url);
        Assert.Equal(["Daft Punk", "Daft Punk", "Daft Punk"], fallback.Collections[0].Items.Select(t => t.Artist));
        Assert.Equal([274_000, 322_000, 544_000], fallback.Collections[0].Items.Select(t => t.DurationMs));
        Assert.Empty(fallback.Warnings);
    }

    [Fact]
    public void PaginaAppleIlleggibile()
    {
        foreach (var html in new[] { Fixture.Text("pages/apple-changed.html"), "", "<script id=\"serialized-server-data\">{broken</script>",
                     "<script type=\"application/ld+json\">{\"@type\":\"MusicPlaylist\",\"name\":\"Empty\",\"track\":[]}</script>" })
        {
            var bundle = AppleMusicPageReader.Parse(html, LinkKind.Playlist, null);
            Assert.Empty(bundle.Collections);
            Assert.Single(bundle.Warnings);
        }
    }

    [Fact]
    public async Task PaginaAppleLettaDallaRete()
    {
        var http = new FakeHttp();
        http.OnFixture("https://music.apple.com/us/playlist/sunday-morning/pl.f4d106fed2bd41149aaacabb233eb5eb", "pages/apple-playlist.html");
        var importer = new LinkImporter(TestIdentity, http.Client, new TestClock().Clock);
        var bundle = await importer.ReadAsync("https://music.apple.com/us/playlist/sunday-morning/pl.f4d106fed2bd41149aaacabb233eb5eb?l=it");
        Assert.Equal(4, bundle.Collections[0].Items.Count);
        Assert.Equal(TestIdentity.UserAgent, http.Requests[0].Header("User-Agent"));
        Assert.Equal(ImportError.NotFound, await ThrowsImport(() => importer.ReadAsync("https://music.apple.com/us/playlist/gone/pl.0000")));
        await ThrowsImport(() => importer.ReadAsync("https://music.apple.com/us/artist/daft-punk/5468295"));
    }

    // MARK: I blocchi script

    [Fact]
    public void BlocchiScript()
    {
        var html = """
            <html><head><SCRIPT src="a.js" defer></SCRIPT><script id=schema:music-playlist type="application/ld+json">{"a":1}</script>
            <script type='application/json' id='data' data-x="1>2">{"b":"</div>"}</script><scripts>no</scripts></head></html>
            """;
        var scripts = HtmlScripts.All(html);
        Assert.Equal(3, scripts.Count);
        Assert.Equal(new Dictionary<string, string> { ["src"] = "a.js", ["defer"] = "" }, scripts[0].Attributes);
        Assert.Empty(scripts[0].Body);
        Assert.Equal("{\"a\":1}", HtmlScripts.Body("schema:music-playlist", html));
        Assert.Equal(["{\"a\":1}"], HtmlScripts.Bodies("application/ld+json", html));
        Assert.Equal("{\"b\":\"</div>\"}", HtmlScripts.Body("data", html));
        Assert.Null(HtmlScripts.Body("missing", html));
    }
}
