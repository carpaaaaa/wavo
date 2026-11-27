// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/TableTests.swift.
using System.Text;
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class TableTests
{
    static List<List<string>> Rows(params string[][] rows) => rows.Select(r => r.ToList()).ToList();

    // MARK: Il lettore di righe

    [Fact]
    public void CampiConVirgoletteVirgoleERitorniACapo()
    {
        var text = "a,b,c\r\n\"x, y\",\"he said \"\"hi\"\"\",\"line1\nline2\"\r\n\r\n,,\r\nlast,12\" Mix,\r\n";
        Assert.Equal(Rows(["a", "b", "c"], ["x, y", "he said \"hi\"", "line1\nline2"], ["last", "12\" Mix", ""]), DelimitedText.Records(text));
    }

    [Fact]
    public void UltimaRigaSenzaRitornoACapoESoloRitornoCarrello()
    {
        Assert.Equal(Rows(["a", "b"], ["c", "d"]), DelimitedText.Records("a,b\rc,d"));
        Assert.Equal(Rows(["a", ""]), DelimitedText.Records("a,\"\""));
        Assert.Equal(Rows(["\""]), DelimitedText.Records("\"\"\"\"\n"));
    }

    [Fact]
    public void SeparatoreRiconosciuto()
    {
        Assert.Equal(';', DelimitedText.Delimiter("a;b;c\n1;2;3"));
        Assert.Equal('\t', DelimitedText.Delimiter("a\tb\tc\n"));
        // il punto e virgola dentro le virgolette non conta
        Assert.Equal(',', DelimitedText.Delimiter("\"a;b;c;d\",e,f\n"));
        Assert.Equal(Rows(["Title", "Artist"], ["X", "Y"]), DelimitedText.Records("sep=;\nTitle;Artist\nX;Y\n"));
        Assert.Equal(Rows(["Title", "Artist"]), DelimitedText.Records("Title,Artist\nX,Y\nZ,W\n", limit: 1));
    }

    [Fact]
    public void Codifiche()
    {
        var plain = "Title,Artist\nJóga,Björk\n";
        var withBom = new byte[] { 0xEF, 0xBB, 0xBF }.Concat(Utf8(plain)).ToArray();
        Assert.Equal(plain, DelimitedText.Decode(withBom));
        var utf16 = new byte[] { 0xFF, 0xFE }.Concat(Encoding.Unicode.GetBytes(plain)).ToArray();
        Assert.Equal(plain, DelimitedText.Decode(utf16));
        var latin = Encoding.Latin1.GetBytes(plain);
        Assert.Equal(plain, DelimitedText.Decode(latin));
    }

    // MARK: Un file vero, con tutto quello che può andare storto

    [Fact]
    public void PlaylistEsportataConCampiDifficili()
    {
        var file = Fixture.File("csv/exported-playlist.csv");
        Assert.Equal(FileFormat.Table, FileImporter.Detect(file));
        var bundle = FileImporter.Read(file);
        var collection = Assert.Single(bundle.Collections);
        Assert.True(collection.Name == "exported-playlist" && collection.Kind == CollectionKind.Playlist && collection.Origin == ImportOrigin.Table);
        Assert.Equal(6, collection.Items.Count);

        var first = collection.Items[0];
        Assert.Equal("Get Lucky (feat. Pharrell Williams & Nile Rodgers)", first.Title);
        Assert.Equal("Daft Punk, Pharrell Williams, Nile Rodgers", first.Artist);
        Assert.Equal(["Daft Punk", "Pharrell Williams", "Nile Rodgers"], first.ArtistNames!);
        Assert.True(first.Album == "Random Access Memories" && first.DurationMs == 369_626 && first.Isrc == "USQX91300108");
        Assert.Equal(ImportDates.Parse("2021-03-04T18:22:11Z"), first.AddedAt);
        Assert.True(first.SourceService == "spotify" && first.SourceId == "69kOkLUCkxIZYexIgSG8rq");
        Assert.Equal("https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq", first.SourceUrl?.OriginalString);

        // virgole dentro il titolo
        Assert.Equal("Harder, Better, Faster, Stronger", collection.Items[1].Title);
        // il codice ISRC scritto coi trattini
        Assert.Equal("GBUM71029604", collection.Items[2].Isrc);
        // virgolette raddoppiate, pollici, e una virgola che fa parte del nome
        var fourth = collection.Items[3];
        Assert.True(fourth.Title == "She Said \"Yeah\"" && fourth.Album == "12\" Singles, Vol. 1");
        Assert.True(fourth.Artist == "Tyler, The Creator" && fourth.ArtistNames is null);
        // ritorni a capo dentro i campi, e due artisti separati da virgola senza spazio
        var fifth = collection.Items[4];
        Assert.True(fifth.Title == "Two\nLines" && fifth.Album == "Album with\r\nnewline");
        Assert.Equal(["First One", "Second One"], fifth.ArtistNames!);
        Assert.Equal("First One, Second One", fifth.Artist);
        // un file locale: resta, senza identificativo
        Assert.True(collection.Items[5].Title == "Demo" && collection.Items[5].SourceId is null && collection.Items[5].DurationMs == 187_000);

        Assert.Equal(["exported-playlist.csv: 1 rows without a title were skipped."], bundle.Warnings);
    }

    [Fact]
    public void PiùPlaylistInUnFileConPuntoEVirgola()
    {
        var bundle = FileImporter.Read(Fixture.File("csv/multi.csv"));
        Assert.Equal(["Workout", "Chill", "Favorite Tracks", "Saved Albums", "Followed Artists"], bundle.Collections.Select(c => c.Name));
        Assert.Equal([CollectionKind.Playlist, CollectionKind.Playlist, CollectionKind.Liked, CollectionKind.Albums, CollectionKind.Artists],
            bundle.Collections.Select(c => c.Kind));
        Assert.Equal(["Around the World", "One More Time"], bundle.Collections[0].Items.Select(t => t.Title));
        Assert.Equal(["Teardrop", "Glory Box"], bundle.Collections[1].Items.Select(t => t.Title));
        Assert.Equal([new ImportedAlbum("In Rainbows", "Radiohead")], bundle.Collections[3].Albums);
        Assert.Equal([new ImportedArtist("Massive Attack")], bundle.Collections[4].Artists);
        var track = bundle.Collections[0].Items[0];
        Assert.True(track.Isrc == "GBDUW0000053" && track.SourceService == "spotify" && track.SourceId == "1pKYYY0dkg23sQQXi0Q5zN");
        Assert.Equal(["multi.csv: 1 podcast episodes were skipped."], bundle.Warnings);
    }

    [Fact]
    public void DurateInOgniForma()
    {
        var text = "Title,Artist,Album,Duration\nA,X,,3:35\nB,X,,215\nC,X,,215000\nD,X,,1:02:03\nE,X,,\nF,X,,soon\n";
        var items = FileImporter.Read(new ImportFile("d.csv", Utf8(text))).Collections[0].Items;
        Assert.Equal([215_000, 215_000, 215_000, 3_723_000, null, null], items.Select(t => t.DurationMs));
    }

    [Fact]
    public void NumeriAssurdiNonFannoCadereNiente()
    {
        // un file rovinato o scritto apposta male: la durata resta ignota, il brano resta
        var text = "Title,Artist,Duration (ms),Added At\nA,X,1e300,9999-99-99\nB,X,99999999999999999999999999,2021-03-04T25:00:00Z\nC,X,-5,\nD,X,nan,\n";
        var items = FileImporter.Read(new ImportFile("d.csv", Utf8(text))).Collections[0].Items;
        Assert.Equal(["A", "B", "C", "D"], items.Select(t => t.Title));
        Assert.All(items, t => Assert.True(t.DurationMs is null && t.AddedAt is null));

        var m3u = FileImporter.Read(new ImportFile("x.m3u", Utf8("#EXTINF:1e300,A - B\n#EXTINF:99999999999999999999,C - D\n")));
        Assert.Equal([null, null], m3u.Collections[0].Items.Select(t => t.DurationMs));
        var json = FileImporter.Read(new ImportFile("x.json", Utf8("[{\"title\":\"A\",\"duration_ms\":1e40},{\"title\":\"B\",\"duration\":1e300}]")));
        Assert.Equal([null, null], json.Collections[0].Items.Select(t => t.DurationMs));
        Assert.Null(SpotifyExportReader.LocalTrack("spotify:local:A:B:C:9223372036854775807")?.DurationMs);
        Assert.EndsWith("Z", ImportDates.Format(DateTimeOffset.MaxValue));
        Assert.EndsWith("Z", ImportDates.Format(DateTimeOffset.MinValue));
        Assert.Null(ImportText.DurationMs("999999999999:00", ImportText.DurationUnit.Auto));
    }

    [Fact]
    public void EsportazioneATabulazioniInUtf16()
    {
        // come esce «Esporta playlist» in testo Unicode: tabulazioni, UTF-16 e solo ritorni carrello
        var text = "Name\tArtist\tComposer\tAlbum\tGenre\tTime\tDate Added\tKind\r"
            + "Get Lucky\tDaft Punk\tThomas Bangalter\tRandom Access Memories\tDance\t370\t3/4/21, 6:22 PM\tApple Music AAC audio file\r"
            + "Teardrop\tMassive Attack\t\tMezzanine\tElectronic\t331\t5/1/21, 8:00 AM\tMPEG audio file\r";
        var file = new ImportFile("Road Trip.txt", new byte[] { 0xFF, 0xFE }.Concat(Encoding.Unicode.GetBytes(text)).ToArray());
        Assert.Equal(FileFormat.Table, FileImporter.Detect(file));
        var collection = FileImporter.Read(file).Collections.First();
        Assert.Equal("Road Trip", collection.Name);
        Assert.Equal(["Get Lucky", "Teardrop"], collection.Items.Select(t => t.Title));
        Assert.Equal([370_000, 331_000], collection.Items.Select(t => t.DurationMs));
        Assert.Equal("Random Access Memories", collection.Items[0].Album);
        // una data che può voler dire due giorni diversi non si indovina
        Assert.Null(collection.Items[0].AddedAt);
    }

    [Fact]
    public void ColonneNumerateEIntestazioniInMaiuscolo()
    {
        var text = "TITLE,ARTIST 1,ARTIST 2,ALBUM,ISRC,DURATION (MS)\nGet Lucky,Daft Punk,Pharrell Williams,Random Access Memories,USQX91300108,369626\n";
        var item = FileImporter.Read(new ImportFile("x.csv", Utf8(text))).Collections[0].Items[0];
        Assert.Equal(["Daft Punk", "Pharrell Williams"], item.ArtistNames!);
        Assert.True(item.DurationMs == 369_626 && item.Isrc == "USQX91300108");
    }

    [Fact]
    public void SenzaColonnaDelTitoloSiAvvisa()
    {
        var bundle = FileImporter.Read(new ImportFile("numbers.csv", Utf8("a,b\n1,2\n")));
        Assert.Empty(bundle.Collections);
        Assert.Equal(["numbers.csv: the format was not recognised."], bundle.Warnings);
    }

    // MARK: Date

    [Fact]
    public void Date()
    {
        Assert.Equal(0, ImportDates.UnixSeconds(ImportDates.Parse("1970-01-01T00:00:00Z")!.Value));
        Assert.Equal(1_690_848_000, ImportDates.UnixSeconds(ImportDates.Parse("2023-08-01")!.Value));
        Assert.Equal(1_614_882_131, ImportDates.UnixSeconds(ImportDates.Parse("2021-03-04T18:22:11Z")!.Value));
        Assert.Equal(ImportDates.Parse("2021-03-04T18:22:11Z"), ImportDates.Parse("2021-03-04 18:22:11 UTC"));
        Assert.Equal(ImportDates.Parse("2021-03-04T18:22:11Z"), ImportDates.Parse("2021-03-04T20:22:11+02:00"));
        Assert.Equal(1_614_882_131.5, ImportDates.UnixSeconds(ImportDates.Parse("2021-03-04T18:22:11.500Z")!.Value));
        Assert.True(ImportDates.Parse("3/4/21") is null && ImportDates.Parse("2021-13-01") is null && ImportDates.Parse("") is null);
        Assert.Equal("2021-03-04T18:22:11Z", ImportDates.Format(ImportDates.FromUnix(1_614_882_131L)!.Value));
        Assert.Equal("2021-03-04T18:22:11.500Z", ImportDates.Format(ImportDates.FromUnix(1_614_882_131.5)!.Value));
        Assert.Equal("1969-12-31T23:59:59Z", ImportDates.Format(ImportDates.FromUnix(-1L)!.Value));
        Assert.True(ImportDates.IsoDurationMs("PT3M29S") == 209_000 && ImportDates.IsoDurationMs("PT1H2M3S") == 3_723_000);
        Assert.Null(ImportDates.IsoDurationMs("3:29"));
    }
}
