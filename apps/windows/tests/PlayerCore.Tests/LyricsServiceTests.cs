// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/LyricsServiceTests.swift.
using System.Text.Json;
using PlayerModels;
using static PlayerCore.Tests.LyricsServiceFixture;

namespace PlayerCore.Tests;

/// <summary>Una fonte finta: risponde sempre la stessa cosa e conta quante volte le si chiede.</summary>
file sealed class FakeProvider(string id, LyricsLookup answer, double delay = 0) : ILyricsProvider
{
    public string Id => id;
    public Counter Asked { get; } = new();

    public async Task<LyricsLookup> LookupAsync(LyricsQuery query, CancellationToken cancellationToken = default)
    {
        Asked.Hit(query.Title);
        if (delay > 0)
        {
            try { await Task.Delay(TimeSpan.FromSeconds(delay), cancellationToken); }
            catch (OperationCanceledException) { }
        }
        return answer;
    }
}

/// <summary>Una fonte che cambia risposta: prima non riesce, poi sì.</summary>
file sealed class ChangingProvider(IReadOnlyList<LyricsLookup> answers) : ILyricsProvider
{
    public string Id => "cambia";
    public Counter Asked { get; } = new();

    public Task<LyricsLookup> LookupAsync(LyricsQuery query, CancellationToken cancellationToken = default)
    {
        var n = Asked.Hit();
        return Task.FromResult(answers[Math.Min(n - 1, answers.Count - 1)]);
    }
}

/// <summary>I pezzi comuni alle prove di questo file.</summary>
file static class LyricsServiceFixture
{
    public static readonly Lyrics WordTimed = Lrc.Parse("[00:01.00] <00:01.00>Luce <00:01.50>bianca\n[00:04.00] <00:04.00>sopra <00:04.60>i <00:04.90>tetti", 125);
    public static readonly Lyrics LineTimed = Lrc.Parse("[00:01.00] Luce bianca\n[00:04.00] sopra i tetti", 125);

    public static LyricsLookup Provided(Lyrics? lyrics, string provider, string? plain = null, bool instrumental = false) =>
        new LyricsLookup.Found(new ProvidedLyrics(lyrics, new LyricsProvenance(provider, lyrics?.WordTimingIsReal ?? false, "7", 125),
            Plain: plain, Instrumental: instrumental));

    /// <summary>Il brano delle prove (nel Swift <c>track</c>).</summary>
    public static readonly Track TestTrack = Invented.Track();

    public static readonly string WordFile = Invented.WordFile(Invented.Song());

    /// <summary>Quello che una fonte ha trovato; se non ha trovato niente la prova fallisce.</summary>
    public static ProvidedLyrics Found(LyricsLookup lookup)
    {
        if (lookup is LyricsLookup.Found found) return found.Value;
        Assert.Fail("niente");
        return null!;
    }

    // Il duetto inventato delle prove TTML: un duetto, un coro, parole divise in sillabe, due strofe.
    public const string DuetTtml = TtmlTests.DuetTtml;
}

public sealed class LyricsServiceOrderTests
{
    [Fact]
    public async Task RealWordsFromTheFirstSourceStopTheSearch()
    {
        var first = new FakeProvider("lrclib", Provided(WordTimed, "lrclib"));
        var second = new FakeProvider("ttml", Provided(WordTimed, "ttml"));
        var answer = await new LyricsService([first, second]).LyricsAsync(TestTrack);
        Assert.Equal("lrclib", answer.Provenance?.Provider);
        Assert.True(answer.Provenance?.WordTimingIsReal == true);
        Assert.Equal("7", answer.Provenance?.Version);
        Assert.Equal(WordTimed, answer.Lyrics);
        // la seconda fonte non è stata disturbata
        Assert.Equal(0, second.Asked.Value);
    }

