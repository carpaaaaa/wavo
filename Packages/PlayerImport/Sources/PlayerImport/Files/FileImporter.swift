import Foundation

/// Un file da leggere: il nome serve a riconoscerlo e a dare un nome alla playlist.
public struct ImportFile: Sendable, Hashable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name; self.data = data
    }

    public init(contentsOf url: URL) throws {
        self.init(name: url.lastPathComponent, data: try Data(contentsOf: url))
    }
}

/// I formati che si riconoscono.
public enum FileFormat: String, Sendable, CaseIterable {
    /// Il formato di andata e ritorno di questo modulo.
    case bundle
    /// `YourLibrary.json` dell'archivio dei dati dell'account Spotify.
    case spotifyLibrary
    /// `Playlist1.json`, `Playlist2.json`… dello stesso archivio.
    case spotifyPlaylists
    /// La libreria di Apple Music o iTunes esportata in XML.
    case appleLibrary
    /// I brani della libreria di YouTube Music da Google Takeout.
    case takeoutSongs
    /// Una playlist di Takeout: solo sigle di video, senza titoli.
    case takeoutPlaylist
    /// L'elenco delle playlist di Takeout: nomi senza brani.
    case takeoutIndex
    /// Un file a colonne (CSV e simili).
    case table
    case m3u
    /// Una lista JSON di `{title, artist, …}`.
    case simpleJSON
    /// Testo libero, un brano per riga.
    case text
    /// Un archivio ancora chiuso.
    case archive
    case unknown
}

/// Legge i file che una persona ha esportato da sé. Non lancia: quello che non si capisce diventa un avviso.
public enum FileImporter {
    /// Le estensioni che vale la pena aprire dentro una cartella.
    static let candidateExtensions: Set<String> = ["json", "csv", "tsv", "xml", "plist", "m3u", "m3u8", "txt"]

    /// File dell'archivio Spotify che non parlano della libreria: si saltano senza nemmeno aprirli, sono enormi.
    static let irrelevantPrefixes = ["streaminghistory", "streaming_history", "userdata", "identity", "inferences", "searchqueries",
                                     "payments", "follow", "marquee", "wrapped", "duo", "family", "read_me", "readme"]

    static func isIrrelevant(_ fileName: String) -> Bool {
        let stem = ImportText.stem(fileName).lowercased()
        return ImportText.fileExtension(fileName) == "json" && irrelevantPrefixes.contains { stem.hasPrefix($0) }
    }

    // MARK: Riconoscere

    public static func detect(_ file: ImportFile) -> FileFormat {
        let ext = ImportText.fileExtension(file.name)
        if ext == "zip" || file.data.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return .archive }
        if isIrrelevant(file.name) { return .unknown }
        if file.data.starts(with: Array("bplist".utf8)) { return .appleLibrary }

        switch ext {
        case "json": return detectJSON(file.data)
        case "xml", "plist": return AppleLibraryReader.looksLikeLibrary(file.data) ? .appleLibrary : .unknown
        case "m3u", "m3u8": return .m3u
        default: break
        }

