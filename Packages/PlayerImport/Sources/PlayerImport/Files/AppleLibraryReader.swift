import Foundation

/// La libreria di Apple Music o iTunes come esce da «Esporta libreria»: una property list con tutti i brani
/// e, a parte, le playlist che li citano per numero.
enum AppleLibraryReader {
    /// Le playlist intelligenti che l'app crea da sola: non le ha fatte la persona.
    static let builtInSmartNames: Set<String> = [
        "recently added", "recently played", "top 25 most played", "my top rated", "90's music", "90\u{2019}s music",
        "classical music", "music videos", "aggiunti di recente", "ascoltati di recente", "i 25 più ascoltati",
        "i miei preferiti", "musica anni '90", "musica anni \u{2019}90", "musica classica", "video musicali",
    ]

    /// Le chiavi che segnano una voce come qualcosa che non è una canzone.
    static let notMusicFlags = ["Podcast", "Movie", "TV Show", "Has Video", "Music Video", "Audiobook", "iTunesU", "Home Video", "Voice Memo"]
    static let notMusicPlaylistFlags = ["Movies", "TV Shows", "Podcasts", "Audiobooks", "iTunesU", "Books", "Voice Memos"]

    static func looksLikeLibrary(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        return head.contains("<plist") && (head.contains("<key>Tracks</key>") || head.contains("Library Persistent ID")
                                           || head.contains("<key>Playlists</key>") || head.contains("Major Version"))
    }

    static func read(_ data: Data, fileName: String, useFallbackParser: Bool = false) -> ImportBundle {
        guard let root = parse(data, useFallbackParser: useFallbackParser) else {
            return ImportBundle(warnings: ["\(fileName): the library file could not be read."])
        }
        guard let rawTracks = JSON.dict(root["Tracks"]) else {
            return ImportBundle(warnings: ["\(fileName): this property list is not a music library."])
        }

        // i brani per numero; quello che non è musica resta fuori e si conta
        var tracks: [Int: ImportedTrack] = [:]
        var loved: Set<Int> = []
        var notMusic: Set<Int> = []
        for (key, value) in rawTracks {
            guard let entry = JSON.dict(value), let id = JSON.int(entry["Track ID"]) ?? Int(key) else { continue }
            guard isMusic(entry), let title = JSON.text(entry["Name"]) else { notMusic.insert(id); continue }
            tracks[id] = ImportedTrack(title: title, artist: JSON.text(entry["Artist"]) ?? JSON.text(entry["Album Artist"]) ?? "",
                                       album: JSON.text(entry["Album"]), durationMs: ImportText.plausibleMs(JSON.int(entry["Total Time"])),
                                       addedAt: entry["Date Added"] as? Date)
            if JSON.bool(entry["Loved"]) == true || JSON.bool(entry["Favorited"]) == true { loved.insert(id) }
        }
        let ordered = tracks.keys.sorted()

        var bundle = ImportBundle()
        let favourites = ordered.filter { loved.contains($0) }.compactMap { tracks[$0] }
        if !favourites.isEmpty {
            bundle.collections.append(ImportedCollection(name: "Favorite Songs", kind: .liked, items: favourites, origin: ImportOrigin.appleLibrary))
        }

        for playlist in JSON.dicts(root["Playlists"]) {
            guard let name = JSON.text(playlist["Name"]), !isSystemPlaylist(playlist, name: name) else { continue }
            let ids = JSON.dicts(playlist["Playlist Items"]).compactMap { JSON.int($0["Track ID"]) }
            let items = ids.compactMap { tracks[$0] }
            // una playlist di soli podcast o video non è da portare
            if items.isEmpty, !ids.isEmpty { continue }
            let dropped = ids.count - items.count
            bundle.collections.append(ImportedCollection(name: name, kind: .playlist, description: JSON.text(playlist["Description"]),
                                                         items: items, origin: ImportOrigin.appleLibrary))
            if dropped > 0 { bundle.warnings.append("\(name): \(dropped) items that are not songs were skipped.") }
        }

        if !ordered.isEmpty {
            bundle.collections.append(ImportedCollection(name: "Library", kind: .playlist, description: "Every song in the exported library.",
                                                         items: ordered.compactMap { tracks[$0] }, origin: ImportOrigin.appleLibrary))
        }
        if !notMusic.isEmpty {
            bundle.warnings.append("\(fileName): \(notMusic.count) items that are not songs (podcasts, videos, audiobooks) were left out.")
        }
        if bundle.collections.isEmpty { bundle.warnings.append("\(fileName): the library has no songs.") }
        return bundle
    }

    /// Prima il lettore di sistema; se manca o rifiuta il file, quello piccolo scritto qui.
    static func parse(_ data: Data, useFallbackParser: Bool) -> [String: Any]? {
        if !useFallbackParser, let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let root = value as? [String: Any] {
            return root
        }
        return PlistXMLReader.parse(data) as? [String: Any]
    }

    static func isMusic(_ entry: [String: Any]) -> Bool {
        if notMusicFlags.contains(where: { JSON.bool(entry[$0]) == true }) { return false }
        let kind = (JSON.text(entry["Kind"]) ?? "").lowercased()
        if ["video", "movie", "book", "audible", "podcast", "ringtone", "pdf", "stream"].contains(where: { kind.contains($0) }) { return false }
        if kind.hasSuffix(" app") { return false }
        let genre = (JSON.text(entry["Genre"]) ?? "").lowercased()
        return genre != "podcast" && genre != "voice memo"
    }

    /// La libreria intera, le viste di sistema, le cartelle e le playlist intelligenti di serie.
    static func isSystemPlaylist(_ playlist: [String: Any], name: String) -> Bool {
        if JSON.bool(playlist["Master"]) == true || playlist["Distinguished Kind"] != nil { return true }
        // una cartella ripete i brani delle playlist che contiene
        if JSON.bool(playlist["Folder"]) == true { return true }
        if notMusicPlaylistFlags.contains(where: { JSON.bool(playlist[$0]) == true }) { return true }
        if JSON.bool(playlist["Music"]) == true || JSON.bool(playlist["Purchased Music"]) == true || JSON.bool(playlist["Party Shuffle"]) == true { return true }
        if playlist["Smart Info"] != nil, builtInSmartNames.contains(name.lowercased()) { return true }
        return false
    }
}