    [Fact]
    public async Task RealWordsFromTheSecondSourceBeatEstimatedOnes()
    {
        var first = new FakeProvider("lrclib", Provided(LineTimed, "lrclib"));
        var second = new FakeProvider("ttml", Provided(WordTimed, "ttml"));
        var answer = await new LyricsService([first, second]).LyricsAsync(TestTrack);
        Assert.Equal("ttml", answer.Provenance?.Provider);
        Assert.True(answer.Lyrics?.WordTimingIsReal == true);
        Assert.True(first.Asked.Value == 1 && second.Asked.Value == 1);
    }

    [Fact]
    public async Task WithoutRealWordsTheFirstSourceWithLinesWins()
    {
        var first = new FakeProvider("lrclib", Provided(LineTimed, "lrclib"));
        var second = new FakeProvider("ttml", Provided(LineTimed, "ttml"));
        var answer = await new LyricsService([first, second]).LyricsAsync(TestTrack);
        Assert.Equal("lrclib", answer.Provenance?.Provider);
        Assert.True(answer.Provenance?.WordTimingIsReal == false);
    }

    [Fact]
    public async Task LineOnlyFromTheSecondSourceBeatsPlainText()
    {
        var first = new FakeProvider("lrclib", Provided(null, "lrclib", plain: "Luce bianca\nsopra i tetti"));
        var second = new FakeProvider("ttml", Provided(LineTimed, "ttml"));
        var answer = await new LyricsService([first, second]).LyricsAsync(TestTrack);
        Assert.Equal("ttml", answer.Provenance?.Provider);
        Assert.Equal(LineTimed, answer.Lyrics);
    }

    [Fact]
    public async Task PlainTextIsBetterThanNothing()
    {
        var first = new FakeProvider("lrclib", Provided(null, "lrclib", plain: "Luce bianca\nsopra i tetti"));
        var second = new FakeProvider("ttml", LyricsLookup.NotFound);
        var answer = await new LyricsService([first, second]).LyricsAsync(TestTrack);
        Assert.Equal(new LyricsResult.Plain("Luce bianca\nsopra i tetti"), answer.Result);
        Assert.Equal("lrclib", answer.Provenance?.Provider);
    }

    [Fact]
    public async Task InstrumentalAndNothing()
    {
        var instrumental = new FakeProvider("lrclib", Provided(null, "lrclib", instrumental: true));
        var nothing = new FakeProvider("ttml", LyricsLookup.NotFound);
        Assert.Equal(LyricsResult.Instrumental, (await new LyricsService([instrumental, nothing]).LyricsAsync(TestTrack)).Result);
        Assert.Equal(LyricsAnswer.None, await new LyricsService([nothing]).LyricsAsync(TestTrack));
        Assert.Equal(LyricsResult.None, (await new LyricsService([]).LyricsAsync(TestTrack)).Result);
        // un brano «strumentale» per una fonte ma col testo per l'altra: vince il testo
        var lines = new FakeProvider("ttml", Provided(LineTimed, "ttml"));
        Assert.Equal(LineTimed, (await new LyricsService([instrumental, lines]).LyricsAsync(TestTrack)).Lyrics);
    }

    [Fact]
    public async Task TwoRequestsForTheSameTrackShareOneSearch()
    {
        var slow = new FakeProvider("lrclib", Provided(WordTimed, "lrclib"), delay: 0.15);
        var service = new LyricsService([slow]);
        // le due partono insieme, come async let nel Swift
        var a = service.LyricsAsync(TestTrack);
        var b = service.LyricsAsync(TestTrack);
        var both = await Task.WhenAll(a, b);
        Assert.Equal(both[0], both[1]);
        Assert.Equal(1, slow.Asked.Value);
        // e la terza la trova già in memoria
        _ = await service.LyricsAsync(TestTrack);
        Assert.Equal(1, slow.Asked.Value);
    }
}

