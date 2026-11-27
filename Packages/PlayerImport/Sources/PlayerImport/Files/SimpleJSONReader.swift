import Foundation

/// Una lista JSON semplice: `[{title, artist, album?, duration_ms?, isrc?}]`, da sola o dentro `{name, tracks}`.
enum SimpleJSONReader {
    static func read(_ data: Data, fileName: String) -> ImportBundle {
        let value = JSON.parse(data)
        let root = JSON.dict(value)
        let entries = JSON.dicts(root?["tracks"] ?? value)
        var items: [ImportedTrack] = []
        var skipped = 0
        for entry in entries {
            guard let title = JSON.text(entry["title"]) ?? JSON.text(entry["name"]) ?? JSON.text(entry["track"]) else { skipped += 1; continue }
            let names = (JSON.array(entry["artists"]) ?? []).compactMap { JSON.text($0) ?? JSON.text(JSON.dict($0)?["name"]) }
            var track = names.isEmpty ? ImportedTrack(title: title, artist: JSON.text(entry["artist"]) ?? "") : ImportedTrack(title: title, artists: names)
            track.album = JSON.text(entry["album"])
            track.durationMs = ImportText.plausibleMs(JSON.int(entry["duration_ms"]) ?? JSON.int(entry["durationMs"]))
            if track.durationMs == nil, let seconds = entry["duration"] as? Double {
                track.durationMs = ImportText.plausibleMs(seconds >= 10_000 ? seconds : seconds * 1000)
            }
            track.isrc = ImportText.isrc(JSON.text(entry["isrc"]))
            track.addedAt = (JSON.text(entry["added_at"]) ?? JSON.text(entry["addedAt"])).flatMap(ImportDates.parse)
            items.append(track)
        }

        var bundle = ImportBundle()
        if items.isEmpty {
            bundle.warnings.append("\(fileName): no songs were found.")
        } else {
            let name = JSON.text(root?["name"]) ?? JSON.text(root?["title"]) ?? ImportText.stem(fileName)
            bundle.collections.append(ImportedCollection(name: name, kind: .playlist, description: JSON.text(root?["description"]),
                                                         items: items, origin: ImportOrigin.json))
        }
        if skipped > 0 { bundle.warnings.append("\(fileName): \(skipped) entries without a title were skipped.") }
        return bundle
    }
}
