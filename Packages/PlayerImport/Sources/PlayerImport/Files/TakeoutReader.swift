import Foundation

/// Google Takeout per YouTube Music. I brani della libreria hanno titolo, album e artisti; le playlist invece
/// portano solo le sigle dei video, e un titolo non si inventa.
enum TakeoutReader {
    /// `music library songs.csv` (e il file dei brani caricati, che ha le stesse colonne).
    static func readSongs(_ text: String, fileName: String) -> ImportBundle {
        let rows = DelimitedText.records(text)
        guard let header = rows.first else { return ImportBundle(warnings: ["\(fileName): the file is empty."]) }
        let keys = header.map(ImportText.columnKey)
        let title = keys.firstIndex(of: "songtitle")
        let album = keys.firstIndex(of: "albumtitle")
        let video = keys.firstIndex(of: "videoid"), link = keys.firstIndex(of: "songurl")
        let duration = keys.firstIndex(of: "durationseconds")
        // «Artist Name 1», «Artist Name 2»… oppure, nei file vecchi, una colonna sola «Artist Names»
        let numbered = keys.enumerated().compactMap { index, key -> (Int, Int)? in
            key.hasPrefix("artistname") ? Int(key.dropFirst("artistname".count)).map { ($0, index) } : nil
        }.sorted { $0.0 < $1.0 }.map(\.1)
        let single = keys.firstIndex(of: "artistnames") ?? keys.firstIndex(of: "artistname")

        var items: [ImportedTrack] = []
        var skipped = 0
        for row in rows.dropFirst() {
            func cell(_ index: Int?) -> String {
                guard let index, index < row.count else { return "" }
                return row[index].trimmed
            }
            let name = cell(title)
            guard !name.isEmpty else { skipped += 1; continue }
            let names = numbered.isEmpty ? ImportText.artistNames(inField: cell(single)) : numbered.map { cell($0) }.filter { !$0.isEmpty }
            var track = ImportedTrack(title: name, artists: names)
            track.album = cell(album).nilIfEmpty
            track.durationMs = ImportText.durationMs(cell(duration), unit: .seconds)
            if let ref = SourceRef.track(from: cell(video), hint: ImportService.youtube) ?? SourceRef.track(from: cell(link)) {
                track.sourceService = ref.service; track.sourceID = ref.id; track.sourceURL = ref.url
            }
            items.append(track)
        }

        var bundle = ImportBundle()
        if !items.isEmpty {
            let uploads = ImportText.stem(fileName).lowercased().contains("upload")
            bundle.collections.append(ImportedCollection(name: uploads ? "Uploaded Songs" : "Library Songs", kind: uploads ? .playlist : .liked,
                                                         items: items, origin: ImportOrigin.youtubeTakeout))
        } else {
            bundle.warnings.append("\(fileName): no songs were found.")
        }
        if skipped > 0 { bundle.warnings.append("\(fileName): \(skipped) rows without a title were skipped.") }
        return bundle
    }

    /// Una playlist di Takeout. Il file porta solo le sigle dei video: ogni brano esce senza titolo, con la sigla come
    /// riferimento, e il titolo si cerca dopo (`YouTubeTitles`), solo per le playlist scelte. Niente si inventa.
    static func readPlaylist(_ text: String, fileName: String) -> ImportBundle {
        let rows = DelimitedText.records(text)
        var name = ImportText.stem(fileName)
        for suffix in ["-videos", " videos", "_videos"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        var items: [ImportedTrack] = []
        var inVideos = false
        var titleColumn: Int?
        var addedColumn: Int?
        for (index, row) in rows.enumerated() {
            let keys = row.map(ImportText.columnKey)
            if keys.first == "videoid" {
                inVideos = true
                addedColumn = keys.firstIndex { $0.contains("creationtimestamp") || $0 == "timecreated" || $0.contains("addedat") }
                continue
            }
            if index == 0, keys.contains("playlistid") {
                // formato vecchio: la prima riga descrive la playlist, e il suo nome sta nella seconda
                titleColumn = keys.firstIndex(of: "title") ?? keys.firstIndex(of: "playlisttitleoriginal")
                continue
            }
            if index == 1, let titleColumn, !inVideos {
                if titleColumn < row.count, let title = row[titleColumn].trimmed.nilIfEmpty { name = title }
                continue
            }
            guard inVideos, let id = row.first?.trimmed, let ref = SourceRef.track(from: id, hint: ImportService.youtube) else { continue }
            var track = ImportedTrack(title: "", artist: "")
            track.sourceService = ref.service; track.sourceID = ref.id; track.sourceURL = ref.url
            if let addedColumn, addedColumn < row.count { track.addedAt = ImportDates.parse(row[addedColumn].trimmed) }
            items.append(track)
        }
        guard !items.isEmpty else { return ImportBundle(warnings: ["\(fileName): the playlist is empty."]) }
        // «Liked music» e «Liked videos» sono i cuori di YouTube: vanno fra i preferiti
        let folded = name.lowercased()
        let kind: CollectionKind = folded == "liked music" ? .liked : .playlist
        return ImportBundle(collections: [ImportedCollection(name: name, kind: kind, items: items, origin: ImportOrigin.youtubeTakeout,
                                                             completeness: .bestEffort)])
    }
}
