import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import PlayerModels

/// L'archivio pubblico di archive.org: concerti, dischi di pubblico dominio, registrazioni libere.
///
/// Si cerca fra gli oggetti audio (`advancedsearch.php`), poi per ogni oggetto si legge l'elenco dei file
/// (`/metadata/<identificativo>`) e si sceglie quale suonare. Ogni registrazione sta di solito in più formati, uno
/// caricato da chi l'ha messa e gli altri ricavati dall'archivio: di serie si prende l'MP3 a bitrate variabile, che
/// suona dappertutto e pesa poco; il FLAC solo se le impostazioni lo chiedono.
public struct InternetArchiveSource: PlaybackSource {
    public static let host = "https://archive.org"

    public struct Settings: Sendable, Equatable {
        /// Vero per preferire il FLAC quando c'è.
        public var preferFLAC: Bool
        /// Quanti oggetti aprire per una ricerca o per trovare un brano: ognuno costa una richiesta.
        public var maxItems: Int
        /// Vero (di serie) per cercare solo dove la musica si può ascoltare liberamente: oggetti con una licenza
        /// aperta dichiarata, concerti dal vivo scambiabili, dischi di pubblico dominio. Sull'archivio c'è anche chi
        /// carica dischi di altri senza permesso: quelli restano fuori.
        public var onlyOpenLicence: Bool

        public init(preferFLAC: Bool = false, maxItems: Int = 3, onlyOpenLicence: Bool = true) {
            self.preferFLAC = preferFLAC; self.maxItems = maxItems; self.onlyOpenLicence = onlyOpenLicence
        }
    }

    public let id = "archive"
    public let displayName: String

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let settings: Settings

    public init(http: any HTTPClient, identity: ClientIdentity, settings: Settings = Settings(), displayName: String = "Internet Archive") {
        self.http = PoliteHTTPClient(http)
        self.identity = identity
        self.settings = settings
        self.displayName = displayName
    }

    public func search(_ query: String, limit: Int) async throws -> [Track] {
        let found = try await files(matching: query, items: min(limit, settings.maxItems))
        return Array(found.map(\.track).prefix(limit))
    }

    public func resolve(_ track: Track) async throws -> Playable? {
        // un brano che viene da qui dice già quale file è
        if let own = track.refs[id] ?? (track.key.hasPrefix("ia:") ? String(track.key.dropFirst(3)) : nil) {
            return try await playable(reference: own, track: track)
        }
        let found = try await files(matching: SourceMatch.query(for: track), items: settings.maxItems)
        let match = SourceMatch.pick(for: track, among: found) { TrackMatcher.Candidate($0.track) }
        return match.map { Playable(url: $0.url, sourceID: id, durationMs: $0.track.durationMs, mime: $0.mime) }
    }

    public func reference(for playable: Playable) -> String? {
        // …/download/<identificativo>/<file>
        let prefix = Self.host + "/download/"
        let text = playable.url.absoluteString
        guard text.hasPrefix(prefix) else { return nil }
        return String(text.dropFirst(prefix.count)).removingPercentEncoding
    }

    public func playable(reference: String, track: Track) async throws -> Playable? {
        guard let slash = reference.firstIndex(of: "/") else { return nil }
        let identifier = String(reference[..<slash]), file = String(reference[reference.index(after: slash)...])
        guard Self.isIdentifier(identifier), Self.isFileName(file), let url = Self.downloadURL(identifier: identifier, file: file) else { return nil }
        return Playable(url: url, sourceID: id, durationMs: track.durationMs, mime: SourceMatch.mime(forExtension: SourceMatch.fileExtension(file)))
    }

    // MARK: Rete

    struct Found: Sendable {
        var track: Track
        var url: URL
        var mime: String?
    }

    /// I file audio dei primi oggetti che rispondono alla ricerca.
    private func files(matching query: String, items: Int) async throws -> [Found] {
        guard let url = Self.searchURL(query, rows: max(1, items), onlyOpenLicence: settings.onlyOpenLicence) else { throw HTTPError.badURL }
        let docs = try await http.json(SearchAnswer.self, from: url, identity: identity).response.docs
        let identifiers = docs.compactMap { $0.identifier }.filter(Self.isIdentifier).prefix(max(1, items))
        // gli oggetti si aprono insieme: sono pochi, e ognuno è una richiesta sola
        let batches = await withTaskGroup(of: (Int, [Found]).self) { group -> [[Found]] in
            for (i, identifier) in identifiers.enumerated() {
                group.addTask { (i, (try? await self.item(identifier)) ?? []) }
            }
            var out = [[Found]](repeating: [], count: identifiers.count)
            for await (i, found) in group { out[i] = found }
            return out
        }
        return Array(batches.joined())
    }

    private func item(_ identifier: String) async throws -> [Found] {
        guard let url = URL(string: "\(Self.host)/metadata/\(identifier)") else { throw HTTPError.badURL }
        let item = try await http.json(Item.self, from: url, identity: identity)
        return Self.tracks(identifier: identifier, item: item, preferFLAC: settings.preferFLAC)
    }

    /// Le raccolte che si possono ascoltare liberamente anche senza una licenza scritta su ogni oggetto.
    static let openCollections = ["etree", "georgeblood", "78rpm", "oldtimeradio", "netlabels"]

    static func searchURL(_ query: String, rows: Int, onlyOpenLicence: Bool = false) -> URL? {
        // le parole di chi cerca fra parentesi, senza i segni che per l'archivio sono comandi
        let words = query.map { "()[]{}:\"\\^~*?!+-/".contains($0) ? " " : $0 }
        let clean = String(words).split(separator: " ").joined(separator: " ")
        guard !clean.isEmpty else { return nil }
        var domanda = "(\(clean)) AND mediatype:audio"
        if onlyOpenLicence {
            domanda += " AND (licenseurl:* OR " + openCollections.map { "collection:\($0)" }.joined(separator: " OR ") + ")"
        }
        return Web.url(host + "/advancedsearch.php", query: [("q", domanda), ("fl[]", "identifier,title,creator"),
                                                              ("rows", String(rows)), ("output", "json")])
    }

