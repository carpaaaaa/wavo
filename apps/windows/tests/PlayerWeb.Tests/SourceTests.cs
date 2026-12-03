// Traduzione di Packages/PlayerWeb/Tests/PlayerWebTests/SourceTests.swift.
using PlayerModels;
using PlayerWeb;

namespace PlayerWeb.Tests;

public class SourceTests
{
    internal static readonly Track Bohemian = new()
    {
        Key = "isrc:GBUM71029604", Title = "Bohemian Rhapsody - Remastered 2011", Artists = [new ArtistRef("Queen")],
        Album = new AlbumRef("A Night At The Opera"), DurationMs = 354_000, Isrc = "GBUM71029604",
    };

    static Track T(string key, string title, string artist, int? ms = null, Dictionary<string, string>? refs = null) =>
        new() { Key = key, Title = title, Artists = [new ArtistRef(artist)], DurationMs = ms, Refs = refs ?? new Dictionary<string, string>() };

    [Fact]
    public void IlRiscontroSceglieLaRegistrazioneGiusta()
    {
        var rows = WebSearchParser.Songs(Fixture.Text("search-songs"));
        Assert.Equal("BSTsnWoslP4", YouTubeMusicSource.Pick(Bohemian, rows)?.VideoId);
        // dal vivo non è lo stesso brano, e «God Save the Queen» non è i Queen
        Assert.Null(YouTubeMusicSource.Pick(T("h:1", "Bohemian Rhapsody (Live)", "Queen", 336_000), rows));
        // una durata lontana non passa anche con titolo e artista uguali
        Assert.Null(YouTubeMusicSource.Pick(T("h:2", "Bohemian Rhapsody", "Queen", 180_000), rows));
        Assert.Null(YouTubeMusicSource.Pick(T("h:3", "Paranoid Android", "Radiohead", 387_000), rows));
        Assert.Null(YouTubeMusicSource.Pick(Bohemian, []));
    }

    [Fact]
    public void LeParoleDellaRicerca()
    {
        Assert.Equal("Bohemian Rhapsody Queen", YouTubeMusicSource.Query(Bohemian));
        var feat = T("h:4", "Get Lucky (feat. Pharrell Williams)", "Daft Punk & Pharrell Williams");
        Assert.Equal("Get Lucky Daft Punk", YouTubeMusicSource.Query(feat));
    }

    [Fact]
    public async Task RisolveESeLoRicorda()
    {
        var transport = new FakeTransport([Fixture.Text("search-songs")]);
        using var dir = new TempDir();
        var source = new YouTubeMusicSource(transport, dir.Path);
        var playable = await source.ResolveAsync(Bohemian);
        Assert.NotNull(playable);
        Assert.Equal("https://music.youtube.com/watch?v=BSTsnWoslP4", playable.Url.AbsoluteUri);
        Assert.Equal("youtube", playable.SourceId);
        Assert.Equal(355_000, playable.DurationMs);
        Assert.False(playable.IsPreview);
        Assert.Equal("BSTsnWoslP4", source.Reference(playable));
        Assert.Equal(1, transport.CallCount);
        Assert.Equal("Bohemian Rhapsody Queen", transport.Calls[0].Query);
        Assert.Equal(WebSearchParser.KnownSongsParams, transport.Calls[0].Params);
        // la seconda volta non si cerca: nemmeno da una sorgente nuova che legge lo stesso file
        await source.ResolveAsync(Bohemian);
        var again = new YouTubeMusicSource(transport, dir.Path);
        Assert.Equal(playable.Url, (await again.ResolveAsync(Bohemian))?.Url);
        Assert.Equal(1, transport.CallCount);
        Assert.True(File.Exists(Path.Combine(dir.Path, WebResolutionCache.FileName)));
    }

    [Fact]
    public async Task NonTrovatoSiRicordaEDàNull()
    {
        var transport = new FakeTransport([Fixture.Text("search-songs")]);
        using var dir = new TempDir();
        var source = new YouTubeMusicSource(transport, dir.Path);
        var other = T("h:3", "Paranoid Android", "Radiohead", 387_000);
        Assert.Null(await source.ResolveAsync(other));
        // prima di dire «non c'è» si guardano anche le altre versioni; poi non si cerca più
        var calls = transport.CallCount;
        Assert.True(calls > 1);
        Assert.Null(await source.ResolveAsync(other));
        Assert.Equal(calls, transport.CallCount);
        source.Forget(other);
        await source.ResolveAsync(other);
        Assert.True(transport.CallCount > calls);
    }

