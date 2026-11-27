import Foundation

/// Quali colonne di un file dicono cosa. Le intestazioni cambiano da uno strumento di esportazione all'altro:
/// si confrontano senza maiuscole, spazi né punteggiatura.
struct TableColumns {
    /// Nomi che da soli bastano a dire «questa è un'intestazione».
    static let strictTitleKeys: Set<String> = ["title", "trackname", "tracktitle", "songtitle", "songname", "song", "track"]

    var title: Int?
    /// Vero quando la colonna del titolo ha un nome che non lascia dubbi.
    var titleIsStrict = false
    var artists: [Int] = []
    var albumArtist: Int?
    var album: Int?
    var duration: Int?
    var durationUnit = ImportText.DurationUnit.auto
    var isrc: Int?
    var added: Int?
    var source: Int?
    var sourceHint: String?
    var playlist: Int?
    var type: Int?

    init(header: [String]) {
        let keys = header.map(ImportText.columnKey)
        func first(_ names: [String]) -> Int? {
            for name in names { if let index = keys.firstIndex(of: name) { return index } }
            return nil
        }

        title = first(["trackname", "tracktitle", "songtitle", "songname", "title", "song", "track", "name"])
        titleIsStrict = title.map { Self.strictTitleKeys.contains(keys[$0]) } ?? false
        album = first(["albumname", "albumtitle", "album", "release"])
        albumArtist = first(["albumartistnames", "albumartistname", "albumartist"])
        isrc = first(["isrc", "trackisrc", "isrccode"])
        added = first(["addedat", "dateadded", "addeddate", "timeadded", "added"])
        playlist = first(["playlistname", "playlisttitle", "playlist"])
        type = first(["type"])

        // «Artist Name 1», «Artist Name 2»…: una colonna per nome, nell'ordine dei numeri
        let numbered = keys.enumerated().compactMap { index, key -> (Int, Int)? in
            for prefix in ["artistname", "artist"] where key.hasPrefix(prefix) {
                if let number = Int(key.dropFirst(prefix.count)) { return (number, index) }
            }
            return nil
        }
        if !numbered.isEmpty {
            artists = numbered.sorted { $0.0 < $1.0 }.map(\.1)
        } else if let index = first(["artistnames", "artistname", "trackartist", "trackartists", "artist", "artists", "creator"]) {
            artists = [index]
        }

        if let index = first(["durationms", "trackdurationms", "lengthms", "milliseconds"]) {
            duration = index; durationUnit = .milliseconds
        } else if let index = first(["durationseconds", "durationsec", "durationinseconds", "lengthseconds", "seconds"]) {
            duration = index; durationUnit = .seconds
        } else if let index = first(["duration", "trackduration", "length", "time", "totaltime"]) {
            duration = index; durationUnit = .auto
        }

        let sourceNames = ["trackuri", "spotifyuri", "uri", "trackurl", "songurl", "url", "link", "spotifyid", "spotifytrackid",
                           "deezerid", "applemusicid", "itunesid", "youtubeid", "youtubemusicid", "videoid", "trackid"]
        if let index = first(sourceNames) {
            source = index
            sourceHint = SourceRef.hint(fromColumn: keys[index])
        }
    }
}

extension TableColumns {
    /// Una colonna «Name» da sola può essere qualunque cosa: vale come titolo solo se accanto c'è l'artista.
    var looksLikeTracks: Bool {
        title != nil && (titleIsStrict || !artists.isEmpty)
    }
}

/// CSV e simili, come escono dagli strumenti che esportano playlist. Una colonna col nome della playlist
/// divide il file in più raccolte; una colonna «Type» distingue preferiti, album e artisti.
enum TableReader {
    private struct Group {
        var name: String
        var kind: CollectionKind
        var items: [ImportedTrack] = []
        var albums: [ImportedAlbum] = []
        var artists: [ImportedArtist] = []
    }

