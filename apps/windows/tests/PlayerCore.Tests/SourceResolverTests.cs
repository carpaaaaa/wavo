// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/SourceResolverTests.swift.
using System.Diagnostics;
using System.Text.Json;
using PlayerModels;

namespace PlayerCore.Tests;

/// <summary>
/// Una sorgente finta. È fatta fuori dal modulo, come quelle che l'app registrerà (i file sul disco, per dire): le basta
/// rispettare <see cref="IPlaybackSource"/>.
/// </summary>
file sealed class FakeSource(string id, bool isPreviewOnly = false, bool has = true, bool fails = false, double delay = 0,
    bool remembers = false) : PlaybackSource
{
    public override string Id => id;
    public override string DisplayName => id.ToUpperInvariant();
    public override bool IsPreviewOnly => isPreviewOnly;
    public Counter Asked { get; } = new();

    Playable Audio => new() { Url = new Uri($"https://{id}.example.org/audio.mp3"), SourceId = id };

    public override async Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default)
    {
        Asked.Hit("resolve");
        if (delay > 0) await Task.Delay(TimeSpan.FromSeconds(delay), cancellationToken);
        if (fails) throw HttpError.Status(500);
        return has ? Audio : null;
    }

    public override Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default)
    {
        Asked.Hit("search");
        if (fails) throw HttpError.Status(500);
        return Task.FromResult<IReadOnlyList<Track>>(has ? [Invented.Track($"Da {id}")] : []);
    }

    public override string? Reference(Playable playable) => remembers ? $"rif-{id}" : null;

    public override Task<Playable?> PlayableAsync(string reference, Track track, CancellationToken cancellationToken = default)
    {
        Asked.Hit($"reference {reference}");
        return Task.FromResult(has ? Audio : null);
    }
}

/// <summary>Una sorgente che prima non ha il brano e poi sì.</summary>
file sealed class LateSource(int from) : PlaybackSource
{
    public override string Id => "tardi";
    public override string DisplayName => "Tardi";
    public Counter Asked { get; } = new();

    public override Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default) =>
        Task.FromResult(Asked.Hit() >= from ? new Playable { Url = new Uri("https://tardi.example.org/a.mp3"), SourceId = Id } : null);
}

public class SourceResolverTests
{
    static readonly Track track = Invented.Track(isrc: "ITABC2600001");

    static SourceResolver.Attempt Attempt(string sourceId, SourceResolver.Outcome outcome) => new(sourceId, outcome);

    [Fact]
    public async Task SourcesAreAskedInOrderAndTheAnswerSaysWhoAnswered()
    {
        FakeSource a = new("a", has: false), b = new("b"), c = new("c");
        var resolution = await new SourceResolver([a, b, c]).ResolveAsync(track);
        Assert.Equal("https://b.example.org/audio.mp3", resolution.Playable?.Url.AbsoluteUri);
        Assert.True(resolution.SourceId == "b" && resolution.SourceName == "B");
        Assert.True(!resolution.IsPreview && !resolution.FromMemory);
        Assert.Equal([Attempt("a", SourceResolver.Outcome.NotFound), Attempt("b", SourceResolver.Outcome.Found)], resolution.Attempts);
        // la terza non è stata disturbata
        Assert.Equal(0, c.Asked.Value);
    }

    [Fact]
    public async Task NobodyHasIt()
    {
        FakeSource a = new("a", has: false), b = new("b", has: false);
        var resolution = await new SourceResolver([a, b]).ResolveAsync(track);
        Assert.True(resolution.Playable is null && resolution.SourceId is null);
        Assert.Equal([SourceResolver.Outcome.NotFound, SourceResolver.Outcome.NotFound], resolution.Attempts.Select(x => x.Outcome));
        Assert.Null((await new SourceResolver().ResolveAsync(track)).Playable);
    }