    [Fact]
    public async Task UnBranoDelSitoNonSiCerca()
    {
        var transport = new FakeTransport();
        using var dir = new TempDir();
        var source = new YouTubeMusicSource(transport, dir.Path);
        var own = T("yt:BSTsnWoslP4", "Bohemian Rhapsody", "Queen", 355_000, new() { ["youtube"] = "BSTsnWoslP4" });
        Assert.Equal(WebSite.Watch("BSTsnWoslP4"), (await source.ResolveAsync(own))?.Url);
        var byKey = T("yt:xQQxllqJXLc", "I Want To Break Free", "Queen");
        Assert.Equal(WebSite.Watch("xQQxllqJXLc"), (await source.ResolveAsync(byKey))?.Url);
        Assert.Equal("youtube", (await source.PlayableAsync("xQQxllqJXLc", byKey))?.SourceId);
        Assert.Null(await source.PlayableAsync("non valido", byKey));
        Assert.Equal(0, transport.CallCount);
    }

    [Fact]
    public async Task LaRicercaDàBraniConLaChiaveDelSito()
    {
        var transport = new FakeTransport([Fixture.Text("search-songs")]);
        using var dir = new TempDir();
        var source = new YouTubeMusicSource(transport, dir.Path);
        var tracks = await source.SearchAsync("  Queen Bohemian Rhapsody ", 3);
        Assert.Equal(3, tracks.Count);
        Assert.Equal(["yt:BSTsnWoslP4", "yt:xQQxllqJXLc", "yt:CbSpT4ROVu0"], tracks.Select(t => t.Key));
        Assert.All(tracks, t => Assert.True(t.Refs.ContainsKey("youtube") && t.DurationMs is not null));
        Assert.Equal("Queen Bohemian Rhapsody", transport.Calls[0].Query);
        Assert.Empty(await source.SearchAsync("   ", 3));
        Assert.Equal(1, transport.CallCount);
    }

    [Fact]
    public async Task SeIlFiltroÈCambiatoSiRiprovaConQuelloNuovo()
    {
        // una risposta senza righe che propone un altro filtro per i brani, poi quella buona
        const string changed = """{"contents":{"tabbedSearchResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[],"header":{"chipCloudRenderer":{"chips":[{"chipCloudChipRenderer":{"navigationEndpoint":{"searchEndpoint":{"query":"x","params":"EgWKAQIIAWoNUOVO"}}}}]}}}}}}]}}}""";
        var transport = new FakeTransport([changed, Fixture.Text("search-songs")]);
        using var dir = new TempDir();
        var clock = new FakeClock();
        var throttle = new WebSearchThrottle(now: () => clock.Now, sleep: clock.Sleep);
        var source = new YouTubeMusicSource(transport, dir.Path, throttle: throttle);
        var tracks = await source.SearchAsync("Queen", 2);
        Assert.Equal(2, tracks.Count);
        Assert.Equal([WebSearchParser.KnownSongsParams, "EgWKAQIIAWoNUOVO"], transport.Calls.Select(c => c.Params));
        // e da lì in poi usa quello nuovo
        await source.SearchAsync("Queen", 1);
        Assert.Equal("EgWKAQIIAWoNUOVO", transport.Calls[^1].Params);
    }

    [Fact]
    public async Task GliErroriPassanoEFannoAspettare()
    {
        var transport = new FakeTransport(failure: WebSearchException.HttpStatus(429));
        using var dir = new TempDir();
        var clock = new FakeClock();
        var throttle = new WebSearchThrottle(now: () => clock.Now, sleep: clock.Sleep);
        var source = new YouTubeMusicSource(transport, dir.Path, throttle: throttle);
        var error = await Assert.ThrowsAsync<WebSearchException>(() => source.SearchAsync("Queen", 1));
        Assert.True(error.Same(WebSearchException.HttpStatus(429)));
        Assert.Equal(1, throttle.CurrentBackoff);
        // un errore non si ricorda come «non c'è»
        transport.Failure = null;
        await source.ResolveAsync(Bohemian);
    }
}

