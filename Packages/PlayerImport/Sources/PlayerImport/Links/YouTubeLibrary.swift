import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// L'accesso a Google per leggere la libreria di YouTube (e quindi di YouTube Music), con l'app che la persona ha
/// registrato lei: client OAuth di tipo «Desktop app», PKCE, ritorno su 127.0.0.1. Solo lettura (`youtube.readonly`).
/// Per i client desktop Google chiede anche il «client secret», che in un'app sul computer non è un segreto vero.
public struct GoogleAuth: Sendable, Hashable {
    public static let readScope = "https://www.googleapis.com/auth/youtube.readonly"
    static let authorizeEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenEndpoint = "https://oauth2.googleapis.com/token"

    public var clientID: String
    public var clientSecret: String
    public var redirectURI: String

    public init(clientID: String, clientSecret: String, redirectURI: String) {
        self.clientID = clientID; self.clientSecret = clientSecret; self.redirectURI = redirectURI
    }

    /// Un client ID di Google finisce sempre così.
    public static func looksLikeClientID(_ text: String) -> Bool {
        let value = text.trimmed
        return value.hasSuffix(".apps.googleusercontent.com") && value.count > 40 && !value.contains(" ")
    }

    public func makeRequest(verifier: String = PKCE.makeVerifier(), state: String = PKCE.makeState()) -> SpotifyAuth.Request? {
        let query = SpotifyAuth.formEncode([
            ("client_id", clientID), ("redirect_uri", redirectURI), ("response_type", "code"),
            ("scope", Self.readScope), ("code_challenge", PKCE.challenge(for: verifier)), ("code_challenge_method", "S256"),
            ("state", state), ("prompt", "select_account"),
        ])
        guard let url = URL(string: Self.authorizeEndpoint + "?" + query) else { return nil }
        return SpotifyAuth.Request(url: url, verifier: verifier, state: state)
    }

    /// Il codice nel ritorno: stessa forma di Spotify (`code`, `state`, `error`).
    public func code(fromCallback url: URL, expectedState: String) throws -> String {
        try SpotifyAuth(clientID: clientID, redirectURI: redirectURI).code(fromCallback: url, expectedState: expectedState)
    }

