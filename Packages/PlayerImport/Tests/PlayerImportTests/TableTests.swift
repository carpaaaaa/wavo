import Foundation
import Testing
@testable import PlayerImport

@Suite struct TableTests {
    // MARK: Il lettore di righe

    @Test func campiConVirgoletteVirgoleERitorniACapo() {
        let text = "a,b,c\r\n\"x, y\",\"he said \"\"hi\"\"\",\"line1\nline2\"\r\n\r\n,,\r\nlast,12\" Mix,\r\n"
        #expect(DelimitedText.records(text) == [["a", "b", "c"], ["x, y", "he said \"hi\"", "line1\nline2"], ["last", "12\" Mix", ""]])
    }

    @Test func ultimaRigaSenzaRitornoACapoESoloRitornoCarrello() {
        #expect(DelimitedText.records("a,b\rc,d") == [["a", "b"], ["c", "d"]])
        #expect(DelimitedText.records("a,\"\"") == [["a", ""]])
        #expect(DelimitedText.records("\"\"\"\"\n") == [["\""]])
    }

    @Test func separatoreRiconosciuto() {
        #expect(DelimitedText.delimiter(for: "a;b;c\n1;2;3") == ";")
        #expect(DelimitedText.delimiter(for: "a\tb\tc\n") == "\t")
        // il punto e virgola dentro le virgolette non conta
        #expect(DelimitedText.delimiter(for: "\"a;b;c;d\",e,f\n") == ",")
        #expect(DelimitedText.records("sep=;\nTitle;Artist\nX;Y\n") == [["Title", "Artist"], ["X", "Y"]])
        #expect(DelimitedText.records("Title,Artist\nX,Y\nZ,W\n", limit: 1) == [["Title", "Artist"]])
    }