public sealed class LyricsServiceCacheTests
{
    [Fact]
    public async Task AnswersAreRememberedOnDisk()
    {
        var directory = Support.TemporaryDirectory();
        var provider = new FakeProvider("lrclib", Provided(WordTimed, "lrclib"));
        var first = await new LyricsService([provider], directory).LyricsAsync(TestTrack);
        Assert.Equal(1, provider.Asked.Value);
        // un'altra sessione, stessa cartella: non si chiede di nuovo, e torna tutto, voce e provenienza comprese
        var again = new FakeProvider("lrclib", LyricsLookup.NotFound);
        var second = await new LyricsService([again], directory).LyricsAsync(TestTrack);
        Assert.Equal(0, again.Asked.Value);
        Assert.Equal(first, second);
        // il file porta la chiave del brano e la versione dello schema
        var key = Lrclib.CacheKey(TestTrack.Title, TestTrack.ArtistLine, TestTrack.Duration);
        Assert.Equal("leonde|lucebianca|125", key);
        var entry = DiskJson.Read<LyricsCache.Entry>(new LyricsCache(directory).File(key));
        Assert.Equal(LyricsCache.Schema, entry?.Schema);
        Assert.Equal(key, entry?.Key);
        // i tempi veri non scadono
        Assert.Null(entry?.Expires);
    }

    [Fact]
    public async Task ANothingExpiresAfterAWeek()
    {
        var directory = Support.TemporaryDirectory();
        var clock = new FakeClock(1_800_000_000);
        var provider = new FakeProvider("lrclib", LyricsLookup.NotFound);
        LyricsService Service() => new([provider], directory, clock.Date);

        Assert.Equal(LyricsResult.None, (await Service().LyricsAsync(TestTrack)).Result);
        Assert.Equal(1, provider.Asked.Value);
        // sei giorni dopo: ci si ricorda che non c'era
        clock.Advance(6 * 24 * 3600);
        Assert.Equal(LyricsResult.None, (await Service().LyricsAsync(TestTrack)).Result);
        Assert.Equal(1, provider.Asked.Value);
        // otto giorni dopo: si chiede di nuovo
        clock.Advance(2 * 24 * 3600);
        Assert.Equal(LyricsResult.None, (await Service().LyricsAsync(TestTrack)).Result);
        Assert.Equal(2, provider.Asked.Value);
    }

    [Fact]
    public async Task AFailedSearchIsNotRememberedAsNothing()
    {
        var directory = Support.TemporaryDirectory();
        // la prima volta la fonte non risponde (rete), la seconda ha il testo
        var provider = new ChangingProvider([LyricsLookup.Unavailable, Provided(WordTimed, "cambia")]);
        Assert.Equal(LyricsResult.None, (await new LyricsService([provider], directory).LyricsAsync(TestTrack)).Result);
        var answer = await new LyricsService([provider], directory).LyricsAsync(TestTrack);
        Assert.Equal(2, provider.Asked.Value);
        Assert.Equal(WordTimed, answer.Lyrics);
    }

    [Fact]
    public async Task EstimatedWordsAreAskedAgainLaterAndAnOutageKeepsTheOldAnswer()
    {
        var directory = Support.TemporaryDirectory();
        var clock = new FakeClock(1_800_000_000);
        // prima il testo riga per riga; un mese dopo la fonte non risponde; poi ha i tempi veri delle parole
        var provider = new ChangingProvider([Provided(LineTimed, "cambia"), LyricsLookup.Unavailable, Provided(WordTimed, "cambia")]);
        LyricsService Service() => new([provider], directory, clock.Date);

        Assert.Equal(LineTimed, (await Service().LyricsAsync(TestTrack)).Lyrics);
        clock.Advance(10 * 24 * 3600);
        Assert.Equal(LineTimed, (await Service().LyricsAsync(TestTrack)).Lyrics);
        Assert.Equal(1, provider.Asked.Value);
        // scaduto, ma la fonte è giù: resta la risposta di prima
        clock.Advance(25 * 24 * 3600);
        Assert.Equal(LineTimed, (await Service().LyricsAsync(TestTrack)).Lyrics);
        Assert.Equal(2, provider.Asked.Value);
        // la volta dopo arrivano i tempi veri
        Assert.Equal(WordTimed, (await Service().LyricsAsync(TestTrack)).Lyrics);
        Assert.Equal(3, provider.Asked.Value);
    }

