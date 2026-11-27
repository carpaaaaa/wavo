// Traduzione di Packages/PlayerWeb/Tests/PlayerWebTests/SearchParserTests.swift.
using PlayerModels;
using PlayerWeb;

namespace PlayerWeb.Tests;

public class SearchParserTests
{
    [Fact]
    public void RigheDiUnaRispostaVera()
    {
        var rows = WebSearchParser.Songs(Fixture.Text("search-songs"));
        Assert.Equal(9, rows.Count);
        var first = rows[0];
        Assert.Equal("BSTsnWoslP4", first.VideoId);
        Assert.Equal("Bohemian Rhapsody", first.Title);
        Assert.Equal([new ArtistRef("Queen", "UCEPMVbUzImPl4p8k4LkGevA")], first.Artists);
        Assert.Equal(new AlbumRef("A Night At The Opera", "MPREb_eEpQf8QskKl"), first.Album);
        Assert.Equal(355_000, first.DurationMs);
        Assert.True(first.IsAudioTrack);
        Assert.False(first.Explicit);
        // la copertina arriva piccola e si chiede più grande
        Assert.Contains("=w544-h544", first.Artwork!.AbsoluteUri);
        Assert.EndsWith("googleusercontent.com", first.Artwork.Host);
    }

    [Fact]
    public void ArtistiInPiùETargaEsplicita()
    {
        var rows = WebSearchParser.Songs(Fixture.Text("search-songs"));
        var explicitRow = rows.Single(r => r.VideoId == "_Xsu44ppnFQ");
        Assert.True(explicitRow.Explicit);
        Assert.Equal(["nimphia", "klyron"], explicitRow.Artists.Select(a => a.Name));
        Assert.Equal(114_000, explicitRow.DurationMs);
        var orchestra = rows.Single(r => r.VideoId == "5eerN0oN_oU");
        Assert.Equal(3, orchestra.Artists.Count);
        Assert.Equal("Symphonic Queen", orchestra.Album?.Title);
        Assert.Equal(379_000, orchestra.DurationMs);
    }

    [Fact]
    public void UnaRigaDiventaUnBrano()
    {
        var track = WebSearchParser.Songs(Fixture.Text("search-songs"))[0].Track;
        Assert.Equal("yt:BSTsnWoslP4", track.Key);
        Assert.Equal("BSTsnWoslP4", track.Refs["youtube"]);
        Assert.Equal("Queen", track.ArtistLine);
        Assert.Equal(355_000, track.DurationMs);
        Assert.Null(track.Explicit);
    }

    [Fact]
    public void RispostaNonFiltrata()
    {
        var data = Fixture.Text("search-plain");
        // il filtro dei brani si legge dai tasti della risposta
        Assert.Equal(WebSearchParser.KnownSongsParams, WebSearchParser.SongsFilterParams(data));
        var rows = WebSearchParser.Songs(data);
        // album e artisti non hanno un video: restano fuori
        Assert.All(rows, r => Assert.True(WebSite.IsVideoId(r.VideoId)));
        var song = rows.Single(r => r.VideoId == "BSTsnWoslP4");
        // «Song • Queen»: la prima parola è il tipo, non un album né un artista
        Assert.Equal(["Queen"], song.Artists.Select(a => a.Name));
        Assert.Null(song.Album);
        Assert.Equal(rows.Count, rows.Select(r => r.VideoId).Distinct().Count());
    }

    [Fact]
    public void Durate()
    {
        Assert.Equal(355_000, WebSearchParser.DurationMs("5:55"));
        Assert.Equal(7_000, WebSearchParser.DurationMs("0:07"));
        Assert.Equal(3_723_000, WebSearchParser.DurationMs("1:02:03"));
        Assert.Equal(720_000, WebSearchParser.DurationMs(" 12:00 "));
        Assert.Null(WebSearchParser.DurationMs("5:75"));
        Assert.Null(WebSearchParser.DurationMs("2.7B plays"));
        Assert.Null(WebSearchParser.DurationMs("1981"));
        Assert.Null(WebSearchParser.DurationMs("5:5:5:5"));
        Assert.Null(WebSearchParser.DurationMs(":30"));
        Assert.Null(WebSearchParser.DurationMs(""));
    }

    [Fact]
    public void RispostaRovinataNonFaDanni()
    {
        Assert.Empty(WebSearchParser.Songs("non è json"));
        Assert.Empty(WebSearchParser.Songs("{}"));
        Assert.Empty(WebSearchParser.Songs("""{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":7}}]}}}"""));
        Assert.Null(WebSearchParser.SongsFilterParams("[]"));
        // una riga senza video o senza titolo si salta, le altre restano
        const string odd = """{"contents":{"sectionListRenderer":{"contents":[{"musicShelfRenderer":{"contents":[{"musicResponsiveListItemRenderer":{"flexColumns":[]}},{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"abcdefghijk"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Titolo"}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Uno & Due"},{"text":" • "},{"text":"Un album"},{"text":" • "},{"text":"3:05"}]}}}]}}]}}]}}}""";
        var rows = WebSearchParser.Songs(odd);
        Assert.Single(rows);
        Assert.Equal(["Uno", "Due"], rows[0].Artists.Select(a => a.Name));
        Assert.Equal("Un album", rows[0].Album?.Title);
        Assert.Equal(185_000, rows[0].DurationMs);
    }

    [Fact]
    public void IndirizziDelSito()
    {
        Assert.Equal("BSTsnWoslP4", WebSite.VideoId(new Uri("https://music.youtube.com/watch?v=BSTsnWoslP4")));
        Assert.Equal("BSTsnWoslP4", WebSite.VideoId(new Uri("https://www.youtube.com/watch?v=BSTsnWoslP4&list=x")));
        Assert.Equal("BSTsnWoslP4", WebSite.VideoId(new Uri("https://youtu.be/BSTsnWoslP4")));
        Assert.Null(WebSite.VideoId(new Uri("https://example.com/watch?v=BSTsnWoslP4")));
        Assert.Null(WebSite.VideoId(new Uri("https://music.youtube.com/watch?v=troppo-corto")));
        Assert.True(WebSite.IsVideoId("BSTsnWoslP4"));
        Assert.False(WebSite.IsVideoId("BSTsnWoslP4'"));
        Assert.False(WebSite.IsVideoId("\"><script>x"));
        var playable = YouTubeMusicSource.MakePlayable("BSTsnWoslP4", 355_000);
        var item = WebItem.From("isrc:GBUM71029604", playable, "a");
        Assert.Equal("BSTsnWoslP4", item?.VideoId);
        Assert.Equal(355, item?.DurationHint);
        Assert.Null(WebItem.From("x", new Playable { Url = new Uri("https://example.com/a.mp3"), SourceId = "local" }));
    }
}
