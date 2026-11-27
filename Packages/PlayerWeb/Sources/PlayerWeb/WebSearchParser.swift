import Foundation
import PlayerModels

/// Una riga di brano come la dà la ricerca del sito.
public struct WebSongRow: Sendable, Equatable {
    public var videoID: String
    public var title: String
    public var artists: [ArtistRef]
    public var album: AlbumRef?
    public var durationMs: Int?
    public var artwork: URL?
    public var explicit: Bool
    /// Il tipo che il sito dà al video: `MUSIC_VIDEO_TYPE_ATV` è la traccia audio del brano.
    public var kind: String?

    public var isAudioTrack: Bool { kind == "MUSIC_VIDEO_TYPE_ATV" }
    public var artistLine: String { artists.map(\.name).joined(separator: ", ") }

    /// Il brano per i cataloghi dell'app: chiave `yt:<video>`, e il video anche fra i riferimenti.
    public var track: Track {
        Track(key: TrackKey.provider("yt", videoID), title: title, artists: artists, album: album, durationMs: durationMs,
              artwork: artwork, explicit: explicit ? true : nil, refs: ["youtube": videoID])
    }
}

/// Legge il JSON della ricerca del sito. Il formato non è un contratto: ogni passo è prudente, e una riga che non
/// si capisce si salta invece di far fallire tutto.
public enum WebSearchParser {
    /// Il filtro «brani» che il sito usava l'ultima volta che è stato letto (novembre 2026): vale finché una
    /// risposta non ne mostra uno diverso.
    public static let knownSongsParams = "EgWKAQIIAWoSEAQQCRAFEAMQEBAKEBUQDhAR"
    /// Tutti i filtri «brani» cominciano così: è il pezzo che dice «solo brani», il resto sono opzioni.
    static let songsParamsPrefix = "EgWKAQII"
    /// Traccia audio, video ufficiale, e «fonte ufficiale» (il brano caricato dall'artista o dall'etichetta, che
    /// per un po' non ha ancora la traccia audio). I video caricati da chiunque (`UGC`) no: spesso sono altre versioni.
    public static let playableKinds: Set<String> = ["MUSIC_VIDEO_TYPE_ATV", "MUSIC_VIDEO_TYPE_OMV", "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC"]

    typealias Object = [String: Any]