    /// L'indirizzo di un file. I nomi dei file possono contenere di tutto (spazi, `%`, `#`): ogni pezzo va codificato.
    static func downloadURL(identifier: String, file: String) -> URL? {
        URL(string: "\(host)/download/\(identifier)/\(Web.path(file))")
    }

    /// Gli identificativi dell'archivio sono lettere, cifre e `._-`, e cominciano con una lettera o una cifra: tutto
    /// il resto (un `..`, per dire) non finisce in un indirizzo.
    static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.first, first.isASCII, first.isLetter || first.isNumber, s.count <= 120 else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// Un nome di file che resta dentro il suo oggetto: niente pezzi vuoti, `.` o `..`.
    static func isFileName(_ s: String) -> Bool {
        !s.isEmpty && s.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    // MARK: Dalle risposte ai modelli

    struct SearchAnswer: Decodable {
        struct Response: Decodable { var docs: [Doc] }
        var response: Response
    }

    struct Doc: Decodable {
        var identifier: String?
    }

    /// Un valore che l'archivio scrive ora come testo, ora come elenco di testi.
    struct Texts: Decodable {
        var values: [String]

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let one = try? c.decode(Loose.self) { values = [one.string] }
            else { values = ((try? c.decode([Loose].self)) ?? []).map(\.string) }
        }

        var first: String? { values.first { !$0.isEmpty } }
    }

    struct Item: Decodable {
        struct Metadata: Decodable {
            var title: Texts?
            var creator: Texts?
        }

        struct File: Decodable {
            var name: String?
            var source: String?
            var format: String?
            var original: String?
            var length: Loose?
            var title: Texts?
            var creator: Texts?
            var artist: Texts?
            var album: Texts?
            var track: Loose?
            var `private`: Loose?
        }

        var metadata: Metadata?
        var files: [File]?
    }

    /// Quanto è buono un formato per suonarlo: più basso è meglio; `nil` se non è audio da suonare.
    static func rank(_ format: String, preferFLAC: Bool) -> Int? {
        let f = format.lowercased()
        if f.contains("flac") { return preferFLAC ? 0 : 6 }
        if f == "vbr mp3" { return 1 }
        if f.contains("mp3") {
            // «128Kbps MP3», «64Kbps MP3»: prima i più ricchi
            let rate = Int(f.prefix { $0.isNumber }) ?? 0
            return rate >= 128 ? 2 : 4
        }
        if f.contains("ogg vorbis") { return 3 }
        if f.contains("mpeg-4 audio") || f.contains("aac") || f.contains("apple lossless") { return 5 }
        return nil
    }

    /// La durata come la scrive l'archivio: secondi («215.43») oppure «mm:ss», a volte «hh:mm:ss».
    static func seconds(_ raw: String?) -> Double? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if !raw.contains(":") { return Double(raw).flatMap { $0 > 0 ? $0 : nil } }
        var total = 0.0
        for part in raw.split(separator: ":", omittingEmptySubsequences: false) {
            guard let value = Double(part), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total > 0 ? total : nil
    }

    /// I brani di un oggetto: per ogni registrazione il file migliore fra i suoi formati.
    static func tracks(identifier: String, item: Item, preferFLAC: Bool) -> [Found] {
        let files = (item.files ?? []).filter { $0.private?.bool != true && isFileName($0.name ?? "") }
        // i file ricavati dicono da quale vengono: è quello che li tiene insieme
        var groups: [String: [Item.File]] = [:], order: [String] = []
        for file in files {
            guard let format = file.format, rank(format, preferFLAC: preferFLAC) != nil, let name = file.name else { continue }
            let root = file.original ?? name
            if groups[root] == nil { order.append(root) }
            groups[root, default: []].append(file)
        }
        let byName = Dictionary(files.compactMap { f in f.name.map { ($0, f) } }, uniquingKeysWith: { a, _ in a })
        var out: [Found] = []
        for root in order {
            guard let group = groups[root],
                  let best = group.min(by: { (rank($0.format ?? "", preferFLAC: preferFLAC) ?? 9) < (rank($1.format ?? "", preferFLAC: preferFLAC) ?? 9) }),
                  let name = best.name, let url = downloadURL(identifier: identifier, file: name) else { continue }
            // titolo e durata stanno spesso solo sul file caricato, non su quelli ricavati
            let source = byName[root]
            let title = best.title?.first ?? source?.title?.first ?? SourceMatch.baseName(root)
            let artist = best.creator?.first ?? best.artist?.first ?? source?.creator?.first ?? source?.artist?.first ?? item.metadata?.creator?.first ?? ""
            let album = best.album?.first ?? source?.album?.first ?? item.metadata?.title?.first
            let duration = seconds(best.length?.string) ?? seconds(source?.length?.string)
            let reference = "\(identifier)/\(name)"
            let track = Track(key: TrackKey.provider("ia", reference),
                              title: title,
                              artists: artist.isEmpty ? [] : [ArtistRef(name: artist)],
                              album: album.map { AlbumRef(title: $0, id: "ia:\(identifier)") },
                              durationMs: duration.map { Int(($0 * 1000).rounded()) },
                              artwork: URL(string: "\(host)/services/img/\(identifier)"),
                              refs: ["archive": reference])
            out.append(Found(track: track, url: url, mime: SourceMatch.mime(forExtension: SourceMatch.fileExtension(name))))
        }
        return out
    }
}
