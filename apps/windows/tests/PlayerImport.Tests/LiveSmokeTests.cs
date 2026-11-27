// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/LiveSmokeTests.swift.

namespace PlayerImport.Tests;

/// <summary>
/// Una prova vera contro gli indirizzi pubblici, per vedere se le forme sono ancora quelle che i lettori si aspettano.
/// Parte solo con <c>LIVE=1</c> nell'ambiente: poche richieste, una dopo l'altra, con una pausa in mezzo. Senza, si salta.
/// </summary>
public class LiveSmokeTests
{
    static readonly ClientIdentity Identity = new("music-import-smoke-test", "0.1");

    static Task Pause() => Task.Delay(TimeSpan.FromSeconds(1.5));

    static void Describe(string label, ImportBundle bundle)
    {
        foreach (var c in bundle.Collections)
        {
            var first = c.Items.FirstOrDefault();
            Console.WriteLine($"LIVE {label}: \"{c.Name}\" kind={c.Kind.RawValue()} tracks={c.Items.Count} albums={c.Albums.Count}"
                + $" declared={c.DeclaredCount?.ToString() ?? "-"} completeness={c.Completeness.RawValue()}"
                + $" withArtist={c.Items.Count(t => t.Artist.Length > 0)} withDuration={c.Items.Count(t => t.DurationMs is not null)}"
                + $" withISRC={c.Items.Count(t => t.Isrc is not null)} withSourceID={c.Items.Count(t => t.SourceId is not null)}"
                + $" first=\"{first?.Title ?? "-"}\" by \"{first?.Artist ?? "-"}\"");
        }
        foreach (var warning in bundle.Warnings) Console.WriteLine($"LIVE {label} warning: {warning}");
        if (bundle.Collections.Count == 0 && bundle.Warnings.Count == 0) Console.WriteLine($"LIVE {label}: nothing");
    }

    [Fact]
    public async Task IndirizziPubblici()
    {
        Assert.SkipUnless(Environment.GetEnvironmentVariable("LIVE") == "1", "Live checks run only with LIVE=1.");
        var http = ImportHttp.CreateClient();
        var importer = new LinkImporter(Identity, http);

        // API pubbliche di Deezer: playlist, album, brano, e un errore scritto nella risposta
        var deezer = new DeezerReader(http, Identity);
        var playlist = await deezer.PlaylistAsync("908622995");
        Describe("deezer playlist", new ImportBundle([playlist]));
        Assert.True(playlist.Items.Count > 0 && playlist.Items.All(t => t.Title.Length > 0 && t.Artist.Length > 0 && t.SourceId is not null));
        Assert.Equal(ImportCompleteness.Complete, playlist.Completeness);
        await Pause();

        var album = await deezer.AlbumAsync("302127");
        Describe("deezer album", new ImportBundle([album]));
        Assert.True(album.Albums.FirstOrDefault()?.Title == "Discovery" && album.Albums[0].Artist == "Daft Punk" && album.Items.Count > 0);
        await Pause();

        var track = await deezer.TrackAsync("3135556");
        Console.WriteLine($"LIVE deezer track: \"{track.Title}\" by \"{track.Artist}\" isrc={track.Isrc ?? "-"} ms={track.DurationMs ?? 0}");
        Assert.Equal("GBDUW0000059", track.Isrc);
        await Pause();

        var missing = await Assert.ThrowsAsync<ImportException>(() => deezer.PlaylistAsync("1"));
        Assert.Equal(ImportError.NotFound, missing.Error);
        await Pause();

        // pagina pubblica di Spotify: una playlist corta e una più lunga di cento brani
        var shortList = await importer.ReadAsync("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M");
        Describe("spotify page", shortList);
        Assert.True(shortList.Collections.First().Items.Count > 0);
        await Pause();

        var longList = await importer.ReadAsync("https://open.spotify.com/playlist/37i9dQZF1DX4o1oenSJRJd");
        Describe("spotify page, long playlist", longList);
        Assert.Equal(ImportCompleteness.Partial, longList.Collections.First().Completeness);
        await Pause();

        // pagina pubblica di Apple Music: una playlist e un album
        var apple = await importer.ReadAsync("https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb");
        Describe("apple page", apple);
        Assert.True(apple.Collections.First().Items.Count > 0);
        await Pause();

        var appleAlbum = await importer.ReadAsync("https://music.apple.com/us/album/random-access-memories/617154241");
        Describe("apple album page", appleAlbum);
        Assert.Equal("Daft Punk", appleAlbum.Collections.First().Albums.First().Artist);
    }
}