    static func read(_ text: String, fileName: String) -> ImportBundle {
        let rows = DelimitedText.records(text)
        guard let header = rows.first else { return ImportBundle(warnings: ["\(fileName): the file is empty."]) }
        let columns = TableColumns(header: header)
        guard columns.looksLikeTracks else {
            return ImportBundle(warnings: ["\(fileName): no title column was found (columns: \(header.joined(separator: ", ")))."])
        }

        var order: [String] = []
        var groups: [String: Group] = [:]
        var skipped = 0, notMusic = 0
        let fallbackName = ImportText.stem(fileName)

        for row in rows.dropFirst() {
            func cell(_ index: Int?) -> String {
                guard let index, index < row.count else { return "" }
                return row[index].trimmed
            }
            let typeText = cell(columns.type).lowercased()
            if typeText.contains("episode") || typeText.contains("podcast") { notMusic += 1; continue }
            let kind = kind(fromType: typeText)
            let playlistName = cell(columns.playlist)

            var names = columns.artists.count > 1
                ? columns.artists.map { cell($0) }.filter { !$0.isEmpty }
                : ImportText.artistNames(inField: cell(columns.artists.first))
            if names.isEmpty { names = ImportText.artistNames(inField: cell(columns.albumArtist)) }
            let artistLine = names.joined(separator: ", ")

            let name: String
            switch kind {
            case .playlist: name = playlistName.isEmpty ? fallbackName : playlistName
            case .liked: name = playlistName.isEmpty ? "Liked Songs" : playlistName
            case .albums: name = "Saved Albums"
            case .artists: name = "Followed Artists"
            }
            let key = "\(kind.rawValue)|\(name)"
            if groups[key] == nil { groups[key] = Group(name: name, kind: kind); order.append(key) }

            switch kind {
            case .albums:
                let title = cell(columns.album).nilIfEmpty ?? cell(columns.title)
                guard !title.isEmpty else { skipped += 1; continue }
                groups[key]?.albums.append(ImportedAlbum(title: title, artist: artistLine))
            case .artists:
                let artist = artistLine.nilIfEmpty ?? cell(columns.title)
                guard !artist.isEmpty else { skipped += 1; continue }
                groups[key]?.artists.append(ImportedArtist(name: artist))
            case .playlist, .liked:
                let title = cell(columns.title)
                guard !title.isEmpty else { skipped += 1; continue }
                var track = names.count > 1 ? ImportedTrack(title: title, artists: names) : ImportedTrack(title: title, artist: artistLine)
                track.album = cell(columns.album).nilIfEmpty
                track.durationMs = ImportText.durationMs(cell(columns.duration), unit: columns.durationUnit)
                track.isrc = ImportText.isrc(cell(columns.isrc))
                track.addedAt = ImportDates.parse(cell(columns.added))
                if let ref = SourceRef.track(from: cell(columns.source), hint: columns.sourceHint) {
                    track.sourceService = ref.service; track.sourceID = ref.id; track.sourceURL = ref.url
                }
                groups[key]?.items.append(track)
            }
        }

        var bundle = ImportBundle()
        for key in order {
            guard let group = groups[key], !(group.items.isEmpty && group.albums.isEmpty && group.artists.isEmpty) else { continue }
            bundle.collections.append(ImportedCollection(name: group.name, kind: group.kind, items: group.items, albums: group.albums,
                                                         artists: group.artists, origin: ImportOrigin.table))
        }
        if skipped > 0 { bundle.warnings.append("\(fileName): \(skipped) rows without a title were skipped.") }
        if notMusic > 0 { bundle.warnings.append("\(fileName): \(notMusic) podcast episodes were skipped.") }
        if bundle.collections.isEmpty, bundle.warnings.isEmpty { bundle.warnings.append("\(fileName): the file has a header but no rows.") }
        return bundle
    }

    static func kind(fromType type: String) -> CollectionKind {
        if type.contains("album") { return .albums }
        if type.contains("artist") { return .artists }
        if type.contains("favo") || type.contains("like") || type.contains("loved") || type.contains("saved") { return .liked }
        return .playlist
    }
}
