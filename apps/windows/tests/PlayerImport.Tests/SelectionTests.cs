// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/SelectionTests.swift.
using System.Text.Json;
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class SelectionTests
{
    static ImportBundle Bundle() => new([
        new ImportedCollection("Liked Songs", CollectionKind.Liked, ImportOrigin.SpotifyExport, items: [new ImportedTrack("A", "X")]),
        new ImportedCollection("Road trip", CollectionKind.Playlist, ImportOrigin.SpotifyExport, items: [new ImportedTrack("B", "Y"), new ImportedTrack("C", "Z")],
            declaredCount: 5, artworkUrl: new Uri("https://i.example/cover.jpg")),
        new ImportedCollection("Empty", CollectionKind.Playlist, ImportOrigin.SpotifyExport),
        new ImportedCollection("Saved Albums", CollectionKind.Albums, ImportOrigin.SpotifyExport, albums: [new ImportedAlbum("Discovery", "Daft Punk")]),
        new ImportedCollection("Followed Artists", CollectionKind.Artists, ImportOrigin.SpotifyExport, artists: [new ImportedArtist("Björk"), new ImportedArtist("Low")]),
    ], ["Road trip: 2 entries that are not songs were skipped.", "Saved Albums: 1 item was left out.", "General note."]);

    [Fact]
    public void RigheConConteggiECopertine()
    {
        var rows = Bundle().Rows;
        // la raccolta vuota non si mostra
        Assert.Equal(["Liked Songs", "Road trip", "Saved Albums", "Followed Artists"], rows.Select(r => r.Name));
        Assert.Equal(["0", "1", "3", "4"], rows.Select(r => r.Id));
        Assert.Equal([1, 5, 1, 2], rows.Select(r => r.Count));
        Assert.Equal("https://i.example/cover.jpg", rows[1].ArtworkUrl?.OriginalString);
        Assert.Equal([CollectionKind.Liked, CollectionKind.Playlist, CollectionKind.Albums, CollectionKind.Artists], rows.Select(r => r.Kind));
    }

    [Fact]
    public void SceltaTieneSoloLeRaccolteEISuoiAvvisi()
    {
        var chosen = Bundle().Selecting(new HashSet<string> { "1", "4" });
        Assert.Equal(["Road trip", "Followed Artists"], chosen.Collections.Select(c => c.Name));
        Assert.Equal(["Road trip: 2 entries that are not songs were skipped.", "General note."], chosen.Warnings);
        Assert.Empty(Bundle().Selecting(new HashSet<string>()).Collections);
    }

    [Fact]
    public void CopertinaSoloHttps()
    {
        Assert.Null(ImportArtwork.Checked(new Uri("http://i.example/a.jpg")));
        Assert.Null(ImportArtwork.Checked(new Uri("file:///etc/passwd")));
        var collection = new ImportedCollection("P", CollectionKind.Playlist, ImportOrigin.Json, artworkUrl: new Uri("https://i.example/a.jpg"));
        var decoded = JsonSerializer.Deserialize<ImportedCollection>(JsonSerializer.Serialize(collection, PlayerModels.Json.Options), PlayerModels.Json.Options);
        Assert.Equal(collection.ArtworkUrl, decoded?.ArtworkUrl);
        var bad = JsonSerializer.Deserialize<ImportedCollection>("""{"name":"P","artwork_url":"http://x.example/a.jpg"}""", PlayerModels.Json.Options);
        Assert.Null(bad?.ArtworkUrl);
    }
}

public class YouTubeTitlesTests
{
    static ImportBundle Takeout()
    {
        var ids = new[] { "dQw4w9WgXcQ", "h5EofwRzit0", "u7K72X4eo_s", "zzzzzzzzzzz" };
        var items = ids.Select(id => new ImportedTrack("", "", sourceService: ImportService.YouTube, sourceId: id)).ToList();
        var library = new ImportedTrack("Never Gonna Give You Up", "Rick Astley", sourceService: ImportService.YouTube, sourceId: "dQw4w9WgXcQ");
        return new ImportBundle([
            new ImportedCollection("Library Songs", CollectionKind.Liked, ImportOrigin.YouTubeTakeout, items: [library]),
            new ImportedCollection("Road trip", CollectionKind.Playlist, ImportOrigin.YouTubeTakeout, items: items),
        ]);
    }

    static string Oembed(string id) => $"https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v%3D{id}&format=json";

