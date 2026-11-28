// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/SourcesTests.swift.
using System.Text.Json;
using PlayerModels;

namespace PlayerCore.Tests;

/// <summary>Un catalogo finto per le anteprime.</summary>
file sealed class PreviewCatalog(Track? refreshed = null, IReadOnlyList<Track>? hits = null) : CatalogProvider
{
    public override string Id => "catalogo";
    public override string IdPrefix => "ct";
    public Counter Asked { get; } = new();

    public override Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default)
    {
        Asked.Hit($"search {query}");
        return Task.FromResult(new SearchResults(tracks: hits ?? []));
    }

    public override Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default) => Task.FromException<Album>(CatalogError.NotFound);
    public override Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default) => Task.FromException<Artist>(CatalogError.NotFound);
    public override Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default) =>
        Task.FromResult<IReadOnlyList<Track>>([]);
    public override Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default) =>
        Task.FromResult<IReadOnlyList<Album>>([]);

    public override Task<Track?> RefreshAsync(Track track, CancellationToken cancellationToken = default)
    {
        Asked.Hit("refresh");
        return Task.FromResult(refreshed);
    }
}

/// <summary>Piccoli aiuti di queste prove: leggere la domanda di un indirizzo, scrivere un dizionario, aspettarsi un errore.</summary>
file static class Check
{
    /// <summary>Il valore di un campo della domanda, decodificato, come <c>URLComponents.queryItems</c>.</summary>
    public static string? Query(Uri url, string name)
    {
        foreach (var pair in url.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var equal = pair.IndexOf('=');
            if (Uri.UnescapeDataString(equal < 0 ? pair : pair[..equal]) != name) continue;
            return equal < 0 ? null : Uri.UnescapeDataString(pair[(equal + 1)..]);
        }
        return null;
    }

    public static IReadOnlyDictionary<string, string> Map(params (string Key, string Value)[] pairs) =>
        pairs.ToDictionary(p => p.Key, p => p.Value);

    /// <summary>Come <c>#expect(throws: valore)</c>: lancia proprio quell'errore.</summary>
    public static async Task Throws<T>(T expected, Func<Task> work) where T : Exception
    {
        var error = await Assert.ThrowsAsync<T>(work);
        Assert.Equal(expected, error);
    }
}

public class PreviewSourceTests
{
    readonly DateTimeOffset now = DateTimeOffset.UnixEpoch.AddSeconds(1_800_000_000);
    readonly Uri lasting = new("https://audio.example.org/anteprime/luce.m4a");

    /// <summary>Un'anteprima con la scadenza nell'indirizzo, come quelle vere.</summary>
    static Uri Expiring(double offset) =>
        new($"https://anteprime.example.org/api/1/1/a/b/c/0/abc.mp3?hdnea=exp={(long)(1_800_000_000 + offset)}~acl=/api/1/1/a/b/c/0/abc.mp3*~data=user_id=0~hmac=0000");

    [Fact]
    public async Task TheTrackPreviewIsUsedAndFlagged()
    {
        var source = new PreviewSource(now: () => now);
        var playable = await source.ResolveAsync(Invented.Track(preview: lasting));
        Assert.NotNull(playable);
        Assert.Equal(lasting, playable.Url);
        Assert.True(playable.IsPreview);
        Assert.Equal("preview", playable.SourceId);
        Assert.Equal(30_000, playable.DurationMs);
        Assert.Equal("audio/mp4", playable.Mime);
        Assert.True(source.IsPreviewOnly);
        // senza anteprima e senza catalogo non c'è niente da dare
        Assert.Null(await source.ResolveAsync(Invented.Track()));
        // e non ha un catalogo suo da cercare
        Assert.Empty(await source.SearchAsync("luce", 5));
    }

    [Fact]
    public void ExpiryIsReadFromTheAddress()
    {
        Assert.True(PreviewSource.IsExpired(Expiring(-10), now));
        // scade fra mezzo minuto: troppo poco per cominciare a suonarla
        Assert.True(PreviewSource.IsExpired(Expiring(30), now));
        Assert.False(PreviewSource.IsExpired(Expiring(600), now));
        Assert.False(PreviewSource.IsExpired(lasting, now));
    }