    @Test func codifiche() throws {
        let plain = "Title,Artist\nJóga,Björk\n"
        let withBOM = Data([0xEF, 0xBB, 0xBF]) + Data(plain.utf8)
        #expect(DelimitedText.decode(withBOM) == plain)
        let utf16 = Data([0xFF, 0xFE]) + (try #require(plain.data(using: .utf16LittleEndian)))
        #expect(DelimitedText.decode(utf16) == plain)
        let latin = try #require(plain.data(using: .isoLatin1))
        #expect(DelimitedText.decode(latin) == plain)
    }

    // MARK: Un file vero, con tutto quello che può andare storto

    @Test func playlistEsportataConCampiDifficili() throws {
        let file = try Fixture.file("csv/exported-playlist.csv")
        #expect(FileImporter.detect(file) == .table)
        let bundle = FileImporter.read(file)
        let collection = try #require(bundle.collections.first)
        #expect(bundle.collections.count == 1)
        #expect(collection.name == "exported-playlist" && collection.kind == .playlist && collection.origin == ImportOrigin.table)
        #expect(collection.items.count == 6)

        let first = collection.items[0]
        #expect(first.title == "Get Lucky (feat. Pharrell Williams & Nile Rodgers)")
        #expect(first.artist == "Daft Punk, Pharrell Williams, Nile Rodgers")
        #expect(first.artistNames == ["Daft Punk", "Pharrell Williams", "Nile Rodgers"])
        #expect(first.album == "Random Access Memories" && first.durationMs == 369_626 && first.isrc == "USQX91300108")
        #expect(first.addedAt == ImportDates.parse("2021-03-04T18:22:11Z"))
        #expect(first.sourceService == "spotify" && first.sourceID == "69kOkLUCkxIZYexIgSG8rq")
        #expect(first.sourceURL?.absoluteString == "https://open.spotify.com/track/69kOkLUCkxIZYexIgSG8rq")

        // virgole dentro il titolo
        #expect(collection.items[1].title == "Harder, Better, Faster, Stronger")
        // il codice ISRC scritto coi trattini
        #expect(collection.items[2].isrc == "GBUM71029604")
        // virgolette raddoppiate, pollici, e una virgola che fa parte del nome
        let fourth = collection.items[3]
        #expect(fourth.title == "She Said \"Yeah\"" && fourth.album == "12\" Singles, Vol. 1")
        #expect(fourth.artist == "Tyler, The Creator" && fourth.artistNames == nil)
        // ritorni a capo dentro i campi, e due artisti separati da virgola senza spazio
        let fifth = collection.items[4]
        #expect(fifth.title == "Two\nLines" && fifth.album == "Album with\r\nnewline")
        #expect(fifth.artistNames == ["First One", "Second One"] && fifth.artist == "First One, Second One")
        // un file locale: resta, senza identificativo
        #expect(collection.items[5].title == "Demo" && collection.items[5].sourceID == nil && collection.items[5].durationMs == 187_000)

        #expect(bundle.warnings == ["exported-playlist.csv: 1 rows without a title were skipped."])
    }

    @Test func piùPlaylistInUnFileConPuntoEVirgola() throws {
        let bundle = FileImporter.read(try Fixture.file("csv/multi.csv"))
        #expect(bundle.collections.map(\.name) == ["Workout", "Chill", "Favorite Tracks", "Saved Albums", "Followed Artists"])
        #expect(bundle.collections.map(\.kind) == [.playlist, .playlist, .liked, .albums, .artists])
        #expect(bundle.collections[0].items.map(\.title) == ["Around the World", "One More Time"])
        #expect(bundle.collections[1].items.map(\.title) == ["Teardrop", "Glory Box"])
        #expect(bundle.collections[3].albums == [ImportedAlbum(title: "In Rainbows", artist: "Radiohead")])
        #expect(bundle.collections[4].artists == [ImportedArtist(name: "Massive Attack")])
        let track = bundle.collections[0].items[0]
        #expect(track.isrc == "GBDUW0000053" && track.sourceService == "spotify" && track.sourceID == "1pKYYY0dkg23sQQXi0Q5zN")
        #expect(bundle.warnings == ["multi.csv: 1 podcast episodes were skipped."])
    }

    @Test func durateInOgniForma() {
        let text = "Title,Artist,Album,Duration\nA,X,,3:35\nB,X,,215\nC,X,,215000\nD,X,,1:02:03\nE,X,,\nF,X,,soon\n"
        let items = FileImporter.read(ImportFile(name: "d.csv", data: Data(text.utf8))).collections[0].items
        #expect(items.map(\.durationMs) == [215_000, 215_000, 215_000, 3_723_000, nil, nil])
    }

    @Test func numeriAssurdiNonFannoCadereNiente() {
        // un file rovinato o scritto apposta male: la durata resta ignota, il brano resta
        let text = "Title,Artist,Duration (ms),Added At\nA,X,1e300,9999-99-99\nB,X,99999999999999999999999999,2021-03-04T25:00:00Z\nC,X,-5,\nD,X,nan,\n"
        let items = FileImporter.read(ImportFile(name: "d.csv", data: Data(text.utf8))).collections[0].items
        #expect(items.map(\.title) == ["A", "B", "C", "D"] && items.allSatisfy { $0.durationMs == nil && $0.addedAt == nil })

        let m3u = FileImporter.read(ImportFile(name: "x.m3u", data: Data("#EXTINF:1e300,A - B\n#EXTINF:99999999999999999999,C - D\n".utf8)))
        #expect(m3u.collections[0].items.map(\.durationMs) == [nil, nil])
        let json = FileImporter.read(ImportFile(name: "x.json", data: Data("[{\"title\":\"A\",\"duration_ms\":1e40},{\"title\":\"B\",\"duration\":1e300}]".utf8)))
        #expect(json.collections[0].items.map(\.durationMs) == [nil, nil])
        #expect(SpotifyExportReader.localTrack("spotify:local:A:B:C:9223372036854775807")?.durationMs == nil)
        #expect(ImportDates.format(.distantFuture).hasSuffix("Z") && ImportDates.format(.distantPast).hasSuffix("Z"))
        #expect(ImportText.durationMs("999999999999:00", unit: .auto) == nil)
    }

    @Test func esportazioneATabulazioniInUTF16() throws {
        // come esce «Esporta playlist» in testo Unicode: tabulazioni, UTF-16 e solo ritorni carrello
        let text = "Name\tArtist\tComposer\tAlbum\tGenre\tTime\tDate Added\tKind\r"
            + "Get Lucky\tDaft Punk\tThomas Bangalter\tRandom Access Memories\tDance\t370\t3/4/21, 6:22 PM\tApple Music AAC audio file\r"
            + "Teardrop\tMassive Attack\t\tMezzanine\tElectronic\t331\t5/1/21, 8:00 AM\tMPEG audio file\r"
        let file = ImportFile(name: "Road Trip.txt", data: Data([0xFF, 0xFE]) + (try #require(text.data(using: .utf16LittleEndian))))
        #expect(FileImporter.detect(file) == .table)
        let collection = try #require(FileImporter.read(file).collections.first)
        #expect(collection.name == "Road Trip")
        #expect(collection.items.map(\.title) == ["Get Lucky", "Teardrop"])
        #expect(collection.items.map(\.durationMs) == [370_000, 331_000])
        #expect(collection.items[0].album == "Random Access Memories")
        // una data che può voler dire due giorni diversi non si indovina
        #expect(collection.items[0].addedAt == nil)
    }

    @Test func colonneNumerateEIntestazioniInMaiuscolo() {
        let text = "TITLE,ARTIST 1,ARTIST 2,ALBUM,ISRC,DURATION (MS)\nGet Lucky,Daft Punk,Pharrell Williams,Random Access Memories,USQX91300108,369626\n"
        let item = FileImporter.read(ImportFile(name: "x.csv", data: Data(text.utf8))).collections[0].items[0]
        #expect(item.artistNames == ["Daft Punk", "Pharrell Williams"] && item.durationMs == 369_626 && item.isrc == "USQX91300108")
    }

    @Test func senzaColonnaDelTitoloSiAvvisa() {
        let bundle = FileImporter.read(ImportFile(name: "numbers.csv", data: Data("a,b\n1,2\n".utf8)))
        #expect(bundle.collections.isEmpty && bundle.warnings == ["numbers.csv: the format was not recognised."])
    }

    // MARK: Date

    @Test func date() {
        #expect(ImportDates.parse("1970-01-01T00:00:00Z")?.timeIntervalSince1970 == 0)
        #expect(ImportDates.parse("2023-08-01")?.timeIntervalSince1970 == 1_690_848_000)
        #expect(ImportDates.parse("2021-03-04T18:22:11Z")?.timeIntervalSince1970 == 1_614_882_131)
        #expect(ImportDates.parse("2021-03-04 18:22:11 UTC") == ImportDates.parse("2021-03-04T18:22:11Z"))
        #expect(ImportDates.parse("2021-03-04T20:22:11+02:00") == ImportDates.parse("2021-03-04T18:22:11Z"))
        #expect(ImportDates.parse("2021-03-04T18:22:11.500Z")?.timeIntervalSince1970 == 1_614_882_131.5)
        #expect(ImportDates.parse("3/4/21") == nil && ImportDates.parse("2021-13-01") == nil && ImportDates.parse("") == nil)
        #expect(ImportDates.format(Date(timeIntervalSince1970: 1_614_882_131)) == "2021-03-04T18:22:11Z")
        #expect(ImportDates.format(Date(timeIntervalSince1970: 1_614_882_131.5)) == "2021-03-04T18:22:11.500Z")
        #expect(ImportDates.format(Date(timeIntervalSince1970: -1)) == "1969-12-31T23:59:59Z")
        #expect(ImportDates.isoDurationMs("PT3M29S") == 209_000 && ImportDates.isoDurationMs("PT1H2M3S") == 3_723_000)
        #expect(ImportDates.isoDurationMs("3:29") == nil)
    }
}
