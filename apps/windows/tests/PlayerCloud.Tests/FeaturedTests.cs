// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/FeaturedTests.swift.
// I brani in evidenza: rotta senza token, la risposta del server com'è, i brani che non sono del server scartati.
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class FeaturedTests
{
    [Fact]
    public async Task RottaSenzaTokenEBraniComeLiMandaIlServer()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/featured", json: """
        {"tracks":[
          {"key":"wv:abcdefghij234567","title":"Caricato","artists":[{"name":"Uno"},{"name":"Due"}],"duration_ms":141014,
           "explicit":true,"refs":{"wavo":"abcdefghij234567"},"artwork":"https://media.example.org/cccccccccccccccccccccccccccccccc"},
          {"key":"isrc:ITABC2600001","title":"Non del server","artists":[{"name":"Altro"}]},
          {"key":"wv:bbbbbbbbbbbbbbbb","title":"","artists":[]}
        ]}
        """);
        var tracks = await MakeClient(http, TestToken).FeaturedTracksAsync();
        var request = Assert.IsType<RecordedRequest>(http.Last);
        Assert.Equal("GET", request.Method);
        Assert.Equal("/v1/featured", request.Path);
        Assert.Null(request.Header("Authorization"));
        Assert.Equal(["wv:abcdefghij234567"], tracks.Select(t => t.Key));
        var primo = tracks[0];
        Assert.Equal("Uno, Due", primo.ArtistLine);
        Assert.Equal(141_014, primo.DurationMs);
        Assert.True(primo.Explicit);
        Assert.Equal("media.example.org", primo.Artwork?.Host);
        Assert.Equal("abcdefghij234567", primo.Refs.GetValueOrDefault("wavo"));
    }

    [Fact]
    public async Task ListaVuota()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/featured", json: """{"tracks":[]}""");
        Assert.Empty(await MakeClient(http).FeaturedTracksAsync());
    }

    [Fact]
    public async Task UnBranoScrittoMaleNonNascondeGliAltri()
    {
        // una copertina che non è un indirizzo: il brano si legge lo stesso (TolerantTrack), senza tracks si ha una lista vuota
        var http = new FakeTransport();
        http.On("GET", "/v1/featured", json: """
        {"tracks":[{"key":"wv:abcdefghij234567","title":"Caricato","artists":[{"name":"Uno"}],"artwork":""},
                   {"key":"wv:cccccccccccccccc","title":"Secondo","artists":[{"name":"Due"}],"duration_ms":"lungo"}]}
        """);
        var tracks = await MakeClient(http).FeaturedTracksAsync();
        Assert.Equal(["wv:abcdefghij234567", "wv:cccccccccccccccc"], tracks.Select(t => t.Key));
        Assert.Null(tracks[0].Artwork);
        Assert.Null(tracks[1].DurationMs);

        http.On("GET", "/v1/featured", json: """{"tracks":null}""");
        Assert.Empty(await MakeClient(http).FeaturedTracksAsync());
    }
}
