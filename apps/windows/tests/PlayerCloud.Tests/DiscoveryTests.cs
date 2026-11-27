// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/DiscoveryTests.swift.
// La scoperta delle playlist pubbliche: ricerca e più seguite. Rotte, parametri, la risposta vera del server (presa da
// un server locale) e la figura del primo brano.
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class DiscoveryTests
{
    readonly FakeTransport http = new();

    RecordedRequest Last() => Assert.IsType<RecordedRequest>(http.Last);

    static string PlaylistPage(string[] names, string? next)
    {
        var items = string.Join(",", names.Select(name =>
            $$"""{"id":"{{name}}","name":"{{name}}","description":"","visibility":"public","collaborative":false,"accent":null,"cover":null,"owner":{"id":"u","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"item_count":1,"followers":0,"role":"viewer","pinned":false,"created_at":1,"updated_at":2}"""));
        return $$"""{"items":[{{items}}],"next_cursor":{{(next is null ? "null" : $"\"{next}\"")}}}""";
    }

    [Fact]
    public async Task RicercaRottaEParametri()
    {
        http.On("GET", "/v1/playlists/search", fixture: "playlists_search");
        var client = MakeClient(http, TestToken);
        var page = await client.SearchPlaylistsAsync("late é+night");
        Assert.Single(page.Items);
        var request = Last();
        Assert.Equal("GET", request.Method);
        Assert.Equal("/v1/playlists/search", request.Path);
        // Spazi, accenti e «+» codificati: il server legge i parametri come un modulo.
        Assert.Equal("q=late%20%C3%A9%2Bnight", request.Query);
        Assert.Equal($"Bearer {TestToken}", request.Header("Authorization"));

        http.On("GET", "/v1/playlists/search", fixture: "playlists_search");
        await client.SearchPlaylistsAsync("night", "abc_-", 30);
        Assert.Equal(new Dictionary<string, string> { ["q"] = "night", ["cursor"] = "abc_-", ["limit"] = "30" }, FakeTransport.QueryOf(Last()));
    }

    [Fact]
    public async Task PiuSeguiteRottaEParametri()
    {
        http.On("GET", "/v1/playlists/popular", json: """{"items":[],"next_cursor":null}""");
        http.On("GET", "/v1/playlists/popular", json: """{"items":[],"next_cursor":null}""");
        var client = MakeClient(http, TestToken);
        var empty = await client.PopularPlaylistsAsync();
        Assert.True(empty.Items.Count == 0 && empty.NextCursor is null);
        Assert.Null(Last().Query);
        await client.PopularPlaylistsAsync("c1", 12);
        Assert.Equal(new Dictionary<string, string> { ["cursor"] = "c1", ["limit"] = "12" }, FakeTransport.QueryOf(Last()));
    }

    [Fact]
    public async Task SenzaSessioneNonParte()
    {
        var client = MakeClient(http);
        Assert.Equal(ApiError.NotSignedIn, await Assert.ThrowsAsync<ApiError>(() => client.SearchPlaylistsAsync("night")));
        Assert.Equal(ApiError.NotSignedIn, await Assert.ThrowsAsync<ApiError>(() => client.PopularPlaylistsAsync()));
        Assert.Empty(http.Requests);
    }

    [Fact]
    public void LaRispostaVeraDelServer()
    {
        var page = DecodeFixture<Page<Playlist>>("playlists_search");
        var list = Assert.IsType<Playlist>(page.Items.FirstOrDefault());
        Assert.Equal("Late night drives", list.Name);
        Assert.Equal("For the empty road home.", list.Description);
        Assert.Equal(PlaylistVisibility.Public, list.Visibility);
        Assert.Equal("ada", list.Owner.Handle);
        Assert.Equal("Ada", list.Owner.DisplayName);
        Assert.Equal(1, list.Followers);
        Assert.Equal(2, list.ItemCount);
        Assert.Equal(PlaylistRole.Follower, list.Role);
        Assert.Null(list.Cover);
        Assert.Equal(new Uri("https://cdn.example.com/a.jpg"), list.Artwork);
        Assert.False(list.CanEditItems);
        Assert.False(string.IsNullOrEmpty(page.NextCursor));
    }

    [Fact]
    public void FiguraAssenteOScrittaMaleNonRompeLElenco()
    {
        // Gli altri elenchi non hanno artwork; un indirizzo scritto male o di un altro tipo vale nessuna figura.
        var without = DecodeFixture<Page<Playlist>>("user_playlists");
        Assert.Null(without.Items.FirstOrDefault()?.Artwork);
        foreach (var value in new[] { "\"\"", "null", "42", """{"url":"x"}""" })
        {
            var json = PlaylistPage(["a"], null).Replace("\"role\":", $"\"artwork\":{value},\"role\":");
            Assert.Contains("artwork", json);
            var page = Decode<Page<Playlist>>(json);
            Assert.Null(page.Items.FirstOrDefault()?.Artwork);
        }
    }

    [Fact]
    public async Task TutteLePagineDellaRicerca()
    {
        http.On("GET", "/v1/playlists/search", json: PlaylistPage(["a", "b"], "c1"));
        http.On("GET", "/v1/playlists/search", json: PlaylistPage(["c"], null));
        var client = MakeClient(http, TestToken);
        var all = await Pagination.CollectAsync(cursor => client.SearchPlaylistsAsync("ab", cursor, 2));
        Assert.Equal(["a", "b", "c"], all.Select(p => p.Id));
        Assert.Equal([null, "c1"], http.Requests.Select(r => FakeTransport.QueryOf(r).GetValueOrDefault("cursor")));
        Assert.All(http.Requests, r => Assert.Equal("ab", FakeTransport.QueryOf(r)["q"]));
    }
}
