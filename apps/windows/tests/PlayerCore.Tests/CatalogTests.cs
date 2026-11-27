// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/CatalogTests.swift.
using System.Text.Json;
using PlayerModels;

namespace PlayerCore.Tests;

/// <summary>Le risposte sono quelle vere del 27 novembre 2026, accorciate (<c>Fixtures</c>).</summary>
public class DeezerCatalogTests
{
    static DeezerCatalog Catalog(MockHTTP http, FakeClock? clock = null)
    {
        clock ??= new FakeClock();
        return new DeezerCatalog(http.Client, Support.TestIdentity, limiter: new HostRateLimiter(now: clock.Reader, sleep: clock.Sleeper), sleep: clock.Sleeper);
    }

    [Fact]
    public async Task SearchMapsTracksAlbumsAndArtists()
    {
        var http = new MockHTTP();
        http.OnFixture("/search?q=", "deezer_search.json");
        http.OnFixture("/search/album?q=", "deezer_search_album.json");
        http.OnFixture("/search/artist?q=", "deezer_search_artist.json");
        var results = await Catalog(http).SearchAsync("daft punk get lucky", 2);

        Assert.Equal(2, results.Tracks.Count);
        var first = results.Tracks[0];
        // col codice ISRC la chiave è il codice
        Assert.Equal("isrc:USQX91300809", first.Key);
        Assert.Equal("USQX91300809", first.Isrc);
        Assert.Equal("Get Lucky (Radio Edit - feat. Pharrell Williams and Nile Rodgers)", first.Title);
        Assert.Equal(new[] { new ArtistRef("Daft Punk", "dz:27") }, first.Artists);
        Assert.Equal(new AlbumRef("Get Lucky (Radio Edit - feat. Pharrell Williams and Nile Rodgers)", "dz:6516139"), first.Album);
        Assert.Equal(248_000, first.DurationMs);
        Assert.False(first.Explicit);
        Assert.Equal(new Dictionary<string, string> { ["deezer"] = "66609426" }, first.Refs);
        // la copertina più grande che c'è
        Assert.Contains("1000x1000", first.Artwork?.AbsoluteUri);
        Assert.Equal("cdnt-preview.dzcdn.net", first.Preview?.Host);
        // senza codice la chiave è quella del catalogo
        var second = results.Tracks[1];
        Assert.Equal("dz:67238735", second.Key);
        Assert.Null(second.Isrc);

        var album = results.Albums.FirstOrDefault();
        Assert.Equal("dz:6575789", album?.Id);
        Assert.Equal("Random Access Memories", album?.Title);
        Assert.Equal(new[] { new ArtistRef("Daft Punk", "dz:27") }, album?.Artists);
        Assert.Equal(13, album?.TrackCount);
        Assert.Equal("album", album?.Kind);
        Assert.Null(album?.Tracks);
        Assert.Equal(new Artist
        {
            Id = "dz:27", Name = "Daft Punk",
            Image = new Uri("https://cdn-images.dzcdn.net/images/artist/638e69b9caaf9f9f3f8826febea7b543/1000x1000-000000-80-0-0.jpg"),
            Fans = 5_245_187, Refs = new Dictionary<string, string> { ["deezer"] = "27" },
        }, results.Artists.FirstOrDefault(), ArtistComparer.Instance);

        // tre domande, col limite e le parole giuste, e ognuna si presenta
        Assert.Equal(3, http.Requests.Count);
        Assert.All(http.Requests, r => Assert.Equal("api.deezer.com", r.Url.Host));
        Assert.All(http.Requests, r => Assert.True(r.Url.Query.Contains("q=daft%20punk%20get%20lucky", StringComparison.Ordinal) &&
                                                   r.Url.Query.Contains("limit=2", StringComparison.Ordinal)));
        Assert.All(http.Requests, r => Assert.Equal(Support.TestIdentity.UserAgent, r.Header("User-Agent")));
    }

