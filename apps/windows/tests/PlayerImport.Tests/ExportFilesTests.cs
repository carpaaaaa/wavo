// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/ExportFilesTests.swift.
using System.Text;
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class ExportFilesTests
{
    // MARK: Archivio dei dati dell'account Spotify

    [Fact]
    public void LibreriaSpotify()
    {
        var file = Fixture.File("spotify-export/YourLibrary.json");
        Assert.Equal(FileFormat.SpotifyLibrary, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        Assert.Equal(["Liked Songs", "Saved Albums", "Followed Artists"], bundle.Collections.Select(c => c.Name));
        Assert.Equal([CollectionKind.Liked, CollectionKind.Albums, CollectionKind.Artists], bundle.Collections.Select(c => c.Kind));
        Assert.All(bundle.Collections, c => Assert.Equal(ImportOrigin.SpotifyExport, c.Origin));

        var liked = bundle.Collections[0].Items;
        Assert.Equal(["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "Nude"], liked.Select(t => t.Title));
        Assert.True(liked[0].Artist == "Daft Punk" && liked[0].Album == "Random Access Memories");
        Assert.True(liked[0].SourceService == "spotify" && liked[0].SourceId == "69kOkLUCkxIZYexIgSG8rq");
        // senza indirizzo il brano resta, senza identificativo
        Assert.True(liked[2].SourceId is null && liked[2].SourceUrl is null);

        var albums = bundle.Collections[1].Albums;
        Assert.Equal(["In Rainbows", "Dummy"], albums.Select(a => a.Title));
        Assert.Equal("Radiohead", albums[0].Artist);
        Assert.Equal("5vkqYmiPBYLaalcmjujWxK", albums[0].SourceId);
        Assert.Equal(["Massive Attack", "Björk"], bundle.Collections[2].Artists.Select(a => a.Name));
        // un brano senza titolo e un artista senza nome
        Assert.Equal(["YourLibrary.json: 2 entries without a name were skipped."], bundle.Warnings);
    }

    [Fact]
    public void PlaylistSpotifyConEpisodioEFileLocale()
    {
        var file = Fixture.File("spotify-export/Playlist1.json");
        Assert.Equal(FileFormat.SpotifyPlaylists, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        Assert.Equal(["Road trip", "Empty one", "Playlist 3"], bundle.Collections.Select(c => c.Name));

        var trip = bundle.Collections[0];
        Assert.True(trip.Description == "For the long drive south" && trip.Kind == CollectionKind.Playlist);
        // l'episodio di podcast e la voce senza titolo restano fuori; l'ordine degli altri non cambia
        Assert.Equal(["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "Demo #01", "Glory Box"], trip.Items.Select(t => t.Title));
        Assert.Equal(ImportDates.Parse("2023-08-01"), trip.Items[0].AddedAt);
        var local = trip.Items[2];
        Assert.True(local.Artist == "Old Band" && local.Album == "Garage Tapes" && local.DurationMs == 187_000 && local.SourceId is null);
        Assert.True(trip.Items[3].Artist == "" && trip.Items[3].AddedAt is null);
        Assert.Empty(bundle.Collections[1].Items);
        Assert.Equal(["Road trip: 1 podcast episodes were skipped.", "Road trip: 1 entries could not be read and were skipped."], bundle.Warnings);
    }

    [Fact]
    public void CartellaInteraDellArchivio()
    {
        var bundle = FileImporter.ReadPath(Fixture.Path("spotify-export"));
        // la cronologia d'ascolto e i dati dell'account non c'entrano e non fanno rumore
        Assert.Equal(["Road trip", "Empty one", "Playlist 3", "Liked Songs", "Saved Albums", "Followed Artists"], bundle.Collections.Select(c => c.Name));
        Assert.Equal(3, bundle.Warnings.Count);
        Assert.Equal(FileFormat.Unknown, FileImporter.Detect(Fixture.File("spotify-export/StreamingHistory_music_0.json")));
    }

    // MARK: Libreria Apple Music / iTunes

    [Fact]
    public void LibreriaAppleSenzaPlaylistDiSistema()
    {
        var file = Fixture.File("apple/Library.xml");
        Assert.Equal(FileFormat.AppleLibrary, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        // via: libreria intera, Musica, Scaricati, Podcast, le intelligenti di serie, la cartella, quella di soli podcast
        Assert.Equal(["Favorite Songs", "Road Trip", "Seventies, more or less", "Nothing yet", "Library"], bundle.Collections.Select(c => c.Name));
        Assert.Equal([CollectionKind.Liked, CollectionKind.Playlist, CollectionKind.Playlist, CollectionKind.Playlist, CollectionKind.Playlist],
            bundle.Collections.Select(c => c.Kind));

        Assert.Equal(["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Heroes - 2017 Remaster"], bundle.Collections[0].Items.Select(t => t.Title));
        var trip = bundle.Collections[1];
        Assert.Equal(["Teardrop", "Get Lucky (feat. Pharrell Williams & Nile Rodgers)"], trip.Items.Select(t => t.Title));
        Assert.Equal("For the long drive south", trip.Description);
        Assert.Equal(["Heroes - 2017 Remaster", "September"], bundle.Collections[2].Items.Select(t => t.Title));
        Assert.Empty(bundle.Collections[3].Items);

        var library = bundle.Collections[4].Items;
        Assert.Equal(["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Heroes - 2017 Remaster", "Teardrop", "September"], library.Select(t => t.Title));
        Assert.True(library[0].Artist == "Daft Punk" && library[0].Album == "Random Access Memories" && library[0].DurationMs == 369_626);
        Assert.Equal(ImportDates.Parse("2021-03-04T18:22:11Z"), library[0].AddedAt);
        // senza artista si prende quello dell'album
        Assert.Equal("Earth, Wind & Fire", library[3].Artist);

        Assert.Equal(["Road Trip: 1 items that are not songs were skipped.",
            "Library.xml: 3 items that are not songs (podcasts, videos, audiobooks) were left out."], bundle.Warnings);
    }

    [Fact]
    public void PlistCheNonÈUnaLibreria()
    {
        var xml = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Major Version</key><integer>1</integer></dict></plist>";
        var bundle = FileImporter.Read(new ImportFile("Other.xml", Utf8(xml)));
        Assert.Empty(bundle.Collections);
        Assert.Equal(["Other.xml: this property list is not a music library."], bundle.Warnings);
    }

    // MARK: Google Takeout

    [Fact]
    public void BraniDellaLibreriaYouTubeMusic()
    {
        var file = Fixture.File("takeout/music library songs.csv");
        Assert.Equal(FileFormat.TakeoutSongs, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        var collection = bundle.Collections.First();
        Assert.True(collection.Name == "Library Songs" && collection.Kind == CollectionKind.Liked && collection.Origin == ImportOrigin.YouTubeTakeout);
        Assert.Equal(["Never Gonna Give You Up", "Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop"], collection.Items.Select(t => t.Title));
        Assert.Equal(["Daft Punk", "Pharrell Williams", "Nile Rodgers"], collection.Items[1].ArtistNames!);
        Assert.True(collection.Items[0].Artist == "Rick Astley" && collection.Items[0].Album == "Whenever You Need Somebody");
        Assert.True(collection.Items[0].SourceService == "youtube" && collection.Items[0].SourceId == "dQw4w9WgXcQ");
        Assert.Equal(["music library songs.csv: 1 rows without a title were skipped."], bundle.Warnings);
    }

    [Fact]
    public void PlaylistDiSoleSigleEsceSenzaTitoli()
    {
        var file = Fixture.File("takeout/Road trip-videos.csv");
        Assert.Equal(FileFormat.TakeoutPlaylist, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        // niente titoli nel file: i brani escono con la sola sigla, il titolo si cerca dopo
        var playlist = bundle.Collections.First();
        Assert.True(playlist.Name == "Road trip" && playlist.Kind == CollectionKind.Playlist && playlist.Origin == ImportOrigin.YouTubeTakeout);
        Assert.Equal(["dQw4w9WgXcQ", "h5EofwRzit0", "u7K72X4eo_s"], playlist.Items.Select(t => t.SourceId));
        Assert.All(playlist.Items, t => Assert.True(t.Title.Length == 0 && t.SourceService == ImportService.YouTube));
        Assert.NotNull(playlist.Items[0].AddedAt);
        Assert.Empty(bundle.Warnings);
        Assert.Equal(3, bundle.Rows.First().Untitled);

        var old = Fixture.File("takeout/old-format.csv");
        Assert.Equal(FileFormat.TakeoutPlaylist, FileImporter.Detect(old));
        var oldBundle = FileImporter.Read(old);
        Assert.True(oldBundle.Collections.First().Name == "Summer 2019" && oldBundle.Collections.First().Items.Count == 2);
    }

    [Fact]
    public void LikedMusicDiTakeoutVaFraIPreferiti()
    {
        var bundle = TakeoutReader.ReadPlaylist("Video ID,Playlist Video Creation Timestamp\ndQw4w9WgXcQ,2024-01-01T00:00:00+00:00\n", "Liked music-videos.csv");
        Assert.Equal(CollectionKind.Liked, bundle.Collections.First().Kind);
    }

    [Fact]
    public void CartellaDiTakeout()
    {
        Assert.Equal(FileFormat.TakeoutIndex, FileImporter.Detect(Fixture.File("takeout/playlists.csv")));
        var bundle = FileImporter.ReadPath(Fixture.Path("takeout"));
        Assert.Equal(new HashSet<string> { "Library Songs", "Road trip", "Summer 2019" }, bundle.Collections.Select(c => c.Name).ToHashSet());
        // le sigle della libreria danno già il titolo di un brano della playlist
        var known = YouTubeTitles.Library(bundle);
        Assert.Equal("Never Gonna Give You Up", known["dQw4w9WgXcQ"].Title);
    }

    // MARK: M3U, testo, JSON

    [Fact]
    public void PlaylistM3U()
    {
        var file = Fixture.File("lists/late-night.m3u8");
        Assert.Equal(FileFormat.M3u, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        var collection = bundle.Collections.First();
        Assert.True(collection.Name == "Late Night" && collection.Origin == ImportOrigin.M3u);
        Assert.Equal(["Get Lucky", "Teardrop", "Glory Box", "Nude", "Jóga"], collection.Items.Select(t => t.Title));
        Assert.Equal(["Daft Punk", "Massive Attack", "Portishead", "Radiohead", "Björk"], collection.Items.Select(t => t.Artist));
        Assert.Equal([369_000, null, 305_000, null, 240_500], collection.Items.Select(t => t.DurationMs));
        Assert.Equal("Dummy", collection.Items[2].Album);
        Assert.Equal(["late-night.m3u8: 1 entries with no title (streams or bare links) were skipped."], bundle.Warnings);
    }

    [Fact]
    public void M3uSenzaIntestazioneETrattiniTipografici()
    {
        // senza #EXTM3U, nella codifica di Windows, e coi trattini medio e lungo fra artista e titolo (scritti coi codici)
        var text = "#EXTINF:200,Sigur Rós \u2013 Hoppípolla\nhoppipolla.mp3\n#EXTINF:180,Air \u2014 La femme d'argent\n#EXTINF:0,Only A Title\n";
        var file = new ImportFile("mix.m3u", DelimitedText.Windows1252.GetBytes(text));
        var items = FileImporter.Read(file).Collections[0].Items;
        Assert.Equal(["Hoppípolla", "La femme d'argent", "Only A Title"], items.Select(t => t.Title));
        Assert.Equal(["Sigur Rós", "Air", ""], items.Select(t => t.Artist));
        Assert.Equal([200_000, 180_000, null], items.Select(t => t.DurationMs));
    }

    [Fact]
    public void ListaDiTesto()
    {
        var file = Fixture.File("lists/road-trip.txt");
        Assert.Equal(FileFormat.Text, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        var collection = bundle.Collections.First();
        Assert.True(collection.Name == "road-trip" && collection.Origin == ImportOrigin.Text);
        Assert.Equal(["Get Lucky", "Teardrop", "Glory Box", "Nude", "Stand by Me", "Bohemian Rhapsody - Remastered 2011"], collection.Items.Select(t => t.Title));
        // «Stand by Me» in una lista a trattini è un titolo senza artista, non «Stand» di «Me»
        Assert.Equal(["Daft Punk", "Massive Attack", "Portishead", "Radiohead", "", "Queen"], collection.Items.Select(t => t.Artist));
        Assert.Equal(2, bundle.Warnings.Count);
        Assert.Contains("1 lines have no artist", bundle.Warnings[0]);
        Assert.Contains("1 lines are links", bundle.Warnings[1]);
    }

    [Fact]
    public void TitoliCheComincianoColCancelletto()
    {
        var text = "# a comment\n#1 Crush - Garbage\n#\n// another comment\nDaft Punk - Get Lucky\n";
        var items = FileImporter.Read(new ImportFile("list.txt", Utf8(text))).Collections[0].Items;
        // «# testo» è un commento; «#1 Crush» è un titolo e non deve sparire
        Assert.Equal(["#1 Crush", "Daft Punk"], items.Select(t => t.Artist));
        Assert.Equal(["Garbage", "Get Lucky"], items.Select(t => t.Title));
    }

    [Fact]
    public void ListaTitoloByArtista()
    {
        var collection = FileImporter.Read(Fixture.File("lists/by.txt")).Collections.First();
        Assert.Equal(["Get Lucky", "Stand by Me", "Teardrop"], collection.Items.Select(t => t.Title));
        Assert.Equal(["Daft Punk", "Ben E. King", "Massive Attack"], collection.Items.Select(t => t.Artist));
    }

    [Fact]
    public void ListaJsonSemplice()
    {
        var file = Fixture.File("lists/simple.json");
        Assert.Equal(FileFormat.SimpleJson, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        var collection = bundle.Collections.First();
        Assert.True(collection.Name == "simple" && collection.Origin == ImportOrigin.Json);
        Assert.Equal(["Get Lucky", "Teardrop", "Nude"], collection.Items.Select(t => t.Title));
        Assert.Equal([369_626, null, 255_000], collection.Items.Select(t => t.DurationMs));
        Assert.True(collection.Items[0].Isrc == "USQX91300108" && collection.Items[0].Album == "Random Access Memories");
        Assert.Equal("Radiohead", collection.Items[2].Artist);
        Assert.Equal(ImportDates.Parse("2024-02-03T10:00:00Z"), collection.Items[2].AddedAt);
        Assert.Equal(["simple.json: 1 entries without a title were skipped."], bundle.Warnings);
    }

    // MARK: Riconoscere

    public static TheoryData<string, string, FileFormat> Riconoscimenti => new()
    {
        { "backup.zip", "PK\u0003\u0004rest", FileFormat.Archive },
        { "notes", "{\"playlists\": []}", FileFormat.SpotifyPlaylists },
        { "anything.txt", "#EXTM3U\n#EXTINF:1,A - B\n", FileFormat.M3u },
        { "list.csv", "Title,Artist\nA,B\n", FileFormat.Table },
        { "list.txt", "Song;Artist\nA;B\n", FileFormat.Table },
        { "list.txt", "Title\nA\nB\n", FileFormat.Table },
        { "list.txt", "Earth, Wind & Fire - September\nDaft Punk - Get Lucky\n", FileFormat.Text },
        { "data.json", "{\"hello\": 1}", FileFormat.Unknown },
        { "data.json", "not json", FileFormat.Unknown },
        { "songs.json", "[{\"title\": \"A\", \"artist\": \"B\"}]", FileFormat.SimpleJson },
        { "list.json", "{\"name\": \"Mix\", \"tracks\": [{\"title\": \"A\"}]}", FileFormat.SimpleJson },
        { "empty.txt", "   \n", FileFormat.Unknown },
        { "Playlist1.json", "{\"playlists\": [{\"name\": \"x\", \"items\": []}]}", FileFormat.SpotifyPlaylists },
        { "videos.csv", "Video ID,Playlist Video Creation Timestamp\nabc,2023\n", FileFormat.TakeoutPlaylist },
        // «Name» senza un artista accanto può essere qualunque cosa
        { "contacts.csv", "Name,Email\nA,b@example.com\n", FileFormat.Unknown },
        { "export.csv", "Name,Artist\nA,B\n", FileFormat.Table },
    };

    [Theory]
    [MemberData(nameof(Riconoscimenti))]
    public void Riconoscimento(string name, string content, FileFormat expected) =>
        Assert.Equal(expected, FileImporter.Detect(new ImportFile(name, Utf8(content))));

    /// <summary>Un JSON salvato col segno UTF-8 in testa (capita spesso su Windows) si riconosce e si legge lo stesso.</summary>
    [Fact]
    public void JsonColSegnoUtf8InTesta()
    {
        var file = new ImportFile("x.json", new byte[] { 0xEF, 0xBB, 0xBF }.Concat(Utf8("[{\"title\":\"A\"}]")).ToArray());
        Assert.Equal(FileFormat.SimpleJson, FileImporter.Detect(file));
        Assert.Equal(["A"], FileImporter.Read(file).Collections[0].Items.Select(t => t.Title));
    }

    [Fact]
    public void AvvisiPerQuelloCheNonSiLegge()
    {
        var zip = FileImporter.Read(new ImportFile("my_spotify_data.zip", [0x50, 0x4B, 0x03, 0x04, 0, 0]));
        Assert.Empty(zip.Collections);
        Assert.Equal(["my_spotify_data.zip: this is an archive. Unzip it and choose the folder."], zip.Warnings);
        Assert.Equal(["No files to import."], FileImporter.Read(new List<ImportFile>()).Warnings);
        var two = FileImporter.Read([new ImportFile("a.json", Utf8("{}")), new ImportFile("b.bin", [0, 1, 2, 0])]);
        Assert.Empty(two.Collections);
        Assert.Equal(["Nothing to import was found in 2 files."], two.Warnings);
    }

    // MARK: Andata e ritorno

    [Fact]
    public void AndataERitornoDelFormatoProprio()
    {
        var original = new ImportBundle();
        original.Append(FileImporter.Read(Fixture.File("csv/exported-playlist.csv")));
        original.Append(FileImporter.Read(Fixture.File("csv/multi.csv")));
        original.Append(FileImporter.Read(Fixture.File("spotify-export/YourLibrary.json")));
        original.Append(FileImporter.Read(Fixture.File("apple/Library.xml")));
        original.Collections[0] = original.Collections[0] with
        {
            Completeness = ImportCompleteness.Partial,
            DeclaredCount = 250,
            SourceUrl = new Uri("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"),
            Description = "Riga uno\nriga \"due\"",
        };
        Assert.True(original.Collections.Count >= 12 && original.Warnings.Count > 0);

        var data = ImportBundleCodec.Encode(original, ImportDates.Parse("2026-11-27T09:00:00Z"));
        var text = Encoding.UTF8.GetString(data);
        Assert.Contains("\"format\" : \"player.import.bundle\"", text);
        Assert.Contains("\"version\" : 1", text);
        Assert.Contains("\"exported_at\" : \"2026-11-27T09:00:00Z\"", text);
        Assert.Contains("\"added_at\" : \"2021-03-04T18:22:11Z\"", text);
        Assert.Contains("\"duration_ms\" : 369626", text);

        Assert.Equal(original, ImportBundleCodec.Decode(data));
        // lo stesso file si riconosce e si rilegge anche passando dal lettore di file
        var file = new ImportFile("library-backup.json", data);
        Assert.Equal(FileFormat.Bundle, FileImporter.Detect(file));
        Assert.Equal(original, FileImporter.Read(file));
        // due salvataggi uguali danno due file uguali
        Assert.Equal(data, ImportBundleCodec.Encode(original, ImportDates.Parse("2026-11-27T09:00:00Z")));
    }

    [Fact]
    public void FormatoProprioTollerante()
    {
        // scritto a mano, senza busta e con campi in meno
        var json = "{\"collections\": [{\"name\": \"Mix\", \"items\": [{\"title\": \"A\"}, {\"title\": \"B\", \"artists\": [\"X\", \"Y\"], \"added_at\": \"2024-01-01\"}]}]}";
        var bundle = ImportBundleCodec.Decode(Utf8(json));
        Assert.Equal(CollectionKind.Playlist, bundle.Collections[0].Kind);
        Assert.Equal(["", "X, Y"], bundle.Collections[0].Items.Select(t => t.Artist));
        Assert.Equal(ImportDates.Parse("2024-01-01"), bundle.Collections[0].Items[1].AddedAt);
        // una versione più nuova si legge e lo si dice
        var newer = "{\"format\": \"player.import.bundle\", \"version\": 9, \"collections\": []}";
        Assert.Single(ImportBundleCodec.Decode(Utf8(newer)).Warnings);
    }

    /// <summary>
    /// Sul Mac il formato di andata e ritorno passa anche da JSONEncoder; qui System.Text.Json con le opzioni comuni deve
    /// dare e rileggere gli stessi nomi dei campi.
    /// </summary>
    [Fact]
    public void StessiCampiConLeOpzioniComuni()
    {
        var bundle = FileImporter.Read(Fixture.File("csv/exported-playlist.csv"));
        var json = System.Text.Json.JsonSerializer.Serialize(bundle, PlayerModels.Json.Options);
        Assert.Contains("\"duration_ms\":369626", json);
        Assert.Contains("\"source_service\":\"spotify\"", json);
        Assert.Equal(bundle, System.Text.Json.JsonSerializer.Deserialize<ImportBundle>(json, PlayerModels.Json.Options));
    }
}
