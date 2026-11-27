import Foundation

/// Chi sa chiedere al sito di YouTube Music una pagina della libreria, dall'interno della pagina vera e con l'accesso
/// che la persona ha fatto lì (lo stesso del lettore). Qui non si sa niente di viste web: l'app passa il trasporto.
public protocol YouTubeMusicBrowsing: Sendable {
    /// La prima pagina di una sezione (`browseID`: `FEmusic_liked_playlists`, `VL<id playlist>`) oppure la pagina dopo
    /// (`continuation`). Torna il JSON del sito com'è. Un accesso mancante o scaduto è `ImportError.unauthorized`.
    func browseJSON(browseID: String?, continuation: String?) async throws -> Data
}

/// Chi legge la libreria di YouTube Music per l'importazione: con le API ufficiali (`YouTubeLibrary`) o dalla pagina
/// del sito con l'accesso del lettore (`YouTubeMusicWebLibrary`). L'importazione non sa quale dei due ha davanti.
public protocol YouTubeLibraryReading: Sendable {
    func overview() async throws -> YouTubeLibrary.Overview
    func playlist(_ summary: YouTubeLibrary.PlaylistSummary) async throws -> ImportBundle
    func likes(_ overview: YouTubeLibrary.Overview) async throws -> ImportBundle
}

extension YouTubeLibrary: YouTubeLibraryReading {}

