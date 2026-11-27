import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum MusicService: String, Codable, Sendable, CaseIterable {
    case deezer, spotify
    case appleMusic = "apple"
    case youtube, tidal, soundcloud, amazon

    public var displayName: String {
        switch self {
        case .deezer: "Deezer"
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        case .youtube: "YouTube Music"
        case .tidal: "Tidal"
        case .soundcloud: "SoundCloud"
        case .amazon: "Amazon Music"
        }
    }
}

public enum LinkKind: String, Codable, Sendable {
    case playlist, album, artist, track
    /// Il profilo di una persona, da cui si leggono le sue playlist pubbliche.
    case user
}

/// Come si può leggere un link, se si può.
public enum LinkSupport: Hashable, Sendable {
    /// Le API pubbliche e ufficiali del servizio, senza chiavi.
    case publicAPI
    /// La pagina pubblica, quella che chiunque apre nel browser: risultato da riguardare, a volte parziale.
    case publicPage
    /// Nessuna strada pulita: si suggerisce il file.
    case fileOnly(suggestion: String)
}

/// Un link riconosciuto e messo in forma canonica.
public struct ParsedLink: Hashable, Sendable {
    public var service: MusicService
    public var kind: LinkKind
    public var id: String
    public var canonicalURL: URL
    public var support: LinkSupport
    /// Il negozio nazionale di Apple Music (`us`, `it`…).
    public var storefront: String?

    public init(service: MusicService, kind: LinkKind, id: String, canonicalURL: URL, support: LinkSupport, storefront: String? = nil) {
        self.service = service; self.kind = kind; self.id = id; self.canonicalURL = canonicalURL
        self.support = support; self.storefront = storefront
    }

    public var isReadable: Bool {
        if case .fileOnly = support { return false }
        return true
    }

    /// Cosa fare quando il link non si può leggere.
    public var suggestion: String? {
        if case .fileOnly(let suggestion) = support { return suggestion }
        return nil
    }
}

/// Riconosce i link di playlist, album, artisti e brani e li riporta a una forma sola.
public enum LinkParser {
    /// Gli accorciatori che si possono solo seguire: l'indirizzo vero è dall'altra parte del rimando.
    static let shortLinkHosts: Set<String> = ["deezer.page.link", "dzr.page.link", "link.deezer.com", "spotify.link", "spotify.app.link"]

