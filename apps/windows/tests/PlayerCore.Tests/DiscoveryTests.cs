// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/DiscoveryTests.swift.
using System.Globalization;
using PlayerModels;

namespace PlayerCore.Tests;

// La stessa canzone

public class SongIdentityTests
{
    static Track Song(string title, string artist = "Daft Punk", string key = "x") =>
        new() { Key = key, Title = title, Artists = [new ArtistRef(artist)] };

    [Fact]
    public void SameSongInOtherEditionsHasTheSameIdentity()
    {
        var plain = SongIdentity.Key(Song("Get Lucky"));
        Assert.Equal(plain, SongIdentity.Key(Song("Get Lucky (feat. Pharrell Williams and Nile Rodgers)")));
        Assert.Equal(plain, SongIdentity.Key(Song("Get Lucky - Radio Edit")));
        Assert.Equal(plain, SongIdentity.Key(Song("Get Lucky (Remastered 2013)")));
        Assert.Equal(plain, SongIdentity.Key(Song("Get Lucky (Live)")));
        Assert.Equal(plain, SongIdentity.Key(Song("GET LUCKY", "daft punk")));
        Assert.Equal(plain, SongIdentity.Key(Song("Get Lucky [Deluxe]")));
    }

    [Fact]
    public void CodeDoesNotMatter()
    {
        Assert.Equal(SongIdentity.Key(Song("Dreams", "Fleetwood Mac", key: "dz:1")), SongIdentity.Key(Song("Dreams", "Fleetwood Mac", key: "isrc:AAA")));
    }

    [Fact]
    public void DifferentSongsOrArtistsStayDifferent()
    {
        Assert.NotEqual(SongIdentity.Key(Song("Get Lucky", "Someone Else")), SongIdentity.Key(Song("Get Lucky")));
        Assert.NotEqual(SongIdentity.Key(Song("One More Chance")), SongIdentity.Key(Song("One More Time")));
    }

    [Fact]
    public void LeadingParenthesisIsKept()
    {
        // il titolo che comincia con una parentesi non si taglia a zero
        Assert.StartsWith("icantgetnosatisfaction", SongIdentity.Key(Song("(I Can't Get No) Satisfaction", "The Rolling Stones")), StringComparison.Ordinal);
        Assert.NotEmpty(SongIdentity.BaseTitle("(I Can't Get No) Satisfaction"));
    }

    [Fact]
    public void CompoundArtistUsesTheFirst()
    {
        Assert.Equal(SongIdentity.Key(Song("Song", "A feat. C")), SongIdentity.Key(Song("Song", "A & B")));
    }
}

// La scelta, senza catalogo

public class SelectionTests
{
    static Track Song(string title, string artist) => new() { Key = $"k:{title}{artist}", Title = title, Artists = [new ArtistRef(artist)] };

    [Fact]
    public void SelectSkipsAvoidedAndDuplicatesInThePool()
    {
        var pool = new List<Track> { Song("A", "x"), Song("A (Live)", "x"), Song("B", "y"), Song("C", "z") };
        var result = Discovery.Select(pool, new HashSet<string> { SongIdentity.Key(Song("C", "z")) }, new HashSet<string>(), 10);
        Assert.Equal(new[] { "A", "B" }, result.Select(t => t.Title));
    }

    [Fact]
    public void SelectPutsRecentArtistsLast()
    {
        var pool = new List<Track> { Song("A", "x"), Song("B", "y"), Song("C", "z") };
        var result = Discovery.Select(pool, new HashSet<string>(), new HashSet<string> { SongIdentity.ArtistKey(Song("A", "x")) }, 3);
        Assert.Equal(new[] { "B", "C", "A" }, result.Select(t => t.Title));
    }

    [Fact]
    public void SpreadSeparatesSameArtist()
    {
        var result = Discovery.Spread([Song("A1", "x"), Song("A2", "x"), Song("B", "y"), Song("C", "z")]);
        foreach (var (a, b) in result.Zip(result.Skip(1))) Assert.NotEqual(SongIdentity.ArtistKey(a), SongIdentity.ArtistKey(b));
        Assert.Equal(4, result.Count);
    }
}

// La radio

public class DiscoveryTests
{
    /// <summary>
    /// Cinquanta artisti con dieci brani ciascuno. L'artista <c>n</c> è vicino ai sette dopo di lui (in giro). La radio di
    /// un artista sono i brani dei suoi vicini, intrecciati.
    /// </summary>
    sealed class FakeCatalog : CatalogProvider
    {
        public override string Id => "dz";
        public override string IdPrefix => "dz";
        public int ArtistCount { get; init; } = 50;
        public bool Failing { get; init; }