public class ThrottleTests
{
    [Fact]
    public async Task DueAlSecondo()
    {
        var clock = new FakeClock();
        var throttle = new WebSearchThrottle(0.5, () => clock.Now, clock.Sleep);
        await throttle.TurnAsync();
        await throttle.TurnAsync();
        await throttle.TurnAsync();
        // la prima passa subito, le altre aspettano mezzo secondo ciascuna
        Assert.Equal(2, clock.Slept.Count);
        Assert.All(clock.Slept, s => Assert.True(Math.Abs(s - 0.5) < 1e-9));
        clock.Advance(5);
        await throttle.TurnAsync();
        Assert.Equal(2, clock.Slept.Count);
    }

    [Fact]
    public async Task DopoGliErroriSiAspettaSemprePiù()
    {
        var clock = new FakeClock();
        var throttle = new WebSearchThrottle(0.5, () => clock.Now, clock.Sleep);
        throttle.Failed();
        Assert.Equal(1, throttle.CurrentBackoff);
        await throttle.TurnAsync();
        Assert.Equal(1, clock.Slept[^1]);
        throttle.Failed();
        throttle.Failed();
        // tre errori di fila: quattro secondi, più della pazienza. Si dice subito che è presto.
        Assert.Equal(4, throttle.CurrentBackoff);
        await Assert.ThrowsAsync<WebSearchException>(throttle.TurnAsync);
        for (var i = 0; i < 10; i++) throttle.Failed();
        Assert.Equal(60, throttle.CurrentBackoff);
        throttle.Succeeded();
        Assert.Equal(0, throttle.CurrentBackoff);
    }
}

public class ResolutionCacheTests
{
    [Fact]
    public void ScriveRileggeEScade()
    {
        using var dir = new TempDir();
        var clock = new FakeClock(1_800_000_000);
        DateTimeOffset Now() => DateTimeOffset.UnixEpoch.AddSeconds(clock.Now);
        var cache = new WebResolutionCache(dir.Path, Now);
        Assert.Equal(WebResolutionCache.Lookup.Unknown, cache.Find("isrc:A"));
        cache.Store("isrc:A", "BSTsnWoslP4", 355_000);
        cache.StoreMissing("isrc:B");
        Assert.Equal(WebResolutionCache.Lookup.Found("BSTsnWoslP4", 355_000), cache.Find("isrc:A"));
        Assert.Equal(WebResolutionCache.Lookup.Missing, cache.Find("isrc:B"));

        // un'altra memoria sullo stesso file vede le stesse cose
        var reopened = new WebResolutionCache(dir.Path, Now);
        Assert.Equal(WebResolutionCache.Lookup.Found("BSTsnWoslP4", 355_000), reopened.Find("isrc:A"));
        Assert.Equal(2, reopened.Count);

        // «non c'è» vale una settimana, «c'è» sei mesi
        clock.Advance(8 * 86_400);
        Assert.Equal(WebResolutionCache.Lookup.Unknown, reopened.Find("isrc:B"));
        Assert.Equal(WebResolutionCache.Lookup.Found("BSTsnWoslP4", 355_000), reopened.Find("isrc:A"));
        clock.Advance(200 * 86_400);
        Assert.Equal(WebResolutionCache.Lookup.Unknown, reopened.Find("isrc:A"));

        reopened.Forget("isrc:A");
        Assert.Equal(1, reopened.Count);
    }

    [Fact]
    public void INonCeVecchiSiRiprovanoELeVersioniScelteSiRicordano()
    {
        using var dir = new TempDir();
        var clock = new FakeClock(WebResolutionCache.MissingValidSince - 86_400);
        DateTimeOffset Now() => DateTimeOffset.UnixEpoch.AddSeconds(clock.Now);
        var cache = new WebResolutionCache(dir.Path, Now);
        // un «non c'è» di quando la ricerca non provava le altre versioni non vale più: si cerca di nuovo
        cache.StoreMissing("isrc:B");
        clock.Advance(2 * 86_400);
        Assert.Equal(WebResolutionCache.Lookup.Unknown, cache.Find("isrc:B"));
        cache.StoreMissing("isrc:B");
        Assert.Equal(WebResolutionCache.Lookup.Missing, cache.Find("isrc:B"));
        // una versione scelta si ricorda come tale, anche riaprendo il file; quella trovata dalla ricerca no
        cache.Store("isrc:A", "BSTsnWoslP4", 355_000, alternate: true);
        cache.Store("isrc:C", "xG16sdjLtc0", null);
        Assert.True(cache.IsAlternate("isrc:A"));
        Assert.False(cache.IsAlternate("isrc:C"));
        Assert.True(new WebResolutionCache(dir.Path, Now).IsAlternate("isrc:A"));
        Assert.Equal(WebResolutionCache.Lookup.Found("BSTsnWoslP4", 355_000), cache.Find("isrc:A"));
    }