    [Fact]
    public async Task AnExpiredPreviewIsReadAgainFromTheCatalogue()
    {
        var fresh = Invented.Track(preview: Expiring(900)) with { Isrc = "ITABC2600001" };
        var catalog = new PreviewCatalog(refreshed: fresh);
        var source = new PreviewSource(catalog: catalog, now: () => now);
        var playable = await source.ResolveAsync(Invented.Track(preview: Expiring(-3600)));
        Assert.NotNull(playable);
        Assert.Equal(Expiring(900), playable.Url);
        Assert.Equal("audio/mpeg", playable.Mime);
        Assert.Equal(["refresh"], catalog.Asked.Log);
        // una ancora buona non disturba il catalogo
        _ = await source.ResolveAsync(Invented.Track(preview: Expiring(600)));
        Assert.Equal(1, catalog.Asked.Value);
    }

    [Fact]
    public async Task WithoutAPreviewTheCatalogueIsSearchedAndOnlyTheSameRecordingCounts()
    {
        var live = Invented.Track("Luce bianca (Live)", seconds: 131, preview: new Uri("https://audio.example.org/live.m4a"));
        var other = Invented.Track("Luce bianca", artist: "Altri", seconds: 125, preview: new Uri("https://audio.example.org/altri.m4a"));
        var silent = Invented.Track("Luce bianca", seconds: 125);
        var right = Invented.Track("Luce bianca (feat. Mare)", seconds: 126, preview: lasting);
        var catalog = new PreviewCatalog(hits: [live, other, silent, right]);
        var playable = await new PreviewSource(catalog: catalog, now: () => now).ResolveAsync(Invented.Track());
        Assert.Equal(lasting, playable?.Url);
        Assert.Equal(["refresh", "search Luce bianca Le Onde"], catalog.Asked.Log);
        // se c'è solo la versione dal vivo, meglio niente
        var onlyLive = new PreviewCatalog(hits: [live, other]);
        Assert.Null(await new PreviewSource(catalog: onlyLive, now: () => now).ResolveAsync(Invented.Track()));
    }
}

public class RemoteAddressTests
{
    [Fact]
    public void FromOutsideOnlyHttpsOpens()
    {
        Assert.True(RemoteAddress.IsAllowed(new Uri("https://is1-ssl.mzstatic.com/image/thumb/a/100x100-75.jpg")));
        // un file su un'altra macchina è una cartella condivisa di rete: aprirla manda fuori l'impronta della password
        Assert.False(RemoteAddress.IsAllowed(new Uri("file://attacker.example/s/a.jpg")));
        Assert.False(RemoteAddress.IsAllowed(new Uri("file:///C:/Users/me/a.jpg")));
        Assert.False(RemoteAddress.IsAllowed(new Uri(@"\\attacker.example\s\a.jpg")));
        Assert.False(RemoteAddress.IsAllowed(new Uri("http://cdn.example.com/a.jpg")));
        Assert.False(RemoteAddress.IsAllowed(new Uri("ftp://cdn.example.com/a.jpg")));
        Assert.False(RemoteAddress.IsAllowed(new Uri("/relativo.jpg", UriKind.Relative)));
        Assert.False(RemoteAddress.IsAllowed(null));
        Assert.Null(RemoteAddress.Allowed(new Uri("file://attacker.example/s/a.jpg")));
    }

    [Fact]
    public async Task APreviewFromTheNetworkIsNeverAFile()
    {
        // L'anteprima di un brano arrivato da un amico: un indirizzo file:// o http non diventa audio da suonare.
        var now = DateTimeOffset.UnixEpoch.AddSeconds(1_800_000_000);
        var source = new PreviewSource(now: () => now);
        Assert.Null(await source.ResolveAsync(Invented.Track(preview: new Uri("file://attacker.example/s/a.m4a"))));
        Assert.Null(await source.ResolveAsync(Invented.Track(preview: new Uri("http://audio.example.org/a.m4a"))));
        // nemmeno quella riletta dal catalogo o trovata cercando
        var catalog = new PreviewCatalog(refreshed: Invented.Track(preview: new Uri("file://attacker.example/s/b.m4a")),
                                         hits: [Invented.Track(preview: new Uri("file://attacker.example/s/c.m4a"))]);
        Assert.Null(await new PreviewSource(catalog: catalog, now: () => now).ResolveAsync(Invented.Track()));
    }
}

