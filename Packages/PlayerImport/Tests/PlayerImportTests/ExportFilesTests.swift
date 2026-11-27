import Foundation
import Testing
@testable import PlayerImport

@Suite struct ExportFilesTests {
    // MARK: Archivio dei dati dell'account Spotify

    @Test func libreriaSpotify() throws {
        let file = try Fixture.file("spotify-export/YourLibrary.json")
        #expect(FileImporter.detect(file) == .spotifyLibrary)
        let bundle = FileImporter.read(file)
        #expect(bundle.collections.map(\.name) == ["Liked Songs", "Saved Albums", "Followed Artists"])
        #expect(bundle.collections.map(\.kind) == [.liked, .albums, .artists])
        #expect(bundle.collections.allSatisfy { $0.origin == ImportOrigin.spotifyExport })

        let liked = bundle.collections[0].items
        #expect(liked.map(\.title) == ["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "Nude"])
        #expect(liked[0].artist == "Daft Punk" && liked[0].album == "Random Access Memories")
        #expect(liked[0].sourceService == "spotify" && liked[0].sourceID == "69kOkLUCkxIZYexIgSG8rq")
        // senza indirizzo il brano resta, senza identificativo
        #expect(liked[2].sourceID == nil && liked[2].sourceURL == nil)

        let albums = bundle.collections[1].albums
        #expect(albums.map(\.title) == ["In Rainbows", "Dummy"] && albums[0].artist == "Radiohead")
        #expect(albums[0].sourceID == "5vkqYmiPBYLaalcmjujWxK")
        #expect(bundle.collections[2].artists.map(\.name) == ["Massive Attack", "Björk"])
        // un brano senza titolo e un artista senza nome
        #expect(bundle.warnings == ["YourLibrary.json: 2 entries without a name were skipped."])
    }

    @Test func playlistSpotifyConEpisodioEFileLocale() throws {
        let file = try Fixture.file("spotify-export/Playlist1.json")
        #expect(FileImporter.detect(file) == .spotifyPlaylists)
        let bundle = FileImporter.read(file)
        #expect(bundle.collections.map(\.name) == ["Road trip", "Empty one", "Playlist 3"])

        let trip = bundle.collections[0]
        #expect(trip.description == "For the long drive south" && trip.kind == .playlist)
        // l'episodio di podcast e la voce senza titolo restano fuori; l'ordine degli altri non cambia
        #expect(trip.items.map(\.title) == ["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop", "Demo #01", "Glory Box"])
        #expect(trip.items[0].addedAt == ImportDates.parse("2023-08-01"))
        let local = trip.items[2]
        #expect(local.artist == "Old Band" && local.album == "Garage Tapes" && local.durationMs == 187_000 && local.sourceID == nil)
        #expect(trip.items[3].artist == "" && trip.items[3].addedAt == nil)
        #expect(bundle.collections[1].items.isEmpty)
        #expect(bundle.warnings == ["Road trip: 1 podcast episodes were skipped.", "Road trip: 1 entries could not be read and were skipped."])
    }

    @Test func cartellaInteraDellArchivio() throws {
        let bundle = try FileImporter.read(at: Fixture.url("spotify-export"))
        // la cronologia d'ascolto e i dati dell'account non c'entrano e non fanno rumore
        #expect(bundle.collections.map(\.name) == ["Road trip", "Empty one", "Playlist 3", "Liked Songs", "Saved Albums", "Followed Artists"])
        #expect(bundle.warnings.count == 3)
        #expect(FileImporter.detect(try Fixture.file("spotify-export/StreamingHistory_music_0.json")) == .unknown)
    }

    // MARK: Libreria Apple Music / iTunes