    [Fact]
    public async Task TheUserChoosesOrderAndWhichAreOn()
    {
        FakeSource a = new("a"), b = new("b"), c = new("c");
        var resolver = new SourceResolver([a, b, c]);
        resolver.SetOrder(["c", "a"]);
        Assert.Equal(["c", "a", "b"], resolver.List().Select(s => s.Id));
        Assert.Equal("c", (await resolver.ResolveAsync(track)).SourceId);

        resolver.SetEnabled(false, "c");
        resolver.Forget(track);
        Assert.Equal("a", (await resolver.ResolveAsync(track)).SourceId);
        Assert.True(resolver.List().FirstOrDefault()?.IsEnabled == false);

        // le scelte si salvano e si rimettono
        var settings = resolver.CurrentSettings;
        Assert.Equal(new SourceResolver.Settings(["c", "a", "b"], new HashSet<string> { "c" }), settings);
        var data = JsonSerializer.SerializeToUtf8Bytes(settings, PlayerModels.Json.Options);
        var again = new SourceResolver([a, b, c]);
        again.Apply(JsonSerializer.Deserialize<SourceResolver.Settings>(data, PlayerModels.Json.Options) ?? new());
        Assert.Equal(settings, again.CurrentSettings);
        Assert.Equal("a", (await again.ResolveAsync(track)).SourceId);
    }

    [Fact]
    public async Task PreviewsAlwaysGoLastAndAreFlagged()
    {
        // l'anteprima è registrata per prima, e la sorgente si dimentica pure di dirlo nell'audio
        FakeSource preview = new("anteprima", isPreviewOnly: true), full = new("intero");
        var resolver = new SourceResolver([preview, full]);
        Assert.Equal(["intero", "anteprima"], resolver.List().Select(s => s.Id));
        var whole = await resolver.ResolveAsync(track);
        Assert.True(whole.SourceId == "intero" && !whole.IsPreview);
        Assert.Equal(0, preview.Asked.Value);

        // anche se l'utente la mette in cima
        resolver.SetOrder(["anteprima", "intero"]);
        Assert.Equal(["intero", "anteprima"], resolver.List().Select(s => s.Id));

        // quando l'intero non c'è arriva l'anteprima, e la risposta lo dice
        var only = await new SourceResolver([preview, new FakeSource("intero", has: false)]).ResolveAsync(track);
        Assert.Equal("anteprima", only.SourceId);
        Assert.True(only.IsPreview && only.Playable?.IsPreview == true);
    }

    [Fact]
    public async Task ASourceRegisteredFromOutsideIsUsed()
    {
        var resolver = new SourceResolver([new FakeSource("a", has: false)]);
        Assert.Null((await resolver.ResolveAsync(track)).Playable);
        // l'app aggiunge la sua (i file sul disco), davanti a tutte
        resolver.Register(new FakeSource("locale"), 0);
        Assert.Equal(["locale", "a"], resolver.List().Select(s => s.Id));
        Assert.Equal("locale", (await resolver.ResolveAsync(track)).SourceId);
        // una con lo stesso nome prende il posto di quella di prima, senza doppioni
        resolver.Register(new FakeSource("locale", has: false));
        Assert.Equal(["locale", "a"], resolver.List().Select(s => s.Id));
        resolver.Unregister("locale");
        Assert.Equal(["a"], resolver.List().Select(s => s.Id));
    }

    [Fact]
    public async Task WhoAnsweredIsRememberedOnDisk()
    {
        var directory = Support.TemporaryDirectory();
        FakeSource a = new("a", has: false), b = new("b", remembers: true);
        _ = await new SourceResolver([a, b], cacheDirectory: directory).ResolveAsync(track);
        Assert.True(a.Asked.Value == 1 && b.Asked.Log.SequenceEqual(["resolve"]));

        // un'altra sessione: si va dritti da chi aveva risposto, col suo riferimento, senza cercare
        var later = await new SourceResolver([a, b], cacheDirectory: directory).ResolveAsync(track);
        Assert.True(later.SourceId == "b" && later.FromMemory);
        Assert.Equal([Attempt("b", SourceResolver.Outcome.Found)], later.Attempts);
        Assert.Equal(1, a.Asked.Value);
        Assert.Equal(["resolve", "reference rif-b"], b.Asked.Log);

        // il file dice chiave → sorgente e riferimento
        var saved = DiskJson.Read<SourceResolver.Memory>(Path.Combine(directory, "sources-memory.json"));
        Assert.Equal("b", saved?.Successes.GetValueOrDefault("isrc:ITABC2600001")?.Source);
        Assert.Equal("rif-b", saved?.Successes.GetValueOrDefault("isrc:ITABC2600001")?.Reference);
    }