        public ArtistRef ArtistRefFor(int n) => new($"Band {n}", $"dz:{n}");

        public Track TrackFor(int artist, int song) => new()
        {
            Key = $"dz:{artist * 100 + song}",
            Title = $"Song {artist}-{song}",
            Artists = [ArtistRefFor(artist)],
            Album = new AlbumRef($"Album {artist}", $"dz:{artist}"),
            Refs = new Dictionary<string, string> { ["deezer"] = $"{artist * 100 + song}" },
        };

        public List<int> Neighbours(int n) => Enumerable.Range(1, 7).Select(k => (n + k) % ArtistCount).ToList();

        static int Number(string id) =>
            int.TryParse(id.Split(':').LastOrDefault() ?? "0", NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var n) ? n : 0;

        public override Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default)
        {
            if (Failing) return Task.FromException<SearchResults>(CatalogError.Quota);
            var found = int.TryParse(query.Replace("Band ", "", StringComparison.Ordinal), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var n);
            return Task.FromResult(new SearchResults(artists: found ? [new Artist { Id = $"dz:{n}", Name = $"Band {n}" }] : []));
        }

        public override Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default) =>
            Task.FromException<Album>(CatalogError.NotFound);

        public override Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default) =>
            Task.FromResult(new Artist { Id = id, Name = $"Band {Number(id)}" });

        public override Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default)
        {
            if (Failing) return Task.FromException<IReadOnlyList<Track>>(CatalogError.Quota);
            return Task.FromResult<IReadOnlyList<Track>>(Enumerable.Range(0, Math.Min(limit, 10)).Select(j => TrackFor(Number(id), j)).ToList());
        }

        public override Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default) =>
            Task.FromResult<IReadOnlyList<Album>>([]);

        public override Task<IReadOnlyList<Artist>> RelatedArtistsAsync(string id, CancellationToken cancellationToken = default)
        {
            if (Failing) return Task.FromException<IReadOnlyList<Artist>>(CatalogError.Quota);
            return Task.FromResult<IReadOnlyList<Artist>>(Neighbours(Number(id)).Select(k => new Artist { Id = $"dz:{k}", Name = $"Band {k}" }).ToList());
        }

        public override Task<IReadOnlyList<Track>> ArtistRadioAsync(string id, int limit, CancellationToken cancellationToken = default)
        {
            if (Failing) return Task.FromException<IReadOnlyList<Track>>(CatalogError.Quota);
            var n = Number(id);
            var result = new List<Track>();
            for (var j = 0; j < 10; j++) foreach (var neighbour in Neighbours(n)) result.Add(TrackFor(neighbour, j));
            return Task.FromResult<IReadOnlyList<Track>>(result.Take(limit).ToList());
        }

        public override Task<Charts> ChartsAsync(CancellationToken cancellationToken = default)
        {
            if (Failing) return Task.FromException<Charts>(CatalogError.Quota);
            return Task.FromResult(new Charts(tracks: Enumerable.Range(0, ArtistCount).Select(k => TrackFor(k, 0)).ToList()));
        }

        public override Task<Track?> TrackByIsrcAsync(string isrc, CancellationToken cancellationToken = default) => Task.FromResult<Track?>(null);

        public override Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default) => Task.FromResult<Track?>(null);
    }

    static Discovery MakeDiscovery(FakeCatalog? catalog = null, ulong seed = 7) => new(catalog ?? new FakeCatalog(), seed: seed);

    static int ArtistNumber(Track track) => int.Parse(track.Artists[0].Id![3..], CultureInfo.InvariantCulture);

    /// <summary>
    /// La prova che conta: da un brano solo, andare avanti duecento volte senza mai una canzone già suonata e senza mai
    /// restare a mani vuote.
    /// </summary>
    [Fact]
    public async Task TwoHundredStepsNeverRepeatAndNeverRunDry()
    {
        var catalog = new FakeCatalog();
        var discovery = MakeDiscovery(catalog);
        var current = catalog.TrackFor(0, 0);
        var played = new HashSet<string> { SongIdentity.Key(current) };
        var recent = new List<string> { SongIdentity.ArtistKey(current) };
        var queue = new List<Track>();
        var steps = 0;
        while (steps < 200)
        {
            if (queue.Count == 0)
            {
                var more = await discovery.MoreAsync(current, played, 10, recentArtists: recent.TakeLast(5).ToHashSet());
                Assert.True(more.Count > 0, $"la radio è rimasta a secco al passo {steps}");
                queue = more.ToList();
            }
            current = queue[0];
            queue.RemoveAt(0);
            var identity = SongIdentity.Key(current);
            Assert.False(played.Contains(identity), $"ripetuto: {current.Title}");
            played.Add(identity);
            recent.Add(SongIdentity.ArtistKey(current));
            steps += 1;
        }
        Assert.Equal(201, played.Count);
    }

    [Fact]
    public async Task NeverSameArtistTwiceInARow()
    {
        var catalog = new FakeCatalog();
        var more = await MakeDiscovery(catalog).MoreAsync(catalog.TrackFor(3, 0), new HashSet<string>(), 20);
        Assert.Equal(20, more.Count);
        foreach (var (a, b) in more.Zip(more.Skip(1))) Assert.NotEqual(SongIdentity.ArtistKey(a), SongIdentity.ArtistKey(b));
    }

    [Fact]
    public async Task DoesNotReturnTheSeedOrAvoidedSongs()
    {
        var catalog = new FakeCatalog();
        var seed = catalog.TrackFor(5, 0);
        // tutto quello che la radio di Band 5 offrirebbe per primo è già suonato
        var avoided = Enumerable.Range(0, 3).SelectMany(j => catalog.Neighbours(5).Select(n => SongIdentity.Key(catalog.TrackFor(n, j)))).ToHashSet();
        var more = await MakeDiscovery(catalog).MoreAsync(seed, avoided, 15);
        Assert.Equal(15, more.Count);
        foreach (var track in more)
        {
            Assert.DoesNotContain(SongIdentity.Key(track), avoided);
            Assert.NotEqual(SongIdentity.Key(seed), SongIdentity.Key(track));
        }
    }

    [Fact]
    public async Task SameSongInAnotherEditionIsNotRepeated()
    {
        var catalog = new FakeCatalog();
        var seed = catalog.TrackFor(0, 0);
        var first = await MakeDiscovery(catalog).MoreAsync(seed, new HashSet<string>(), 5);
        // la stessa canzone con un'altra edizione già suonata: non deve tornare
        var edition = first[0] with { Title = first[0].Title + " (Remastered 2011)", Key = "isrc:OTHER" };
        // senza il «già suonato» la stessa canzone tornerebbe (stesso seme, stessa radio)
        var without = await MakeDiscovery(catalog, seed: 99).MoreAsync(seed, new HashSet<string>(), 30);
        Assert.Contains(without, t => SongIdentity.Key(t) == SongIdentity.Key(first[0]));
        var again = await MakeDiscovery(catalog, seed: 99).MoreAsync(seed, new HashSet<string> { SongIdentity.Key(edition) }, 30);
        Assert.DoesNotContain(again, t => SongIdentity.Key(t) == SongIdentity.Key(first[0]));
    }

    [Fact]
    public async Task RecentArtistsComeLastNotNever()
    {
        var catalog = new FakeCatalog();
        var seed = catalog.TrackFor(0, 0);
        // con tutti gli artisti vicini «recenti» la radio dà comunque brani (allargando)
        var recent = Enumerable.Range(0, 50).Select(n => SongIdentity.ArtistKey(catalog.TrackFor(n, 0))).ToHashSet();
        var more = await MakeDiscovery(catalog).MoreAsync(seed, new HashSet<string>(), 8, recentArtists: recent);
        Assert.Equal(8, more.Count);
    }

    [Fact]
    public async Task TasteArtistsAreMixedIn()
    {
        var catalog = new FakeCatalog();
        var seed = catalog.TrackFor(0, 0);
        // pochi brani, così le classifiche non servono mai. Gli artisti 31...37 (i vicini di 30) non sono vicini di 0:
        // se compaiono, vengono dai gusti
        int Lontani(IReadOnlyList<Track> tracks) => tracks.Count(t => catalog.Neighbours(30).Contains(ArtistNumber(t)));
        var senza = await MakeDiscovery(catalog).MoreAsync(seed, new HashSet<string>(), 12);
        var con = await MakeDiscovery(catalog).MoreAsync(seed, new HashSet<string>(), 12, taste: [catalog.ArtistRefFor(30)]);
        Assert.Equal(0, Lontani(senza));
        Assert.True(Lontani(con) > 0);
    }

    [Fact]
    public async Task OfflineCatalogGivesNothingInsteadOfLooping()
    {
        var catalog = new FakeCatalog { Failing = true };
        var more = await MakeDiscovery(catalog).MoreAsync(catalog.TrackFor(0, 0), new HashSet<string>(), 10);
        Assert.Empty(more);
    }

    [Fact]
    public async Task UnknownArtistIdIsSearchedByName()
    {
        var catalog = new FakeCatalog();
        // un brano che arriva da un altro catalogo: l'artista si cerca per nome nel catalogo principale
        var seed = new Track { Key = "it:1", Title = "Cover", Artists = [new ArtistRef("Band 4", "it:99")] };
        var more = await MakeDiscovery(catalog).MoreAsync(seed, new HashSet<string>(), 6);
        Assert.Equal(6, more.Count);
        // i brani vengono dai vicini di Band 4 (5...11), non dalle classifiche
        var vicini = catalog.Neighbours(4).ToHashSet();
        foreach (var track in more) Assert.Contains(ArtistNumber(track), vicini);
    }

    [Fact]
    public async Task BecauseYouListenNeverReturnsTheArtistsOwnSongs()
    {
        var catalog = new FakeCatalog();
        var tracks = await MakeDiscovery(catalog).BecauseYouListenAsync(catalog.ArtistRefFor(10), count: 12);
        Assert.Equal(12, tracks.Count);
        Assert.DoesNotContain(tracks, t => t.Artists[0].Name == "Band 10");
    }

    [Fact]
    public async Task SimilarArtistsSkipWhatYouAlreadyHave()
    {
        var catalog = new FakeCatalog();
        var similar = await MakeDiscovery(catalog).SimilarArtistsAsync([catalog.ArtistRefFor(10), catalog.ArtistRefFor(20)],
            new HashSet<string> { "dz:11", "band12" }, count: 8);
        Assert.Equal(8, similar.Count);
        Assert.DoesNotContain(similar, a => a.Id == "dz:11" || a.Name == "Band 12");
        Assert.Equal(similar.Count, similar.Select(a => a.Id).ToHashSet().Count);
    }

    [Fact]
    public async Task MixInterleavesTasteArtists()
    {
        var catalog = new FakeCatalog();
        var mix = await MakeDiscovery(catalog).MixAsync([catalog.ArtistRefFor(0), catalog.ArtistRefFor(25)], count: 12);
        Assert.Equal(12, mix.Count);
        Assert.Equal(12, mix.Select(t => SongIdentity.Key(t)).ToHashSet().Count);
    }
}