    [Fact]
    public async Task AnotherSchemaIsIgnored()
    {
        var directory = Support.TemporaryDirectory();
        var key = new LyricsQuery(TestTrack).CacheKey;
        var cache = new LyricsCache(directory);
        var old = new LyricsCache.Entry
        {
            Schema = LyricsCache.Schema + 1, Key = key, SavedAt = DateTimeOffset.UtcNow, Expires = null,
            Answer = new LyricsAnswer(LyricsResult.Instrumental),
        };
        DiskJson.Write(old, cache.File(key));
        var provider = new FakeProvider("lrclib", Provided(WordTimed, "lrclib"));
        var answer = await new LyricsService([provider], directory).LyricsAsync(TestTrack);
        Assert.Equal(1, provider.Asked.Value);
        Assert.Equal(WordTimed, answer.Lyrics);
    }

    [Fact]
    public async Task RefreshAndForgetAskAgain()
    {
        var directory = Support.TemporaryDirectory();
        var provider = new FakeProvider("lrclib", Provided(LineTimed, "lrclib"));
        var service = new LyricsService([provider], directory);
        _ = await service.LyricsAsync(TestTrack);
        _ = await service.LyricsAsync(TestTrack);
        Assert.Equal(1, provider.Asked.Value);
        _ = await service.LyricsAsync(TestTrack, refresh: true);
        Assert.Equal(2, provider.Asked.Value);
        service.Forget(TestTrack);
        _ = await service.LyricsAsync(TestTrack);
        Assert.Equal(3, provider.Asked.Value);
    }

    [Fact]
    public async Task ARichAnswerSurvivesTheRoundTrip()
    {
        // voci, cori e sillabe tornano dal disco come erano
        var directory = Support.TemporaryDirectory();
        var duet = Ttml.Parse(DuetTtml);
        Assert.NotNull(duet);
        var provider = new FakeProvider("ttml", Provided(duet, "ttml"));
        _ = await new LyricsService([provider], directory).LyricsAsync(TestTrack);
        var again = await new LyricsService([], directory).LyricsAsync(TestTrack);
        Assert.Equal(duet, again.Lyrics);
        Assert.Equal(2, again.Lyrics?.Lines[1].Background?.Words.FirstOrDefault()?.Syllables.Count);
        Assert.Equal(LyricVoice.Group, again.Lyrics?.Lines[2].Voice);
    }
}

// Le fonti vere, su risposte finte

public sealed class LrclibProviderTests
{
    readonly LyricsQuery query = new("Luce bianca", "Le Onde", "Tetti", 125);

    [Fact]
    public async Task TheWordFileIsUsedWhenItPassesTheCheck()
    {
        var http = new MockHTTP();
        var exact = Invented.Record(1, Invented.Song()) with { Lyricsfile = WordFile, PlainLyrics = "Luce bianca sopra i tetti" };
        http.On("/api/get", body: Invented.Json(exact));
        http.On("/api/search", body: Invented.Json([exact, Invented.Record(20, Invented.Other(1)), Invented.Record(21, Invented.Other(2))]));
        var found = Found(await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));
        Assert.Equal(new LyricsProvenance("lrclib", true, "1", 125), found.Provenance);
        var lyrics = found.Lyrics;
        Assert.NotNull(lyrics);
        Assert.True(lyrics.WordTimingIsReal);
        Assert.Equal(36, lyrics.Lines.Count);
        // la seconda parola parte un quarto di secondo dopo la prima, come dice il file
        Assert.True(Math.Abs(lyrics.Lines[0].Words[1].Start - 5.25) < 0.006);
        Assert.Equal("Luce bianca sopra i tetti", found.Plain);

