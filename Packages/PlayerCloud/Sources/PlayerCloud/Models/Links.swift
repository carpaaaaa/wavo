import Foundation

// I link del profilo: come si leggono dall'indirizzo (piattaforma e nome, senza scaricare niente) e l'anteprima ricca
// di YouTube, Spotify e SoundCloud, che la dà il server (`GET /v1/users/:handle/link-preview`).

/// La piattaforma di un link, riconosciuta dall'indirizzo e non dal `kind` salvato: quello è solo un suggerimento, e un
/// `kind: instagram` su un indirizzo di un altro sito non deve avere l'icona di Instagram.
public enum LinkPlatform: String, CaseIterable, Sendable {
    case instagram, tiktok, youtube, x, twitch, discord, github, soundcloud, spotify, website

    /// Il tipo da mandare al server per questa piattaforma.
    public var linkKind: LinkKind { LinkKind(rawValue: rawValue) }

    /// Il nome come si legge.
    public var displayName: String {
        switch self {
        case .instagram: "Instagram"
        case .tiktok: "TikTok"
        case .youtube: "YouTube"
        case .x: "X"
        case .twitch: "Twitch"
        case .discord: "Discord"
        case .github: "GitHub"
        case .soundcloud: "SoundCloud"
        case .spotify: "Spotify"
        case .website: "Website"
        }
    }
}

/// Chi fornisce l'anteprima.
public struct LinkProvider: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let youtube = LinkProvider(rawValue: "youtube")
    public static let spotify = LinkProvider(rawValue: "spotify")
    public static let soundcloud = LinkProvider(rawValue: "soundcloud")
}

/// L'anteprima di un link: titolo, autore e miniatura, come li ha dati il sito. La miniatura sta su un host del sito
/// stesso (il server lo controlla), non sul server dell'app.
public struct LinkPreview: Codable, Hashable, Sendable {
    public var provider: LinkProvider
    /// Che cosa è: `video`, `playlist`, `track`, `album`, `artist`, `episode`, `show`, `set`, `user`.
    public var type: String
    /// L'indirizzo canonico.
    public var url: String
    public var title: String
    public var author: String?
    public var thumbnail: URL?

    public init(provider: LinkProvider, type: String, url: String, title: String, author: String? = nil, thumbnail: URL? = nil) {
        self.provider = provider; self.type = type; self.url = url; self.title = title; self.author = author; self.thumbnail = thumbnail
    }

    enum CodingKeys: String, CodingKey { case provider, type, url, title, author, thumbnail }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(LinkProvider.self, forKey: .provider)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        title = try c.decode(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        // Un indirizzo che non si legge non fa cadere l'anteprima: resta senza miniatura.
        thumbnail = (try? c.decodeIfPresent(URL.self, forKey: .thumbnail)) ?? nil
    }
}

struct LinkPreviewAnswer: Decodable, Sendable {
    var preview: LinkPreview?
}

extension APIClient {
    /// `GET /v1/users/:handle/link-preview?url=`: l'anteprima di un link che sta nel profilo di quella persona, o `nil`
    /// se non ne ha una (un sito non previsto, un video privato, un sito che non risponde). `.notFound` se il link non
    /// è nel profilo o la persona non si può vedere; `.rateLimited` se si chiede troppo. Si chiede quando si punta il
    /// link, non all'apertura del profilo, e la risposta si tiene per la sessione.
    public func linkPreview(handle: String, url: String) async throws -> LinkPreview? {
        try await json("GET", ["users", HandleRules.normalize(handle), "link-preview"], query: [URLQueryItem(name: "url", value: url)],
                       as: LinkPreviewAnswer.self).preview
    }
}

/// Come si mostra un link sul profilo: la piattaforma, il testo breve (il nome utente o cosa è) e dove porta.
public struct LinkDisplay: Hashable, Sendable {
    public var platform: LinkPlatform
    /// Quello che si scrive sul segno: `@carpa`, `user/repo`, `YouTube video`, `example.com`.
    public var text: String
    /// Il nome utente, quando l'indirizzo ne ha uno (`@carpa`, `user/repo`).
    public var handle: String?
    /// L'host senza `www.`: dice sempre dove porta davvero.
    public var host: String
    /// Vero se il server può dare un'anteprima ricca (YouTube, Spotify o SoundCloud fatti come li riconosce).
    public var canPreview: Bool
}

/// Legge un indirizzo di link per mostrarlo. Non scarica niente.
public enum LinkInfo {
    public static func platform(of url: URL) -> LinkPlatform {
        let host = hostOf(url)
        if isHost(host, "instagram.com") { return .instagram }
        if isHost(host, "tiktok.com") { return .tiktok }
        if isHost(host, "youtube.com") || host == "youtu.be" { return .youtube }
        if isHost(host, "x.com") || isHost(host, "twitter.com") { return .x }
        if isHost(host, "twitch.tv") { return .twitch }
        if host == "discord.gg" || isHost(host, "discord.com") { return .discord }
        if isHost(host, "github.com") { return .github }
        if isHost(host, "soundcloud.com") { return .soundcloud }
        if host == "open.spotify.com" || isHost(host, "spotify.com") { return .spotify }
        return .website
    }

    public static func canPreview(_ url: URL) -> Bool { describe(url).canPreview }

