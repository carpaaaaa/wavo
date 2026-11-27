// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/DeezerTests.swift.
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class DeezerTests
{
    const string Base = "https://api.deezer.com";

    [Fact]
    public async Task PlaylistConPagine()
    {
        var http = new FakeHttp();
        // la scheda dichiara cinque brani ma ne porta due: gli altri arrivano a pagine, seguendo «next»
        http.OnFixture($"{Base}/playlist/908622995", "deezer/playlist.json");
        http.OnFixture($"{Base}/playlist/908622995/tracks?index=0&limit=2", "deezer/tracks-page1.json");
        http.OnFixture($"{Base}/playlist/908622995/tracks?limit=2&index=2", "deezer/tracks-page2.json");
        http.OnFixture($"{Base}/playlist/908622995/tracks?limit=2&index=4", "deezer/tracks-page3.json");
        var reader = new DeezerReader(http.Client, TestIdentity, new TestClock().Clock, pageSize: 2);

        var playlist = await reader.PlaylistAsync("908622995");
        Assert.True(playlist.Name == "En mode 60" && playlist.Kind == CollectionKind.Playlist && playlist.Origin == ImportOrigin.DeezerApi);
        Assert.Equal("Les meilleurs hits des années 60 sont dans cette playlist.", playlist.Description);
        Assert.True(playlist.DeclaredCount == 5 && playlist.Completeness == ImportCompleteness.Complete);
        Assert.Equal("https://www.deezer.com/playlist/908622995", playlist.SourceUrl?.OriginalString);
        Assert.Equal(["Hey Jude (Remastered 2015)", "(I Can't Get No) Satisfaction", "Respect", "Good Vibrations", "Space Oddity"],
            playlist.Items.Select(t => t.Title));

        var first = playlist.Items[0];
        Assert.True(first.Artist == "The Beatles" && first.Album == "1 (Remastered 2015)" && first.DurationMs == 429_000);
        Assert.True(first.Isrc == "GBUM71505902" && first.SourceService == "deezer" && first.SourceId == "116348632");
        Assert.Equal("https://www.deezer.com/track/116348632", first.SourceUrl?.OriginalString);
        Assert.Equal(ImportDates.FromUnix(1_703_151_038L), first.AddedAt);
        // un brano senza codice ISRC tiene l'identificativo, così lo si può chiedere dopo
        Assert.True(playlist.Items[3].Isrc is null && playlist.Items[3].SourceId == "540954");

        Assert.Equal([$"{Base}/playlist/908622995", $"{Base}/playlist/908622995/tracks?index=0&limit=2",
            $"{Base}/playlist/908622995/tracks?limit=2&index=2", $"{Base}/playlist/908622995/tracks?limit=2&index=4"], http.Urls);
        Assert.All(http.Requests, r => Assert.Equal(TestIdentity.UserAgent, r.Header("User-Agent")));
    }

    [Fact]
    public async Task PlaylistInteraInUnaRisposta()
    {
        var http = new FakeHttp();
        http.OnFixture($"{Base}/playlist/908622995", "deezer/playlist-whole.json");
        var playlist = await new DeezerReader(http.Client, TestIdentity, new TestClock().Clock).PlaylistAsync("908622995");
        // tutti i brani sono già nella scheda: una richiesta sola
        Assert.Equal(5, playlist.Items.Count);
        Assert.Single(http.Urls);
    }

    [Fact]
    public async Task PlaylistTroncataÈParziale()
    {
        var http = new FakeHttp();
        http.OnFixture($"{Base}/playlist/908622995", "deezer/playlist.json");
        http.OnFixture($"{Base}/playlist/908622995/tracks?index=0&limit=100", "deezer/tracks-page3.json");
        var bundle = await new LinkImporter(TestIdentity, http.Client, new TestClock().Clock).ReadAsync("https://www.deezer.com/fr/playlist/908622995");
        Assert.True(bundle.Collections[0].Completeness == ImportCompleteness.Partial && bundle.Collections[0].Items.Count == 1);
        Assert.Equal(["En mode 60: only 1 of 5 tracks could be read."], bundle.Warnings);
    }

    [Fact]
    public async Task ErroreScrittoDentroUnaRisposta200()
    {
        var http = new FakeHttp();
        http.OnFixture($"{Base}/playlist/1", "deezer/error-not-found.json");
        http.OnFixture($"{Base}/playlist/2", "deezer/error-private.json");
        http.On($"{Base}/playlist/3", FakeHttp.Reply.Json("{\"error\":{\"type\":\"ParameterException\",\"message\":\"Wrong parameter\",\"code\":500}}"));
        http.On($"{Base}/playlist/4", FakeHttp.Reply.Json("<html>maintenance</html>"));
        http.On($"{Base}/playlist/5", FakeHttp.Reply.Json("", 503));
        var reader = new DeezerReader(http.Client, TestIdentity, new TestClock().Clock);
        Assert.Equal(ImportError.NotFound, await ThrowsImport(() => reader.PlaylistAsync("1")));
        // privata: si dice, e non si cerca un altro modo
        Assert.Equal(ImportError.NotPublic, await ThrowsImport(() => reader.PlaylistAsync("2")));
        Assert.Equal(new ImportError.ServiceError("Deezer", 500, "Wrong parameter"), await ThrowsImport(() => reader.PlaylistAsync("3")));
        Assert.Equal(new ImportError.ShapeChanged("the answer is not a JSON object"), await ThrowsImport(() => reader.PlaylistAsync("4")));
        Assert.Equal(new ImportError.Http(503, $"{Base}/playlist/5"), await ThrowsImport(() => reader.PlaylistAsync("5")));
        Assert.Equal(new ImportError.InvalidId("12/../3"), await ThrowsImport(() => reader.PlaylistAsync("12/../3")));
    }

    [Fact]
    public async Task QuotaFinitaSiAspettaESiRiprovaUnaVolta()
    {
        var http = new FakeHttp();
        var clock = new TestClock();
        var quota = new FakeHttp.Reply(Body: Fixture.Data("deezer/error-quota.json"));
        http.On($"{Base}/playlist/908622995", quota, new FakeHttp.Reply(Body: Fixture.Data("deezer/playlist-whole.json")));
        var reader = new DeezerReader(http.Client, TestIdentity, clock.Clock);
        var playlist = await reader.PlaylistAsync("908622995");
        Assert.Equal(5, playlist.Items.Count);
        Assert.True(clock.Sleeps.Contains(5) && http.Urls.Count == 2);

        // se la quota resta finita anche dopo l'attesa, ci si ferma
        var stuck = new FakeHttp();
        stuck.On($"{Base}/playlist/908622995", quota);
        var waiting = new TestClock();
        Assert.Equal(new ImportError.RateLimited(5),
            await ThrowsImport(() => new DeezerReader(stuck.Client, TestIdentity, waiting.Clock).PlaylistAsync("908622995")));
        Assert.True(stuck.Urls.Count == 2 && waiting.Sleeps.Count(s => s == 5) == 1);
    }

    [Fact]
    public async Task NonPiùDiOttoRichiesteAlSecondo()
    {
        var http = new FakeHttp();
        var clock = new TestClock();
        http.OnFixture($"{Base}/track/3135556", "deezer/track.json");
        var reader = new DeezerReader(http.Client, TestIdentity, clock.Clock);
        var start = clock.Now;
        for (var i = 0; i < 17; i++) await reader.TrackAsync("3135556");
        // diciassette richieste: sedici intervalli da un ottavo di secondo
        Assert.True(Math.Abs(clock.Now - start - 2.0) < 0.0001);
        Assert.All(clock.Sleeps, s => Assert.True(s <= 0.125 + 0.0001));

        // anche partendo tutte insieme restano distanziate
        var burst = new TestClock();
        var parallel = new DeezerReader(http.Client, TestIdentity, burst.Clock);
        var begin = burst.Now;
        await Task.WhenAll(Enumerable.Range(0, 9).Select(_ => Task.Run(() => parallel.TrackAsync("3135556"))));
        Assert.True(burst.Now - begin >= 1.0 - 0.0001);
    }

    [Fact]
    public async Task AlbumArtistaEBrano()
    {
        var http = new FakeHttp();
        http.OnFixture($"{Base}/album/302127", "deezer/album.json");
        http.OnFixture($"{Base}/artist/27", "deezer/artist.json");
        http.OnFixture($"{Base}/track/3135556", "deezer/track.json");
        var reader = new DeezerReader(http.Client, TestIdentity, new TestClock().Clock);

        var album = await reader.AlbumAsync("302127");
        Assert.True(album.Kind == CollectionKind.Albums && album.Name == "Discovery" && album.Count == 1);
        Assert.Equal([new ImportedAlbum("Discovery", "Daft Punk", 3, "2001-03-07", "724384960650", SourceService: "deezer", SourceId: "302127",
            SourceUrl: new Uri("https://www.deezer.com/album/302127"))], album.Albums);
        Assert.Equal(["One More Time", "Aerodynamic", "Harder, Better, Faster, Stronger"], album.Items.Select(t => t.Title));
        // i brani di un album non portano il codice ISRC: resta l'identificativo
        Assert.All(album.Items, t => Assert.True(t.Album == "Discovery" && t.Isrc is null && t.SourceId is not null));

        var artist = await reader.ArtistAsync("27");
        Assert.True(artist.Kind == CollectionKind.Artists && artist.Artists.Select(a => a.Name).SequenceEqual(["Daft Punk"]) && artist.Artists[0].SourceId == "27");

        var track = await reader.TrackAsync("3135556");
        Assert.True(track.Title == "Harder, Better, Faster, Stronger" && track.Isrc == "GBDUW0000059" && track.DurationMs == 226_000);
    }

    [Fact]
    public async Task ProfiloPubblico()
    {
        var http = new FakeHttp();
        http.OnFixture($"{Base}/user/1687950/playlists?index=0&limit=100", "deezer/user-playlists.json");
        http.OnFixture($"{Base}/playlist/908622995", "deezer/playlist-whole.json");
        http.OnFixture($"{Base}/playlist/1111111111", "deezer/playlist-loved-empty.json");
        http.OnFixture($"{Base}/playlist/2222222222", "deezer/error-private.json");
        var importer = new LinkImporter(TestIdentity, http.Client, new TestClock().Clock);

        var bundle = await importer.ReadAsync("https://www.deezer.com/it/profile/1687950");
        Assert.Equal(["En mode 60", "Loved Tracks"], bundle.Collections.Select(c => c.Name));
        Assert.Equal([CollectionKind.Playlist, CollectionKind.Liked], bundle.Collections.Select(c => c.Kind));
        // la playlist privata non ferma le altre: diventa un avviso
        Assert.Single(bundle.Warnings);
        Assert.StartsWith("Hidden: could not be read", bundle.Warnings[0]);
    }

    [Fact]
    public async Task LinkDiUnBranoEDiUnAlbum()
    {
        var http = new FakeHttp();
        http.OnFixture($"{Base}/track/3135556", "deezer/track.json");
        http.OnFixture($"{Base}/album/302127", "deezer/album.json");
        var importer = new LinkImporter(TestIdentity, http.Client, new TestClock().Clock);
        var single = await importer.ReadAsync("https://www.deezer.com/track/3135556");
        Assert.True(single.Collections[0].Items.Count == 1 && single.Collections[0].Name == "Harder, Better, Faster, Stronger");
        var album = await importer.ReadAsync("deezer.com/us/album/302127");
        Assert.True(album.Collections[0].Kind == CollectionKind.Albums && album.Warnings.Count == 0);
    }

    [Fact]
    public void CopertinaDellaPlaylist()
    {
        var url = DeezerReader.Artwork(new Dictionary<string, object?> { ["picture"] = "https://cdn.example/p.jpg", ["picture_xl"] = "https://cdn.example/xl.jpg" },
            "picture");
        Assert.Equal("https://cdn.example/xl.jpg", url?.OriginalString);
        Assert.Null(DeezerReader.Artwork(new Dictionary<string, object?> { ["cover_big"] = "http://cdn.example/b.jpg" }, "cover"));
    }
}