        // la domanda precisa porta titolo, artista, album e durata; tutte si presentano con l'identità data
        var get = http.Requests.FirstOrDefault(r => r.Url.AbsolutePath == "/api/get");
        Assert.NotNull(get);
        var address = get.Url.AbsoluteUri;
        Assert.StartsWith("https://lrclib.net/api/get?", address);
        Assert.True(address.Contains("track_name=Luce%20bianca") && address.Contains("artist_name=Le%20Onde"));
        Assert.True(address.Contains("album_name=Tetti") && address.Contains("duration=125"));
        Assert.All(http.Requests, r => Assert.Equal("ProvaLettore/1.0 (https://example.org/lettore)", r.Header("User-Agent")));
        // un artista solo: una ricerca sola
        Assert.Equal(1, http.Count("/api/search"));
    }

    [Fact]
    public async Task ABrokenWordFileFallsBackToTheLineVersion()
    {
        var http = new MockHTTP();
        var exact = Invented.Record(1, Invented.Song());
        var brokenWords = Invented.Record(31, Invented.Broken()) with { Lyricsfile = Invented.WordFile(Invented.Broken()) };
        http.On("/api/get", body: Invented.Json(exact));
        http.On("/api/search", body: Invented.Json([brokenWords, Invented.Record(20, Invented.Other(1)), Invented.Record(21, Invented.Other(2))]));
        var found = Found(await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));
        Assert.Equal("1", found.Provenance.Version);
        Assert.False(found.Provenance.WordTimingIsReal);
        Assert.True(found.Lyrics?.WordTimingIsReal == false);
    }

    [Fact]
    public async Task ABrokenExactAnswerIsReplacedByAHealthyVersion()
    {
        var http = new MockHTTP();
        http.On("/api/get", body: Invented.Json(Invented.Record(1, Invented.Broken())));
        var copies = Enumerable.Range(10, 5).Select(i => Invented.Record(i, Invented.Broken()));
        http.On("/api/search", body: Invented.Json([.. copies, Invented.Record(20, Invented.Other(1)), Invented.Record(21, Invented.Other(2))]));
        var found = Found(await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));
        Assert.True(found.Provenance.Version == "20" || found.Provenance.Version == "21");
    }

    [Fact]
    public async Task WithoutAnExactAnswerTheBestOfTheSearchIsUsed()
    {
        var http = new MockHTTP();
        http.On("/api/get", status: 404, body: """{"message":"Failed to find specified track","name":"TrackNotFound","statusCode":404}""");
        var far = Invented.Record(40, Invented.Song(), duration: 128.5);
        var near = Invented.Record(41, Invented.Song(), duration: 125.4);
        var other = new LrclibRecord { Id = 42, TrackName = "Luce nera", ArtistName = "Le Onde", Duration = 125, SyncedLyrics = Invented.Lrc(Invented.Song()) };
        http.On("/api/search", body: Invented.Json([far, other, near]));
        var found = Found(await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));
        Assert.Equal("41", found.Provenance.Version);
        Assert.Equal(125.4, found.Provenance.RecordDuration);
        Assert.Equal(36, found.Lyrics?.Lines.Count);
    }

    [Fact]
    public async Task AnExactAnswerWithoutTimesDoesNotHideATimedVersion()
    {
        var http = new MockHTTP();
        var plainOnly = new LrclibRecord { Id = 5, TrackName = "Luce bianca", ArtistName = "Le Onde", Duration = 125, PlainLyrics = "Luce bianca\nsopra i tetti" };
        http.On("/api/get", body: Invented.Json(plainOnly));
        http.On("/api/search", body: Invented.Json([plainOnly, Invented.Record(41, Invented.Song())]));
        var found = Found(await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));
        Assert.Equal("41", found.Provenance.Version);
        Assert.NotNull(found.Lyrics);
    }

    [Fact]
    public async Task PlainTextAndInstrumentalAreToldApart()
    {
        var plainOnly = new LrclibRecord { Id = 5, TrackName = "Luce bianca", ArtistName = "Le Onde", Duration = 125, PlainLyrics = "Luce bianca\nsopra i tetti" };
        var http = new MockHTTP();
        http.On("/api/get", body: Invented.Json(plainOnly));
        http.On("/api/search", body: "[]");
        Assert.Equal(
            new LyricsLookup.Found(new ProvidedLyrics(null, new LyricsProvenance("lrclib", false, "5", 125), Plain: "Luce bianca\nsopra i tetti")),
            await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));

        http = new MockHTTP();
        http.On("/api/get", body: Invented.Json(new LrclibRecord { Id = 6, TrackName = "Luce bianca", ArtistName = "Le Onde", Duration = 125, Instrumental = true }));
        http.On("/api/search", body: "[]");
        var found = Found(await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));
        Assert.True(found.Instrumental && found.Lyrics is null && found.Plain is null);
    }

    [Fact]
    public async Task NothingAndNoAnswerAreDifferentThings()
    {
        var http = new MockHTTP();
        http.On("/api/get", status: 404);
        http.On("/api/search", body: "[]");
        Assert.Equal(LyricsLookup.NotFound, await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));

        // senza rete non si può dire che il testo non c'è
        http = new MockHTTP();
        http.Fail("lrclib.net");
        Assert.Equal(LyricsLookup.Unavailable, await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));

        // il servizio in errore: lo stesso
        http = new MockHTTP();
        http.On("/api/get", status: 503);
        http.On("/api/search", status: 503);
        Assert.Equal(LyricsLookup.Unavailable, await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(query));
    }

    [Fact]
    public async Task SeveralArtistsAreSearchedTogetherAndAlone()
    {
        var http = new MockHTTP();
        http.On("/api/get", status: 404);
        // la versione giusta sta sotto il primo artista da solo
        http.On("/api/search?track_name=Luce%20bianca&artist_name=Le%20Onde%20%26%20Mare", body: "[]");
        http.On("/api/search?track_name=Luce%20bianca&artist_name=Le%20Onde", body: Invented.Json([Invented.Record(41, Invented.Song())]));
        var both = new LyricsQuery("Luce bianca", "Le Onde & Mare", Duration: 125);
        var found = Found(await new LrclibProvider(http.Client, Support.TestIdentity).LookupAsync(both));
        Assert.Equal("41", found.Provenance.Version);
        Assert.Equal(2, http.Count("/api/search"));
    }
}