public class AudiusSourceTests
{
    static MockHTTP Network(string host = "https://api.audius.co")
    {
        var http = new MockHTTP();
        http.On("https://api.audius.co", body: $$"""{"data":["{{host}}"],"env":"prod"}""");
        http.OnFixture("/v1/tracks/search?query=", "audius_search.json");
        return http;
    }

    [Fact]
    public async Task TheHostIsDiscoveredOnceAndRemembered()
    {
        var http = Network(host: "https://nodo.example.org/");
        var source = new AudiusSource(http.Client, Support.TestIdentity);
        _ = await source.SearchAsync("lofi", 3);
        _ = await source.SearchAsync("lofi", 3);
        // .NET scrive l'indirizzo senza percorso con la barra finale
        Assert.Equal([
            "https://api.audius.co/",
            "https://nodo.example.org/v1/tracks/search?query=lofi&app_name=ProvaLettore&limit=3",
            "https://nodo.example.org/v1/tracks/search?query=lofi&app_name=ProvaLettore&limit=3",
        ], http.Requests.Select(r => r.Url.AbsoluteUri));
        Assert.All(http.Requests, r => Assert.Equal(Support.TestIdentity.UserAgent, r.Header("User-Agent")));
    }

    [Fact]
    public async Task TheRealDiscoveryAnswerReads()
    {
        var http = new MockHTTP();
        http.OnFixture("https://api.audius.co", "audius_hosts.json");
        http.OnFixture("/v1/tracks/search?query=", "audius_search.json");
        _ = await new AudiusSource(http.Client, Support.TestIdentity).SearchAsync("lofi", 3);
        Assert.Equal("api.audius.co", http.Requests[^1].Url.Host);
    }

    [Fact]
    public async Task WithoutDiscoveryItFallsBackToTheMainHost()
    {
        var http = new MockHTTP();
        http.On("https://api.audius.co", status: 500);
        http.OnFixture("/v1/tracks/search?query=", "audius_search.json");
        var tracks = await new AudiusSource(http.Client, Support.TestIdentity).SearchAsync("lofi", 3);
        Assert.Equal(2, tracks.Count);
        Assert.Equal("api.audius.co", http.Requests[^1].Url.Host);
    }

    [Fact]
    public async Task ItsOwnCatalogueMaps()
    {
        var tracks = await new AudiusSource(Network().Client, Support.TestIdentity).SearchAsync("lofi", 3);
        // tre risposte, ma la prima non si può sentire (il nodo dice che l'audio non c'è)
        Assert.Equal(2, tracks.Count);
        var first = tracks[0];
        Assert.Equal("au:YmJWK", first.Key);
        Assert.Equal("kirbytape mix vol. 13 - lofi house edition", first.Title);
        Assert.Equal([new ArtistRef("omgkirby", "au:QN9QR")], first.Artists);
        Assert.Equal(1_690_000, first.DurationMs);
        Assert.Equal(Check.Map(("audius", "YmJWK")), first.Refs);
        Assert.True(first.Artwork?.AbsoluteUri.EndsWith("/1000x1000.jpg", StringComparison.Ordinal) == true);
        Assert.Null(first.Isrc);
    }

    [Fact]
    public async Task ATrackOfItsOwnResolvesWithoutSearching()
    {
        var http = Network();
        var source = new AudiusSource(http.Client, Support.TestIdentity);
        var own = Invented.Track("kirbytape mix vol. 13 - lofi house edition", artist: "omgkirby", seconds: 1690, key: "au:YmJWK");
        var playable = await source.ResolveAsync(own);
        Assert.NotNull(playable);
        Assert.Equal("https://api.audius.co/v1/tracks/YmJWK/stream?app_name=ProvaLettore", playable.Url.AbsoluteUri);
        Assert.True(playable.SourceId == "audius" && !playable.IsPreview);
        Assert.Equal(1_690_000, playable.DurationMs);
        Assert.Equal(0, http.Count("/v1/tracks/search"));
        // il riferimento è l'identificativo, e da quello si rifà l'indirizzo
        Assert.Equal("YmJWK", source.Reference(playable));
        Assert.Equal(playable.Url, (await source.PlayableAsync("YmJWK", own))?.Url);
        Assert.Null(await source.PlayableAsync("../x", own));
    }