    public func exchange(code: String, verifier: String, http: any HTTPClient, identity: ClientIdentity, now: Date = Date()) async throws -> SpotifyToken {
        guard let url = URL(string: Self.tokenEndpoint) else { throw ImportError.oauth("bad endpoint") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(identity.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(SpotifyAuth.formEncode([
            ("code", code), ("client_id", clientID), ("client_secret", clientSecret), ("redirect_uri", redirectURI),
            ("grant_type", "authorization_code"), ("code_verifier", verifier),
        ]).utf8)
        let (data, response) = try await http.send(request)
        let object = JSON.dict(JSON.parse(data)) ?? [:]
        guard (200..<300).contains(response.statusCode) else {
            let reason = [JSON.text(object["error"]), JSON.text(object["error_description"])].compactMap { $0 }.joined(separator: ": ")
            throw ImportError.oauth(reason.isEmpty ? "HTTP \(response.statusCode)" : reason)
        }
        guard let access = JSON.text(object["access_token"]) else { throw ImportError.oauth("the answer carries no access token") }
        let lifetime = TimeInterval(min(max(JSON.int(object["expires_in"]) ?? 3600, 0), 86_400))
        return SpotifyToken(accessToken: access, refreshToken: JSON.text(object["refresh_token"]), expiresAt: now.addingTimeInterval(lifetime),
                            scope: JSON.text(object["scope"]))
    }
}

/// La libreria di YouTube della persona dalle YouTube Data API v3 ufficiali: le sue playlist (anche quelle fatte in
/// YouTube Music, che sono playlist di YouTube) e i video che le piacciono (i «mi piace» di YouTube Music ci finiscono
/// dentro, insieme a quelli dei video normali). Si legge soltanto. Ogni pagina di cinquanta voci costa un'unità della
/// quota del progetto (diecimila al giorno, di serie).
public actor YouTubeLibrary {
    public struct PlaylistSummary: Sendable, Hashable {
        public var id: String
        public var title: String
        public var description: String?
        public var itemCount: Int?
        public var artworkURL: URL?

        public init(id: String, title: String, description: String? = nil, itemCount: Int? = nil, artworkURL: URL? = nil) {
            self.id = id; self.title = title; self.description = description; self.itemCount = itemCount; self.artworkURL = artworkURL
        }
    }

    public struct Overview: Sendable, Hashable {
        /// La playlist dei «mi piace» (di solito `LL`) e quante voci ha.
        public var likesID: String?
        public var likedCount: Int
        public var playlists: [PlaylistSummary]
        /// Il nome della riga dei «mi piace»: «Liked videos» con le API, «Liked music» dalla pagina del sito.
        public var likesTitle: String

        public init(likesID: String?, likedCount: Int, playlists: [PlaylistSummary], likesTitle: String = "Liked videos") {
            self.likesID = likesID; self.likedCount = likedCount; self.playlists = playlists; self.likesTitle = likesTitle
        }
    }

    static let host = "www.googleapis.com"
    static let base = "https://www.googleapis.com/youtube/v3"
    static let maxPages = 400

    private let http: any HTTPClient
    private let identity: ClientIdentity
    private let tokens: any SpotifyTokenSource
    private let pacer: RequestPacer

    public init(http: any HTTPClient, identity: ClientIdentity, tokens: any SpotifyTokenSource, clock: ImportClock = .system) {
        self.http = http; self.identity = identity; self.tokens = tokens
        pacer = RequestPacer(perSecond: 5, clock: clock)
    }

    // MARK: Letture

    /// Le playlist e il conto dei «mi piace», senza leggere le voci.
    public func overview() async throws -> Overview {
        let channel = JSON.dicts(try await get(url("/channels", [("part", "contentDetails"), ("mine", "true")]))["items"]).first
        let likesID = JSON.text(JSON.dict(JSON.dict(channel?["contentDetails"])?["relatedPlaylists"])?["likes"])
        var likedCount = 0
        if let likesID, !likesID.isEmpty {
            // la playlist dei «mi piace» può non rispondere (account senza canale, o tenuta privata dal servizio)
            do {
                let page = try await get(url("/playlistItems", [("part", "id"), ("playlistId", likesID), ("maxResults", "1")]))
                likedCount = JSON.int(JSON.dict(page["pageInfo"])?["totalResults"]) ?? 0
            } catch ImportError.notFound {
                likedCount = 0
            }
        }
        let entries = try await paged(url("/playlists", [("part", "snippet,contentDetails"), ("mine", "true"), ("maxResults", "50")]))
        let playlists = entries.compactMap { entry -> PlaylistSummary? in
            guard let id = JSON.text(entry["id"]), let snippet = JSON.dict(entry["snippet"]), let title = JSON.text(snippet["title"]) else { return nil }
            return PlaylistSummary(id: id, title: title, description: JSON.text(snippet["description"])?.trimmed.nilIfEmpty,
                                   itemCount: JSON.int(JSON.dict(entry["contentDetails"])?["itemCount"]),
                                   artworkURL: Self.artwork(snippet["thumbnails"]))
        }
        return Overview(likesID: likesID, likedCount: likedCount, playlists: playlists)
    }

    public func playlist(_ summary: PlaylistSummary) async throws -> ImportBundle {
        try await collection(id: summary.id, name: summary.title, kind: .playlist, description: summary.description,
                             declared: summary.itemCount, artwork: summary.artworkURL)
    }

    public func likes(_ overview: Overview) async throws -> ImportBundle {
        guard let id = overview.likesID else { return ImportBundle() }
        return try await collection(id: id, name: overview.likesTitle, kind: .liked, description: nil, declared: overview.likedCount, artwork: nil)
    }

    private func collection(id: String, name: String, kind: CollectionKind, description: String?, declared: Int?, artwork: URL?) async throws -> ImportBundle {
        let entries = try await paged(url("/playlistItems", [("part", "snippet"), ("playlistId", id), ("maxResults", "50")]))
        var items: [ImportedTrack] = []
        var hidden = 0
        for entry in entries {
            guard let track = Self.track(entry) else { hidden += 1; continue }
            items.append(track)
        }
        var bundle = ImportBundle()
        bundle.collections.append(ImportedCollection(name: name, kind: kind, description: description, items: items, origin: ImportOrigin.youtubeAPI,
                                                     declaredCount: declared, sourceURL: URL(string: "https://music.youtube.com/playlist?list=\(id)"),
                                                     artworkURL: artwork))
        if hidden > 0 {
            bundle.warnings.append(hidden == 1 ? "\(name): 1 video is private or was removed, so it was left out."
                                               : "\(name): \(hidden) videos are private or were removed, so they were left out.")
        }
        return bundle
    }

    // MARK: Rete

    private func url(_ path: String, _ query: [(String, String)]) -> URL {
        var components = URLComponents(string: Self.base + path)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }

    private func get(_ url: URL) async throws -> [String: Any] {
        guard url.scheme == "https", url.host == Self.host else { throw ImportError.shapeChanged("a page link points outside the service") }
        var force = false, refreshed = false
        while true {
            try await pacer.wait()
            let token = try await tokens.accessToken(forceRefresh: force)
            force = false
            let (data, response) = try await http.get(url, identity: identity, headers: ["Authorization": "Bearer \(token)"])
            let object = JSON.dict(JSON.parse(data))
            switch response.statusCode {
            case 200..<300:
                guard let object else { throw ImportError.shapeChanged("the answer is not a JSON object") }
                return object
            case 401:
                guard !refreshed else { throw ImportError.unauthorized }
                refreshed = true; force = true
            case 403:
                let failure = JSON.dict(object?["error"])
                let reason = JSON.text(JSON.dicts(failure?["errors"]).first?["reason"]) ?? ""
                if reason.contains("quota") || reason == "rateLimitExceeded" { throw ImportError.rateLimited(retryAfter: nil) }
                if reason == "accessNotConfigured" || reason == "SERVICE_DISABLED" {
                    throw ImportError.forbidden("Turn on YouTube Data API v3 in the Google Cloud project of your app.")
                }
                throw ImportError.forbidden(JSON.text(failure?["message"]) ?? "The account or the app is not allowed to read this.")
            case 404:
                throw ImportError.notFound
            case 429:
                throw ImportError.rateLimited(retryAfter: nil)
            default:
                throw ImportError.http(status: response.statusCode, url: url.absoluteString)
            }
        }
    }

    /// Tutte le pagine, seguendo `nextPageToken`.
    private func paged(_ first: URL) async throws -> [[String: Any]] {
        var all: [[String: Any]] = []
        var token: String?
        var seen: Set<String> = []
        for _ in 0..<Self.maxPages {
            var components = URLComponents(url: first, resolvingAgainstBaseURL: false)!
            if let token { components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "pageToken", value: token)] }
            let page = try await get(components.url!)
            all += JSON.dicts(page["items"])
            guard let next = JSON.text(page["nextPageToken"]), seen.insert(next).inserted else { break }
            token = next
        }
        return all
    }

