// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/HostedSourceTests.swift.
using PlayerModels;

namespace PlayerCore.Tests;

/// <summary>Una sorgente che dice di avere tutto, per vedere che non la si disturba per i brani caricati sul server.</summary>
file sealed class Greedy : PlaybackSource
{
    public override string Id => "avida";
    public override string DisplayName => "Avida";
    public Counter Asked { get; } = new();

    public override Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        Asked.Hit();
        return Task.FromResult<Playable?>(new Playable { Url = new Uri("https://avida.example.org/altro.mp3"), SourceId = Id });
    }
}

public class HostedSourceTests
{
    static readonly Uri server = new("https://server.example.org");
    static readonly Track hosted = new()
    {
        Key = "wv:abcdefghij234567", Title = "Caricato", Artists = [new ArtistRef("Qualcuno")], DurationMs = 141_000,
    };

    static HostedSource Source(Uri? at = null) => new(at ?? server, "App");

    [Fact]
    public async Task TheAudioAddressComesFromTheIdAndTheAppServer()
    {
        var playable = await Source().ResolveAsync(hosted);
        Assert.NotNull(playable);
        Assert.Equal("https://server.example.org/v1/tracks/abcdefghij234567/audio", playable.Url.AbsoluteUri);
        Assert.Equal("wavo", playable.SourceId);
        Assert.Equal(141_000, playable.DurationMs);
        Assert.False(playable.IsPreview);
        // il tipo dell'audio lo dice il server nella risposta
        Assert.Null(playable.Mime);
        Assert.Equal("App", Source().DisplayName);
    }

    [Theory]
    [InlineData("http://127.0.0.1:8787/", "http://127.0.0.1:8787/v1/tracks/abcdefghij234567/audio")]
    [InlineData("http://127.0.0.1:8787", "http://127.0.0.1:8787/v1/tracks/abcdefghij234567/audio")]
    [InlineData("https://example.org/api", "https://example.org/api/v1/tracks/abcdefghij234567/audio")]
    [InlineData("https://example.org/api/", "https://example.org/api/v1/tracks/abcdefghij234567/audio")]
    public async Task AServerWithAPathKeepsIt(string at, string expected)
    {
        var playable = await Source(new Uri(at)).ResolveAsync(hosted);
        Assert.Equal(expected, playable?.Url.AbsoluteUri);
    }

    [Fact]
    public async Task OnlyWellFormedIdsAreAccepted()
    {
        var source = Source();
        foreach (var key in new[] { "wv:short", "wv:ABCDEFGHIJ234567", "wv:abcdefghij23456/", "wv:abcdefghij2345678", "wv:../../../etc/pas",
                     "wv:abcdefghij234561", "wv:abcdefghij23456à", "isrc:ITABC2600001" })
            Assert.True(await source.ResolveAsync(hosted with { Key = key }) is null, key);
        // un link nascosto nella fotografia non conta: l'indirizzo è sempre quello del server
        var track = hosted with { Refs = new Dictionary<string, string> { ["wavo"] = "https://altrove.example.org/brutto.mp3" } };
        Assert.Equal("server.example.org", (await source.ResolveAsync(track))?.Url.Host);
    }

    [Fact]
    public void OnlyItsOwnKeysAreClaimed()
    {
        var source = Source();
        Assert.True(source.Claims(hosted));
        // anche un id scritto male è suo: nessun'altra sorgente lo deve cercare per titolo
        Assert.True(source.Claims(hosted with { Key = "wv:short" }));
        Assert.False(source.Claims(hosted with { Key = "isrc:ITABC2600001" }));
        Assert.False(new Greedy().Claims(hosted));
        Assert.Equal("abcdefghij234567", HostedSource.HostedId(hosted));
    }

    [Fact]
    public async Task TheResolverAsksOnlyTheServerForItsTracksWhateverTheOrder()
    {
        var greedy = new Greedy();
        var resolver = new SourceResolver([greedy, Source()]);
        var resolution = await resolver.ResolveAsync(hosted);
        Assert.Equal("wavo", resolution.SourceId);
        Assert.Equal("App", resolution.SourceName);
        Assert.Equal([new SourceResolver.Attempt("wavo", SourceResolver.Outcome.Found)], resolution.Attempts);
        Assert.Equal(0, greedy.Asked.Value);
        // gli altri brani vanno come prima: la sorgente del server non li vuole
        var other = await resolver.ResolveAsync(Invented.Track(isrc: "ITABC2600002"));
        Assert.Equal("avida", other.SourceId);
        Assert.Equal(["avida"], other.Attempts.Select(a => a.SourceId));
    }

    [Fact]
    public async Task AMalformedIdIsNotFoundAndNotSearchedElsewhere()
    {
        var greedy = new Greedy();
        var resolver = new SourceResolver([greedy, Source()]);
        var resolution = await resolver.ResolveAsync(hosted with { Key = "wv:short" });
        Assert.Null(resolution.Playable);
        Assert.Equal([new SourceResolver.Attempt("wavo", SourceResolver.Outcome.NotFound)], resolution.Attempts);
        Assert.Equal(0, greedy.Asked.Value);
    }

    [Fact]
    public async Task WithTheServerSourceSwitchedOffItsTracksAreNotSearchedElsewhere()
    {
        var greedy = new Greedy();
        var resolver = new SourceResolver([greedy, Source()]);
        resolver.SetEnabled(false, "wavo");
        var resolution = await resolver.ResolveAsync(hosted);
        Assert.Null(resolution.Playable);
        Assert.Equal([new SourceResolver.Attempt("wavo", SourceResolver.Outcome.Skipped)], resolution.Attempts);
        Assert.Equal(0, greedy.Asked.Value);
    }
}