    [Fact]
    public async Task ARememberedSourceThatLostTheTrackIsForgotten()
    {
        var directory = Support.TemporaryDirectory();
        _ = await new SourceResolver([new FakeSource("a", has: false), new FakeSource("b", remembers: true)], cacheDirectory: directory).ResolveAsync(track);
        // la volta dopo «b» non ce l'ha più, e «c» sì
        FakeSource b = new("b", has: false, remembers: true), c = new("c");
        var resolution = await new SourceResolver([new FakeSource("a", has: false), b, c], cacheDirectory: directory).ResolveAsync(track);
        Assert.True(resolution.SourceId == "c" && !resolution.FromMemory);
        // «b» è stata provata (riferimento, poi ricerca) e ha detto di no; «a» aveva già detto di no da poco
        Assert.Equal(["reference rif-b", "resolve"], b.Asked.Log);
        Assert.Equal([Attempt("b", SourceResolver.Outcome.NotFound), Attempt("a", SourceResolver.Outcome.Skipped), Attempt("c", SourceResolver.Outcome.Found)],
            resolution.Attempts);
    }

    [Fact]
    public async Task SuccessesLastThirtyDays()
    {
        var directory = Support.TemporaryDirectory();
        var clock = new FakeClock(1_800_000_000);
        FakeSource a = new("a", has: false), b = new("b");
        SourceResolver Resolver() => new([a, b], cacheDirectory: directory, now: clock.Date);
        _ = await Resolver().ResolveAsync(track);
        clock.Advance(29 * 24 * 3600);
        Assert.True((await Resolver().ResolveAsync(track)).FromMemory);
        Assert.Equal(1, a.Asked.Value);
        // dopo trenta giorni si ricomincia da capo
        clock.Advance(31 * 24 * 3600);
        var fresh = await Resolver().ResolveAsync(track);
        Assert.True(!fresh.FromMemory && fresh.SourceId == "b");
        Assert.Equal(2, a.Asked.Value);
    }

    [Fact]
    public async Task ANoIsRememberedForSixHours()
    {
        var directory = Support.TemporaryDirectory();
        var clock = new FakeClock(1_800_000_000);
        var a = new LateSource(from: 2);
        var preview = new FakeSource("anteprima", isPreviewOnly: true);
        SourceResolver Resolver() => new([a, preview], cacheDirectory: directory, now: clock.Date);

        // «tardi» non ce l'ha: si ripiega sull'anteprima
        Assert.Equal("anteprima", (await Resolver().ResolveAsync(track)).SourceId);
        Assert.Equal(1, a.Asked.Value);
        // cinque ore dopo, anche da un'altra sessione, non la si disturba di nuovo
        clock.Advance(5 * 3600);
        var second = await Resolver().ResolveAsync(track);
        Assert.Equal([Attempt("tardi", SourceResolver.Outcome.Skipped), Attempt("anteprima", SourceResolver.Outcome.Found)], second.Attempts);
        Assert.Equal(1, a.Asked.Value);
        // sette ore dopo sì: e ora il brano intero c'è, e passa davanti all'anteprima ricordata
        clock.Advance(2 * 3600);
        var third = await Resolver().ResolveAsync(track);
        Assert.True(third.SourceId == "tardi" && !third.IsPreview);
        Assert.Equal(2, a.Asked.Value);
    }

    [Fact]
    public async Task ASlowSourceDoesNotHoldTheOthers()
    {
        FakeSource slow = new("lenta", delay: 5), quick = new("svelta");
        var resolver = new SourceResolver([slow, quick], timeout: 0.05);
        var began = Stopwatch.StartNew();
        var resolution = await resolver.ResolveAsync(track);
        Assert.True(began.Elapsed.TotalSeconds < 2);
        Assert.Equal("svelta", resolution.SourceId);
        Assert.Equal([Attempt("lenta", SourceResolver.Outcome.TimedOut), Attempt("svelta", SourceResolver.Outcome.Found)], resolution.Attempts);
    }