    [Fact]
    public async Task TitoliDallaLibreriaEDallOEmbed()
    {
        var http = new FakeHttp();
        http.On(Oembed("h5EofwRzit0"), FakeHttp.Reply.Json("""{"title":"Get Lucky","author_name":"Daft Punk - Topic"}"""));
        http.On(Oembed("u7K72X4eo_s"), FakeHttp.Reply.Json("""{"title":"Massive Attack - Teardrop (Official Video)","author_name":"MassiveAttackVEVO"}"""));
        http.On(Oembed("zzzzzzzzzzz"), FakeHttp.Reply.Json("Unauthorized", 401));
        var source = Takeout().Selecting(new HashSet<string> { "1" });
        var titles = new YouTubeTitles(TestIdentity, http.Client, clock: new TestClock().Clock);
        var filled = await titles.FillAsync(source, YouTubeTitles.Library(Takeout()));
        var items = filled.Collections.First().Items;
        Assert.Equal(["Never Gonna Give You Up", "Get Lucky", "Teardrop", ""], items.Select(t => t.Title));
        Assert.Equal(["Rick Astley", "Daft Punk", "Massive Attack", ""], items.Select(t => t.Artist));
        // la sigla resta, per il confronto e per riconoscere il brano dopo
        Assert.All(items, t => Assert.True(t.SourceService == ImportService.YouTube && t.SourceId is not null));
        Assert.Equal(["1 YouTube video is private or was removed, so its title couldn't be found."], filled.Warnings);
        // il brano della libreria non è stato chiesto in rete
        Assert.DoesNotContain(http.Urls, u => u.Contains("dQw4w9WgXcQ"));
        // la lettura di partenza non è cambiata
        Assert.Equal("", source.Collections[0].Items[1].Title);
    }

    [Fact]
    public async Task ConLaChiaveCinquantaPerVolta()
    {
        var http = new FakeHttp();
        var url = "https://www.googleapis.com/youtube/v3/videos?part=snippet,contentDetails&id=h5EofwRzit0,u7K72X4eo_s,zzzzzzzzzzz&maxResults=50&key=KEY";
        http.On(url, FakeHttp.Reply.Json("""
            {"items":[{"id":"h5EofwRzit0","snippet":{"title":"Get Lucky","channelTitle":"Daft Punk - Topic"},"contentDetails":{"duration":"PT6M9S"}},
                      {"id":"u7K72X4eo_s","snippet":{"title":"Teardrop","channelTitle":"Massive Attack - Topic"},"contentDetails":{"duration":"PT5M31S"}}]}
            """));
        var titles = new YouTubeTitles(TestIdentity, http.Client, "KEY", new TestClock().Clock);
        var filled = await titles.FillAsync(Takeout().Selecting(new HashSet<string> { "1" }), YouTubeTitles.Library(Takeout()));
        var items = filled.Collections.First().Items;
        Assert.True(items[1].Title == "Get Lucky" && items[1].DurationMs == 369_000);
        Assert.Single(http.Urls);
    }

    [Fact]
    public async Task ChiaveRifiutataSiDice()
    {
        var http = new FakeHttp();
        var url = "https://www.googleapis.com/youtube/v3/videos?part=snippet,contentDetails&id=h5EofwRzit0,u7K72X4eo_s,zzzzzzzzzzz&maxResults=50&key=BAD";
        http.On(url, FakeHttp.Reply.Json("""{"error":{"message":"API key not valid."}}""", 400));
        var titles = new YouTubeTitles(TestIdentity, http.Client, "BAD", new TestClock().Clock);
        Assert.Equal(new ImportError.Forbidden("API key not valid."),
            await ThrowsImport(() => titles.FillAsync(Takeout().Selecting(new HashSet<string> { "1" }), YouTubeTitles.Library(Takeout()))));
    }

    [Fact]
    public void FormeDelTitolo()
    {
        Assert.Equal("Song", YouTubeTitles.VideoLabelsRemoved("Song (Official Music Video) [HD]"));
        Assert.Equal("Song (Live at Wembley)", YouTubeTitles.VideoLabelsRemoved("Song (Live at Wembley)"));
        Assert.Equal("Bohemian Rhapsody", YouTubeTitles.VideoLabelsRemoved("Bohemian Rhapsody (Official Video Remastered)"));
        Assert.Equal(3_723_000, YouTubeTitles.IsoDurationMs("PT1H2M3S"));
        Assert.Equal("Massive Attack", YouTubeTitles.Track("Teardrop", "Massive Attack - Topic")?.Artist);
    }
}