/// La libreria di YouTube Music letta dalla pagina del sito, con l'accesso che la persona ha fatto nel lettore.
///
/// Si chiedono le stesse pagine che il sito chiede quando si apre la Libreria: l'elenco delle playlist
/// (`FEmusic_liked_playlists`), i brani di una playlist (`VL<id>`) e «Liked music» (`VLLM`), pagina dopo pagina. Non
/// servono chiavi né revisioni di Google, e c'è anche «Liked music», che le API ufficiali non danno.
///
/// Il JSON del sito cambia forma ogni tanto: qui si cercano i pezzi per nome dovunque stiano (le righe dei brani,
/// le tessere delle playlist, il seguito della pagina), così un riordino dei contenitori non rompe la lettura.
public actor YouTubeMusicWebLibrary: YouTubeLibraryReading {
    public static let likesID = "LM"
    public static let likesTitle = "Liked music"
    /// Oltre questo numero di pagine ci si ferma: una libreria vera non ci arriva, un giro senza fine sì.
    static let maxPages = 400

    private let transport: any YouTubeMusicBrowsing

    public init(transport: any YouTubeMusicBrowsing) {
        self.transport = transport
    }

    // MARK: Letture

    public func overview() async throws -> YouTubeLibrary.Overview {
        var pages = [try await page(browseID: "FEmusic_liked_playlists")]
        var seen: Set<String> = []
        while pages.count < Self.maxPages, let next = Self.continuation(in: Self.gridArea(pages.last!)), seen.insert(next).inserted {
            pages.append(try await page(continuation: next))
        }
        var playlists: [YouTubeLibrary.PlaylistSummary] = []
        var ids: Set<String> = []
        for page in pages {
            for summary in Self.playlists(in: Self.gridArea(page)) where ids.insert(summary.id).inserted {
                playlists.append(summary)
            }
        }
        if playlists.isEmpty, pages.contains(where: Self.asksToSignIn) { throw ImportError.unauthorized }
        // «Liked music»: il numero sta nell'intestazione della sua pagina
        var likedCount = 0
        do {
            let liked = try await page(browseID: "VL" + Self.likesID)
            likedCount = Self.declaredCount(in: liked) ?? Self.tracks(in: Self.shelf(liked)).items.count
        } catch ImportError.notFound {
            likedCount = 0
        }
        return YouTubeLibrary.Overview(likesID: Self.likesID, likedCount: likedCount, playlists: playlists, likesTitle: Self.likesTitle)
    }

    public func playlist(_ summary: YouTubeLibrary.PlaylistSummary) async throws -> ImportBundle {
        try await collection(id: summary.id, name: summary.title, kind: .playlist, description: summary.description,
                             declared: summary.itemCount, artwork: summary.artworkURL)
    }

    public func likes(_ overview: YouTubeLibrary.Overview) async throws -> ImportBundle {
        try await collection(id: overview.likesID ?? Self.likesID, name: overview.likesTitle, kind: .liked, description: nil,
                             declared: overview.likedCount, artwork: nil)
    }

    private func collection(id: String, name: String, kind: CollectionKind, description: String?, declared: Int?, artwork: URL?) async throws -> ImportBundle {
        var current = try await page(browseID: "VL" + id)
        var items: [ImportedTrack] = []
        var hidden = 0
        var seen: Set<String> = []
        for _ in 0..<Self.maxPages {
            let shelf = Self.shelf(current)
            let read = Self.tracks(in: shelf)
            items += read.items
            hidden += read.hidden
            guard let next = Self.continuation(in: shelf), seen.insert(next).inserted else { break }
            current = try await page(continuation: next)
        }
        var bundle = ImportBundle()
        bundle.collections.append(ImportedCollection(name: name, kind: kind, description: description, items: items,
                                                     origin: ImportOrigin.youtubeWeb, declaredCount: declared,
                                                     sourceURL: URL(string: "https://music.youtube.com/playlist?list=\(id)"),
                                                     artworkURL: artwork))
        if hidden > 0 {
            bundle.warnings.append(hidden == 1 ? "\(name): 1 song is no longer available, so it was left out."
                                               : "\(name): \(hidden) songs are no longer available, so they were left out.")
        }
        return bundle
    }

    private func page(browseID: String) async throws -> [String: Any] {
        try object(try await transport.browseJSON(browseID: browseID, continuation: nil))
    }

    private func page(continuation: String) async throws -> [String: Any] {
        try object(try await transport.browseJSON(browseID: nil, continuation: continuation))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let object = JSON.dict(JSON.parse(data)) else { throw ImportError.shapeChanged("the answer is not a JSON object") }
        if let error = JSON.dict(object["error"]) {
            let code = JSON.int(error["code"])
            if code == 401 || code == 403 { throw ImportError.unauthorized }
            if code == 404 { throw ImportError.notFound }
            throw ImportError.service(name: "YouTube Music", code: code, message: JSON.text(error["message"]) ?? "error")
        }
        return object
    }

    // MARK: Forme (statiche, per le prove)

    /// La zona delle tessere delle playlist: la griglia della prima pagina o il seguito di una pagina dopo.
    static func gridArea(_ page: [String: Any]) -> Any {
        first(of: ["gridRenderer", "gridContinuation", "appendContinuationItemsAction", "musicShelfRenderer", "musicShelfContinuation"], in: page) ?? page
    }

    /// La zona dei brani di una playlist: lo scaffale della prima pagina o il seguito di una pagina dopo. Le sezioni
    /// di consigli sotto la playlist stanno fuori di qui, e i loro seguiti non si seguono.
    static func shelf(_ page: [String: Any]) -> Any {
        first(of: ["musicPlaylistShelfRenderer", "musicPlaylistShelfContinuation", "appendContinuationItemsAction",
                   "musicShelfRenderer", "musicShelfContinuation"], in: page) ?? page
    }

    /// Le playlist fra le tessere (vista a griglia) o le righe (vista a elenco) della Libreria. «Liked music» e
    /// «Episodes for later» restano fuori: la prima ha la sua riga, la seconda non è musica.
    static func playlists(in area: Any) -> [YouTubeLibrary.PlaylistSummary] {
        let cards = renderers(["musicTwoRowItemRenderer", "musicResponsiveListItemRenderer"], in: area)
        return cards.compactMap { card in
            guard let browseID = browseID(of: card), browseID.hasPrefix("VL") else { return nil }
            let id = String(browseID.dropFirst(2))
            guard !id.isEmpty, id != likesID, id != "SE", let title = title(of: card) else { return nil }
            let subtitle = texts(card["subtitle"]) + texts(flexColumn(card, 1))
            return YouTubeLibrary.PlaylistSummary(id: id, title: title, description: nil,
                                                  itemCount: lastNumber(in: subtitle.joined(separator: " ")),
                                                  artworkURL: thumbnail(of: card))
        }
    }

    /// I brani di uno scaffale, e quanti non si possono più ascoltare (grigi, senza video).
    static func tracks(in shelf: Any) -> (items: [ImportedTrack], hidden: Int) {
        var items: [ImportedTrack] = []
        var hidden = 0
        for row in renderers(["musicResponsiveListItemRenderer"], in: shelf) {
            if let track = track(row) { items.append(track) } else { hidden += 1 }
        }
        return (items, hidden)
    }

    /// Una riga della playlist: titolo, artisti (le parti che portano a un artista o a un canale), album, durata,
    /// video. Una riga grigia (tolta, privata, non nel paese) non diventa un brano.
    static func track(_ row: [String: Any]) -> ImportedTrack? {
        if JSON.text(row["musicItemRendererDisplayPolicy"]) == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT" { return nil }
        guard let videoID = videoID(of: row), let title = texts(flexColumn(row, 0)).first?.trimmed.nilIfEmpty else { return nil }
        let second = runs(flexColumn(row, 1))
        // le parti che portano alla pagina di un artista: allora è un brano del catalogo e il titolo è già pulito
        let artists = second.filter { pageType(of: $0) == "MUSIC_PAGE_TYPE_ARTIST" }.compactMap { JSON.text($0["text"])?.trimmed.nilIfEmpty }
        let thirdRuns = runs(flexColumn(row, 2))
        let album = thirdRuns.first(where: { browseID(ofRun: $0)?.hasPrefix("MPRE") == true }).flatMap { JSON.text($0["text"])?.trimmed.nilIfEmpty }
        let duration = texts(fixedColumn(row, 0)).first.flatMap(durationMs)
        var track: ImportedTrack
        if !artists.isEmpty {
            track = ImportedTrack(title: title, artists: artists, album: album, durationMs: duration)
        } else {
            // un video caricato da un canale: la riga dice «Canale • 1,2 Mln di visualizzazioni», conta il primo
            // pezzo, e «Artista - Titolo» si separa come con le API
            let line = second.compactMap { JSON.text($0["text"]) }.joined()
            guard let channel = line.components(separatedBy: " • ").first?.trimmed.nilIfEmpty,
                  let guessed = YouTubeTitles.track(title: title, channel: channel) else { return nil }
            track = guessed
            track.album = album
            track.durationMs = duration
        }
        track.sourceService = ImportService.youtube
        track.sourceID = videoID
        track.sourceURL = URL(string: "https://music.youtube.com/watch?v=\(videoID)")
        return track
    }

    /// Il numero di brani scritto nell'intestazione della pagina: «8.8M views • 248 tracks • 19 hours» dà 248,
    /// «1.234 brani • oltre 60 ore» dà 1234. Le visualizzazioni (numeri abbreviati, «views») si saltano; il conto dei
    /// brani viene prima della durata.
    static func declaredCount(in page: [String: Any]) -> Int? {
        guard let header = first(of: ["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer", "musicEditablePlaylistDetailHeaderRenderer"], in: page),
              let second = first(of: ["secondSubtitle"], in: header) else { return nil }
        let abbreviated = try? NSRegularExpression(pattern: #"\d[\d.,]*\s?[KMBkmb]\b|\d[\d.,]*\s?(?:Mln|mln|Mrd|mila|Md)\b"#)
        for text in texts(second) {
            let lower = text.lowercased()
            if lower.contains("view") || lower.contains("visualizz") || lower.contains("vues") || lower.contains("aufrufe") { continue }
            if let abbreviated, abbreviated.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { continue }
            if let number = firstNumber(in: text) { return number }
        }
        return nil
    }

    /// Il seguito della pagina, dentro la zona data: la forma vecchia (`nextContinuationData`) o quella nuova
    /// (`continuationItemRenderer` con il suo comando).
    static func continuation(in area: Any) -> String? {
        if let data = first(of: ["nextContinuationData"], in: area), let token = JSON.text(data["continuation"]) { return token }
        if let item = first(of: ["continuationItemRenderer"], in: area), let command = first(of: ["continuationCommand"], in: item),
           let token = JSON.text(command["token"]) { return token }
        return nil
    }

    /// La pagina chiede di entrare: il sito l'ha servita a chi non ha fatto l'accesso.
    static func asksToSignIn(_ page: [String: Any]) -> Bool {
        first(of: ["signInEndpoint"], in: page) != nil
    }

    // MARK: Aiuti

    /// Il primo oggetto sotto una delle chiavi date, visitando in ordine e in profondità.
    static func first(of keys: [String], in node: Any) -> [String: Any]? {
        if let dict = node as? [String: Any] {
            for key in keys { if let found = dict[key] as? [String: Any] { return found } }
            for value in orderedValues(dict) { if let found = first(of: keys, in: value) { return found } }
        } else if let array = node as? [Any] {
            for value in array { if let found = first(of: keys, in: value) { return found } }
        }
        return nil
    }

    /// Tutti gli oggetti sotto le chiavi date, in ordine; dentro uno trovato non si scende (niente doppioni).
    static func renderers(_ keys: [String], in node: Any) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func visit(_ node: Any) {
            if let dict = node as? [String: Any] {
                var matched = false
                for key in keys { if let found = dict[key] as? [String: Any] { out.append(found); matched = true } }
                if matched { return }
                for value in orderedValues(dict) { visit(value) }
            } else if let array = node as? [Any] {
                array.forEach(visit)
            }
        }
        visit(node)
        return out
    }

    /// I valori di un oggetto in un ordine fisso: `JSONSerialization` non conserva quello del testo, e le chiavi del
    /// sito che contano (`contents` prima di `continuations`) vengono così prima delle altre.
    private static func orderedValues(_ dict: [String: Any]) -> [Any] {
        let priority = ["contents", "items", "continuationItems", "header"]
        let keys = dict.keys.sorted { a, b in
            let pa = priority.firstIndex(of: a) ?? priority.count, pb = priority.firstIndex(of: b) ?? priority.count
            return pa != pb ? pa < pb : a < b
        }
        return keys.compactMap { dict[$0] }
    }

    static func runs(_ text: Any?) -> [[String: Any]] {
        guard let text = JSON.dict(text) else { return [] }
        if let runs = text["runs"] as? [Any] { return runs.compactMap { $0 as? [String: Any] } }
        if let simple = JSON.text(text["simpleText"]) { return [["text": simple]] }
        return []
    }

    static func texts(_ text: Any?) -> [String] {
        runs(text).compactMap { JSON.text($0["text"]) }
    }

    private static func flexColumn(_ row: [String: Any], _ index: Int) -> Any? {
        let columns = (row["flexColumns"] as? [Any]) ?? []
        guard index < columns.count else { return nil }
        return JSON.dict(JSON.dict(columns[index])?["musicResponsiveListItemFlexColumnRenderer"])?["text"]
    }

    private static func fixedColumn(_ row: [String: Any], _ index: Int) -> Any? {
        let columns = (row["fixedColumns"] as? [Any]) ?? []
        guard index < columns.count else { return nil }
        return JSON.dict(JSON.dict(columns[index])?["musicResponsiveListItemFixedColumnRenderer"])?["text"]
    }

    private static func title(of card: [String: Any]) -> String? {
        (texts(card["title"]).first ?? texts(flexColumn(card, 0)).first)?.trimmed.nilIfEmpty
    }

    private static func browseID(of card: [String: Any]) -> String? {
        if let id = JSON.text(JSON.dict(JSON.dict(card["navigationEndpoint"])?["browseEndpoint"])?["browseId"]) { return id }
        for run in runs(card["title"]) + runs(flexColumn(card, 0)) { if let id = browseID(ofRun: run) { return id } }
        return nil
    }

    private static func browseID(ofRun run: [String: Any]) -> String? {
        JSON.text(JSON.dict(JSON.dict(run["navigationEndpoint"])?["browseEndpoint"])?["browseId"])
    }

    /// Dove porta un pezzo di testo: la pagina di un artista, di un canale, di un album.
    private static func pageType(of run: [String: Any]) -> String? {
        guard let endpoint = JSON.dict(JSON.dict(run["navigationEndpoint"])?["browseEndpoint"]) else { return nil }
        return JSON.text(JSON.dict(JSON.dict(endpoint["browseEndpointContextSupportedConfigs"])?["browseEndpointContextMusicConfig"])?["pageType"])
    }

    private static func videoID(of row: [String: Any]) -> String? {
        if let id = JSON.text(JSON.dict(row["playlistItemData"])?["videoId"]), !id.isEmpty { return id }
        if let watch = first(of: ["watchEndpoint"], in: row), let id = JSON.text(watch["videoId"]), !id.isEmpty { return id }
        return nil
    }

    private static func thumbnail(of card: [String: Any]) -> URL? {
        guard let renderer = first(of: ["musicThumbnailRenderer"], in: card),
              let list = JSON.dict(renderer["thumbnail"])?["thumbnails"] as? [Any] else { return nil }
        // la più grande è l'ultima; gli indirizzi senza schema («//lh3…») si completano
        for entry in list.reversed() {
            guard var text = JSON.text(JSON.dict(entry)?["url"]) else { continue }
            if text.hasPrefix("//") { text = "https:" + text }
            if let url = ImportArtwork.checked(text: text) { return url }
        }
        return nil
    }

    /// «3:45» o «1:02:03» in millisecondi.
    static func durationMs(_ text: String) -> Int? {
        let parts = text.trimmed.split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
        let seconds = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return seconds > 0 ? seconds * 1000 : nil
    }

    /// Il primo numero di un testo, con i separatori delle migliaia di ogni lingua («1.234», «1,234», «1 234»).
    static func firstNumber(in text: String) -> Int? {
        numbers(in: text).first
    }

    /// L'ultimo numero di un testo: nelle tessere delle playlist il conto dei brani viene per ultimo.
    static func lastNumber(in text: String) -> Int? {
        numbers(in: text).last
    }

    private static func numbers(in text: String) -> [Int] {
        // cifre, eventualmente separate da un punto, una virgola o uno spazio (anche quello stretto) seguiti da tre cifre
        let pattern = #"\d{1,3}(?:[.,\x{00A0}\x{202F} ]\d{3})+|\d+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).flatMap { Int(text[$0].filter(\.isNumber)) }
        }
    }
}
