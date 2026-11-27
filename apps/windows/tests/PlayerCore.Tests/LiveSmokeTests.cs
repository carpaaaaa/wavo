// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/LiveSmokeTests.swift.
using System.Text;
using System.Text.Json;
using PlayerModels;

namespace PlayerCore.Tests;

/// <summary>
/// Le prove sulla rete vera: girano solo con <c>LIVE=1 dotnet test --filter LiveSmokeTests</c>, una richiesta o poco
/// più per servizio, una dopo l'altra (le prove di una stessa classe xUnit non girano mai insieme). Servono a vedere
/// che le risposte vere hanno ancora la forma che ci si aspetta; quello che stampano (nell'uscita della prova) è da
/// leggere, non solo da vedere verde.
/// </summary>
public sealed class LiveSmokeTests
{
    readonly IHttpClient http = new SystemHttpClient();
    /// <summary>Un nome qualunque: quello vero lo dà l'app.</summary>
    readonly ClientIdentity identity = new("PlayerCoreSmokeTest", "0.1");

    static void Note(FormattableString text) =>
        TestContext.Current.TestOutputHelper?.WriteLine("[live] " + FormattableString.Invariant(text));

    /// <summary>L'ultimo pezzo del percorso di un indirizzo (nel Swift <c>lastPathComponent</c>).</summary>
    static string? LastPath(Uri? url) => url is null ? null : Path.GetFileName(url.AbsolutePath);

    /// <summary>L'estensione del percorso, senza punto (nel Swift <c>pathExtension</c>).</summary>
    static string? Extension(Uri? url) => url is null ? null : Path.GetExtension(url.AbsolutePath).TrimStart('.');

    [Fact]
    public async Task Deezer()
    {
        Assert.SkipUnless(Environment.GetEnvironmentVariable("LIVE") == "1", "Va sulla rete vera: solo con LIVE=1");
        var catalog = new DeezerCatalog(http, identity);
        var results = await catalog.SearchAsync("daft punk get lucky", 3);
        var first = results.Tracks.FirstOrDefault();
        Assert.NotNull(first);
        Note($"deezer search: {results.Tracks.Count} brani, {results.Albums.Count} album, {results.Artists.Count} artisti");
        Note($"deezer primo brano: {first.Title} | {first.ArtistLine} | key {first.Key} | isrc {first.Isrc ?? "manca"} | {first.DurationMs ?? 0} ms | anteprima {first.Preview is not null} | copertina {LastPath(first.Artwork) ?? "manca"}");
        Assert.True((first.DurationMs ?? 0) > 0);
        Assert.True(first.Refs.ContainsKey("deezer"));
        Assert.NotNull(first.Artwork);
        if (first.Preview is { } preview)
            Note($"deezer anteprima scaduta: {PreviewSource.IsExpired(preview, DateTimeOffset.UtcNow)}, con scadenza nell'indirizzo: {preview.AbsoluteUri.Contains("exp=")}");

        var byCode = await catalog.TrackByIsrcAsync("USQX91300108");
        Note($"deezer isrc USQX91300108: {byCode?.Title ?? "niente"} | {byCode?.ArtistLine ?? ""} | album {byCode?.Album?.Title ?? ""}");
        Assert.Equal("isrc:USQX91300108", byCode?.Key);

        var albumId = byCode?.Album?.Id;
        Assert.NotNull(albumId);
        var album = await catalog.AlbumAsync(albumId);
        Note($"deezer album {albumId}: {album.Title}, {album.Year ?? 0}, {album.Tracks?.Count ?? 0} brani su {album.TrackCount ?? 0}, tipo {album.Kind ?? "?"}");
        Assert.True(album.Tracks is { Count: > 0 });

        var charts = await catalog.ChartsAsync();
        Note($"deezer classifiche: {charts.Tracks.Count} brani, {charts.Albums.Count} album, {charts.Artists.Count} artisti");
        Assert.NotEmpty(charts.Tracks);

        var missing = await catalog.TrackByIsrcAsync("ZZZZZ0000000");
        Note($"deezer isrc inesistente: {(missing is null ? "niente, come atteso" : "ha risposto qualcosa")}");
        Assert.Null(missing);
    }