// I gusti

public class TasteTests
{
    static Track MakeTrack(string artist, string? id = null) =>
        new() { Key = Guid.NewGuid().ToString().ToUpperInvariant(), Title = "T", Artists = [new ArtistRef(artist, id)] };

    [Fact]
    public void RecentPlaysWeighMoreThanOldOnes()
    {
        var now = DateTimeOffset.UtcNow;
        var plays = new[] { new Taste.Play(MakeTrack("Old"), now.AddSeconds(-90 * 86_400)),
                            new Taste.Play(MakeTrack("New"), now.AddSeconds(-1 * 86_400)) };
        var top = Taste.TopArtists(plays, now: now);
        Assert.Equal(new[] { "New", "Old" }, top.Select(w => w.Artist.Name));
    }

    [Fact]
    public void HeartsFollowsAndAlbumsAddUp()
    {
        var top = Taste.TopArtists([], hearts: [MakeTrack("A"), MakeTrack("A")], followed: [new Artist { Id = "dz:9", Name = "B" }],
            albums: [new Album { Id = "x", Title = "X", Artists = [new ArtistRef("C")] }]);
        // A: 2+2, B: 3, C: 1,5
        Assert.Equal(new[] { "A", "B", "C" }, top.Select(w => w.Artist.Name));
        Assert.Equal("dz:9", top[1].Artist.Id);
    }