    @Test func libreriaAppleSenzaPlaylistDiSistema() throws {
        let file = try Fixture.file("apple/Library.xml")
        #expect(FileImporter.detect(file) == .appleLibrary)
        let bundle = FileImporter.read(file)
        // via: libreria intera, Musica, Scaricati, Podcast, le intelligenti di serie, la cartella, quella di soli podcast
        #expect(bundle.collections.map(\.name) == ["Favorite Songs", "Road Trip", "Seventies, more or less", "Nothing yet", "Library"])
        #expect(bundle.collections.map(\.kind) == [.liked, .playlist, .playlist, .playlist, .playlist])

        #expect(bundle.collections[0].items.map(\.title) == ["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Heroes - 2017 Remaster"])
        let trip = bundle.collections[1]
        #expect(trip.items.map(\.title) == ["Teardrop", "Get Lucky (feat. Pharrell Williams & Nile Rodgers)"])
        #expect(trip.description == "For the long drive south")
        #expect(bundle.collections[2].items.map(\.title) == ["Heroes - 2017 Remaster", "September"])
        #expect(bundle.collections[3].items.isEmpty)

        let library = bundle.collections[4].items
        #expect(library.map(\.title) == ["Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Heroes - 2017 Remaster", "Teardrop", "September"])
        #expect(library[0].artist == "Daft Punk" && library[0].album == "Random Access Memories" && library[0].durationMs == 369_626)
        #expect(library[0].addedAt == ImportDates.parse("2021-03-04T18:22:11Z"))
        // senza artista si prende quello dell'album
        #expect(library[3].artist == "Earth, Wind & Fire")

        #expect(bundle.warnings == ["Road Trip: 1 items that are not songs were skipped.",
                                    "Library.xml: 3 items that are not songs (podcasts, videos, audiobooks) were left out."])
    }

    @Test func lettoreDiRiservaDàLoStessoRisultato() throws {
        let data = try Fixture.data("apple/Library.xml")
        let system = AppleLibraryReader.read(data, fileName: "Library.xml")
        let fallback = AppleLibraryReader.read(data, fileName: "Library.xml", useFallbackParser: true)
        #expect(system == fallback)
        #expect(fallback.collections.count == 5)
    }

    @Test func plistCheNonÈUnaLibreria() {
        let xml = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Major Version</key><integer>1</integer></dict></plist>"
        let bundle = FileImporter.read(ImportFile(name: "Other.xml", data: Data(xml.utf8)))
        #expect(bundle.collections.isEmpty && bundle.warnings == ["Other.xml: this property list is not a music library."])
    }

    // MARK: Google Takeout

    @Test func braniDellaLibreriaYouTubeMusic() throws {
        let file = try Fixture.file("takeout/music library songs.csv")
        #expect(FileImporter.detect(file) == .takeoutSongs)
        let bundle = FileImporter.read(file)
        let collection = try #require(bundle.collections.first)
        #expect(collection.name == "Library Songs" && collection.kind == .liked && collection.origin == ImportOrigin.youtubeTakeout)
        #expect(collection.items.map(\.title) == ["Never Gonna Give You Up", "Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Teardrop"])
        #expect(collection.items[1].artistNames == ["Daft Punk", "Pharrell Williams", "Nile Rodgers"])
        #expect(collection.items[0].artist == "Rick Astley" && collection.items[0].album == "Whenever You Need Somebody")
        #expect(collection.items[0].sourceService == "youtube" && collection.items[0].sourceID == "dQw4w9WgXcQ")
        #expect(bundle.warnings == ["music library songs.csv: 1 rows without a title were skipped."])
    }

    @Test func playlistDiSoleSigleEsceSenzaTitoli() throws {
        let file = try Fixture.file("takeout/Road trip-videos.csv")
        #expect(FileImporter.detect(file) == .takeoutPlaylist)
        let bundle = FileImporter.read(file)
        // niente titoli nel file: i brani escono con la sola sigla, il titolo si cerca dopo
        let playlist = try #require(bundle.collections.first)
        #expect(playlist.name == "Road trip" && playlist.kind == .playlist && playlist.origin == ImportOrigin.youtubeTakeout)
        #expect(playlist.items.map(\.sourceID) == ["dQw4w9WgXcQ", "h5EofwRzit0", "u7K72X4eo_s"])
        #expect(playlist.items.allSatisfy { $0.title.isEmpty && $0.sourceService == ImportService.youtube })
        #expect(playlist.items[0].addedAt != nil)
        #expect(bundle.warnings.isEmpty)
        #expect(bundle.rows.first?.untitled == 3)

        let old = try Fixture.file("takeout/old-format.csv")
        #expect(FileImporter.detect(old) == .takeoutPlaylist)
        let oldBundle = FileImporter.read(old)
        #expect(oldBundle.collections.first?.name == "Summer 2019" && oldBundle.collections.first?.items.count == 2)
    }

    @Test func likedMusicDiTakeoutVaFraIPreferiti() {
        let bundle = TakeoutReader.readPlaylist("Video ID,Playlist Video Creation Timestamp\ndQw4w9WgXcQ,2024-01-01T00:00:00+00:00\n",
                                                fileName: "Liked music-videos.csv")
        #expect(bundle.collections.first?.kind == .liked)
    }

    @Test func cartellaDiTakeout() throws {
        #expect(FileImporter.detect(try Fixture.file("takeout/playlists.csv")) == .takeoutIndex)
        let bundle = try FileImporter.read(at: Fixture.url("takeout"))
        #expect(Set(bundle.collections.map(\.name)) == ["Library Songs", "Road trip", "Summer 2019"])
        // le sigle della libreria danno già il titolo di un brano della playlist
        let known = YouTubeTitles.library(in: bundle)
        #expect(known["dQw4w9WgXcQ"]?.title == "Never Gonna Give You Up")
    }

    // MARK: M3U, testo, JSON

    @Test func playlistM3U() throws {
        let file = try Fixture.file("lists/late-night.m3u8")
        #expect(FileImporter.detect(file) == .m3u)
        let bundle = FileImporter.read(file)
        let collection = try #require(bundle.collections.first)
        #expect(collection.name == "Late Night" && collection.origin == ImportOrigin.m3u)
        #expect(collection.items.map(\.title) == ["Get Lucky", "Teardrop", "Glory Box", "Nude", "Jóga"])
        #expect(collection.items.map(\.artist) == ["Daft Punk", "Massive Attack", "Portishead", "Radiohead", "Björk"])
        #expect(collection.items.map(\.durationMs) == [369_000, nil, 305_000, nil, 240_500])
        #expect(collection.items[2].album == "Dummy")
        #expect(bundle.warnings == ["late-night.m3u8: 1 entries with no title (streams or bare links) were skipped."])
    }

    @Test func m3uSenzaIntestazioneETrattiniTipografici() throws {
        // senza #EXTM3U, nella codifica di Windows, e coi trattini medio e lungo fra artista e titolo
        let text = "#EXTINF:200,Sigur R\u{F3}s \u{2013} Hopp\u{ED}polla\nhoppipolla.mp3\n#EXTINF:180,Air \u{2014} La femme d'argent\n#EXTINF:0,Only A Title\n"
        let file = ImportFile(name: "mix.m3u", data: try #require(text.data(using: .windowsCP1252)))
        let items = FileImporter.read(file).collections[0].items
        #expect(items.map(\.title) == ["Hopp\u{ED}polla", "La femme d'argent", "Only A Title"])
        #expect(items.map(\.artist) == ["Sigur R\u{F3}s", "Air", ""])
        #expect(items.map(\.durationMs) == [200_000, 180_000, nil])
    }

    @Test func listaDiTesto() throws {
        let file = try Fixture.file("lists/road-trip.txt")
        #expect(FileImporter.detect(file) == .text)
        let bundle = FileImporter.read(file)
        let collection = try #require(bundle.collections.first)
        #expect(collection.name == "road-trip" && collection.origin == ImportOrigin.text)
        #expect(collection.items.map(\.title) == ["Get Lucky", "Teardrop", "Glory Box", "Nude", "Stand by Me", "Bohemian Rhapsody - Remastered 2011"])
        // «Stand by Me» in una lista a trattini è un titolo senza artista, non «Stand» di «Me»
        #expect(collection.items.map(\.artist) == ["Daft Punk", "Massive Attack", "Portishead", "Radiohead", "", "Queen"])
        #expect(bundle.warnings.count == 2)
        #expect(bundle.warnings[0].contains("1 lines have no artist") && bundle.warnings[1].contains("1 lines are links"))
    }

    @Test func titoliCheComincianoColCancelletto() {
        let text = "# a comment\n#1 Crush - Garbage\n#\n// another comment\nDaft Punk - Get Lucky\n"
        let items = FileImporter.read(ImportFile(name: "list.txt", data: Data(text.utf8))).collections[0].items
        // «# testo» è un commento; «#1 Crush» è un titolo e non deve sparire
        #expect(items.map(\.artist) == ["#1 Crush", "Daft Punk"] && items.map(\.title) == ["Garbage", "Get Lucky"])
    }

    @Test func listaTitoloByArtista() throws {
        let collection = try #require(FileImporter.read(try Fixture.file("lists/by.txt")).collections.first)
        #expect(collection.items.map(\.title) == ["Get Lucky", "Stand by Me", "Teardrop"])
        #expect(collection.items.map(\.artist) == ["Daft Punk", "Ben E. King", "Massive Attack"])
    }

    @Test func listaJSONSemplice() throws {
        let file = try Fixture.file("lists/simple.json")
        #expect(FileImporter.detect(file) == .simpleJSON)
        let bundle = FileImporter.read(file)
        let collection = try #require(bundle.collections.first)
        #expect(collection.name == "simple" && collection.origin == ImportOrigin.json)
        #expect(collection.items.map(\.title) == ["Get Lucky", "Teardrop", "Nude"])
        #expect(collection.items.map(\.durationMs) == [369_626, nil, 255_000])
        #expect(collection.items[0].isrc == "USQX91300108" && collection.items[0].album == "Random Access Memories")
        #expect(collection.items[2].artist == "Radiohead" && collection.items[2].addedAt == ImportDates.parse("2024-02-03T10:00:00Z"))
        #expect(bundle.warnings == ["simple.json: 1 entries without a title were skipped."])
    }

    // MARK: Riconoscere

    @Test(arguments: [
        ("backup.zip", "PK\u{03}\u{04}rest", FileFormat.archive),
        ("notes", "{\"playlists\": []}", .spotifyPlaylists),
        ("anything.txt", "#EXTM3U\n#EXTINF:1,A - B\n", .m3u),
        ("list.csv", "Title,Artist\nA,B\n", .table),
        ("list.txt", "Song;Artist\nA;B\n", .table),
        ("list.txt", "Title\nA\nB\n", .table),
        ("list.txt", "Earth, Wind & Fire - September\nDaft Punk - Get Lucky\n", .text),
        ("data.json", "{\"hello\": 1}", .unknown),
        ("data.json", "not json", .unknown),
        ("songs.json", "[{\"title\": \"A\", \"artist\": \"B\"}]", .simpleJSON),
        ("list.json", "{\"name\": \"Mix\", \"tracks\": [{\"title\": \"A\"}]}", .simpleJSON),
        ("empty.txt", "   \n", .unknown),
        ("Playlist1.json", "{\"playlists\": [{\"name\": \"x\", \"items\": []}]}", .spotifyPlaylists),
        ("videos.csv", "Video ID,Playlist Video Creation Timestamp\nabc,2023\n", .takeoutPlaylist),
        // «Name» senza un artista accanto può essere qualunque cosa
        ("contacts.csv", "Name,Email\nA,b@example.com\n", .unknown),
        ("export.csv", "Name,Artist\nA,B\n", .table),
    ])
    func riconoscimento(name: String, content: String, expected: FileFormat) {
        #expect(FileImporter.detect(ImportFile(name: name, data: Data(content.utf8))) == expected)
    }

    @Test func avvisiPerQuelloCheNonSiLegge() {
        let zip = FileImporter.read(ImportFile(name: "my_spotify_data.zip", data: Data([0x50, 0x4B, 0x03, 0x04, 0, 0])))
        #expect(zip.collections.isEmpty && zip.warnings == ["my_spotify_data.zip: this is an archive. Unzip it and choose the folder."])
        #expect(FileImporter.read([ImportFile]()).warnings == ["No files to import."])
        let two = FileImporter.read([ImportFile(name: "a.json", data: Data("{}".utf8)), ImportFile(name: "b.bin", data: Data([0, 1, 2, 0]))])
        #expect(two.collections.isEmpty && two.warnings == ["Nothing to import was found in 2 files."])
    }

    // MARK: Andata e ritorno

    @Test func andataERitornoDelFormatoProprio() throws {
        var original = ImportBundle()
        original.append(FileImporter.read(try Fixture.file("csv/exported-playlist.csv")))
        original.append(FileImporter.read(try Fixture.file("csv/multi.csv")))
        original.append(FileImporter.read(try Fixture.file("spotify-export/YourLibrary.json")))
        original.append(FileImporter.read(try Fixture.file("apple/Library.xml")))
        original.collections[0].completeness = .partial
        original.collections[0].declaredCount = 250
        original.collections[0].sourceURL = URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        original.collections[0].description = "Riga uno\nriga \"due\""
        #expect(original.collections.count >= 12 && !original.warnings.isEmpty)

        let data = try ImportBundleCodec.encode(original, exportedAt: ImportDates.parse("2026-11-27T09:00:00Z"))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"format\" : \"player.import.bundle\"") && text.contains("\"version\" : 1"))
        #expect(text.contains("\"exported_at\" : \"2026-11-27T09:00:00Z\""))
        #expect(text.contains("\"added_at\" : \"2021-03-04T18:22:11Z\"") && text.contains("\"duration_ms\" : 369626"))

        #expect(try ImportBundleCodec.decode(data) == original)
        // lo stesso file si riconosce e si rilegge anche passando dal lettore di file
        let file = ImportFile(name: "library-backup.json", data: data)
        #expect(FileImporter.detect(file) == .bundle)
        #expect(FileImporter.read(file) == original)
        // due salvataggi uguali danno due file uguali
        #expect(try ImportBundleCodec.encode(original, exportedAt: ImportDates.parse("2026-11-27T09:00:00Z")) == data)
    }

    @Test func formatoProprioTollerante() throws {
        // scritto a mano, senza busta e con campi in meno
        let json = "{\"collections\": [{\"name\": \"Mix\", \"items\": [{\"title\": \"A\"}, {\"title\": \"B\", \"artists\": [\"X\", \"Y\"], \"added_at\": \"2024-01-01\"}]}]}"
        let bundle = try ImportBundleCodec.decode(Data(json.utf8))
        #expect(bundle.collections[0].kind == .playlist && bundle.collections[0].items.map(\.artist) == ["", "X, Y"])
        #expect(bundle.collections[0].items[1].addedAt == ImportDates.parse("2024-01-01"))
        // una versione più nuova si legge e lo si dice
        let newer = "{\"format\": \"player.import.bundle\", \"version\": 9, \"collections\": []}"
        #expect(try ImportBundleCodec.decode(Data(newer.utf8)).warnings.count == 1)
    }
}