    [Fact]
    public async Task Itunes()
    {
        Assert.SkipUnless(Environment.GetEnvironmentVariable("LIVE") == "1", "Va sulla rete vera: solo con LIVE=1");
        var catalog = new ITunesCatalog(http, identity);
        var songs = await catalog.SearchTracksAsync("daft punk get lucky", 3);
        var first = songs.FirstOrDefault();
        Assert.NotNull(first);
        Note($"itunes search: {songs.Count} brani; primo: {first.Title} | {first.ArtistLine} | key {first.Key} | {first.DurationMs ?? 0} ms | anteprima {Extension(first.Preview) ?? "manca"} | copertina {LastPath(first.Artwork) ?? "manca"}");
        Assert.StartsWith("it:", first.Key);
        Assert.True(first.Artwork?.AbsoluteUri.Contains("600x600bb") == true);
        Assert.NotNull(first.Preview);

        var albumId = first.Album?.Id;
        Assert.NotNull(albumId);
        var album = await catalog.AlbumAsync(albumId);
        Note($"itunes album {albumId}: {album.Title}, {album.Year ?? 0}, {album.Tracks?.Count ?? 0} brani");
        Assert.True(album.Tracks is { Count: > 0 });
    }

    [Fact]
    public async Task Lrclib()
    {
        Assert.SkipUnless(Environment.GetEnvironmentVariable("LIVE") == "1", "Va sulla rete vera: solo con LIVE=1");
        var provider = new LrclibProvider(http, identity);
        var query = new LyricsQuery("Get Lucky", "Daft Punk", "Random Access Memories", 369);
        var answer = await provider.LookupAsync(query);
        if (answer is not LyricsLookup.Found { Value: var found })
        {
            Assert.Fail($"lrclib non ha risposto: {answer}");
            return;
        }
        var lyrics = found.Lyrics;
        Assert.NotNull(lyrics);
        Note($"lrclib: voce {found.Provenance.Version ?? "?"}, durata della voce {found.Provenance.RecordDuration ?? 0} s, {lyrics.Lines.Count} righe, parole vere {lyrics.WordTimingIsReal}, strofe {lyrics.StanzaStarts.Count}, testo senza tempi {found.Plain is not null}");
        Note($"lrclib prima riga a {lyrics.Lines.FirstOrDefault()?.Start ?? -1} s con {lyrics.Lines.FirstOrDefault()?.Words.Count ?? 0} parole");
        Assert.True(lyrics.Lines.Count > 10);
        if (DurationOffset.Guess(query.Duration, found.Provenance.RecordDuration) is { } guess)
            Note($"lrclib: l'audio chiesto dura {guess.Difference} s più della voce: correzione proposta {guess.OffsetMs} ms");

        // un brano che non esiste: 404, quindi «non c'è», non «non ha risposto»
        var nothing = await provider.LookupAsync(new LyricsQuery("Nessun brano con questo titolo zzqx", "Nessuno zzqx", Duration: 100));
        Note($"lrclib brano inesistente: {nothing}");
        Assert.Equal(LyricsLookup.NotFound, nothing);
    }