    [Fact]
    public async Task AnAlbumComesWithItsTracks()
    {
        var http = new MockHTTP();
        http.OnFixture("/album/6575789", "deezer_album.json");
        // l'identificativo si accetta col prefisso o senza
        foreach (var id in new[] { "dz:6575789", "6575789" })
        {
            var album = await Catalog(http).AlbumAsync(id);
            Assert.Equal("dz:6575789", album.Id);
            Assert.Equal("Random Access Memories", album.Title);
            Assert.Equal(2013, album.Year);
            Assert.Equal(13, album.TrackCount);
            Assert.Equal("album", album.Kind);
            Assert.Equal(new[] { new ArtistRef("Daft Punk", "dz:27") }, album.Artists);
            Assert.Equal(new Dictionary<string, string> { ["deezer"] = "6575789" }, album.Refs);
            var tracks = album.Tracks;
            Assert.NotNull(tracks);
            Assert.Equal(3, tracks.Count);
            Assert.Equal("Give Life Back to Music", tracks[0].Title);
            Assert.Equal("dz:67238728", tracks[0].Key);
            Assert.Equal(274_000, tracks[0].DurationMs);
            // il terzo brano non ripete l'album: prende titolo e copertina da quello che lo contiene
            Assert.Equal(new AlbumRef("Random Access Memories", "dz:6575789"), tracks[2].Album);
            Assert.Equal(album.Artwork, tracks[2].Artwork);
            Assert.NotNull(tracks[2].Artwork);
        }
        Assert.Equal("https://api.deezer.com/album/6575789", http.Requests.LastOrDefault()?.Url.AbsoluteUri);
    }

    [Fact]
    public async Task ArtistPagesMap()
    {
        var http = new MockHTTP();
        http.OnFixture("/artist/27", "deezer_artist.json");
        http.OnFixture("/artist/27/top", "deezer_top.json");
        http.OnFixture("/artist/27/albums", "deezer_artist_albums.json");
        http.OnFixture("/artist/27/related", "deezer_related.json");
        var deezer = Catalog(http);

        var artist = await deezer.ArtistAsync("dz:27");
        Assert.True(artist.Name == "Daft Punk" && artist.Fans == 5_245_187 && artist.Id == "dz:27");

        var top = await deezer.ArtistTopTracksAsync("dz:27", 2);
        Assert.Equal(2, top.Count);
        Assert.Equal("Instant Crush (feat. Julian Casablancas)", top[0].Title);
        // qui il catalogo dice tutti quelli che hanno contribuito, non solo il primo artista
        Assert.Equal(new ArtistRef("Daft Punk", "dz:27"), top[0].Artists.FirstOrDefault());
        Assert.True(top[0].Artists.Count >= 1);
        Assert.Equal("https://api.deezer.com/artist/27/top?limit=2", http.Requests.LastOrDefault()?.Url.AbsoluteUri);

        var albums = await deezer.ArtistAlbumsAsync("27");
        Assert.Equal(2, albums.Count);
        Assert.True(albums[0].Id == "dz:494309801" && albums[0].Year == 2023 && albums[0].Kind == "album");

        var related = await deezer.RelatedArtistsAsync("dz:27");
        Assert.True(related.FirstOrDefault()?.Name == "Justice" && related.FirstOrDefault()?.Id == "dz:6404");
    }