    /// Le righe di brano di una risposta, nell'ordine del sito. `kinds` nullo tiene ogni tipo di video (per le prove).
    public static func songs(from data: Data, keeping kinds: Set<String>? = playableKinds) -> [WebSongRow] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { return [] }
        var rows: [WebSongRow] = []
        var seen: Set<String> = []
        for section in sections(root) {
            let items = (section["musicShelfRenderer"] as? Object)?["contents"] as? [Object]
                ?? (section["itemSectionRenderer"] as? Object)?["contents"] as? [Object] ?? []
            for item in items {
                guard let renderer = item["musicResponsiveListItemRenderer"] as? Object, let row = row(renderer) else { continue }
                // senza tipo si prende (le risposte filtrate lo hanno sempre); video caricati da chiunque e puntate no
                if let kind = row.kind, let kinds, !kinds.contains(kind) { continue }
                if seen.insert(row.videoID).inserted { rows.append(row) }
            }
        }
        return rows
    }

    /// Il filtro «brani» che questa risposta propone fra i suoi tasti, se c'è.
    public static func songsFilterParams(from data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? Object else { return nil }
        for list in sectionLists(root) {
            let chips = ((list["header"] as? Object)?["chipCloudRenderer"] as? Object)?["chips"] as? [Object] ?? []
            for chip in chips {
                let endpoint = ((chip["chipCloudChipRenderer"] as? Object)?["navigationEndpoint"] as? Object)?["searchEndpoint"] as? Object
                if let params = endpoint?["params"] as? String, params.hasPrefix(songsParamsPrefix) {
                    return params.removingPercentEncoding ?? params
                }
            }
        }
        return nil
    }

    /// «5:55» → 355000, «1:02:03» → 3723000; `nil` se non è una durata.
    public static func durationMs(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var seconds = 0
        for (i, part) in parts.enumerated() {
            guard !part.isEmpty, part.count <= (i == 0 ? 3 : 2), part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(part) else { return nil }
            if i > 0, value > 59 { return nil }
            seconds = seconds * 60 + value
        }
        return seconds * 1000
    }

    // MARK: Dentro la risposta

    static func sectionLists(_ root: Object) -> [Object] {
        let contents = root["contents"] as? Object
        var lists: [Object] = []
        let tabs = (contents?["tabbedSearchResultsRenderer"] as? Object)?["tabs"] as? [Object] ?? []
        for tab in tabs {
            if let list = ((tab["tabRenderer"] as? Object)?["content"] as? Object)?["sectionListRenderer"] as? Object { lists.append(list) }
        }
        if let list = contents?["sectionListRenderer"] as? Object { lists.append(list) }
        return lists
    }

    static func sections(_ root: Object) -> [Object] {
        sectionLists(root).flatMap { $0["contents"] as? [Object] ?? [] }
    }

    static func runs(_ column: Object) -> [Object] {
        ((column["musicResponsiveListItemFlexColumnRenderer"] as? Object)?["text"] as? Object)?["runs"] as? [Object] ?? []
    }

    static func text(_ runs: [Object]) -> String {
        runs.compactMap { $0["text"] as? String }.joined()
    }

    static func row(_ renderer: Object) -> WebSongRow? {
        let columns = renderer["flexColumns"] as? [Object] ?? []
        guard let first = columns.first else { return nil }
        let titleRuns = runs(first)
        let title = text(titleRuns).trimmingCharacters(in: .whitespacesAndNewlines)
        let watch = (titleRuns.first?["navigationEndpoint"] as? Object)?["watchEndpoint"] as? Object
        let id = (renderer["playlistItemData"] as? Object)?["videoId"] as? String ?? watch?["videoId"] as? String
        guard let videoID = id, WebSite.isVideoID(videoID), !title.isEmpty else { return nil }
        let kind = ((watch?["watchEndpointMusicSupportedConfigs"] as? Object)?["watchEndpointMusicConfig"] as? Object)?["musicVideoType"] as? String

        var artists: [ArtistRef] = []
        var album: AlbumRef?
        var duration: Int?
        if columns.count > 1 {
            // la seconda colonna è «artisti • album • durata», a pezzi separati da un punto
            var groups: [[Object]] = [[]]
            for run in runs(columns[1]) {
                if (run["text"] as? String)?.trimmingCharacters(in: .whitespaces) == "•" { groups.append([]) } else { groups[groups.count - 1].append(run) }
            }
            var pieces = groups.filter { !$0.isEmpty }.map(piece)
            // nelle risposte non filtrate manca la durata e il primo pezzo è il tipo («Song», «Video»): non è un artista
            if !pieces.contains(where: { $0.durationMs != nil }), pieces.count > 1, let first = pieces.first, first.artists.isEmpty, first.album == nil {
                pieces.removeFirst()
            }
            var artistsTaken = false
            for piece in pieces {
                if let ms = piece.durationMs { duration = ms; continue }
                if let linked = piece.album { album = linked; continue }
                if !piece.artists.isEmpty { artists += piece.artists; artistsTaken = true; continue }
                if piece.text.isEmpty || looksLikeCount(piece.text) { continue }
                // pezzi senza collegamento: il primo sono gli artisti, quello dopo l'album
                if !artistsTaken {
                    artists = splitArtists(piece.text).map { ArtistRef(name: $0) }
                    artistsTaken = true
                } else if album == nil {
                    album = AlbumRef(title: piece.text)
                }
            }
        }
        return WebSongRow(videoID: videoID, title: title, artists: artists, album: album, durationMs: duration,
                          artwork: artwork(renderer), explicit: isExplicit(renderer), kind: kind)
    }

    struct Piece {
        var text: String
        var artists: [ArtistRef] = []
        var album: AlbumRef?
        var durationMs: Int?
    }

    /// Un pezzo della seconda colonna: una durata, un album col suo collegamento, degli artisti, o testo e basta.
    static func piece(_ group: [Object]) -> Piece {
        let whole = text(group).trimmingCharacters(in: .whitespaces)
        var piece = Piece(text: whole)
        if let ms = durationMs(whole) { piece.durationMs = ms; return piece }
        var loose: [String] = []
        for run in group {
            guard let name = run["text"] as? String else { continue }
            guard let browse = (run["navigationEndpoint"] as? Object)?["browseEndpoint"] as? Object, let browseID = browse["browseId"] as? String else {
                loose.append(name)
                continue
            }
            let page = ((browse["browseEndpointContextSupportedConfigs"] as? Object)?["browseEndpointContextMusicConfig"] as? Object)?["pageType"] as? String
            if page == "MUSIC_PAGE_TYPE_ALBUM" || browseID.hasPrefix("MPRE") {
                piece.album = AlbumRef(title: name, id: browseID)
            } else if page == "MUSIC_PAGE_TYPE_ARTIST" || page == "MUSIC_PAGE_TYPE_USER_CHANNEL" || browseID.hasPrefix("UC") {
                piece.artists.append(ArtistRef(name: name, id: browseID))
            } else {
                loose.append(name)
            }
        }
        // accanto ad artisti con la loro pagina ce ne possono essere senza: sono i nomi rimasti fra una virgola e l'altra
        if !piece.artists.isEmpty {
            piece.artists += splitArtists(loose.joined()).map { ArtistRef(name: $0) }
        }
        return piece
    }

    static func splitArtists(_ text: String) -> [String] {
        text.replacingOccurrences(of: " & ", with: ", ").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// «2.7B plays», «30M views»: un conteggio, non un album.
    static func looksLikeCount(_ text: String) -> Bool {
        text.range(of: #"^[\d.,]+\s?[KMBkmb]?\s"#, options: .regularExpression) != nil
    }

    static func isExplicit(_ renderer: Object) -> Bool {
        let badges = renderer["badges"] as? [Object] ?? []
        return badges.contains { (($0["musicInlineBadgeRenderer"] as? Object)?["icon"] as? Object)?["iconType"] as? String == "MUSIC_EXPLICIT_BADGE" }
    }

    static func artwork(_ renderer: Object) -> URL? {
        let thumbnails = (((renderer["thumbnail"] as? Object)?["musicThumbnailRenderer"] as? Object)?["thumbnail"] as? Object)?["thumbnails"] as? [Object] ?? []
        let best = thumbnails.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }
        guard var address = best?["url"] as? String else { return nil }
        // le copertine arrivano piccole (60 e 120 punti): lo stesso indirizzo le dà più grandi cambiando la misura
        if let range = address.range(of: #"=w\d+-h\d+"#, options: .regularExpression) { address.replaceSubrange(range, with: "=w544-h544") }
        return URL(string: address)
    }
}