    [Fact]
    public async Task ATrackFromElsewhereIsAcceptedOnlyIfItIsTheSameRecording()
    {
        var source = new AudiusSource(Network().Client, Support.TestIdentity);
        // stesso titolo, stesso artista, stessa durata
        var same = Invented.Track("kirbytape mix vol. 13 - lofi house edition", artist: "omgkirby", album: null, seconds: 1691);
        Assert.Equal("https://api.audius.co/v1/tracks/YmJWK/stream?app_name=ProvaLettore", (await source.ResolveAsync(same))?.Url.AbsoluteUri);
        // stesso titolo ma un'altra durata: è un'altra cosa
        var cut = Invented.Track("kirbytape mix vol. 13 - lofi house edition", artist: "omgkirby", album: null, seconds: 240);
        Assert.Null(await source.ResolveAsync(cut));
        Assert.Null(await source.ResolveAsync(Invented.Track()));
        // quello che non si può sentire non si propone, anche se è lui
        var gone = Invented.Track("Stars In The Sky - Lofi Beats", artist: "Lofi Beats", album: null, seconds: 71);
        Assert.Null(await source.ResolveAsync(gone));
    }

    [Fact]
    public async Task AFailedSearchForgetsTheHost()
    {
        var http = new MockHTTP();
        http.On("https://api.audius.co", body: """{"data":["https://nodo.example.org"]}""");
        http.On("nodo.example.org", status: 502);
        var source = new AudiusSource(http.Client, Support.TestIdentity);
        await Check.Throws(HttpError.Status(502), () => source.SearchAsync("lofi", 3));
        await Check.Throws(HttpError.Status(502), () => source.SearchAsync("lofi", 3));
        // il nodo caduto non resta in memoria: alla seconda ricerca si chiede di nuovo quali ci sono
        // (.NET scrive l'indirizzo senza percorso con la barra finale)
        Assert.Equal(2, http.Requests.Count(r => r.Url.AbsoluteUri == "https://api.audius.co/"));
    }
}

public class InternetArchiveSourceTests
{
    /// <summary>
    /// Un oggetto dell'archivio fatto a mano nella forma di quelli veri: due registrazioni in più formati, nomi di file
    /// difficili, un file che non si può scaricare.
    /// </summary>
    const string HandmadeItem = """
        {"metadata":{"identifier":"prova-oggetto","title":"Tetti","creator":["Le Onde","Mare"],"mediatype":"audio"},
         "files":[
          {"name":"disco 1/01 Luce%3A bianca #1.flac","source":"original","format":"Flac","length":"215.43","title":"Luce bianca","creator":"Le Onde","album":"Tetti","track":"1"},
          {"name":"disco 1/01 Luce%3A bianca #1.mp3","source":"derivative","format":"VBR MP3","original":"disco 1/01 Luce%3A bianca #1.flac","length":"03:35","title":"Luce bianca","creator":"Le Onde","album":"Tetti"},
          {"name":"disco 1/01 Luce%3A bianca #1_64kb.mp3","source":"derivative","format":"64Kbps MP3","original":"disco 1/01 Luce%3A bianca #1.flac","length":"03:35"},
          {"name":"disco 1/01 Luce%3A bianca #1.png","source":"derivative","format":"PNG","original":"disco 1/01 Luce%3A bianca #1.flac"},
          {"name":"02 Resta ancora.ogg","source":"original","format":"Ogg Vorbis","length":"1:01:02"},
          {"name":"02 Resta ancora_128.mp3","source":"derivative","format":"128Kbps MP3","original":"02 Resta ancora.ogg"},
          {"name":"03 Segreto.mp3","source":"original","format":"VBR MP3","length":"100","private":"true"},
          {"name":"prova-oggetto_meta.xml","source":"metadata","format":"Metadata"}
         ]}
        """;

    static MockHTTP Network()
    {
        var http = new MockHTTP();
        http.OnFixture("/advancedsearch.php", "archive_search.json");
        http.OnFixture("/metadata/freihoch2_2017-05-21_PodcastSpezial", "archive_metadata.json");
        // un oggetto che non esiste più: l'archivio risponde con un oggetto vuoto
        http.On("/metadata/FuselabPodcast23Deef", body: "{}");
        return http;
    }

