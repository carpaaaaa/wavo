// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/SpotifyWebLibraryTests.swift.
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

/// <summary>Il lettore web finto: per ogni operazione e scostamento risponde col JSON scritto qui, e ricorda le richieste.</summary>
sealed class FakePathfinder : ISpotifyWebQuerying
{
    readonly object gate = new();
    readonly Dictionary<string, string> answers = [];
    readonly List<(string Operation, Dictionary<string, object?> Patch, string? Teach)> asked = [];

    public List<(string Operation, Dictionary<string, object?> Patch, string? Teach)> Asked { get { lock (gate) return [.. asked]; } }

    /// <summary><paramref name="key"/>: l'operazione, più <c>@&lt;offset&gt;</c> per una pagina precisa, più <c>#&lt;uri&gt;</c> per una playlist precisa.</summary>
    public void On(string key, string json) { lock (gate) answers[key] = json; }

    public Task<byte[]> QueryAsync(string operation, string patch, string? teach, CancellationToken cancellationToken = default)
    {
        var values = JsonTree.Dict(JsonTree.Parse(patch)) ?? [];
        var offset = JsonTree.Int(values.Get("offset"));
        var uri = values.Get("uri") as string;
        var keys = new[] { uri is null ? null : $"{operation}#{uri}", offset is null ? null : $"{operation}@{offset}", operation }.OfType<string>();
        string? answer;
        lock (gate)
        {
            asked.Add((operation, values, teach));
            answer = keys.Select(k => answers.GetValueOrDefault(k)).FirstOrDefault(a => a is not null);
        }
        if (answer is null) throw new ImportException(ImportError.NotFound);
        return Task.FromResult(Utf8(answer));
    }
}

static class LibreriaFinta
{
    public static string Playlist(string id, string name, string owner = "carpa") =>
        Fill("""{"item":{"__typename":"PlaylistResponseWrapper","data":{"__typename":"Playlist","name":"@0@","uri":"spotify:playlist:@1@","ownerV2":{"data":{"__typename":"User","name":"@2@"}},"images":{"items":[{"sources":[{"url":"https://i.scdn.co/image/small","width":60},{"url":"https://i.scdn.co/image/big","width":640}]}]}}}}""", name, id, owner);

    public const string Liked = """{"item":{"__typename":"PseudoPlaylistResponseWrapper","data":{"__typename":"PseudoPlaylist","name":"Liked Songs","count":812,"uri":"spotify:user:carpa:collection"}}}""";
    public const string Album = """{"item":{"__typename":"AlbumResponseWrapper","data":{"__typename":"Album","name":"Random Access Memories","uri":"spotify:album:4m2880jivSbbyEGAKfITCa","artists":{"items":[{"profile":{"name":"Daft Punk"}}]}}}}""";
    public const string Artist = """{"item":{"__typename":"ArtistResponseWrapper","data":{"__typename":"Artist","uri":"spotify:artist:4tZwfgrHOc3mvqYlEYSvVi","profile":{"name":"Daft Punk"}}}}""";

    public static string Page(string[] items, int total) =>
        Fill("""{"data":{"me":{"libraryV3":{"__typename":"LibraryPage","items":[@0@],"pagingInfo":{"limit":50},"totalCount":@1@}}}}""", string.Join(",", items), total);

    public static string Count(int total) =>
        Fill("""{"data":{"playlistV2":{"__typename":"Playlist","content":{"__typename":"PlaylistItemsPage","items":[],"totalCount":@0@}}}}""", total);
}

public class SpotifyWebLibraryTests
{
    [Fact]
    public async Task PanoramicaDallaLibreriaConIConteggi()
    {
        var player = new FakePathfinder();
        player.On("libraryV3@0", LibreriaFinta.Page([LibreriaFinta.Liked, LibreriaFinta.Playlist("night", "Night drive"), LibreriaFinta.Album], 53));
        player.On("libraryV3@50", LibreriaFinta.Page([LibreriaFinta.Playlist("daily", "Daily Mix 1", owner: "Spotify"), LibreriaFinta.Artist], 53));
        player.On("fetchPlaylist#spotify:playlist:night", LibreriaFinta.Count(42));
        player.On("fetchPlaylist#spotify:playlist:daily", LibreriaFinta.Count(50));
        var overview = await new SpotifyWebLibrary(player).OverviewAsync();
        Assert.True(overview.LikedCount == 812 && overview.AlbumCount == 1 && overview.ArtistCount == 1);
        Assert.Equal(["Night drive", "Daily Mix 1"], overview.Playlists.Select(p => p.Name));
        Assert.Equal([42, 50], overview.Playlists.Select(p => p.TrackCount));
        Assert.Equal("https://i.scdn.co/image/big", overview.Playlists[0].ArtworkUrl?.OriginalString);
        // anche le playlist di altri si possono scegliere
        Assert.True(overview.ReadsEveryPlaylist && overview.CanReadTracks(overview.Playlists[1]));
        // la Libreria si chiede piatta (cartelle aperte), e chi insegna è la pagina giusta
        var library = player.Asked.Where(a => a.Operation == "libraryV3").ToList();
        Assert.Equal(2, library.Count);
        Assert.All(library, a => Assert.True(JsonTree.Bool(a.Patch.Get("flatten")) == true && a.Teach == "/"));
        Assert.Contains(player.Asked, a => a.Operation == "fetchPlaylist" && a.Teach == "/playlist/night" && JsonTree.Int(a.Patch.Get("limit")) == 1);
    }

