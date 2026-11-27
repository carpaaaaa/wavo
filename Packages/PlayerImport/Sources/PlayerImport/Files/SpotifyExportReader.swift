import Foundation

/// L'archivio dei dati dell'account che Spotify consegna a chi lo chiede: i file JSON, già estratti.
enum SpotifyExportReader {
    /// `YourLibrary.json`: brani salvati, album salvati, artisti seguiti.
    static func readLibrary(_ data: Data, fileName: String) -> ImportBundle {
        guard let root = JSON.dict(JSON.parse(data)) else {
            return ImportBundle(warnings: ["\(fileName): the file could not be read."])
        }
        var bundle = ImportBundle()
        var skipped = 0

        var tracks: [ImportedTrack] = []
        for entry in JSON.dicts(root["tracks"]) {
            guard let title = JSON.text(entry["track"]) else { skipped += 1; continue }
            let ref = JSON.text(entry["uri"]).flatMap { SourceRef.track(from: $0) }
            tracks.append(ImportedTrack(title: title, artist: JSON.text(entry["artist"]) ?? "", album: JSON.text(entry["album"]),
                                        sourceService: ref?.service, sourceID: ref?.id, sourceURL: ref?.url))
        }
        if !tracks.isEmpty {
            bundle.collections.append(ImportedCollection(name: "Liked Songs", kind: .liked, items: tracks, origin: ImportOrigin.spotifyExport))
        }

        var albums: [ImportedAlbum] = []
        for entry in JSON.dicts(root["albums"]) {
            guard let title = JSON.text(entry["album"]) else { skipped += 1; continue }
            let id = JSON.text(entry["uri"]).flatMap { bareID($0, kind: "album") }
            albums.append(ImportedAlbum(title: title, artist: JSON.text(entry["artist"]) ?? "",
                                        sourceService: id == nil ? nil : ImportService.spotify, sourceID: id,
                                        sourceURL: id.flatMap { URL(string: "https://open.spotify.com/album/\($0)") }))
        }
        if !albums.isEmpty {
            bundle.collections.append(ImportedCollection(name: "Saved Albums", kind: .albums, albums: albums, origin: ImportOrigin.spotifyExport))
        }

        var artists: [ImportedArtist] = []
        for entry in JSON.dicts(root["artists"]) {
            guard let name = JSON.text(entry["name"]) else { skipped += 1; continue }
            let id = JSON.text(entry["uri"]).flatMap { bareID($0, kind: "artist") }
            artists.append(ImportedArtist(name: name, sourceService: id == nil ? nil : ImportService.spotify, sourceID: id,
                                          sourceURL: id.flatMap { URL(string: "https://open.spotify.com/artist/\($0)") }))
        }
        if !artists.isEmpty {
            bundle.collections.append(ImportedCollection(name: "Followed Artists", kind: .artists, artists: artists, origin: ImportOrigin.spotifyExport))
        }

        if skipped > 0 { bundle.warnings.append("\(fileName): \(skipped) entries without a name were skipped.") }
        return bundle
    }

    /// `Playlist1.json` e seguenti: le playlist coi loro brani.
    static func readPlaylists(_ data: Data, fileName: String) -> ImportBundle {
        guard let root = JSON.dict(JSON.parse(data)) else {
            return ImportBundle(warnings: ["\(fileName): the file could not be read."])
        }
        var bundle = ImportBundle()
        for (index, playlist) in JSON.dicts(root["playlists"]).enumerated() {
            let name = JSON.text(playlist["name"]) ?? "Playlist \(index + 1)"
            var items: [ImportedTrack] = []
            var episodes = 0, unreadable = 0
            for entry in JSON.dicts(playlist["items"]) {
                let added = JSON.text(entry["addedDate"]).flatMap(ImportDates.parse)
                if let track = JSON.dict(entry["track"]) {
                    guard let title = JSON.text(track["trackName"]) else { unreadable += 1; continue }
                    let ref = JSON.text(track["trackUri"]).flatMap { SourceRef.track(from: $0) }
                    items.append(ImportedTrack(title: title, artist: JSON.text(track["artistName"]) ?? "", album: JSON.text(track["albumName"]),
                                               addedAt: added, sourceService: ref?.service, sourceID: ref?.id, sourceURL: ref?.url))
                } else if let local = JSON.dict(entry["localTrack"]), let uri = JSON.text(local["uri"]), var track = localTrack(uri) {
                    track.addedAt = added
                    items.append(track)
                } else if JSON.dict(entry["episode"]) != nil || JSON.dict(entry["audiobook"]) != nil {
                    // podcast e audiolibri non sono musica
                    episodes += 1
                } else {
                    unreadable += 1
                }
            }
            bundle.collections.append(ImportedCollection(name: name, kind: .playlist, description: JSON.text(playlist["description"]),
                                                         items: items, origin: ImportOrigin.spotifyExport))
            if episodes > 0 { bundle.warnings.append("\(name): \(episodes) podcast episodes were skipped.") }
            if unreadable > 0 { bundle.warnings.append("\(name): \(unreadable) entries could not be read and were skipped.") }
        }
        return bundle
    }

    /// `spotify:album:<id>` → `<id>`.
    static func bareID(_ uri: String, kind: String) -> String? {
        let parts = uri.split(separator: ":").map(String.init)
        guard parts.count == 3, parts[0] == "spotify", parts[1] == kind, !parts[2].isEmpty else { return nil }
        return parts[2]
    }

    /// Un file della persona messo in playlist: `spotify:local:artista:album:titolo:secondi`, coi nomi codificati.
    static func localTrack(_ uri: String) -> ImportedTrack? {
        let parts = uri.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 5, parts[0] == "spotify", parts[1] == "local" else { return nil }
        func decode(_ text: String) -> String {
            (text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text).trimmed
        }
        let title = decode(parts[4])
        guard !title.isEmpty else { return nil }
        let seconds = parts.count > 5 ? Int(parts[5]) : nil
        return ImportedTrack(title: title, artist: decode(parts[2]), album: decode(parts[3]).nilIfEmpty,
                             durationMs: seconds.flatMap { ImportText.plausibleMs(Double($0) * 1000) })
    }
}