    [Fact]
    public async Task SearchReadsTheItemsAndPicksTheMP3()
    {
        var http = Network();
        var tracks = await new InternetArchiveSource(http.Client, Support.TestIdentity).SearchAsync("kevin macleod: (live)", 5);
        Assert.Single(tracks);
        var track = tracks[0];
        // l'archivio ha il FLAC caricato e l'MP3 ricavato: di serie si prende l'MP3
        Assert.Equal("ia:freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3", track.Key);
        Assert.Equal("freihoch2 Podcast Spezial", track.Title);
        Assert.Equal([new ArtistRef("DJ Robb")], track.Artists);
        Assert.Equal(new AlbumRef("freihoch2 - Das Magazin fuer freie Musik in 2 freien Radios", "ia:freihoch2_2017-05-21_PodcastSpezial"), track.Album);
        // la durata dell'MP3 è scritta «61:59»
        Assert.Equal(3_719_000, track.DurationMs);
        Assert.Equal("https://archive.org/services/img/freihoch2_2017-05-21_PodcastSpezial", track.Artwork?.AbsoluteUri);
        Assert.Equal(Check.Map(("archive", "freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3")), track.Refs);

        // la domanda: le parole senza i segni che per l'archivio sono comandi, solo audio, i campi che servono
        var search = http.Requests.FirstOrDefault(r => r.Url.AbsolutePath == "/advancedsearch.php")?.Url;
        Assert.NotNull(search);
        Assert.True(Check.Query(search, "q")?.StartsWith("(kevin macleod live) AND mediatype:audio AND (licenseurl:*", StringComparison.Ordinal) == true);
        Assert.Equal("identifier,title,creator", Check.Query(search, "fl[]"));
        Assert.Equal("3", Check.Query(search, "rows"));
        Assert.Equal("json", Check.Query(search, "output"));
        Assert.Equal(2, http.Count("/metadata/"));
        Assert.All(http.Requests, r => Assert.Equal(Support.TestIdentity.UserAgent, r.Header("User-Agent")));
    }

    [Fact]
    public async Task FlacOnlyWhenAsked()
    {
        var source = new InternetArchiveSource(Network().Client, Support.TestIdentity, settings: new InternetArchiveSource.Settings(PreferFlac: true));
        var track = (await source.SearchAsync("x", 5)).FirstOrDefault();
        Assert.NotNull(track);
        Assert.EndsWith(".flac", track.Key, StringComparison.Ordinal);
        // la durata del FLAC è scritta in secondi
        Assert.Equal(3_719_510, track.DurationMs);
        var playable = await source.ResolveAsync(track);
        Assert.NotNull(playable);
        Assert.Equal("audio/flac", playable.Mime);
    }

    [Fact]
    public async Task ResolveAcceptsOnlyTheSameRecording()
    {
        var http = Network();
        var source = new InternetArchiveSource(http.Client, Support.TestIdentity);
        var wanted = Invented.Track("freihoch2 Podcast Spezial", artist: "DJ Robb", album: null, seconds: 3720);
        var playable = await source.ResolveAsync(wanted);
        Assert.NotNull(playable);
        Assert.Equal("https://archive.org/download/freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3", playable.Url.AbsoluteUri);
        Assert.True(playable.SourceId == "archive" && playable.Mime == "audio/mpeg" && playable.DurationMs == 3_719_000);
        Assert.Equal("freihoch2_2017-05-21_PodcastSpezial/freihoch2_2017-05-21_PodcastSpezial.mp3", source.Reference(playable));
        // un altro brano, anche se la ricerca dà gli stessi oggetti, no
        Assert.Null(await source.ResolveAsync(Invented.Track()));
        // un brano che viene da qui non ha bisogno di ricerche
        var before = http.Requests.Count;
        var own = await source.ResolveAsync(Invented.Track(key: "ia:prova-oggetto/disco 1/01 Luce bianca.mp3"));
        Assert.NotNull(own);
        Assert.Equal("https://archive.org/download/prova-oggetto/disco%201/01%20Luce%20bianca.mp3", own.Url.AbsoluteUri);
        Assert.Equal(before, http.Requests.Count);
    }