    [Fact]
    public async Task ATrackByISRCAndTheChart()
    {
        var http = new MockHTTP();
        http.OnFixture("/track/isrc:USQX91300108", "deezer_track.json");
        http.OnFixture("/chart", "deezer_chart.json");
        var deezer = Catalog(http);

        // il codice si pulisce prima di finire nell'indirizzo
        var track = await deezer.TrackByIsrcAsync("us-qx9-13-00108");
        Assert.NotNull(track);
        Assert.Equal("isrc:USQX91300108", track.Key);
        Assert.Equal("Get Lucky (feat. Pharrell Williams and Nile Rodgers)", track.Title);
        Assert.Equal(367_000, track.DurationMs);
        Assert.Equal("Random Access Memories", track.Album?.Title);
        Assert.Contains("Daft Punk", track.Artists.Select(a => a.Name));
        Assert.True(track.Artists.Count > 1);
        Assert.Equal("https://api.deezer.com/track/isrc:USQX91300108", http.Requests.LastOrDefault()?.Url.AbsoluteUri);
        // un codice che non è un ISRC non parte nemmeno
        Assert.Null(await deezer.TrackByIsrcAsync("../chart"));
        Assert.Single(http.Requests);

        var charts = await deezer.ChartsAsync();
        Assert.True(charts.Tracks.Count == 2 && charts.Albums.Count == 2 && charts.Artists.Count == 2);
        Assert.True(charts.Tracks[0].Explicit);
        Assert.Equal("Pomme", charts.Albums[0].Artists.FirstOrDefault()?.Name);
    }

    [Fact]
    public async Task ErrorsHideInsideASuccessfulAnswer()
    {
        var http = new MockHTTP();
        http.OnFixture("api.deezer.com", "deezer_error.json");
        var deezer = Catalog(http);
        // «no data» con stato 200: per un album è «non trovato», per un codice ISRC è «non c'è»
        await Expect.Throws(CatalogError.NotFound, () => deezer.AlbumAsync("dz:1"));
        Assert.Null(await deezer.TrackByIsrcAsync("ITABC2600001"));
        Assert.Null(await deezer.TrackByIdAsync("dz:0"));
        // un identificativo che non è un numero non diventa un indirizzo
        await Expect.Throws(CatalogError.NotFound, () => deezer.AlbumAsync("dz:../chart"));

        var other = new MockHTTP();
        other.On("api.deezer.com", body: """{"error":{"type":"OAuthException","message":"Invalid OAuth access token.","code":300}}""");
        await Expect.Throws(CatalogError.Provider(300, "Invalid OAuth access token."), () => Catalog(other).ChartsAsync());

        var down = new MockHTTP();
        down.On("api.deezer.com", status: 503);
        await Expect.Throws(HttpError.Status(503), () => Catalog(down).ChartsAsync());
    }

    [Fact]
    public async Task TheQuotaErrorWaitsAndRetriesOnce()
    {
        const string quota = """{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}""";
        var http = new MockHTTP();
        http.On("/artist/27", body: quota);
        http.OnFixture("/artist/27", "deezer_artist.json");
        var clock = new FakeClock();
        var artist = await Catalog(http, clock).ArtistAsync("27");
        Assert.Equal("Daft Punk", artist.Name);
        Assert.Equal(2, http.Requests.Count);
        // ha aspettato almeno il tempo detto, più un po' a caso
        Assert.Single(clock.Slept);
        Assert.InRange(clock.Slept[0], 1.5, 2.0);

        // se il servizio insiste, una volta sola: poi l'errore torna a chi ha chiesto
        var stubborn = new MockHTTP();
        stubborn.On("/artist/27", body: quota);
        await Expect.Throws(CatalogError.Quota, () => Catalog(stubborn).ArtistAsync("27"));
        Assert.Equal(2, stubborn.Requests.Count);
    }

    [Fact]
    public async Task ItKeepsToEightRequestsASecond()
    {
        var http = new MockHTTP();
        http.OnFixture("/artist/27", "deezer_artist.json");
        var clock = new FakeClock();
        var deezer = Catalog(http, clock);
        for (var i = 0; i < 17; i++) _ = await deezer.ArtistAsync("27");
        // otto subito, otto dopo un secondo, la diciassettesima dopo due
        Assert.True(Math.Abs(clock.Slept.Sum() - 2) < 1e-9);
    }