public sealed class TtmlProviderTests
{
    readonly LyricsQuery query = new("Luce bianca", "Le Onde", "Tetti & cieli", 124.6);

    static string Body(string ttml) => JsonSerializer.Serialize(new Dictionary<string, string> { ["ttml"] = ttml });

    [Fact]
    public async Task TheQuestionCarriesSongArtistAlbumAndWholeSeconds()
    {
        var http = new MockHTTP();
        http.On("/getLyrics", body: Body(DuetTtml));
        var provider = new TtmlLyricsProvider(http.Client, Support.TestIdentity, apiKey: "chiave-di-prova");
        var found = Found(await provider.LookupAsync(query));
        Assert.Equal("ttml", found.Provenance.Provider);
        Assert.True(found.Provenance.WordTimingIsReal);
        Assert.Equal(125.0, found.Provenance.RecordDuration);
        Assert.Equal(16, found.Provenance.Version?.Length);
        Assert.Equal(4, found.Lyrics?.Lines.Count);

        var request = http.Requests.FirstOrDefault();
        Assert.NotNull(request);
        var address = request.Url.AbsoluteUri;
        Assert.StartsWith("https://api.betterlyrics.org/getLyrics?", address);
        Assert.True(address.Contains("s=Luce%20bianca") && address.Contains("a=Le%20Onde"));
        Assert.True(address.Contains("al=Tetti%20%26%20cieli") && address.Contains("d=125"));
        Assert.Equal("chiave-di-prova", request.Header("X-API-Key"));
        Assert.Equal(Support.TestIdentity.UserAgent, request.Header("User-Agent"));
    }