    public static func describe(_ url: URL) -> LinkDisplay {
        let platform = platform(of: url)
        let host = hostOf(url)
        let parts = pathParts(url)
        var text = platform.displayName
        var handle: String?
        var preview = false

        func user(_ reserved: Set<String>, at index: Int = 0) -> String? {
            guard parts.indices.contains(index), !reserved.contains(parts[index].lowercased()), isName(parts[index]) else { return nil }
            return "@" + parts[index]
        }

        switch platform {
        case .instagram:
            handle = user(["p", "reel", "reels", "stories", "explore", "accounts", "tv", "direct", "about", "legal"])
        case .tiktok:
            if let first = parts.first, first.hasPrefix("@"), isName(String(first.dropFirst())) { handle = first }
        case .x:
            handle = user(["i", "home", "intent", "share", "search", "hashtag", "explore", "settings", "messages", "notifications", "compose", "login", "tos", "privacy"])
        case .twitch:
            handle = user(["directory", "videos", "downloads", "jobs", "p", "settings", "subscriptions", "turbo", "store", "search", "friends"])
        case .github:
            let reserved: Set<String> = ["orgs", "topics", "settings", "marketplace", "features", "about", "pricing", "explore", "sponsors", "login", "join", "notifications", "collections", "trending"]
            if let first = parts.first, !reserved.contains(first.lowercased()), isName(first) {
                handle = parts.count >= 2 && isName(parts[1]) ? "\(first)/\(parts[1])" : "@" + first
            }
        case .discord:
            if host == "discord.gg" || parts.first == "invite" { text = "Discord server" } else if parts.first == "users" { text = "Discord profile" }
        case .youtube:
            let first = parts.first ?? ""
            if first.hasPrefix("@"), isName(String(first.dropFirst())) {
                handle = first
            } else if host == "youtu.be" || first == "watch" {
                text = "YouTube video"
                preview = host == "youtu.be" ? parts.first.map(isYouTubeID) ?? false : isYouTubeID(query(url, "v"))
            } else if ["shorts", "live", "embed", "v"].contains(first) {
                text = first == "live" ? "YouTube live" : first == "shorts" ? "YouTube short" : "YouTube video"
                preview = parts.count > 1 && isYouTubeID(parts[1])
            } else if first == "playlist" {
                text = "YouTube playlist"
                preview = isYouTubeList(query(url, "list"))
            } else if ["c", "user"].contains(first), parts.count > 1, isName(parts[1]) {
                handle = "@" + parts[1]
            } else if first == "channel" {
                text = "YouTube channel"
            }
        case .spotify:
            var rest = parts
            if let first = rest.first, first.lowercased().hasPrefix("intl-") { rest.removeFirst() }
            if rest.count >= 2 {
                let names = ["track": "track", "album": "album", "playlist": "playlist", "artist": "artist", "episode": "episode", "show": "podcast", "user": "profile"]
                if let name = names[rest[0]] { text = "Spotify " + name }
                preview = host == "open.spotify.com" && names[rest[0]] != nil && rest[0] != "user" && isSpotifyID(rest[1])
            }
        case .soundcloud:
            let valid = !parts.isEmpty && parts.count <= 3 && parts.allSatisfy(isName)
            if valid, !(parts.count == 3 && parts[1] != "sets"), !(parts.count == 2 && parts[1] == "sets") {
                if parts.count == 1 { handle = "@" + parts[0] } else { text = prettySlug(parts[parts.count - 1]) }
                preview = true
            }
        case .website:
            text = host
        }
        if let handle { text = handle }
        return LinkDisplay(platform: platform, text: text, handle: handle, host: host, canPreview: preview && hostOfPreview(platform, host))
    }

    // MARK: Pezzi

    private static func hostOf(_ url: URL) -> String {
        var host = (url.host() ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private static func hostOfPreview(_ platform: LinkPlatform, _ host: String) -> Bool {
        switch platform {
        case .youtube: ["youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"].contains(host)
        case .spotify: host == "open.spotify.com"
        case .soundcloud: ["soundcloud.com", "m.soundcloud.com"].contains(host)
        default: false
        }
    }

    private static func isHost(_ host: String, _ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }

    private static func pathParts(_ url: URL) -> [String] {
        url.path(percentEncoded: false).split(separator: "/").map(String.init)
    }

    private static func query(_ url: URL, _ name: String) -> String {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value ?? ""
    }

    /// Un nome utente: lettere, cifre, punto, trattino e trattino basso, al massimo 40.
    private static func isName(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 40 && text.unicodeScalars.allSatisfy { ($0.properties.isAlphabetic || ("0"..."9").contains($0) || $0 == "." || $0 == "_" || $0 == "-") }
    }

    private static func isYouTubeID(_ text: String) -> Bool {
        text.count == 11 && text.unicodeScalars.allSatisfy { ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) || $0 == "_" || $0 == "-" }
    }

    private static func isYouTubeList(_ text: String) -> Bool {
        (10...64).contains(text.count) && text.unicodeScalars.allSatisfy { ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) || $0 == "_" || $0 == "-" }
    }

    private static func isSpotifyID(_ text: String) -> Bool {
        text.count == 22 && text.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0)) }
    }

    /// `nope-nope-1` diventa `Nope nope 1`.
    private static func prettySlug(_ slug: String) -> String {
        let words = slug.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        guard let first = words.first else { return slug }
        return first.uppercased() + words.dropFirst()
    }
}