    [Fact]
    public void RecordTypesUseTheSharedNames()
    {
        Assert.Equal("compilation", DeezerCatalog.Kind("compile"));
        Assert.True(DeezerCatalog.Kind("single") == "single" && DeezerCatalog.Kind("ep") == "ep" && DeezerCatalog.Kind(null) == null);
        var raw = JsonSerializer.Deserialize<DeezerCatalog.DZAlbum>("""{"id":"12","title":"Il meglio","record_type":"compile","nb_tracks":20}""",
            PlayerModels.Json.Options);
        Assert.NotNull(raw);
        // gli identificativi scritti come testo si leggono come quelli scritti come numero
        Assert.Equal(new Album
        {
            Id = "dz:12", Title = "Il meglio", Artists = [], TrackCount = 20, Kind = "compilation",
            Refs = new Dictionary<string, string> { ["deezer"] = "12" },
        }, DeezerCatalog.Album(raw), AlbumComparer.Instance);
    }

    [Fact]
    public async Task EnrichFetchesTheCodeWhenTheSearchDidNotGiveIt()
    {
        var http = new MockHTTP();
        http.OnFixture("/search?q=", "deezer_search.json");
        http.OnFixture("/track/67238735", "deezer_track.json");
        var deezer = Catalog(http);
        var found = await deezer.SearchTracksAsync("get lucky", 2);
        Assert.Single(http.Requests);
        // chi ha già il codice resta com'è, senza altre richieste
        Assert.Equal(found[0], await deezer.EnrichAsync(found[0]));
        Assert.Single(http.Requests);
        // chi non lo ha viene riletto: arriva il codice, e la chiave diventa quella buona
        var enriched = await deezer.EnrichAsync(found[1]);
        Assert.Equal("USQX91300108", enriched.Isrc);
        Assert.Equal("isrc:USQX91300108", enriched.Key);
        Assert.Equal("67238735", enriched.Refs.GetValueOrDefault("deezer"));
        Assert.Equal("https://api.deezer.com/track/67238735", http.Requests.LastOrDefault()?.Url.AbsoluteUri);
        // un brano che il catalogo non conosce torna com'è
        var stranger = Invented.Track();
        Assert.Equal(stranger, await deezer.EnrichAsync(stranger));
    }
}

public class ITunesCatalogTests
{
    static ITunesCatalog Catalog(MockHTTP http, FakeClock? clock = null)
    {
        clock ??= new FakeClock();
        return new ITunesCatalog(http.Client, Support.TestIdentity, country: "US", limiter: new HostRateLimiter(now: clock.Reader, sleep: clock.Sleeper), sleep: clock.Sleeper);
    }

    /// <summary>Come <c>URL.pathExtension</c>: l'estensione senza il punto.</summary>
    static string? PathExtension(Uri? url) => url is null ? null : Path.GetExtension(url.AbsolutePath).TrimStart('.');