    [Fact]
    public async Task WithoutAKeyNoKeyIsSent()
    {
        var http = new MockHTTP();
        http.On("/getLyrics", body: Body(DuetTtml));
        _ = await new TtmlLyricsProvider(http.Client, Support.TestIdentity).LookupAsync(new LyricsQuery("Luce bianca", "Le Onde"));
        Assert.Null(http.Requests.FirstOrDefault()?.Header("X-API-Key"));
        // senza album né durata quei due pezzi non ci sono
        var address = http.Requests.FirstOrDefault()?.Url.AbsoluteUri ?? "";
        Assert.True(!address.Contains("al=") && !address.Contains("d="));
    }

    [Fact]
    public async Task RefusalsAreNothingAndNeverAnError()
    {
        var cases = new[]
        {
            (401, LyricsLookup.NotFound), (404, LyricsLookup.NotFound), (403, LyricsLookup.NotFound),
            (429, LyricsLookup.Unavailable), (500, LyricsLookup.Unavailable),
        };
        foreach (var (status, expected) in cases)
        {
            var http = new MockHTTP();
            http.On("/getLyrics", status: status, body: """{"error":"API key required","message":"Uncached queries require a valid API key via X-API-Key header"}""");
            Assert.Equal(expected, await new TtmlLyricsProvider(http.Client, Support.TestIdentity).LookupAsync(query));
        }
        var down = new MockHTTP();
        down.Fail("/getLyrics");
        Assert.Equal(LyricsLookup.Unavailable, await new TtmlLyricsProvider(down.Client, Support.TestIdentity).LookupAsync(query));
        // una risposta buona ma senza testo, o con un testo che non si legge
        var empty = new MockHTTP();
        empty.On("/getLyrics", body: "{}");
        Assert.Equal(LyricsLookup.NotFound, await new TtmlLyricsProvider(empty.Client, Support.TestIdentity).LookupAsync(query));
        var broken = new MockHTTP();
        broken.On("/getLyrics", body: Body("<tt><body><p begin=\"1\">tagliato"));
        Assert.Equal(LyricsLookup.NotFound, await new TtmlLyricsProvider(broken.Client, Support.TestIdentity).LookupAsync(query));
    }
}

public sealed class LyricsServiceOnTheNetworkTests
{
    [Fact]
    public async Task TheSecondSourceIsAskedOnlyWhenTheFirstHasNoRealWords()
    {
        // lrclib ha solo le righe: si chiede anche il TTML, che ha le parole
        var http = new MockHTTP();
        http.On("/api/get", body: Invented.Json(Invented.Record(1, Invented.Song())));
        http.On("/api/search", body: "[]");
        http.On("/getLyrics", body: JsonSerializer.Serialize(new Dictionary<string, string> { ["ttml"] = DuetTtml }));
        var answer = await new LyricsService(http.Client, Support.TestIdentity).LyricsAsync(TestTrack);
        Assert.Equal("ttml", answer.Provenance?.Provider);
        Assert.Equal(1, http.Count("/getLyrics"));

        // lrclib ha il file delle parole: il TTML non si chiede
        http = new MockHTTP();
        var worded = Invented.Record(1, Invented.Song()) with { Lyricsfile = WordFile };
        http.On("/api/get", body: Invented.Json(worded));
        http.On("/api/search", body: "[]");
        http.On("/getLyrics", body: JsonSerializer.Serialize(new Dictionary<string, string> { ["ttml"] = DuetTtml }));
        answer = await new LyricsService(http.Client, Support.TestIdentity).LyricsAsync(TestTrack);
        Assert.Equal("lrclib", answer.Provenance?.Provider);
        Assert.True(answer.Provenance?.WordTimingIsReal == true);
        Assert.Equal(0, http.Count("/getLyrics"));

        // il TTML risponde 401: restano le righe di lrclib
        http = new MockHTTP();
        http.On("/api/get", body: Invented.Json(Invented.Record(1, Invented.Song())));
        http.On("/api/search", body: "[]");
        http.On("/getLyrics", status: 401);
        answer = await new LyricsService(http.Client, Support.TestIdentity).LyricsAsync(TestTrack);
        Assert.Equal("lrclib", answer.Provenance?.Provider);
        Assert.True(answer.Lyrics?.WordTimingIsReal == false);
    }
}