    public static func parse(_ text: String) -> ParsedLink? {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        if trimmed.lowercased().hasPrefix("spotify:") { return spotifyURI(trimmed) }
        guard let components = components(trimmed), let host = host(components) else { return nil }
        // il percorso resta codificato: quello che si legge qui torna dentro un indirizzo
        let path = components.percentEncodedPath.split(separator: "/").map(String.init)
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })

        switch host {
        case "deezer.com": return deezer(path)
        case "open.spotify.com", "play.spotify.com": return spotify(path)
        case "music.apple.com", "geo.music.apple.com", "embed.music.apple.com", "beta.music.apple.com": return apple(path, query)
        case "youtube.com", "music.youtube.com", "youtu.be": return youtube(host, path, query)
        case "tidal.com", "listen.tidal.com": return tidal(path)
        case "soundcloud.com": return soundcloud(path)
        default: return host.hasPrefix("music.amazon.") ? amazon(host, path) : nil
        }
    }

    /// Se è un link accorciato che va seguito, il suo indirizzo.
    public static func shortLink(_ text: String) -> URL? {
        guard let components = components(text.trimmed), let host = host(components), shortLinkHosts.contains(host) else { return nil }
        return components.url
    }

    /// Come `parse`, ma segue anche i link accorciati. Lancia se alla fine non c'è un link che si riconosce.
    public static func resolve(_ text: String, http: any HTTPClient, identity: ClientIdentity) async throws -> ParsedLink {
        if let link = parse(text) { return link }
        guard var url = shortLink(text) else { throw ImportError.unrecognizedLink(text.trimmed) }
        // il client di rete di solito segue da sé; se no, si legge l'intestazione Location, per pochi salti
        for _ in 0..<5 {
            let (_, response) = try await http.get(url, identity: identity, accept: "text/html,*/*")
            if let final = response.url, let link = parse(final.absoluteString) { return link }
            guard (300..<400).contains(response.statusCode), let location = response.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: location, relativeTo: url)?.absoluteURL, next.scheme == "https" else { break }
            if let link = parse(next.absoluteString) { return link }
            url = next
        }
        throw ImportError.unrecognizedLink(text.trimmed)
    }

    // MARK: Pezzi

    private static func components(_ text: String) -> URLComponents? {
        guard !text.isEmpty else { return nil }
        let withScheme = text.contains("://") ? text : "https://" + text
        guard let components = URLComponents(string: withScheme), let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return components
    }

    private static func host(_ components: URLComponents) -> String? {
        guard var host = components.host?.lowercased() else { return nil }
        for prefix in ["www.", "m."] where host.hasPrefix(prefix) { host = String(host.dropFirst(prefix.count)) }
        return host
    }

    private static func isDigits(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }

    private static let fileRoute = "Export the playlist to a file (CSV, M3U or a text list) and import that file instead."

    private static func fileOnly(_ service: MusicService) -> LinkSupport {
        switch service {
        case .youtube:
            .fileOnly(suggestion: "YouTube Music has no way to read a playlist from a link without signing in. Export your data with Google Takeout and import those files instead.")
        default:
            .fileOnly(suggestion: "\(service.displayName) has no way to read this from a link without signing in. \(fileRoute)")
        }
    }

    // MARK: Servizi

    private static func deezer(_ path: [String]) -> ParsedLink? {
        let kinds: [String: LinkKind] = ["playlist": .playlist, "album": .album, "artist": .artist, "track": .track, "profile": .user]
        // davanti può esserci la lingua: /fr/playlist/…
        guard let index = path.firstIndex(where: { kinds[$0.lowercased()] != nil }), index <= 1, index + 1 < path.count,
              let kind = kinds[path[index].lowercased()], isDigits(path[index + 1]) else { return nil }
        let id = path[index + 1]
        guard let url = URL(string: "https://www.deezer.com/\(path[index].lowercased())/\(id)") else { return nil }
        return ParsedLink(service: .deezer, kind: kind, id: id, canonicalURL: url, support: .publicAPI)
    }

    private static let spotifyKinds: [String: LinkKind] = ["playlist": .playlist, "album": .album, "artist": .artist, "track": .track]

    private static func spotifyLink(_ kindName: String, _ id: String) -> ParsedLink? {
        guard let kind = spotifyKinds[kindName], id.count == 22, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let url = URL(string: "https://open.spotify.com/\(kindName)/\(id)") else { return nil }
        // la pagina pubblica mostra playlist e album; artisti e brani da soli no
        let support: LinkSupport = kind == .playlist || kind == .album
            ? .publicPage
            : .fileOnly(suggestion: "Only playlist and album links can be read from Spotify. Paste a playlist link, or import your account data export.")
        return ParsedLink(service: .spotify, kind: kind, id: id, canonicalURL: url, support: support)
    }

    private static func spotify(_ path: [String]) -> ParsedLink? {
        var parts = path
        if let first = parts.first, first.lowercased().hasPrefix("intl-") { parts.removeFirst() }
        if parts.first?.lowercased() == "embed" { parts.removeFirst() }
        // forma vecchia: /user/<nome>/playlist/<id>
        if parts.count >= 4, parts[0].lowercased() == "user" { parts.removeFirst(2) }
        guard parts.count >= 2 else { return nil }
        return spotifyLink(parts[0].lowercased(), parts[1])
    }

    private static func spotifyURI(_ text: String) -> ParsedLink? {
        var parts = text.split(separator: ":").map(String.init)
        guard parts.first?.lowercased() == "spotify" else { return nil }
        parts.removeFirst()
        if parts.count >= 4, parts[0].lowercased() == "user" { parts.removeFirst(2) }
        guard parts.count == 2 else { return nil }
        return spotifyLink(parts[0].lowercased(), parts[1])
    }

    private static func apple(_ path: [String], _ query: [String: String]) -> ParsedLink? {
        var parts = path
        var storefront = "us"
        if let first = parts.first, first.count == 2, first.allSatisfy({ $0.isASCII && $0.isLetter }) {
            storefront = first.lowercased()
            parts.removeFirst()
        }
        guard parts.count >= 2, let id = parts.last, isToken(id) else { return nil }
        let slug = parts.count >= 3 && isAppleSlug(parts[1]) ? parts[1] + "/" : ""
        let kindName = parts[0].lowercased()
        let base = "https://music.apple.com/\(storefront)"
        switch kindName {
        case "playlist":
            guard id.hasPrefix("pl."), let url = URL(string: "\(base)/playlist/\(slug)\(id)") else { return nil }
            return ParsedLink(service: .appleMusic, kind: .playlist, id: id, canonicalURL: url, support: .publicPage, storefront: storefront)
        case "album":
            guard isDigits(id) else { return nil }
            // «?i=» indica un brano dentro l'album
            if let track = query["i"], isDigits(track), let url = URL(string: "\(base)/song/\(track)") {
                return ParsedLink(service: .appleMusic, kind: .track, id: track, canonicalURL: url, support: appleFileOnly, storefront: storefront)
            }
            guard let url = URL(string: "\(base)/album/\(slug)\(id)") else { return nil }
            return ParsedLink(service: .appleMusic, kind: .album, id: id, canonicalURL: url, support: .publicPage, storefront: storefront)
        case "artist", "song":
            guard isDigits(id), let url = URL(string: "\(base)/\(kindName)/\(slug)\(id)") else { return nil }
            return ParsedLink(service: .appleMusic, kind: kindName == "artist" ? .artist : .track, id: id, canonicalURL: url,
                              support: appleFileOnly, storefront: storefront)
        default:
            return nil
        }
    }

    private static let appleFileOnly = LinkSupport.fileOnly(
        suggestion: "Only playlist and album links can be read from Apple Music. Paste a playlist link, or export your library to a file and import that.")

    /// La parte leggibile dell'indirizzo, che Apple accetta anche codificata.
    private static func isAppleSlug(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 200 && !text.contains("?") && !text.contains("#")
    }

    private static func youtube(_ host: String, _ path: [String], _ query: [String: String]) -> ParsedLink? {
        let music = host == "music.youtube.com"
        let base = music ? "https://music.youtube.com" : "https://www.youtube.com"
        func link(_ kind: LinkKind, _ id: String, _ address: String) -> ParsedLink? {
            guard isToken(id), let url = URL(string: address) else { return nil }
            return ParsedLink(service: .youtube, kind: kind, id: id, canonicalURL: url, support: fileOnly(.youtube))
        }
        if let list = query["list"], !list.isEmpty { return link(.playlist, list, "\(base)/playlist?list=\(list)") }
        if host == "youtu.be", let id = path.first { return link(.track, id, "\(base)/watch?v=\(id)") }
        if let video = query["v"], !video.isEmpty { return link(.track, video, "\(base)/watch?v=\(video)") }
        guard let first = path.first else { return nil }
        if first == "channel", path.count >= 2 { return link(.artist, path[1], "\(base)/channel/\(path[1])") }
        if first == "browse", path.count >= 2 { return link(.album, path[1], "\(base)/browse/\(path[1])") }
        if first.hasPrefix("@"), first.count > 1 {
            let handle = String(first.dropFirst())
            return link(.artist, handle, "\(base)/@\(handle)")
        }
        return nil
    }

    private static func tidal(_ path: [String]) -> ParsedLink? {
        var parts = path
        if parts.first?.lowercased() == "browse" { parts.removeFirst() }
        let kinds: [String: LinkKind] = ["playlist": .playlist, "album": .album, "artist": .artist, "track": .track]
        guard parts.count >= 2, let kind = kinds[parts[0].lowercased()], isToken(parts[1]),
              let url = URL(string: "https://tidal.com/browse/\(parts[0].lowercased())/\(parts[1])") else { return nil }
        return ParsedLink(service: .tidal, kind: kind, id: parts[1], canonicalURL: url, support: fileOnly(.tidal))
    }

    private static func soundcloud(_ path: [String]) -> ParsedLink? {
        let reserved: Set<String> = ["discover", "search", "you", "stream", "upload", "charts", "pages", "settings", "people", "tags", "feed"]
        guard let user = path.first, isToken(user), !reserved.contains(user.lowercased()) else { return nil }
        let kind: LinkKind
        let id: String
        if path.count == 1 {
            kind = .artist; id = user
        } else if path[1].lowercased() == "sets", path.count >= 3, isToken(path[2]) {
            kind = .playlist; id = "\(user)/sets/\(path[2])"
        } else if path.count == 2, isToken(path[1]), !["tracks", "albums", "sets", "reposts", "likes", "popular-tracks"].contains(path[1].lowercased()) {
            kind = .track; id = "\(user)/\(path[1])"
        } else {
            return nil
        }
        guard let url = URL(string: "https://soundcloud.com/\(id)") else { return nil }
        return ParsedLink(service: .soundcloud, kind: kind, id: id, canonicalURL: url, support: fileOnly(.soundcloud))
    }

    private static func amazon(_ host: String, _ path: [String]) -> ParsedLink? {
        let kinds: [String: LinkKind] = ["playlists": .playlist, "user-playlists": .playlist, "albums": .album, "artists": .artist, "tracks": .track]
        guard path.count >= 2, let kind = kinds[path[0].lowercased()], isToken(path[1]),
              let url = URL(string: "https://\(host)/\(path[0].lowercased())/\(path[1])") else { return nil }
        return ParsedLink(service: .amazon, kind: kind, id: path[1], canonicalURL: url, support: fileOnly(.amazon))
    }
}