    [Fact]
    public void UnFileRovinatoRiparteDaVuoto()
    {
        using var dir = new TempDir();
        File.WriteAllText(Path.Combine(dir.Path, WebResolutionCache.FileName), "{ rotto");
        var cache = new WebResolutionCache(dir.Path);
        Assert.Equal(WebResolutionCache.Lookup.Unknown, cache.Find("x"));
        cache.Store("x", "BSTsnWoslP4", null);
        Assert.Equal(WebResolutionCache.Lookup.Found("BSTsnWoslP4", null), cache.Find("x"));
        var text = File.ReadAllText(Path.Combine(dir.Path, WebResolutionCache.FileName));
        Assert.Contains("\"videoID\":\"BSTsnWoslP4\"", text);
    }

    // Altre versioni

    static WebSongRow Row(string id, string title, string artist, string kind, int? ms = null) =>
        new() { VideoId = id, Title = title, Artists = [new ArtistRef(artist)], DurationMs = ms, Kind = kind };

    static readonly Track Gold = new() { Key = "isrc:QZES51841180", Title = "Gxldchainnn", Artists = [new ArtistRef("Radical")], DurationMs = 132_000 };

    [Fact]
    public void LeVersioniMostranoLeUploadEScartanoQuelloCheNonCentra()
    {
        WebSongRow[] rows =
        [
            Row("AAAAAAAAAAA", "Radical - Gxldchainnn {slowed + reverb}", "Frank", "MUSIC_VIDEO_TYPE_UGC"),
            Row("BBBBBBBBBBB", "*radical - gxldchain*", "Cxps Trxsh", "MUSIC_VIDEO_TYPE_UGC"),
            Row("CCCCCCCCCCC", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_UGC"),
            Row("DDDDDDDDDDD", "YOUNG RADICAL - GXLDCHAINNN [INSTRUMENTAL]", "prometazina", "MUSIC_VIDEO_TYPE_UGC"),
            Row("EEEEEEEEEEE", "Gold Chain", "HideNF", "MUSIC_VIDEO_TYPE_ATV"),
            Row("FFFFFFFFFFF", "Gxldchainnn", "Altro Artista", "MUSIC_VIDEO_TYPE_ATV"),
            Row("GGGGGGGGGGG", "Gxldchainnn (10 HOURS)", "Radical", "MUSIC_VIDEO_TYPE_UGC", 36_000_000),
        ];
        var found = YouTubeMusicSource.RankVersions(rows, Gold, 8);
        // quella senza parole di un'altra versione prima; poi la rallentata (è la stessa canzone cambiata) e per ultima la
        // strumentale (senza la voce non è più quella canzone); il resto fuori
        Assert.Equal(["CCCCCCCCCCC", "AAAAAAAAAAA", "DDDDDDDDDDD"], found.Select(v => v.VideoId));
        Assert.All(found, v => Assert.False(v.IsOfficial));
    }

    [Fact]
    public void LeUfficialiVannoPrimaDelleUpload()
    {
        WebSongRow[] rows =
        [
            Row("AAAAAAAAAAA", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_UGC"),
            Row("BBBBBBBBBBB", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC", 133_000),
            Row("AAAAAAAAAAA", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_ATV"),
        ];
        var found = YouTubeMusicSource.RankVersions(rows, Gold, 8);
        // lo stesso video non compare due volte, e l'ufficiale è il primo
        Assert.Equal(["BBBBBBBBBBB", "AAAAAAAAAAA"], found.Select(v => v.VideoId));
        Assert.True(found[0].IsOfficial);
        Assert.Single(YouTubeMusicSource.RankVersions(rows, Gold, 1));
    }

    [Fact]
    public void RigheSenzaTipoNonSonoVersioni()
    {
        // un podcast o una recensione non ha il tipo del video: non è una versione del brano
        WebSongRow[] rows = [new() { VideoId = "AAAAAAAAAAA", Title = "Gxldchainnn recensione", Artists = [new ArtistRef("Radical")] }];
        Assert.Empty(YouTubeMusicSource.RankVersions(rows, Gold, 8));
    }

    [Fact]
    public void SiSuonaDaSolaSoloUnaVersioneQuasiCertamenteQuella()
    {
        // né un caricamento senza durata, né una versione ritoccata, né una durata lontana: meglio far scegliere
        WebSongRow[] dubbie =
        [
            Row("AAAAAAAAAAA", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_UGC"),
            Row("BBBBBBBBBBB", "Gxldchainnn (slowed)", "Radical", "MUSIC_VIDEO_TYPE_ATV", 132_000),
            Row("CCCCCCCCCCC", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_UGC", 180_000),
            Row("DDDDDDDDDDD", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_ATV", 160_000),
        ];
        Assert.Null(YouTubeMusicSource.PickAlternate(dubbie, Gold));
        // un caricamento con la durata quasi identica sì
        WebSongRow[] upload = [.. dubbie, Row("EEEEEEEEEEE", "Radical - Gxldchainnn", "Qualcuno", "MUSIC_VIDEO_TYPE_UGC", 130_500)];
        Assert.Equal("EEEEEEEEEEE", YouTubeMusicSource.PickAlternate(upload, Gold)?.VideoId);
        // e un'ufficiale con la durata vicina viene prima di tutte
        WebSongRow[] ufficiale = [.. upload, Row("FFFFFFFFFFF", "Gxldchainnn", "Radical", "MUSIC_VIDEO_TYPE_OMV", 141_000)];
        Assert.Equal("FFFFFFFFFFF", YouTubeMusicSource.PickAlternate(ufficiale, Gold)?.VideoId);
    }

    [Fact]
    public async Task SeLaRicercaStrettaNonTrovaSuonaLaVersioneIntera()
    {
        // la ricerca dei brani non ha niente; quella senza filtro ha la traccia ufficiale: suona quella, non l'anteprima
        var transport = new FakeTransport(["{}", Fixture.Text("search-plain")]);
        using var dir = new TempDir();
        var source = new YouTubeMusicSource(transport, dir.Path);
        var playable = await source.ResolveAsync(SourceTests.Bohemian);
        Assert.Equal("https://music.youtube.com/watch?v=BSTsnWoslP4", playable?.Url.AbsoluteUri);
        Assert.Contains(transport.Calls, c => c.Params == "");
        // si ricorda come versione scelta: la barra offre di cambiarla
        Assert.True(source.IsAlternate(SourceTests.Bohemian));
    }

    [Fact]
    public async Task CercaLeVersioniSenzaFiltroEDaLeUploadDelSito()
    {
        // la risposta non filtrata ha anche i video caricati da altri, quella dei brani no
        var transport = new FakeTransport([Fixture.Text("search-songs"), Fixture.Text("search-plain")]);
        using var dir = new TempDir();
        var source = new YouTubeMusicSource(transport, dir.Path);
        var found = await source.VersionsAsync(SourceTests.Bohemian);
        Assert.Contains(transport.Calls, c => c.Params == "");
        Assert.Contains(transport.Calls, c => c.Params == WebSearchParser.KnownSongsParams);
        // le due upload di «Bohemian Rhapsody» arrivano dalla risposta non filtrata
        Assert.Contains(found, v => v.VideoId == "xG16sdjLtc0" && !v.IsOfficial);
        Assert.True(found[0].IsOfficial);
    }

    [Fact]
    public async Task LaVersioneSceltaVieneDataSenzaCercare()
    {
        var transport = new FakeTransport(["{}"]);
        using var dir = new TempDir();
        var source = new YouTubeMusicSource(transport, dir.Path);
        // prima il brano non si trova: «non trovato» si ricorda
        Assert.Null(await source.ResolveAsync(Gold));
        var version = new WebVersion("CCCCCCCCCCC", "Gxldchainnn", "Radical", 130_000, null, false);
        source.Choose(version, Gold);
        var calls = transport.CallCount;
        var playable = await source.ResolveAsync(Gold);
        Assert.NotNull(playable);
        Assert.Equal("https://music.youtube.com/watch?v=CCCCCCCCCCC", playable.Url.AbsoluteUri);
        Assert.Equal(130_000, playable.DurationMs);
        // la scelta vale anche dopo un riavvio (la cache sta su disco) e non costa ricerche
        var again = new YouTubeMusicSource(transport, dir.Path);
        Assert.Equal(playable.Url, (await again.ResolveAsync(Gold))?.Url);
        Assert.Equal(calls, transport.CallCount);
    }
}