    [Fact]
    public async Task BraniDiUnaPlaylistVera()
    {
        var player = new FakePathfinder();
        // la risposta vera del lettore (accorciata a due brani, più un episodio aggiunto)
        player.On("fetchPlaylist", Fixture.Text("spotify_web_fetchPlaylist.json"));
        var summary = new SpotifyWebApi.PlaylistSummary("37i9dQZF1DXcBWIGoYBM5M", "Today's Top Hits", TrackCount: 3);
        var bundle = await new SpotifyWebLibrary(player).PlaylistAsync(summary);
        var items = bundle.Collections[0].Items;
        Assert.Equal(2, items.Count);
        Assert.True(items[0].Title == "Babydoll" && items[0].Artist == "Jamie Miller" && items[0].Album == "Babydoll");
        Assert.True(items[0].DurationMs == 178_822 && items[0].SourceService == "spotify" && items[0].SourceId == "1o9mAOmNm3wT2NdyGV1Ard");
        Assert.Contains("1 entries that are not songs", bundle.Warnings.First());
        // tre voci in tutto: basta una pagina
        Assert.Single(player.Asked);
        Assert.Equal("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M", player.Asked[0].Patch.Get("uri"));
    }

    [Fact]
    public async Task PiaciutiAPagine()
    {
        var player = new FakePathfinder();
        static string Track(string name) =>
            Fill("""{"__typename":"UserLibraryTrackResponse","track":{"__typename":"TrackResponseWrapper","data":{"__typename":"Track","name":"@0@","uri":"spotify:track:@1@","artists":{"items":[{"profile":{"name":"A"}}]},"albumOfTrack":{"name":"Al"},"trackDuration":{"totalMilliseconds":200000}}}}""", name, name);
        player.On("fetchLibraryTracks@0",
            Fill("""{"data":{"me":{"library":{"tracks":{"items":[@0@],"totalCount":51}}}}}""", string.Join(",", Enumerable.Range(0, 50).Select(i => Track($"t{i}")))));
        player.On("fetchLibraryTracks@50", Fill("""{"data":{"me":{"library":{"tracks":{"items":[@0@],"totalCount":51}}}}}""", Track("last")));
        var bundle = await new SpotifyWebLibrary(player).LikedSongsAsync();
        Assert.True(bundle.Collections.First().Kind == CollectionKind.Liked && bundle.Collections.First().Items.Count == 51);
        Assert.All(player.Asked, a => Assert.Equal("/collection/tracks", a.Teach));
    }

    /// <summary>Una pagina vuota a metà (un intoppo del lettore) non deve chiudere la lettura: la playlist arrivava monca.</summary>
    [Fact]
    public async Task UnaPaginaVuotaAMetaNonTroncaLaPlaylist()
    {
        var player = new FakePathfinder();
        static string Track(string name) =>
            Fill("""{"__typename":"UserLibraryTrackResponse","track":{"__typename":"TrackResponseWrapper","data":{"__typename":"Track","name":"@0@","uri":"spotify:track:@1@","artists":{"items":[{"profile":{"name":"A"}}]},"albumOfTrack":{"name":"Al"},"trackDuration":{"totalMilliseconds":200000}}}}""", name, name);
        static string Page(IEnumerable<string> names) =>
            Fill("""{"data":{"me":{"library":{"tracks":{"items":[@0@],"totalCount":120}}}}}""", string.Join(",", names.Select(Track)));
        player.On("fetchLibraryTracks@0", Page(Enumerable.Range(0, 50).Select(i => $"a{i}")));
        player.On("fetchLibraryTracks@50", Page([]));
        player.On("fetchLibraryTracks@100", Page(Enumerable.Range(0, 20).Select(i => $"c{i}")));
        var bundle = await new SpotifyWebLibrary(player).LikedSongsAsync();
        // la pagina di mezzo resta vuota anche la seconda volta: si perdono solo quei cinquanta, non gli ultimi venti
        Assert.Equal(70, bundle.Collections.First().Items.Count);
        Assert.Equal(2, player.Asked.Count(a => JsonTree.Int(a.Patch.Get("offset")) == 50));
    }

    [Fact]
    public async Task AlbumEArtistiDallaLibreria()
    {
        var player = new FakePathfinder();
        player.On("libraryV3", LibreriaFinta.Page([LibreriaFinta.Album, LibreriaFinta.Artist], 2));
        var library = new SpotifyWebLibrary(player);
        var albums = await library.SavedAlbumsAsync();
        var artists = await library.FollowedArtistsAsync();
        Assert.Equal("Random Access Memories", albums.Collections.First().Albums.First().Title);
        Assert.Equal("Daft Punk", albums.Collections.First().Albums.First().Artist);
        Assert.Equal("Daft Punk", artists.Collections.First().Artists.First().Name);
        // la Libreria si legge una volta sola
        Assert.Single(player.Asked, a => a.Operation == "libraryV3");
    }
}