    // MARK: Forme

    /// Una voce di playlist. Il canale di chi ha caricato il video (`videoOwnerChannelTitle`) è l'artista: i brani di
    /// YouTube Music stanno su canali «Artista - Topic». I video privati o tolti non hanno canale e restano fuori.
    static func track(_ entry: [String: Any]) -> ImportedTrack? {
        guard let snippet = JSON.dict(entry["snippet"]),
              let id = JSON.text(JSON.dict(snippet["resourceId"])?["videoId"]),
              let owner = JSON.text(snippet["videoOwnerChannelTitle"]),
              var track = YouTubeTitles.track(title: JSON.text(snippet["title"]), channel: owner) else { return nil }
        track.sourceService = ImportService.youtube
        track.sourceID = id
        track.sourceURL = URL(string: "https://music.youtube.com/watch?v=\(id)")
        track.addedAt = JSON.text(snippet["publishedAt"]).flatMap(ImportDates.parse)
        return track
    }

    /// La miniatura più grande che c'è.
    static func artwork(_ thumbnails: Any?) -> URL? {
        let all = JSON.dict(thumbnails) ?? [:]
        for size in ["maxres", "standard", "high", "medium", "default"] {
            if let url = ImportArtwork.checked(text: JSON.text(JSON.dict(all[size])?["url"])) { return url }
        }
        return nil
    }
}

/// Un permesso che non si rinnova: quello di Google senza accesso offline dura un'ora, e basta per un'importazione.
public struct FixedToken: SpotifyTokenSource {
    private let token: SpotifyToken
    public init(_ token: SpotifyToken) { self.token = token }
    public func accessToken(forceRefresh: Bool) async throws -> String {
        guard !forceRefresh, !token.isExpired() else { throw ImportError.unauthorized }
        return token.accessToken
    }
}
