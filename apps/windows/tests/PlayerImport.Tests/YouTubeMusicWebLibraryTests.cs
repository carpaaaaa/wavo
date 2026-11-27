// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/YouTubeMusicWebLibraryTests.swift.
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

/// <summary>Un sito finto: a ogni pagina chiesta risponde col JSON scritto qui, e ricorda cosa gli è stato chiesto.</summary>
sealed class FakeBrowse : IYouTubeMusicBrowsing
{
    readonly object gate = new();
    readonly Dictionary<string, string> pages = [];
    readonly List<string> asked = [];

    public List<string> Asked { get { lock (gate) return [.. asked]; } }

    public void OnBrowse(string id, string json) { lock (gate) pages["b:" + id] = json; }
    public void OnContinuation(string token, string json) { lock (gate) pages["c:" + token] = json; }

    public Task<byte[]> BrowseJsonAsync(string? browseId, string? continuation, CancellationToken cancellationToken = default)
    {
        var key = browseId is not null ? "b:" + browseId : "c:" + (continuation ?? "");
        string? json;
        lock (gate)
        {
            asked.Add(key);
            json = pages.GetValueOrDefault(key);
        }
        if (json is null) throw new ImportException(ImportError.NotFound);
        return Task.FromResult(Utf8(json));
    }
}

/// <summary>Pezzi del JSON del sito, scritti come li manda: tessere, righe, seguiti.</summary>
static class SitoFinto
{
    public static string Card(string title, string? browse, string[]? subtitle = null, string? thumb = null)
    {
        var nav = browse is null ? "" : Fill(""","navigationEndpoint":{"browseEndpoint":{"browseId":"@0@"}}""", browse);
        var sub = string.Join(",", (subtitle ?? []).Select(s => Fill("""{"text":"@0@"}""", s)));
        var image = thumb is null ? "" : Fill(""","thumbnailRenderer":{"musicThumbnailRenderer":{"thumbnail":{"thumbnails":[{"url":"https://x/small.jpg"},{"url":"@0@"}]}}}""", thumb);
        return Fill("""{"musicTwoRowItemRenderer":{"title":{"runs":[{"text":"@0@"}]},"subtitle":{"runs":[@1@]}@2@@3@}}""", title, sub, nav, image);
    }

    public static string Row(string title, string? video, (string Name, string? Browse)[] artists, (string Title, string Browse)? album = null,
        string? duration = "3:45", bool grey = false)
    {
        var artistRuns = string.Join(",", artists.Select((artist, index) =>
        {
            var link = artist.Browse is null ? ""
                : Fill(""","navigationEndpoint":{"browseEndpoint":{"browseId":"@0@","browseEndpointContextSupportedConfigs":{"browseEndpointContextMusicConfig":{"pageType":"MUSIC_PAGE_TYPE_ARTIST"}}}}""", artist.Browse);
            var separator = index == 0 ? "" : """{"text":" & "},""";
            return separator + Fill("""{"text":"@0@"@1@}""", artist.Name, link);
        }));
        var albumRuns = album is { } a ? Fill("""[{"text":"@0@","navigationEndpoint":{"browseEndpoint":{"browseId":"@1@"}}}]""", a.Title, a.Browse) : "[]";
        var fixedColumns = duration is null ? "" : Fill(""","fixedColumns":[{"musicResponsiveListItemFixedColumnRenderer":{"text":{"runs":[{"text":"@0@"}]}}}]""", duration);
        var item = video is null ? "" : Fill(""","playlistItemData":{"videoId":"@0@"}""", video);
        var policy = grey ? ",\"musicItemRendererDisplayPolicy\":\"MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT\"" : "";
        return Fill("""
            {"musicResponsiveListItemRenderer":{"flexColumns":[
              {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"@0@"}]}}},
              {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[@1@]}}},
              {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":@2@}}}]@3@@4@@5@}}
            """, title, artistRuns, albumRuns, fixedColumns, item, policy);
    }

    public static string NewContinuation(string token) =>
        Fill("""{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"@0@","request":"CONTINUATION_REQUEST_TYPE_BROWSE"}}}}""", token);

    /// <summary>La Libreria, con la griglia delle playlist e il seguito nuovo in fondo.</summary>
    public static string Library(string[] cards, string? next = null)
    {
        var items = string.Join(",", next is null ? cards : [.. cards, NewContinuation(next)]);
        return Fill("""{"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"gridRenderer":{"items":[@0@]}}]}}}}]}}}""", items);
    }