    [Fact]
    public void SameArtistMergesAndKeepsTheId()
    {
        var top = Taste.TopArtists([new Taste.Play(MakeTrack("daft punk"), DateTimeOffset.UtcNow)], hearts: [MakeTrack("Daft Punk", id: "dz:27")]);
        Assert.Single(top);
        Assert.Equal("dz:27", top[0].Artist.Id);
    }

    [Fact]
    public void TopGenresSumWeights()
    {
        Genre pop = new(132, "Pop"), rock = new(152, "Rock");
        var top = Taste.TopGenres([(1, [pop]), (1, [rock]), (1.5, [pop]), (0.2, [])], limit: 2);
        Assert.Equal(new[] { pop, rock }, top);
    }
}

// Deezer: generi e radio

public class DeezerGenreTests
{
    static DeezerCatalog MakeCatalog(MockHTTP http)
    {
        var clock = new FakeClock();
        return new DeezerCatalog(http.Client, Support.TestIdentity, limiter: new HostRateLimiter(now: clock.Reader, sleep: clock.Sleeper), sleep: clock.Sleeper);
    }

    [Fact]
    public async Task GenresDropsAll()
    {
        var http = new MockHTTP();
        http.On("/genre", body: """{"data":[{"id":0,"name":"All"},{"id":132,"name":"Pop"},{"id":116,"name":"Rap/Hip Hop"}]}""");
        var genres = await MakeCatalog(http).GenresAsync();
        Assert.Equal(new[] { new Genre(132, "Pop"), new Genre(116, "Rap/Hip Hop") }, genres);
    }