    [Fact]
    public async Task SearchMapsSongsAlbumsAndArtists()
    {
        var http = new MockHTTP();
        http.OnFixture("entity=song", "itunes_search_song.json");
        http.OnFixture("entity=album", "itunes_search_album.json");
        http.OnFixture("entity=musicArtist", "itunes_search_artist.json");
        var results = await Catalog(http).SearchAsync("daft punk get lucky", 2);

        var song = results.Tracks.FirstOrDefault();
        Assert.NotNull(song);
        // qui non ci sono codici ISRC: la chiave è quella del catalogo
        Assert.Equal("it:617154366", song.Key);
        Assert.Null(song.Isrc);
        Assert.Equal("Get Lucky", song.Title);
        Assert.Equal(new[] { new ArtistRef("Daft Punk, Pharrell Williams & Nile Rodgers", "it:5468295") }, song.Artists);
        Assert.Equal(new AlbumRef("Random Access Memories", "it:617154241"), song.Album);
        Assert.Equal(369_629, song.DurationMs);
        Assert.False(song.Explicit);
        Assert.Equal(new Dictionary<string, string> { ["itunes"] = "617154366" }, song.Refs);
        Assert.Equal("m4a", PathExtension(song.Preview));
        // la copertina da 100 punti diventa da 600
        Assert.EndsWith("/600x600bb.jpg", song.Artwork?.AbsoluteUri);
        Assert.True(song.Artwork?.AbsoluteUri.Contains("100x100", StringComparison.Ordinal) == false);

        var album = results.Albums.FirstOrDefault();
        Assert.NotNull(album);
        Assert.True(album.Id == "it:617154241" && album.Title == "Random Access Memories" && album.Year == 2013);
        Assert.True(album.TrackCount == 14 && album.Kind == "album");
        Assert.EndsWith("/600x600bb.jpg", album.Artwork?.AbsoluteUri);
        Assert.Equal(new Artist { Id = "it:5468295", Name = "Daft Punk", Refs = new Dictionary<string, string> { ["itunes"] = "5468295" } },
            results.Artists.FirstOrDefault(), ArtistComparer.Instance);

        Assert.Equal(3, http.Requests.Count);
        var address = http.Requests[0].Url.AbsoluteUri;
        Assert.StartsWith("https://itunes.apple.com/search?", address);
        Assert.True(address.Contains("term=daft%20punk%20get%20lucky", StringComparison.Ordinal) && address.Contains("media=music", StringComparison.Ordinal) &&
                    address.Contains("limit=2", StringComparison.Ordinal) && address.Contains("country=US", StringComparison.Ordinal));
        Assert.All(http.Requests, r => Assert.Equal(Support.TestIdentity.UserAgent, r.Header("User-Agent")));
    }

    [Fact]
    public async Task LookupsGiveAlbumsWithTracksAndArtistPages()
    {
        var http = new MockHTTP();
        http.OnFixture("id=617154241", "itunes_lookup_album.json");
        http.OnFixture("id=5468295", "itunes_lookup_artist.json");
        var itunes = Catalog(http);

        var album = await itunes.AlbumAsync("it:617154241");
        Assert.Equal("Random Access Memories", album.Title);
        var tracks = album.Tracks;
        Assert.NotNull(tracks);
        Assert.Equal(3, tracks.Count);
        Assert.True(tracks[0].Title == "Give Life Back to Music" && tracks[0].Key == "it:617154353");
        Assert.Contains("/lookup?id=617154241&media=music&entity=song", http.Requests.LastOrDefault()?.Url.AbsoluteUri);

        var artist = await itunes.ArtistAsync("5468295");
        Assert.Equal(new Artist { Id = "it:5468295", Name = "Daft Punk", Refs = new Dictionary<string, string> { ["itunes"] = "5468295" } },
            artist, ArtistComparer.Instance);
        var albums = await itunes.ArtistAlbumsAsync("it:5468295");
        Assert.Equal(2, albums.Count);
        Assert.All(albums, a => Assert.True(a.Id.StartsWith("it:", StringComparison.Ordinal) && a.Title.Length > 0));
    }

    [Fact]
    public async Task WhatItCannotDoItSays()
    {
        var http = new MockHTTP();
        http.On("itunes.apple.com", body: """{"resultCount":0,"results":[]}""");
        var itunes = Catalog(http);
        await Expect.Throws(CatalogError.Unsupported, () => itunes.ChartsAsync());
        Assert.Null(await itunes.TrackByIsrcAsync("USQX91300108"));
        Assert.Empty(await itunes.RelatedArtistsAsync("it:5468295"));
        // niente richieste per le cose che non sa fare
        Assert.Empty(http.Requests);
        // una scheda vuota è «non trovato»
        await Expect.Throws(CatalogError.NotFound, () => itunes.AlbumAsync("it:1"));
        await Expect.Throws(CatalogError.NotFound, () => itunes.AlbumAsync("it:abc"));
        // e una ricerca vuota è solo vuota
        Assert.Empty(await itunes.SearchTracksAsync("niente", 5));
    }