    /// <summary>Una pagina di playlist nella forma a due colonne, con i consigli sotto e il loro seguito (da non seguire).</summary>
    public static string Playlist(string[] rows, string? header = null, string? next = null)
    {
        var head = header is null ? "{}"
            : Fill("""{"musicResponsiveHeaderRenderer":{"title":{"runs":[{"text":"Liked music"}]},"secondSubtitle":{"runs":[{"text":"@0@"},{"text":" • "},{"text":"60+ ore"}]}}}""", header);
        var items = string.Join(",", next is null ? rows : [.. rows, NewContinuation(next)]);
        var suggestion = Row("Not mine", "zzz", [("Other", "UCo")]);
        return Fill("""
            {"contents":{"twoColumnBrowseResultsRenderer":{
              "tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[@0@]}}}}],
              "secondaryContents":{"sectionListRenderer":{"contents":[
                {"musicPlaylistShelfRenderer":{"playlistId":"X","contents":[@1@]}},
                {"musicShelfRenderer":{"title":{"runs":[{"text":"Suggestions"}]},"contents":[@2@],
                  "continuations":[{"nextContinuationData":{"continuation":"SUGGESTIONS"}}]}}]}}}}}
            """, head, items, suggestion);
    }
}

public class YouTubeMusicWebLibraryTests
{
    [Fact]
    public async Task PanoramicaDallaLibreria()
    {
        var site = new FakeBrowse();
        site.OnBrowse("FEmusic_liked_playlists", SitoFinto.Library([
            SitoFinto.Card("New playlist", null),
            SitoFinto.Card("Liked music", "VLLM", ["Auto playlist"]),
            SitoFinto.Card("Night drive", "VLPLnight", ["Playlist", " • ", "carpa", " • ", "1.204 brani"], "//lh3.googleusercontent.com/n=w544"),
            SitoFinto.Card("Episodes for later", "VLSE"),
        ], "P2"));
        site.OnContinuation("P2",
            Fill("""{"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[@0@]}}]}""", SitoFinto.Card("Gym", "VLPLgym", ["Playlist • 23 songs"])));
        site.OnBrowse("VLLM", SitoFinto.Playlist([SitoFinto.Row("A", "a1", [("X", "UCx")])], header: "2.345 brani"));
        var overview = await new YouTubeMusicWebLibrary(site).OverviewAsync();
        Assert.Equal(["Night drive", "Gym"], overview.Playlists.Select(p => p.Title));
        Assert.Equal(["PLnight", "PLgym"], overview.Playlists.Select(p => p.Id));
        Assert.Equal([1204, 23], overview.Playlists.Select(p => p.ItemCount));
        Assert.Equal("https://lh3.googleusercontent.com/n=w544", overview.Playlists[0].ArtworkUrl?.OriginalString);
        Assert.True(overview.LikesId == "LM" && overview.LikedCount == 2345 && overview.LikesTitle == "Liked music");
    }

    [Fact]
    public async Task PlaylistPaginaDopoPaginaSenzaIConsigli()
    {
        var site = new FakeBrowse();
        site.OnBrowse("VLPLnight", SitoFinto.Playlist([
            SitoFinto.Row("Get Lucky", "v1", [("Daft Punk", "UCdp"), ("Pharrell Williams", "UCpw")], ("Random Access Memories", "MPREb_ram"), "6:09"),
            SitoFinto.Row("Gone", "v2", [("Someone", "UCs")], grey: true),
        ], next: "N1"));
        // il seguito nella forma vecchia, con un altro seguito che non porta da nessuna parte
        var row = SitoFinto.Row("Instant Crush", "v3", [("Daft Punk", "UCdp")], ("Random Access Memories", "MPREb_ram"), "5:37");
        site.OnContinuation("N1", Fill("""
            {"continuationContents":{"musicPlaylistShelfContinuation":{"contents":[@0@],
              "continuations":[{"nextContinuationData":{"continuation":"N2"}}]}}}
            """, row));
        site.OnContinuation("N2", """{"continuationContents":{"musicPlaylistShelfContinuation":{"contents":[]}}}""");
        var summary = new YouTubeLibrary.PlaylistSummary("PLnight", "Night drive", ItemCount: 3);
        var bundle = await new YouTubeMusicWebLibrary(site).PlaylistAsync(summary);
        var items = bundle.Collections[0].Items;
        Assert.Equal(["Get Lucky", "Instant Crush"], items.Select(t => t.Title));
        Assert.Equal(["Daft Punk", "Pharrell Williams"], items[0].ArtistNames!);
        Assert.Equal("Random Access Memories", items[0].Album);
        Assert.True(items[0].DurationMs == 369_000 && items[0].SourceId == "v1" && items[0].SourceService == "youtube");
        Assert.True(bundle.Collections[0].Origin == ImportOrigin.YouTubeWeb && bundle.Collections[0].Kind == CollectionKind.Playlist);
        Assert.Equal(["Night drive: 1 song is no longer available, so it was left out."], bundle.Warnings);
        Assert.DoesNotContain("c:SUGGESTIONS", site.Asked);
    }