    [Fact]
    public void EachRecordingGetsItsBestFileAndHardNamesAreEncoded()
    {
        var item = JsonSerializer.Deserialize<InternetArchiveSource.Item>(HandmadeItem, PlayerModels.Json.Options);
        Assert.NotNull(item);
        var found = InternetArchiveSource.Tracks("prova-oggetto", item, preferFlac: false);
        // due registrazioni: il file che non si può scaricare e le immagini non contano
        Assert.Equal(2, found.Count);
        // la prima: fra FLAC, MP3 variabile e MP3 a 64 kbit vince l'MP3 variabile; durata «03:35»
        Assert.Equal("Luce bianca", found[0].Track.Title);
        Assert.Equal([new ArtistRef("Le Onde")], found[0].Track.Artists);
        Assert.Equal("Tetti", found[0].Track.Album?.Title);
        Assert.Equal(215_000, found[0].Track.DurationMs);
        Assert.Equal("audio/mpeg", found[0].Mime);
        // spazi, «#» e un «%» che era già nel nome: tutto codificato, la barra della cartella no
        Assert.Equal("https://archive.org/download/prova-oggetto/disco%201/01%20Luce%253A%20bianca%20%231.mp3", found[0].Url.AbsoluteUri);
        Assert.Equal("ia:prova-oggetto/disco 1/01 Luce%3A bianca #1.mp3", found[0].Track.Key);
        var source = new InternetArchiveSource(new MockHTTP().Client, Support.TestIdentity);
        var playable = new Playable { Url = found[0].Url, SourceId = "archive" };
        Assert.Equal("prova-oggetto/disco 1/01 Luce%3A bianca #1.mp3", source.Reference(playable));
        // la seconda: l'MP3 a 128 kbit ricavato passa davanti all'Ogg caricato; titolo dal nome del file, artista
        // dall'oggetto (il primo, se sono più d'uno), durata «1:01:02» presa dal file caricato
        Assert.Equal("02 Resta ancora", found[1].Track.Title);
        Assert.Equal([new ArtistRef("Le Onde")], found[1].Track.Artists);
        Assert.Equal(3_662_000, found[1].Track.DurationMs);
        Assert.EndsWith("/02%20Resta%20ancora_128.mp3", found[1].Url.AbsoluteUri, StringComparison.Ordinal);

        // col FLAC preferito cambia solo la prima
        var lossless = InternetArchiveSource.Tracks("prova-oggetto", item, preferFlac: true);
        Assert.True(lossless[0].Url.AbsoluteUri.EndsWith(".flac", StringComparison.Ordinal) && lossless[0].Mime == "audio/flac");
        Assert.Equal(215_430, lossless[0].Track.DurationMs);
        Assert.Equal(found[1].Url, lossless[1].Url);
    }

    [Fact]
    public async Task AReferenceRoundTrips()
    {
        var source = new InternetArchiveSource(new MockHTTP().Client, Support.TestIdentity);
        var track = Invented.Track(seconds: 215);
        var playable = await source.PlayableAsync("prova-oggetto/disco 1/01 Luce%3A bianca #1.mp3", track);
        Assert.NotNull(playable);
        Assert.Equal("https://archive.org/download/prova-oggetto/disco%201/01%20Luce%253A%20bianca%20%231.mp3", playable.Url.AbsoluteUri);
        Assert.True(playable.DurationMs == 215_000 && playable.Mime == "audio/mpeg");
        // un identificativo che non è dell'archivio non diventa un indirizzo
        Assert.Null(await source.PlayableAsync("../../etc/x.mp3", track));
        Assert.Null(await source.PlayableAsync("senza-file", track));
    }

    [Fact]
    public void DurationsAndFormats()
    {
        Assert.Equal(215.43, InternetArchiveSource.Seconds("215.43"));
        Assert.Equal(215, InternetArchiveSource.Seconds("03:35"));
        Assert.Equal(3662, InternetArchiveSource.Seconds("1:01:02"));
        Assert.Null(InternetArchiveSource.Seconds(""));
        Assert.Null(InternetArchiveSource.Seconds("lungo"));
        Assert.Null(InternetArchiveSource.Seconds(null));
        Assert.Null(InternetArchiveSource.Seconds("0"));
        // l'ordine dei formati
        var order = new[] { "64Kbps MP3", "Flac", "Ogg Vorbis", "VBR MP3", "128Kbps MP3" }
            .OrderBy(f => InternetArchiveSource.Rank(f, preferFlac: false) ?? 9).ToList();
        Assert.Equal(["VBR MP3", "128Kbps MP3", "Ogg Vorbis", "64Kbps MP3", "Flac"], order);
        Assert.Equal(0, InternetArchiveSource.Rank("24bit Flac", preferFlac: true));
        Assert.Null(InternetArchiveSource.Rank("Spectrogram", preferFlac: false));
        Assert.Null(InternetArchiveSource.Rank("Columbia Peaks", preferFlac: false));
        Assert.True(InternetArchiveSource.IsIdentifier("gd77-05-08.sbd_hicks"));
        Assert.True(!InternetArchiveSource.IsIdentifier("a/b") && !InternetArchiveSource.IsIdentifier(""));
    }