    [Fact]
    public async Task RefusalsAreAQuotaError()
    {
        var http = new MockHTTP();
        http.On("itunes.apple.com", status: 403);
        await Expect.Throws(CatalogError.Quota, () => Catalog(http).SearchTracksAsync("x", 1));
    }

    [Fact]
    public async Task ItKeepsToFifteenRequestsAMinute()
    {
        var http = new MockHTTP();
        http.On("itunes.apple.com", body: """{"resultCount":0,"results":[]}""");
        var clock = new FakeClock();
        var itunes = Catalog(http, clock);
        for (var i = 0; i < 16; i++) _ = await itunes.SearchTracksAsync("x", 1);
        // quindici subito, la sedicesima un minuto dopo la prima
        Assert.Single(clock.Slept);
        Assert.True(Math.Abs(clock.Slept[0] - 60) < 1e-9);
    }

    [Fact]
    public async Task RefreshRereadsATrack()
    {
        var http = new MockHTTP();
        http.OnFixture("id=617154366", "itunes_search_song.json");
        var old = Invented.Track("Get Lucky", artist: "Daft Punk", key: "it:617154366", refs: new Dictionary<string, string> { ["itunes"] = "617154366" });
        var fresh = await Catalog(http).RefreshAsync(old);
        Assert.NotNull(fresh);
        Assert.NotNull(fresh.Preview);
        Assert.Equal("it:617154366", fresh.Key);
        Assert.Null(await Catalog(http).RefreshAsync(Invented.Track()));
    }
}

/// <summary>Un catalogo finto: risponde con quello che gli si dà, o fallisce.</summary>
file sealed class StubCatalog(string id, string idPrefix, bool fails = false, IReadOnlyList<Track>? tracks = null, bool supportsCharts = true) : CatalogProvider
{
    readonly IReadOnlyList<Track> tracks = tracks ?? [];

    public override string Id => id;
    public override string IdPrefix => idPrefix;
    public Counter Asked { get; } = new();

    void Check(string what)
    {
        Asked.Hit(what);
        if (fails) throw HttpError.Status(503);
    }

    /// <summary>La risposta, o l'errore dentro il lavoro (come una funzione async del Swift che lancia).</summary>
    Task<T> Reply<T>(string what, Func<T> value)
    {
        try
        {
            Check(what);
            return Task.FromResult(value());
        }
        catch (Exception e)
        {
            return Task.FromException<T>(e);
        }
    }

    public override Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default) =>
        Reply("search", () => new SearchResults(tracks));

    public override Task<Album> AlbumAsync(string albumId, CancellationToken cancellationToken = default) =>
        Reply($"album {albumId}", () => new Album { Id = Prefixed(Bare(albumId)), Title = $"Album di {id}", Artists = [] });

    public override Task<Artist> ArtistAsync(string artistId, CancellationToken cancellationToken = default) =>
        Reply($"artist {artistId}", () => new Artist { Id = Prefixed(Bare(artistId)), Name = $"Artista di {id}" });

    public override Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string artistId, int limit = 10, CancellationToken cancellationToken = default) =>
        Reply("top", () => tracks);

    public override Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string artistId, CancellationToken cancellationToken = default) =>
        Reply<IReadOnlyList<Album>>("albums", () => []);

    public override Task<Charts> ChartsAsync(CancellationToken cancellationToken = default) =>
        Reply("charts", () => supportsCharts ? new Charts(tracks) : throw CatalogError.Unsupported);

    public override Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default) =>
        Reply("refresh", () => track.Refs.ContainsKey(id) ? track with { Isrc = "ITABC2600001" } : null);
}

public class CatalogRouterTests
{
    readonly Track one = Invented.Track("Uno"), two = Invented.Track("Due");

