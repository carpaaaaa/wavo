import Foundation

/// Playlist M3U e M3U8: quello che conta sono le righe `#EXTINF`, che portano durata, artista e titolo.
enum M3UReader {
    static func read(_ text: String, fileName: String) -> ImportBundle {
        var name = ImportText.stem(fileName)
        var items: [ImportedTrack] = []
        var pending: ImportedTrack?
        var nextAlbum: String?, nextArtist: String?
        var streams = 0

        func flush() {
            if let track = pending { items.append(track) }
            pending = nil
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmed
            if line.isEmpty { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("#EXTINF:") {
                // due #EXTINF di fila: la lista non ha percorsi, ogni riga è un brano
                flush()
                pending = track(fromInfo: String(line.dropFirst("#EXTINF:".count)), artist: nextArtist, album: nextAlbum)
                nextAlbum = nil; nextArtist = nil
            } else if upper.hasPrefix("#PLAYLIST:") {
                if let title = String(line.dropFirst("#PLAYLIST:".count)).trimmed.nilIfEmpty { name = title }
            } else if upper.hasPrefix("#EXTALB:") {
                nextAlbum = String(line.dropFirst("#EXTALB:".count)).trimmed.nilIfEmpty
            } else if upper.hasPrefix("#EXTART:") {
                nextArtist = String(line.dropFirst("#EXTART:".count)).trimmed.nilIfEmpty
            } else if line.hasPrefix("#") {
                continue
            } else if pending != nil {
                flush()
            } else if let track = track(fromPath: line) {
                // nessuna riga di informazioni: resta il nome del file
                items.append(track)
            } else {
                streams += 1
            }
        }
        flush()

        var bundle = ImportBundle()
        if items.isEmpty {
            bundle.warnings.append("\(fileName): no songs were found.")
        } else {
            bundle.collections.append(ImportedCollection(name: name, kind: .playlist, items: items, origin: ImportOrigin.m3u))
        }
        if streams > 0 { bundle.warnings.append("\(fileName): \(streams) entries with no title (streams or bare links) were skipped.") }
        return bundle
    }

    /// `215,Artista - Titolo`, anche con attributi fra la durata e la virgola.
    static func track(fromInfo info: String, artist: String?, album: String?) -> ImportedTrack? {
        var inQuotes = false
        var comma: String.Index?
        for index in info.indices {
            if info[index] == "\"" { inQuotes.toggle() }
            if info[index] == ",", !inQuotes { comma = index; break }
        }
        guard let comma else { return nil }
        let label = String(info[info.index(after: comma)...]).trimmed
        guard !label.isEmpty else { return nil }
        let seconds = Double(info[..<comma].split(separator: " ").first.map(String.init) ?? "")
        let duration = seconds.flatMap { ImportText.plausibleMs($0 * 1000) }
        if let (labelArtist, title) = ImportText.splitDash(label) {
            return ImportedTrack(title: title, artist: labelArtist, album: album, durationMs: duration)
        }
        return ImportedTrack(title: label, artist: artist ?? "", album: album, durationMs: duration)
    }

    /// Da un percorso senza altre informazioni: `…/03 Artista - Titolo.mp3`. Un indirizzo di rete non dice niente.
    static func track(fromPath path: String) -> ImportedTrack? {
        guard !path.lowercased().hasPrefix("http://"), !path.lowercased().hasPrefix("https://"), !path.lowercased().hasPrefix("rtmp") else { return nil }
        let decoded = path.hasPrefix("file://") ? (path.removingPercentEncoding ?? path) : path
        var stem = ImportText.stem(decoded)
        // il numero di traccia davanti al nome
        stem = stem.replacingOccurrences(of: #"^\d{1,3}[\s._-]+(?=\D)"#, with: "", options: .regularExpression).trimmed
        guard !stem.isEmpty else { return nil }
        if let (artist, title) = ImportText.splitDash(stem) { return ImportedTrack(title: title, artist: artist) }
        return ImportedTrack(title: stem, artist: "")
    }
}