        // dal contenuto: i primi caratteri dicono quasi tutto
        let isUTF16 = file.data.starts(with: [0xFF, 0xFE]) || file.data.starts(with: [0xFE, 0xFF])
        if !isUTF16 {
            let head = String(decoding: file.data.prefix(2048), as: UTF8.self).trimmed
            if head.hasPrefix("{") || head.hasPrefix("[") {
                let json = detectJSON(file.data)
                if json != .unknown { return json }
            }
            if head.hasPrefix("<?xml") || head.hasPrefix("<plist") || head.hasPrefix("<!DOCTYPE plist") {
                return AppleLibraryReader.looksLikeLibrary(file.data) ? .appleLibrary : .unknown
            }
            if head.hasPrefix("#EXTM3U") || head.hasPrefix("\u{FEFF}#EXTM3U") { return .m3u }
            // byte nulli: non è testo
            if file.data.prefix(2048).contains(0) { return .unknown }
        }
        let text = DelimitedText.decode(file.data)
        if let table = detectTable(text) { return table }
        if ext == "csv" || ext == "tsv" { return .unknown }
        return text.trimmed.isEmpty ? .unknown : .text
    }

    static func detectJSON(_ data: Data) -> FileFormat {
        guard let value = JSON.parse(data) else { return .unknown }
        if let object = JSON.dict(value) {
            if JSON.text(object["format"]) == ImportBundleCodec.formatName || JSON.array(object["collections"]) != nil { return .bundle }
            if JSON.array(object["playlists"]) != nil { return .spotifyPlaylists }
            if let tracks = JSON.array(object["tracks"]) {
                let first = JSON.dicts(tracks).first
                if first?["title"] != nil || first?["name"] != nil { return .simpleJSON }
                return .spotifyLibrary
            }
            if JSON.array(object["albums"]) != nil || JSON.array(object["artists"]) != nil { return .spotifyLibrary }
            return .unknown
        }
        if let list = JSON.array(value) {
            let first = JSON.dicts(list).first
            return first?["title"] != nil || first?["name"] != nil || first?["track"] != nil ? .simpleJSON : .unknown
        }
        return .unknown
    }

    /// Un file a colonne si riconosce dall'intestazione: deve avere nomi che si conoscono.
    static func detectTable(_ text: String) -> FileFormat? {
        // per l'intestazione basta l'inizio del file
        guard let header = DelimitedText.records(String(text.prefix(65_536)), limit: 1).first, !header.isEmpty else { return nil }
        let keys = Set(header.map(ImportText.columnKey))
        if keys.contains("playlistid") {
            // il formato vecchio di Takeout ha due blocchi: i dati della playlist, poi i video
            let hasVideoBlock = text.split(whereSeparator: \.isNewline).contains { line in
                line.drop { $0 == "\"" || $0.isWhitespace }.lowercased().hasPrefix("video id")
            }
            return hasVideoBlock ? .takeoutPlaylist : .takeoutIndex
        }
        if keys.contains("songtitle") { return .takeoutSongs }
        let columns = TableColumns(header: header)
        if keys.contains("videoid"), columns.title == nil { return .takeoutPlaylist }
        guard columns.looksLikeTracks else { return nil }
        // una colonna sola: dev'essere proprio un'intestazione, non la prima riga di una lista scritta a mano
        if header.count == 1 { return TableColumns.strictTitleKeys.contains(keys.first ?? "") ? .table : nil }
        return .table
    }

    // MARK: Leggere

    public static func read(_ file: ImportFile) -> ImportBundle {
        read([file])
    }

    public static func read(_ files: [ImportFile]) -> ImportBundle {
        var bundle = ImportBundle()
        var unknown: [String] = []
        for file in files {
            switch detect(file) {
            case .bundle:
                do { bundle.append(try ImportBundleCodec.decode(file.data)) }
                catch { bundle.warnings.append("\(file.name): the backup could not be read.") }
            case .spotifyLibrary: bundle.append(SpotifyExportReader.readLibrary(file.data, fileName: file.name))
            case .spotifyPlaylists: bundle.append(SpotifyExportReader.readPlaylists(file.data, fileName: file.name))
            case .appleLibrary: bundle.append(AppleLibraryReader.read(file.data, fileName: file.name))
            case .takeoutSongs: bundle.append(TakeoutReader.readSongs(DelimitedText.decode(file.data), fileName: file.name))
            case .takeoutPlaylist: bundle.append(TakeoutReader.readPlaylist(DelimitedText.decode(file.data), fileName: file.name))
            case .takeoutIndex: break
            case .table: bundle.append(TableReader.read(DelimitedText.decode(file.data), fileName: file.name))
            case .m3u: bundle.append(M3UReader.read(DelimitedText.decode(file.data), fileName: file.name))
            case .simpleJSON: bundle.append(SimpleJSONReader.read(file.data, fileName: file.name))
            case .text: bundle.append(TextListReader.read(DelimitedText.decode(file.data), fileName: file.name))
            case .archive: bundle.warnings.append("\(file.name): this is an archive. Unzip it and choose the folder.")
            case .unknown: unknown.append(file.name)
            }
        }
        if files.count == 1, let name = unknown.first {
            bundle.warnings.append("\(name): the format was not recognised.")
        } else if bundle.collections.isEmpty, bundle.warnings.isEmpty {
            bundle.warnings.append(files.isEmpty ? "No files to import." : "Nothing to import was found in \(files.count) files.")
        }
        return bundle
    }

    /// Un file o una cartella (anche annidata).
    public static func read(at url: URL) throws -> ImportBundle {
        read(try files(at: [url]))
    }

    public static func read(at urls: [URL]) throws -> ImportBundle {
        read(try files(at: urls))
    }

    /// Apre i file indicati; delle cartelle prende solo i tipi che si sanno leggere, in ordine di nome.
    public static func files(at urls: [URL], maxBytes: Int = 512 * 1024 * 1024) throws -> [ImportFile] {
        let manager = FileManager.default
        var result: [ImportFile] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
            }
            guard isDirectory.boolValue else {
                result.append(try ImportFile(contentsOf: url))
                continue
            }
            var inside: [URL] = []
            if let walker = manager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
                while let entry = walker.nextObject() as? URL {
                    guard candidateExtensions.contains(entry.pathExtension.lowercased()), !isIrrelevant(entry.lastPathComponent) else { continue }
                    let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard values?.isRegularFile == true, (values?.fileSize ?? 0) <= maxBytes else { continue }
                    inside.append(entry)
                }
            }
            // l'ordine numerico mette Playlist2 prima di Playlist10
            inside.sort { $0.path.compare($1.path, options: [.numeric, .caseInsensitive]) == .orderedAscending }
            let base = url.standardizedFileURL.path
            for entry in inside {
                let path = entry.standardizedFileURL.path
                let relative = path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : entry.lastPathComponent
                result.append(ImportFile(name: relative, data: try Data(contentsOf: entry)))
            }
        }
        return result
    }
}