    /// <summary>Un canale che non è la pagina di un artista: il titolo «Artista - Titolo» si separa.</summary>
    [Fact]
    public void VideoCaricatoDaUnCanale()
    {
        var row = SitoFinto.Row("Daft Punk - Get Lucky (Official Audio)", "v9", [("DaftPunkVEVO", null)], duration: "4:08");
        var dict = JsonTree.Dict(JsonTree.Parse(row))!;
        var track = YouTubeMusicWebLibrary.Track(JsonTree.Dict(dict.Get("musicResponsiveListItemRenderer"))!);
        Assert.True(track?.Title == "Get Lucky" && track.Artist == "Daft Punk" && track.DurationMs == 248_000);
    }

    [Fact]
    public async Task MiPiaceDiventanoPreferiti()
    {
        var site = new FakeBrowse();
        site.OnBrowse("VLLM", SitoFinto.Playlist([
            SitoFinto.Row("One", "o1", [("A", "UCa")], ("Al", "MPREa")),
            SitoFinto.Row("Two", "o2", [("B", "UCb")], ("Bl", "MPREb")),
        ], header: "2 songs"));
        var overview = new YouTubeLibrary.Overview("LM", 2, [], "Liked music");
        var bundle = await new YouTubeMusicWebLibrary(site).LikesAsync(overview);
        Assert.True(bundle.Collections.First().Kind == CollectionKind.Liked && bundle.Collections.First().Items.Count == 2);
        Assert.Equal("Liked music", bundle.Collections.First().Name);
    }

    [Fact]
    public async Task SenzaAccessoChiedeDiEntrare()
    {
        var site = new FakeBrowse();
        site.OnBrowse("FEmusic_liked_playlists",
            """{"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"musicNotifierShelfRenderer":{"button":{"buttonRenderer":{"navigationEndpoint":{"signInEndpoint":{"hack":true}}}}}}]}}}}]}}}""");
        Assert.Equal(ImportError.Unauthorized, await ThrowsImport(() => new YouTubeMusicWebLibrary(site).OverviewAsync()));
    }

    [Fact]
    public void NumeriInOgniLingua()
    {
        Assert.Equal(1234, YouTubeMusicWebLibrary.FirstNumber("1.234 brani"));
        Assert.Equal(1234, YouTubeMusicWebLibrary.FirstNumber("1,234 songs"));
        Assert.Equal(1234, YouTubeMusicWebLibrary.FirstNumber("1\u202F234 titres"));
        Assert.Equal(23, YouTubeMusicWebLibrary.LastNumber("Playlist • carpa • 23 songs"));
        Assert.Equal(3_723_000, YouTubeMusicWebLibrary.DurationMs("1:02:03"));
        Assert.Null(YouTubeMusicWebLibrary.DurationMs("live"));
    }

    /// <summary>
    /// Le risposte vere del sito (27 nov 2026, senza accesso, una playlist pubblica da 248 brani), accorciate a cinque
    /// righe più il seguito, e tre righe nella pagina dopo.
    /// </summary>
    [Fact]
    public async Task PaginaVeraDelSito()
    {
        var first = Fixture.Text("youtube-web/playlist.json");
        var page = JsonTree.Dict(JsonTree.Parse(first))!;
        Assert.Equal(248, YouTubeMusicWebLibrary.DeclaredCount(page));
        var shelf = YouTubeMusicWebLibrary.Shelf(page);
        var read = YouTubeMusicWebLibrary.Tracks(shelf);
        Assert.Equal(5, read.Items.Count + read.Hidden);
        Assert.True(read.Items.First().Title == "Bohemian Rhapsody (Digital Remaster)" && read.Items.First().Artist == "Queen");
        Assert.True(read.Items.First().DurationMs == 360_000 && read.Items.First().SourceId == "fJ9rUzIMcZQ");
        // il seguito giusto è quello dello scaffale, non quello dei consigli sotto
        var token = YouTubeMusicWebLibrary.Continuation(shelf);
        Assert.StartsWith("4qmFsgKHARIkVkxQTDBHdnNMUWlsME", token);

        var site = new FakeBrowse();
        site.OnBrowse("VLPL0GvsLQil0MmYC96KEs_7dTNsLm1PS6JX", first);
        site.OnContinuation(token ?? "", Fixture.Text("youtube-web/playlist-dopo.json"));
        var summary = new YouTubeLibrary.PlaylistSummary("PL0GvsLQil0MmYC96KEs_7dTNsLm1PS6JX", "Top 500", ItemCount: 248);
        var bundle = await new YouTubeMusicWebLibrary(site).PlaylistAsync(summary);
        var all = bundle.Collections[0].Items;
        Assert.True(all.Count + (bundle.Warnings.Count == 0 ? 0 : 1) >= 7);
        Assert.Equal(2, site.Asked.Count);
        // nessuna riga resta senza artista
        Assert.All(all, t => Assert.NotEmpty(t.Artist));
    }
}