    [Fact]
    public async Task Ttml()
    {
        Assert.SkipUnless(Environment.GetEnvironmentVariable("LIVE") == "1", "Va sulla rete vera: solo con LIVE=1");
        var provider = new TtmlLyricsProvider(http, identity);
        var query = new LyricsQuery("Get Lucky", "Daft Punk", "Random Access Memories", 369);
        var url = provider.Url(query);
        Assert.NotNull(url);
        var response = await http.GetAsync(url, identity);
        var data = response.Data;
        Note($"ttml: stato {response.StatusCode}, limite {response.Header("x-ratelimit-limit") ?? "?"}, restano {response.Header("x-ratelimit-remaining") ?? "?"}, corpo: {Encoding.UTF8.GetString(data, 0, Math.Min(160, data.Length))}");
        if (response.StatusCode == 200 && Decode(data)?.GetValueOrDefault("ttml") is { } text)
        {
            // il metodo si chiama come il tipo: serve il nome intero
            var document = global::PlayerCore.Ttml.ReadDocument(text, query.Duration);
            var voices = document?.Lyrics.Lines.Select(l => l.Voice).OfType<LyricVoice>().Distinct() ?? Enumerable.Empty<LyricVoice>();
            Note($"ttml letto: {document?.Lyrics.Lines.Count ?? 0} righe, parole vere {document?.Lyrics.WordTimingIsReal ?? false}, voci [{string.Join(", ", voices)}], cori {document?.Lyrics.Lines.Count(l => l.Background is not null) ?? 0}, durata {document?.Duration ?? 0}");
            Assert.NotNull(document);
        }
        else
        {
            // senza chiave il servizio rifiuta i brani che non ha già in memoria: per noi è «niente da qui»
            Assert.Contains(response.StatusCode, new[] { 401, 403, 404, 429 });
        }
    }

    /// <summary>Il corpo come dizionario di testi, o niente se non lo è.</summary>
    static Dictionary<string, string>? Decode(byte[] data)
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, string>>(data); }
        catch (JsonException) { return null; }
    }

    [Fact]
    public async Task Audius()
    {
        Assert.SkipUnless(Environment.GetEnvironmentVariable("LIVE") == "1", "Va sulla rete vera: solo con LIVE=1");
        var source = new AudiusSource(http, identity);
        var tracks = await source.SearchAsync("lofi", 5);
        var first = tracks.FirstOrDefault();
        Assert.NotNull(first);
        Note($"audius search: {tracks.Count} brani; primo: {first.Title} | {first.ArtistLine} | key {first.Key} | {first.DurationMs ?? 0} ms | copertina {first.Artwork is not null}");
        Assert.StartsWith("au:", first.Key);
        var playable = await source.ResolveAsync(first);
        Assert.NotNull(playable);
        Note($"audius audio: {playable.Url.AbsoluteUri}");
        // l'audio non si scarica: si guarda solo che l'indirizzo risponda (un byte)
        var request = new HttpRequest(playable.Url)
        {
            Headers = new Dictionary<string, string> { ["Range"] = "bytes=0-0", ["User-Agent"] = identity.UserAgent },
        };
        var response = await http.SendAsync(request);
        Note($"audius audio: stato {response.StatusCode}, tipo {response.Header("Content-Type") ?? "?"}, da {response.Url.Host}");
        Assert.Contains(response.StatusCode, new[] { 200, 206 });
    }

    [Fact]
    public async Task Archive()
    {
        Assert.SkipUnless(Environment.GetEnvironmentVariable("LIVE") == "1", "Va sulla rete vera: solo con LIVE=1");
        var source = new InternetArchiveSource(http, identity, new InternetArchiveSource.Settings(MaxItems: 2));
        var tracks = await source.SearchAsync("kevin macleod netlabel", 4);
        Note($"archive search: {tracks.Count} brani");
        foreach (var track in tracks.Take(3))
            Note($"archive: {track.Title} | {track.ArtistLine} | {track.DurationMs ?? 0} ms | {track.Key}");
        var first = tracks.FirstOrDefault();
        Assert.NotNull(first);
        Assert.StartsWith("ia:", first.Key);
        var playable = await source.ResolveAsync(first);
        Assert.NotNull(playable);
        Note($"archive audio: {playable.Url.AbsoluteUri} ({playable.Mime ?? "?"})");
        Assert.StartsWith("https://archive.org/download/", playable.Url.AbsoluteUri);
    }
}