    [Fact]
    public async Task ErrorsAreRememberedOnlyBriefly()
    {
        var clock = new FakeClock(1_800_000_000);
        FakeSource broken = new("rotta", fails: true), empty = new("vuota", has: false);
        var resolver = new SourceResolver([broken, empty], now: clock.Date);
        Assert.Equal([SourceResolver.Outcome.Failed, SourceResolver.Outcome.NotFound], (await resolver.ResolveAsync(track)).Attempts.Select(x => x.Outcome));
        // subito dopo non la si richiede (di solito è la rete), ma dopo due minuti sì: un errore non vale un «no»
        Assert.Equal([SourceResolver.Outcome.Skipped, SourceResolver.Outcome.Skipped], (await resolver.ResolveAsync(track)).Attempts.Select(x => x.Outcome));
        Assert.Equal(1, broken.Asked.Value);
        clock.Advance(121);
        Assert.Equal([SourceResolver.Outcome.Failed, SourceResolver.Outcome.Skipped], (await resolver.ResolveAsync(track)).Attempts.Select(x => x.Outcome));
        Assert.Equal(2, broken.Asked.Value);
    }

    [Fact]
    public async Task ErrorsAreNotWrittenToDisk()
    {
        var directory = Support.TemporaryDirectory();
        var broken = new FakeSource("rotta", fails: true);
        _ = await new SourceResolver([broken], cacheDirectory: directory).ResolveAsync(track);
        // un'altra sessione la prova di nuovo
        Assert.Equal([SourceResolver.Outcome.Failed],
            (await new SourceResolver([broken], cacheDirectory: directory).ResolveAsync(track)).Attempts.Select(x => x.Outcome));
        Assert.Equal(2, broken.Asked.Value);
    }

    [Fact]
    public async Task TwoRequestsForTheSameTrackShareOneSearch()
    {
        var slow = new FakeSource("a", delay: 0.15);
        var resolver = new SourceResolver([slow]);
        var first = resolver.ResolveAsync(track);
        var second = resolver.ResolveAsync(track);
        var (x, y) = (await first, await second);
        Assert.True(x == y && x.SourceId == "a");
        Assert.Equal(1, slow.Asked.Value);
    }

    [Fact]
    public async Task ForgetAsksEveryoneAgain()
    {
        FakeSource a = new("a", has: false), b = new("b");
        var resolver = new SourceResolver([a, b]);
        _ = await resolver.ResolveAsync(track);
        _ = await resolver.ResolveAsync(track);
        Assert.Equal(1, a.Asked.Value);
        resolver.Forget(track);
        _ = await resolver.ResolveAsync(track);
        Assert.Equal(2, a.Asked.Value);
    }

    [Fact]
    public async Task ForgetErrorsAsksTheBrokenSourceAgainButNotTheOnesThatSaidNo()
    {
        // chi preme play di nuovo vuole che si riprovi subito: l'errore di un minuto fa non deve contare, il «non ce l'ho» sì
        FakeSource broken = new("rotta", fails: true), no = new("no", has: false);
        var resolver = new SourceResolver([broken, no]);
        _ = await resolver.ResolveAsync(track);
        var second = await resolver.ResolveAsync(track);
        Assert.Equal([SourceResolver.Outcome.Skipped, SourceResolver.Outcome.Skipped], second.Attempts.Select(x => x.Outcome));
        resolver.ForgetErrors(track);
        var third = await resolver.ResolveAsync(track);
        Assert.Equal([SourceResolver.Outcome.Failed, SourceResolver.Outcome.Skipped], third.Attempts.Select(x => x.Outcome));
        Assert.Equal(2, broken.Asked.Value);
        Assert.Equal(1, no.Asked.Value);
    }

    [Fact]
    public async Task SearchGoesThroughTheSourcesWithACatalogue()
    {
        FakeSource a = new("a"), empty = new("vuota", has: false), broken = new("rotta", fails: true);
        FakeSource preview = new("anteprima", isPreviewOnly: true), off = new("spenta");
        var resolver = new SourceResolver([preview, broken, a, empty, off]);
        resolver.SetEnabled(false, "spenta");
        var results = await resolver.SearchAsync("luce", 5);
        // solo chi ha risposto qualcosa: non le rotte, non le vuote, non le spente, non le anteprime
        Assert.Equal(["a"], results.Select(r => r.Source.Id));
        Assert.Equal(["Da a"], results.FirstOrDefault().Tracks?.Select(t => t.Title) ?? []);
        Assert.True(preview.Asked.Value == 0 && off.Asked.Value == 0);
    }
}