    [Fact]
    public async Task ASearchWithOnlySymbolsDoesNotLeave()
    {
        var http = new MockHTTP();
        await Check.Throws(HttpError.BadUrl, () => new InternetArchiveSource(http.Client, Support.TestIdentity).SearchAsync("()*", 3));
        Assert.Empty(http.Requests);
    }
}

public class SubsonicSourceTests
{
    const string SubsonicSearch = """
        {"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.53.3","openSubsonic":true,
         "searchResult3":{"song":[
          {"id":"a1b2c3","parent":"al-1","isDir":false,"title":"Luce bianca","album":"Tetti","artist":"Le Onde","track":1,"year":2026,
           "coverArt":"mf-a1b2c3_66f0","size":8123456,"contentType":"audio/flac","suffix":"flac","duration":125,"bitRate":912,
           "path":"Le Onde/Tetti/01 - Luce bianca.flac","created":"2026-10-01T10:00:00Z","albumId":"al-1","artistId":"ar-1","type":"music",
           "isrc":["ITABC2600001"],"replayGain":{"trackGain":-7.2,"albumGain":-6.9}},
          {"id":42,"title":"Luce bianca (Live)","album":"Dal vivo","artist":"Le Onde","duration":131,"contentType":"audio/mpeg","suffix":"mp3"}
         ]}}}
        """;

    static SubsonicSource Source(MockHTTP http, string @base = "https://musica.example.org") =>
        new(new SubsonicSource.Config(new Uri(@base), "ada", "sesame"), http.Client, Support.TestIdentity, salt: () => "c19b2d");

    [Fact]
    public async Task EveryRequestCarriesTheSaltedToken()
    {
        var http = new MockHTTP();
        http.On("/rest/ping.view", body: """{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.53.3","openSubsonic":true}}""");
        Assert.True(await Source(http).PingAsync());
        // la password non viaggia: viaggiano il sale e md5(password + sale)
        Assert.Equal("https://musica.example.org/rest/ping.view?u=ada&t=26719a1196d2a940705a59634eb18eab&s=c19b2d&v=1.16.1&c=ProvaLettore&f=json",
            http.Requests.FirstOrDefault()?.Url.AbsoluteUri);
        Assert.True(http.Requests.FirstOrDefault()?.Url.AbsoluteUri.Contains("sesame", StringComparison.Ordinal) == false);
    }

    [Fact]
    public async Task WrongCredentialsAreAnErrorInsideASuccessfulAnswer()
    {
        var http = new MockHTTP();
        http.On("/rest/", body: """{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":40,"message":"Wrong username or password"}}}""");
        await Check.Throws(SubsonicSource.Failure.Server(40, "Wrong username or password"), () => Source(http).PingAsync());
        await Check.Throws(SubsonicSource.Failure.Server(40, "Wrong username or password"), () => Source(http).SearchAsync("x", 3));
        var down = new MockHTTP();
        down.On("/rest/", status: 502);
        await Check.Throws(HttpError.Status(502), () => Source(down).PingAsync());
        var odd = new MockHTTP();
        odd.On("/rest/", body: "<html>non è il server</html>");
        await Check.Throws(SubsonicSource.Failure.BadResponse, () => Source(odd).PingAsync());
    }