    [Fact]
    public async Task GenreChartsAsksForTheGenreAndTheLimit()
    {
        var http = new MockHTTP();
        http.On("/chart/132", body: """{"tracks":{"data":[{"id":1,"title":"A","duration":100,"artist":{"id":2,"name":"X"},"album":{"id":3,"title":"Al"}}]},"albums":{"data":[{"id":3,"title":"Al","artist":{"id":2,"name":"X"}}]},"artists":{"data":[{"id":2,"name":"X"}]}}""");
        var charts = await MakeCatalog(http).GenreChartsAsync(132, 500);
        Assert.True(charts.Tracks.Count == 1 && charts.Albums.Count == 1 && charts.Artists.Count == 1);
        var url = http.Requests.LastOrDefault()?.Url.AbsoluteUri ?? "";
        Assert.True(url.Contains("/chart/132", StringComparison.Ordinal) && url.Contains("limit=100", StringComparison.Ordinal));
    }

    [Fact]
    public async Task AlbumGenresComeFromTheAlbumAnswer()
    {
        var http = new MockHTTP();
        http.On("/album/302127", body: """{"id":302127,"title":"Discovery","genre_id":113,"genres":{"data":[{"id":113,"name":"Dance"},{"id":-1,"name":"x"}]}}""");
        var genres = await MakeCatalog(http).GenresOfAlbumAsync("dz:302127");
        Assert.Equal(new[] { new Genre(113, "Dance") }, genres);
    }

    [Fact]
    public async Task ArtistRadioMapsTracks()
    {
        var http = new MockHTTP();
        http.On("/artist/27/radio", body: """{"data":[{"id":9,"title":"Technologic","duration":200,"artist":{"id":27,"name":"Daft Punk"},"album":{"id":1,"title":"Human After All"}}]}""");
        var tracks = await MakeCatalog(http).ArtistRadioAsync("dz:27", 25);
        Assert.Equal(new[] { "Technologic" }, tracks.Select(t => t.Title));
        Assert.True(http.Requests.LastOrDefault()?.Url.AbsoluteUri.Contains("limit=25", StringComparison.Ordinal) == true);
    }

    [Fact]
    public async Task RouterReallyForwardsTheNewQuestions()
    {
        // senza un inoltro scritto nel router, risponderebbe la risposta di serie (vuota) senza chiedere a nessuno
        var http = new MockHTTP();
        http.On("/genre", body: """{"data":[{"id":132,"name":"Pop"}]}""");
        http.On("/artist/27/radio", body: """{"data":[{"id":9,"title":"T","duration":200,"artist":{"id":27,"name":"D"}}]}""");
        http.On("/album/1", body: """{"id":1,"title":"A","genres":{"data":[{"id":132,"name":"Pop"}]}}""");
        http.On("/chart/132", body: """{"tracks":{"data":[]},"albums":{"data":[]},"artists":{"data":[]}}""");
        var router = new CatalogRouter(MakeCatalog(http));
        Assert.Single(await router.GenresAsync());
        Assert.Single(await router.ArtistRadioAsync("dz:27", 10));
        Assert.Single(await router.GenresOfAlbumAsync("dz:1"));
        _ = await router.GenreChartsAsync(132, 10);
    }
}