    [Fact]
    public async Task ThePrimaryAnswersWhenItCan()
    {
        StubCatalog primary = new("primo", "dz", tracks: [one]), secondary = new("secondo", "it", tracks: [two]);
        var router = new CatalogRouter(primary, secondary);
        Assert.Equal(new[] { one }, (await router.SearchAsync("x", 5)).Tracks);
        Assert.Equal(new[] { one }, (await router.ChartsAsync()).Tracks);
        Assert.Equal(0, secondary.Asked.Value);
        Assert.True(router.Id == "primo" && router.IdPrefix == "dz");
    }

    [Fact]
    public async Task TheSecondaryTakesOverOnFailure()
    {
        StubCatalog primary = new("primo", "dz", fails: true, tracks: [one]), secondary = new("secondo", "it", tracks: [two]);
        var router = new CatalogRouter(primary, secondary);
        Assert.Equal(new[] { two }, (await router.SearchAsync("x", 5)).Tracks);
        Assert.Equal(new[] { two }, await router.SearchTracksAsync("x", 5));
        Assert.Equal(new[] { two }, await router.ArtistTopTracksAsync("27", 3));
        Assert.True(primary.Asked.Value == 3 && secondary.Asked.Value == 3);
    }

    [Fact]
    public async Task WhenBothFailTheFirstErrorComesBack()
    {
        StubCatalog primary = new("primo", "dz", fails: true), secondary = new("secondo", "it", supportsCharts: false);
        var router = new CatalogRouter(primary, secondary);
        await Expect.Throws(HttpError.Status(503), () => router.ChartsAsync());
        // senza un secondo catalogo, l'errore del primo
        await Expect.Throws(HttpError.Status(503), () => new CatalogRouter(primary).SearchAsync("x", 1));
    }

    [Fact]
    public async Task AnIdentifierGoesToTheCatalogThatOwnsIt()
    {
        StubCatalog primary = new("primo", "dz"), secondary = new("secondo", "it");
        var router = new CatalogRouter(primary, secondary);
        // un identificativo del secondo catalogo non passa dal primo
        Assert.Equal("it:617154241", (await router.AlbumAsync("it:617154241")).Id);
        Assert.Equal(0, primary.Asked.Value);
        Assert.Equal("dz:27", (await router.ArtistAsync("dz:27")).Id);
        Assert.Equal(new[] { "album it:617154241" }, secondary.Asked.Log);
        // e se il suo catalogo non risponde, chiederlo all'altro non servirebbe: torna l'errore
        var broken = new CatalogRouter(new StubCatalog("primo", "dz", fails: true), secondary);
        await Expect.Throws(HttpError.Status(503), () => broken.AlbumAsync("dz:1"));
        Assert.Equal(1, secondary.Asked.Value);
        // senza prefisso si prova il primo e poi il secondo
        Assert.Equal("it:42", (await broken.AlbumAsync("42")).Id);
    }

    [Fact]
    public async Task RefreshAsksWhoKnowsTheTrack()
    {
        StubCatalog primary = new("primo", "dz"), secondary = new("secondo", "it");
        var router = new CatalogRouter(primary, secondary);
        var known = Invented.Track(refs: new Dictionary<string, string> { ["secondo"] = "9" });
        Assert.Equal("ITABC2600001", (await router.RefreshAsync(known))?.Isrc);
        // prima chi ne porta il riferimento
        Assert.True(secondary.Asked.Log.SequenceEqual(["refresh"]) && primary.Asked.Value == 0);
        Assert.Null(await router.RefreshAsync(Invented.Track()));
        // `enrich` passa da lì
        Assert.Equal("ITABC2600001", (await router.EnrichAsync(known)).Isrc);
    }
}

file static class Expect
{
    /// <summary>Come <c>#expect(throws: valore)</c> del Swift: un errore di quel tipo, uguale a quello atteso.</summary>
    public static async Task Throws<T>(T expected, Func<Task> work) where T : Exception
    {
        var error = await Assert.ThrowsAnyAsync<T>(work);
        Assert.Equal(expected, error);
    }
}