    [Fact]
    public async Task SearchMapsSongs()
    {
        var http = new MockHTTP();
        http.On("/rest/search3.view", body: SubsonicSearch);
        var tracks = await Source(http).SearchAsync("luce bianca", 7);
        Assert.Equal(2, tracks.Count);
        // col codice ISRC la chiave è il codice; l'identificativo del server sta nei riferimenti
        Assert.Equal("isrc:ITABC2600001", tracks[0].Key);
        Assert.True(tracks[0].Title == "Luce bianca" && tracks[0].ArtistLine == "Le Onde" && tracks[0].Album?.Title == "Tetti");
        Assert.Equal(125_000, tracks[0].DurationMs);
        Assert.Equal(Check.Map(("subsonic", "a1b2c3"), ("subsonic.cover", "mf-a1b2c3_66f0")), tracks[0].Refs);
        // la copertina non sta nel brano: il suo indirizzo porterebbe le credenziali in giro
        Assert.Null(tracks[0].Artwork);
        // senza codice: l'impronta di titolo, artista e durata (gli identificativi a numero si leggono lo stesso)
        Assert.StartsWith("h:", tracks[1].Key, StringComparison.Ordinal);
        Assert.Equal("42", tracks[1].Refs.GetValueOrDefault("subsonic"));
        var first = http.Requests.FirstOrDefault()?.Url;
        Assert.NotNull(first);
        Assert.Equal("luce bianca", Check.Query(first, "query"));
        Assert.Equal("7", Check.Query(first, "songCount"));
        Assert.True(Check.Query(first, "albumCount") == "0" && Check.Query(first, "artistCount") == "0");
    }

    [Fact]
    public async Task ResolveStreamsTheSameRecording()
    {
        var http = new MockHTTP();
        http.On("/rest/search3.view", body: SubsonicSearch);
        var subsonic = Source(http);
        var playable = await subsonic.ResolveAsync(Invented.Track());
        Assert.NotNull(playable);
        // fra lo studio e il dal vivo, quello chiesto
        Assert.Equal("https://musica.example.org/rest/stream.view?u=ada&t=26719a1196d2a940705a59634eb18eab&s=c19b2d&v=1.16.1&c=ProvaLettore&f=json&id=a1b2c3",
            playable.Url.AbsoluteUri);
        Assert.True(playable.SourceId == "subsonic" && playable.Mime == "audio/flac" && playable.DurationMs == 125_000 && !playable.IsPreview);
        Assert.Equal("a1b2c3", subsonic.Reference(playable));
        // un brano che il server non ha
        Assert.Null(await subsonic.ResolveAsync(Invented.Track("Mare d'inverno")));
        // un brano già trovato lì si chiede col suo identificativo, senza cercare
        var before = http.Requests.Count;
        var known = Invented.Track(refs: Check.Map(("subsonic", "a1b2c3")));
        Assert.Equal(playable.Url, (await subsonic.ResolveAsync(known))?.Url);
        Assert.Equal(playable.Url, (await subsonic.PlayableAsync("a1b2c3", known))?.Url);
        Assert.Equal(before, http.Requests.Count);
    }

    [Fact]
    public void AddressesFollowTheServerRoot()
    {
        var nested = Source(new MockHTTP(), @base: "https://casa.example.org/musica/");
        Assert.Equal("https://casa.example.org/musica/rest/getCoverArt.view?u=ada&t=26719a1196d2a940705a59634eb18eab&s=c19b2d&v=1.16.1&c=ProvaLettore&f=json&id=mf-a1b2c3_66f0&size=600",
            nested.CoverArtUrl("mf-a1b2c3_66f0", size: 600)?.AbsoluteUri);
    }

    [Fact]
    public void TheSaltIsFreshEachTime()
    {
        string a = SubsonicSource.RandomSalt(), b = SubsonicSource.RandomSalt();
        Assert.True(a.Length == 12 && a.All(char.IsAsciiHexDigit));
        Assert.NotEqual(a, b);
    }
}

public class ArchiveSafetyTests
{
    [Fact]
    public void NamesThatLeaveTheItemAreRefused()
    {
        Assert.False(InternetArchiveSource.IsIdentifier(".."));
        Assert.False(InternetArchiveSource.IsIdentifier("-x"));
        Assert.True(InternetArchiveSource.IsFileName("disco 1/01 Luce.mp3"));
        Assert.False(InternetArchiveSource.IsFileName("../x.mp3"));
        Assert.False(InternetArchiveSource.IsFileName("a//b.mp3"));
        Assert.False(InternetArchiveSource.IsFileName(""));
    }
}

public class ArchivioLiberoTests
{
    [Fact]
    public void DiSerieSoloMusicaLibera()
    {
        var url = InternetArchiveSource.SearchUrl("karol g bby wow", rows: 3, onlyOpenLicence: true)!;
        var q = Check.Query(url, "q")!;
        Assert.StartsWith("(karol g bby wow) AND mediatype:audio AND (licenseurl:* OR collection:etree", q, StringComparison.Ordinal);
        Assert.True(new InternetArchiveSource.Settings().OnlyOpenLicence);
    }
}
