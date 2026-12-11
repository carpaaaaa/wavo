import Foundation
import PlayerModels

// MARK: - Valori scelti da un elenco

public struct NameEffect: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let none = NameEffect(rawValue: "none")
    public static let glow = NameEffect(rawValue: "glow")
    public static let gradient = NameEffect(rawValue: "gradient")
    public static let shimmer = NameEffect(rawValue: "shimmer")
    public static let typewriter = NameEffect(rawValue: "typewriter")
    public static let tint = NameEffect(rawValue: "tint")
    public static let wave = NameEffect(rawValue: "wave")
    public static let offset = NameEffect(rawValue: "offset")
}

public struct RingStyle: OpenValue {
    public var rawValue: String
    /// `dither`, il nome di prima di `neon` (cambiato il 30 novembre 2026), vale `neon`: lo mandano ancora un server di
    /// prima e le risposte salvate prima del cambio.
    public init(rawValue: String) { self.rawValue = PlateStyle.currentName(rawValue) }
    public static let none = RingStyle(rawValue: "none")
    public static let solid = RingStyle(rawValue: "solid")
    public static let glow = RingStyle(rawValue: "glow")
    public static let double = RingStyle(rawValue: "double")
    /// I tre temi dei membri, uguali a quelli del bordo della scheda (`PlateStyle`).
    public static let gold = RingStyle(rawValue: "gold")
    public static let shadow = RingStyle(rawValue: "shadow")
    public static let neon = RingStyle(rawValue: "neon")

    /// Vero per gli stili riservati ai membri (il server risponde 403 `members_only` a chi non ha il diritto).
    public var isMembersOnly: Bool { PlateStyle.memberStyles.contains(rawValue) }
}

/// Il tema del bordo della scheda del profilo: solo per i membri.
public struct PlateStyle: OpenValue {
    public var rawValue: String
    /// `dither`, il nome di prima di `neon`, vale `neon` (vedi `currentName`).
    public init(rawValue: String) { self.rawValue = Self.currentName(rawValue) }
    public static let gold = PlateStyle(rawValue: "gold")
    public static let shadow = PlateStyle(rawValue: "shadow")
    public static let neon = PlateStyle(rawValue: "neon")

    /// Gli stili dei membri, uguali per il bordo e per l'anello.
    public static let memberStyles: Set<String> = ["gold", "shadow", "neon"]

    /// Il nome di adesso di uno stile: `dither` è diventato `neon` il 30 novembre 2026 (il neon rosso al posto del
    /// retino). Il server nuovo non manda più `dither`, ma uno di prima sì, e lo accetta ancora in scrittura.
    public static func currentName(_ raw: String) -> String { raw == "dither" ? "neon" : raw }
    /// Falso per uno stile arrivato da un server più nuovo di questo client.
    public var isKnown: Bool { Self.memberStyles.contains(rawValue) }
}

public struct ShowcaseKind: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let track = ShowcaseKind(rawValue: "track")
    public static let album = ShowcaseKind(rawValue: "album")
    public static let artist = ShowcaseKind(rawValue: "artist")
    public static let playlist = ShowcaseKind(rawValue: "playlist")
}

public struct LinkKind: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let website = LinkKind(rawValue: "website")
    public static let instagram = LinkKind(rawValue: "instagram")
    public static let tiktok = LinkKind(rawValue: "tiktok")
    public static let youtube = LinkKind(rawValue: "youtube")
    public static let x = LinkKind(rawValue: "x")
    public static let twitch = LinkKind(rawValue: "twitch")
    public static let discord = LinkKind(rawValue: "discord")
    public static let github = LinkKind(rawValue: "github")
    public static let soundcloud = LinkKind(rawValue: "soundcloud")
    public static let spotify = LinkKind(rawValue: "spotify")
    public static let other = LinkKind(rawValue: "other")
}

/// La lingua delle email: `en` o `it`.
public struct AccountLanguage: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let english = AccountLanguage(rawValue: "en")
    public static let italian = AccountLanguage(rawValue: "it")
}

public struct ShareListening: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let friends = ShareListening(rawValue: "friends")
    public static let off = ShareListening(rawValue: "off")
}

public struct FriendRequestPolicy: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let everyone = FriendRequestPolicy(rawValue: "everyone")
    public static let friendsOfFriends = FriendRequestPolicy(rawValue: "friends_of_friends")
    public static let nobody = FriendRequestPolicy(rawValue: "nobody")
}

/// Il rapporto fra chi guarda un profilo e chi lo ha.
public struct Relation: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let me = Relation(rawValue: "self")
    public static let friend = Relation(rawValue: "friend")
    public static let requestSent = Relation(rawValue: "request_sent")
    public static let requestReceived = Relation(rawValue: "request_received")
    public static let none = Relation(rawValue: "none")
}

// MARK: - I pezzi del profilo

/// La sfumatura della scheda: da 1 a 3 colori `#RRGGBB`, un angolo in gradi interi da 0 a 360, facoltativo il carattere
/// del nome (`jakarta`, `grotesk`, `serif`, `wide`) e, facoltativo, `mix`: quanta parte della scheda (da 0 a 100) copre
/// il primo colore. Senza `mix` vale 50, e un server di prima non lo conosce: per questo a 50 non si manda.
public struct ProfileTheme: Codable, Hashable, Sendable {
    public static let defaultMix = 50

    public var colors: [String]
    public var angle: Int
    public var font: String?
    public var mix: Int?

    public init(colors: [String], angle: Int = 135, font: String? = nil, mix: Int? = nil) {
        self.colors = colors; self.angle = angle; self.font = font
        // 50 è il valore di base: non si scrive, così un server che non conosce `mix` accetta lo stesso il tema
        self.mix = mix.map { min(100, max(0, $0)) }.flatMap { $0 == Self.defaultMix ? nil : $0 }
    }

    enum CodingKeys: String, CodingKey { case colors, angle, font, mix }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        colors = try c.decodeIfPresent([String].self, forKey: .colors) ?? []
        angle = try c.decodeIfPresent(Int.self, forKey: .angle) ?? 135
        font = try c.decodeIfPresent(String.self, forKey: .font)
        mix = try c.decodeIfPresent(Int.self, forKey: .mix).map { min(100, max(0, $0)) }
    }

    /// La parte della scheda coperta dal primo colore, da 0 a 100: 50 quando manca.
    public var effectiveMix: Int { mix ?? Self.defaultMix }
}

/// Il bordo della scheda del profilo, uno dei tre temi dei membri. Nullo se non c'è o se chi lo ha non ha più il diritto
/// (il server allora non lo manda).
public struct ProfilePlate: Codable, Hashable, Sendable {
    public var style: PlateStyle

    public init(style: PlateStyle) { self.style = style }
}

/// I bonus dell'account, in due regole (dal 30 novembre 2026):
/// - `member`, la personalizzazione del profilo: la membership di Buy Me a Coffee (qualsiasi livello) o i badge founder e
///   founder_friend («GOAT», tutto sbloccato gratis dall'11 dicembre 2026);
/// - `rooms`, le stanze pubbliche (titolo, riga, «Rooms for you»): qualsiasi sostegno, cioè supporter (una donazione
///   qualsiasi), member, founder, founder_friend o contributor.
public struct Perks: Codable, Hashable, Sendable {
    public var member: Bool
    public var rooms: Bool

    /// Senza `rooms` vale `member`: chi ha i bonus dei membri ha sempre anche le stanze.
    public init(member: Bool, rooms: Bool? = nil) { self.member = member; self.rooms = rooms ?? member }

    enum CodingKeys: String, CodingKey { case member, rooms }

    /// Un server di prima manda solo `member`, e lì le stanze pubbliche erano dei membri: `rooms` mancante vale `member`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        member = try c.decodeIfPresent(Bool.self, forKey: .member) ?? false
        rooms = try c.decodeIfPresent(Bool.self, forKey: .rooms) ?? member
    }

    /// I badge che danno i bonus dei membri; ne basta uno. Per i profili degli altri il client decide da qui.
    public static let badges: Set<BadgeID> = [.member, .founder, .founderFriend]
    /// I badge che aprono le stanze pubbliche; ne basta uno.
    public static let roomBadges: Set<BadgeID> = [.supporter, .member, .founder, .founderFriend, .contributor]

    /// Il diritto letto dai badge, quando il server non dice `perks` (i profili degli altri, un server di prima).
    public static func fromBadges(_ owned: [Badge]) -> Perks {
        Perks(member: owned.contains { badges.contains($0.id) }, rooms: owned.contains { roomBadges.contains($0.id) })
    }
}

/// Come la scheda del profilo sta sopra lo sfondo: opacità da 0,2 a 1, sfocatura da 0 a 40.
public struct ProfileCard: Codable, Hashable, Sendable {
    public var opacity: Double
    public var blur: Double

    public init(opacity: Double = 1, blur: Double = 0) {
        self.opacity = opacity; self.blur = blur
    }
}

/// L'anello attorno alla foto, e la decorazione scelta (si disegna nello stesso colore, con o senza la linea dello
/// stile). Un anello salvato prima delle decorazioni non ne ha.
public struct AvatarRing: Codable, Hashable, Sendable {
    public var color: String
    public var style: RingStyle
    public var decoration: AvatarDecoration?

    public init(color: String, style: RingStyle, decoration: AvatarDecoration? = nil) {
        self.color = color; self.style = style; self.decoration = decoration
    }
}

/// Lo stato scritto dalla persona. Uno scaduto il server non lo mostra più.
public struct ProfileStatus: Codable, Hashable, Sendable {
    public var emoji: String?
    public var text: String
    public var expiresAt: ServerTime?

    public init(emoji: String? = nil, text: String, expiresAt: ServerTime? = nil) {
        self.emoji = emoji; self.text = text; self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case emoji, text
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        expiresAt = try c.decodeIfPresent(ServerTime.self, forKey: .expiresAt)
    }
}

/// Una cosa in vetrina sul profilo: il tipo e un'istantanea libera (al massimo 2 kB), che il server conserva com'è.
public struct ShowcaseEntry: Codable, Hashable, Sendable {
    public var kind: ShowcaseKind
    /// Tutti i campi dell'istantanea tranne `kind`.
    public var fields: [String: JSONValue]

    public init(kind: ShowcaseKind, fields: [String: JSONValue]) {
        self.kind = kind
        self.fields = fields
        self.fields["kind"] = nil
    }

    /// Un brano in vetrina, con la sua istantanea intera.
    public init(track: Track) {
        self.init(kind: .track, fields: ((try? JSONValue(encoding: Snapshot.fitting(track)))?.objectValue) ?? ["key": .string(track.key), "title": .string(track.title)])
    }

    public init(album: AlbumSnapshot) {
        self.init(kind: .album, fields: ((try? JSONValue(encoding: album))?.objectValue) ?? ["key": .string(album.key), "title": .string(album.title)])
    }

    public init(artist: ArtistSnapshot) {
        self.init(kind: .artist, fields: ((try? JSONValue(encoding: artist))?.objectValue) ?? ["key": .string(artist.key), "name": .string(artist.name)])
    }

    /// Una playlist in vetrina: l'id e il nome bastano per aprirla.
    public init(playlistID: String, name: String) {
        self.init(kind: .playlist, fields: ["id": .string(playlistID), "name": .string(name)])
    }

    public var key: String? { fields["key"]?.stringValue }
    public var title: String? { fields["title"]?.stringValue ?? fields["name"]?.stringValue }

    /// Il brano, se questa voce è un brano con un'istantanea leggibile.
    public var track: Track? { kind == .track ? try? JSONValue.object(fields).decoded(as: Track.self) : nil }
    public var album: AlbumSnapshot? { kind == .album ? try? JSONValue.object(fields).decoded(as: AlbumSnapshot.self) : nil }
    public var artist: ArtistSnapshot? { kind == .artist ? try? JSONValue.object(fields).decoded(as: ArtistSnapshot.self) : nil }

    public init(from decoder: Decoder) throws {
        var object = try [String: JSONValue](from: decoder)
        kind = ShowcaseKind(rawValue: object["kind"]?.stringValue ?? "")
        object["kind"] = nil
        fields = object
    }

    public func encode(to encoder: Encoder) throws {
        var object = fields
        object["kind"] = .string(kind.rawValue)
        try object.encode(to: encoder)
    }
}

/// Un link del profilo: solo https, al massimo 200 caratteri.
public struct ProfileLink: Codable, Hashable, Sendable {
    public var kind: LinkKind
    public var url: String
    public var label: String?

    public init(kind: LinkKind, url: String, label: String? = nil) {
        self.kind = kind; self.url = url; self.label = label
    }
}

/// L'account Discord collegato.
public struct DiscordAccount: Codable, Hashable, Sendable {
    public var username: String

    public init(username: String) {
        self.username = username
    }
}

public struct PrivacySettings: Codable, Hashable, Sendable {
    public var shareListening: ShareListening
    /// Fino a quando l'ascolto non si condivide (una sessione privata), o nullo.
    public var privateUntil: ServerTime?
    public var friendRequests: FriendRequestPolicy
    public var discoverable: Bool
    public var showPlaylists: Bool
    public var leaderboard: Bool
    public var showViews: Bool
    public var showDiscord: Bool
    /// Vero se la sintesi dei gusti si vede agli amici (accesa di base per gli account nuovi; manca da un server di prima: falso).
    public var shareTaste: Bool
    /// Chi può cominciare a seguirmi: `everyone` o `nobody`.
    public var followPolicy: FollowPolicy
    /// Falso: i numeri e le liste di chi mi segue e di chi seguo li vedo solo io.
    public var showFollowCounts: Bool
    /// Chi può reagire a quello che ascolto: amici, anche chi mi segue, o nessuno.
    public var songReactions: ReactionPolicy
    /// Chi può seguire la mia sessione (manca da un server di prima: solo amici).
    public var listenAlong: ListenAlongPolicy
    /// A chi si mostrano i gusti, se li condivido (manca da un server di prima: agli amici).
    public var tasteAudience: TasteAudience

    public init(shareListening: ShareListening = .friends, privateUntil: ServerTime? = nil, friendRequests: FriendRequestPolicy = .everyone,
                discoverable: Bool = true, showPlaylists: Bool = true, leaderboard: Bool = true, showViews: Bool = true, showDiscord: Bool = false,
                shareTaste: Bool = false, followPolicy: FollowPolicy = .everyone, showFollowCounts: Bool = true, songReactions: ReactionPolicy = .friends,
                listenAlong: ListenAlongPolicy = .friends, tasteAudience: TasteAudience = .friends) {
        self.shareListening = shareListening; self.privateUntil = privateUntil; self.friendRequests = friendRequests
        self.discoverable = discoverable; self.showPlaylists = showPlaylists; self.leaderboard = leaderboard
        self.showViews = showViews; self.showDiscord = showDiscord; self.shareTaste = shareTaste
        self.followPolicy = followPolicy; self.showFollowCounts = showFollowCounts; self.songReactions = songReactions
        self.listenAlong = listenAlong; self.tasteAudience = tasteAudience
    }

    enum CodingKeys: String, CodingKey {
        case discoverable, leaderboard
        case shareListening = "share_listening"
        case privateUntil = "private_until"
        case friendRequests = "friend_requests"
        case showPlaylists = "show_playlists"
        case showViews = "show_views"
        case showDiscord = "show_discord"
        case shareTaste = "share_taste"
        case followPolicy = "follow_policy"
        case showFollowCounts = "show_follow_counts"
        case songReactions = "song_reactions"
        case listenAlong = "listen_along"
        case tasteAudience = "taste_audience"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Quello che manca vale come le impostazioni di base del server.
        shareListening = try c.decodeIfPresent(ShareListening.self, forKey: .shareListening) ?? .friends
        privateUntil = try c.decodeIfPresent(ServerTime.self, forKey: .privateUntil)
        friendRequests = try c.decodeIfPresent(FriendRequestPolicy.self, forKey: .friendRequests) ?? .everyone
        discoverable = try c.decodeIfPresent(Bool.self, forKey: .discoverable) ?? true
        showPlaylists = try c.decodeIfPresent(Bool.self, forKey: .showPlaylists) ?? true
        leaderboard = try c.decodeIfPresent(Bool.self, forKey: .leaderboard) ?? true
        showViews = try c.decodeIfPresent(Bool.self, forKey: .showViews) ?? true
        showDiscord = try c.decodeIfPresent(Bool.self, forKey: .showDiscord) ?? false
        shareTaste = try c.decodeIfPresent(Bool.self, forKey: .shareTaste) ?? false
        followPolicy = try c.decodeIfPresent(FollowPolicy.self, forKey: .followPolicy) ?? .everyone
        showFollowCounts = try c.decodeIfPresent(Bool.self, forKey: .showFollowCounts) ?? true
        songReactions = try c.decodeIfPresent(ReactionPolicy.self, forKey: .songReactions) ?? .friends
        listenAlong = try c.decodeIfPresent(ListenAlongPolicy.self, forKey: .listenAlong) ?? .friends
        tasteAudience = try c.decodeIfPresent(TasteAudience.self, forKey: .tasteAudience) ?? .friends
    }
}

// MARK: - Il profilo

/// La parte del profilo uguale nelle due viste (quella privata e quella che vedono gli altri).
public struct UserProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var handle: String
    public var displayName: String
    public var bio: String
    public var pronouns: String
    public var location: String
    public var accent: String?
    /// Il colore del banner quando non c'è un'immagine.
    public var bannerColor: String?
    public var avatar: MediaImage?
    public var banner: MediaImage?
    /// L'immagine dietro a tutta la scheda del profilo (solo membri: il server la manda solo a chi ha il diritto).
    public var background: MediaImage?
    public var theme: ProfileTheme?
    public var card: ProfileCard?
    /// Il bordo della scheda (solo membri): nullo se non c'è.
    public var plate: ProfilePlate?
    public var nameEffect: NameEffect
    public var avatarRing: AvatarRing?
    public var status: ProfileStatus?
    /// La nota veloce di 24 ore, sopra la foto: la vedono gli amici e chi la scrive. Nulla se non c'è o è scaduta.
    public var note: ProfileNote?
    public var showcase: [ShowcaseEntry]
    /// La canzone del profilo: la prima di `anthems`.
    public var anthem: Track?
    /// Le canzoni del profilo, fino a 3, in ordine. Un server più vecchio manda solo `anthem`: diventa un elenco di uno.
    public var anthems: [Track]
    public var links: [ProfileLink]
    /// Nell'ordine del catalogo, poi dal più recente.
    public var badges: [Badge]
    public var featuredBadges: [FeaturedBadge]
    /// I gusti condivisi (`Share my taste`): i propri sempre, quelli di un altro solo se è un amico che li condivide.
    public var taste: TasteSummary?
    public var createdAt: ServerTime

    enum CodingKeys: String, CodingKey {
        case id, handle, bio, pronouns, location, accent, avatar, banner, background, theme, card, status, showcase, anthem, anthems, links, badges, taste
        case note, plate
        case displayName = "display_name"
        case bannerColor = "banner_color"
        case nameEffect = "name_effect"
        case avatarRing = "avatar_ring"
        case featuredBadges = "featured_badges"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        handle = try c.decode(String.self, forKey: .handle)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? handle
        bio = try c.decodeIfPresent(String.self, forKey: .bio) ?? ""
        pronouns = try c.decodeIfPresent(String.self, forKey: .pronouns) ?? ""
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        accent = try c.decodeIfPresent(String.self, forKey: .accent)
        bannerColor = try c.decodeIfPresent(String.self, forKey: .bannerColor)
        avatar = try c.decodeIfPresent(MediaImage.self, forKey: .avatar)
        banner = try c.decodeIfPresent(MediaImage.self, forKey: .banner)
        background = try c.decodeIfPresent(MediaImage.self, forKey: .background)
        theme = try c.decodeIfPresent(ProfileTheme.self, forKey: .theme)
        card = try c.decodeIfPresent(ProfileCard.self, forKey: .card)
        // un tema che questo client non conosce vale come nessun bordo
        plate = try c.decodeIfPresent(ProfilePlate.self, forKey: .plate).flatMap { $0.style.isKnown ? $0 : nil }
        nameEffect = try c.decodeIfPresent(NameEffect.self, forKey: .nameEffect) ?? .none
        avatarRing = try c.decodeIfPresent(AvatarRing.self, forKey: .avatarRing)
        status = try c.decodeIfPresent(ProfileStatus.self, forKey: .status)
        note = try c.decodeIfPresent(ProfileNote.self, forKey: .note)
        showcase = try c.decodeIfPresent([ShowcaseEntry].self, forKey: .showcase) ?? []
        anthem = try c.trackIfPresent(forKey: .anthem)
        anthems = try c.decodeIfPresent([TolerantTrack].self, forKey: .anthems)?.map(\.value) ?? anthem.map { [$0] } ?? []
        links = try c.decodeIfPresent([ProfileLink].self, forKey: .links) ?? []
        badges = try c.decodeIfPresent([Badge].self, forKey: .badges) ?? []
        featuredBadges = try c.decodeIfPresent([FeaturedBadge].self, forKey: .featuredBadges) ?? []
        taste = try c.decodeIfPresent(TasteSummary.self, forKey: .taste)
        createdAt = try c.decode(ServerTime.self, forKey: .createdAt)
    }

    /// Vero se dai badge risulta il diritto ai bonus dei membri (member, founder o founder_friend).
    public var hasMemberPerks: Bool { Perks.fromBadges(badges).member }

    /// Lo stesso utente com'è dentro agli elenchi.
    public var compact: CompactUser {
        CompactUser(id: id, handle: handle, displayName: displayName, avatar: avatar, accent: accent)
    }
}

/// Il profilo come lo vede solo chi lo ha: `GET /v1/me`, verifica, accesso.
@dynamicMemberLookup
public struct PrivateUser: Codable, Hashable, Sendable, Identifiable {
    public var profile: UserProfile
    public var views: Int
    public var discord: DiscordAccount?
    /// Nulla per un account nato da Discord senza un'email verificata.
    public var email: String?
    public var emailVerified: Bool
    public var hasPassword: Bool
    /// Vero se all'account è collegato un account Google (si entra anche con Google).
    public var googleConnected: Bool
    /// Vero per un account nato da Discord che non ha ancora scelto il suo handle: la prima scelta non conta fra i cambi.
    public var needsHandleReview: Bool
    public var language: AccountLanguage
    public var privacy: PrivacySettings

    public var id: String { profile.id }

    public subscript<T>(dynamicMember keyPath: KeyPath<UserProfile, T>) -> T { profile[keyPath: keyPath] }

    enum CodingKeys: String, CodingKey {
        case views, discord, email, language, privacy
        case emailVerified = "email_verified"
        case hasPassword = "has_password"
        case googleConnected = "google"
        case needsHandleReview = "needs_handle_review"
    }

    public init(from decoder: Decoder) throws {
        // Il profilo e il resto stanno nello stesso oggetto.
        profile = try UserProfile(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        views = try c.decodeIfPresent(Int.self, forKey: .views) ?? 0
        discord = try c.decodeIfPresent(DiscordAccount.self, forKey: .discord)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        emailVerified = try c.decodeIfPresent(Bool.self, forKey: .emailVerified) ?? false
        hasPassword = try c.decodeIfPresent(Bool.self, forKey: .hasPassword) ?? false
        googleConnected = try c.decodeIfPresent(Bool.self, forKey: .googleConnected) ?? false
        needsHandleReview = try c.decodeIfPresent(Bool.self, forKey: .needsHandleReview) ?? false
        language = try c.decodeIfPresent(AccountLanguage.self, forKey: .language) ?? .english
        privacy = try c.decode(PrivacySettings.self, forKey: .privacy)
    }

    public func encode(to encoder: Encoder) throws {
        try profile.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(views, forKey: .views)
        try c.encode(discord, forKey: .discord)
        try c.encode(email, forKey: .email)
        try c.encode(emailVerified, forKey: .emailVerified)
        try c.encode(hasPassword, forKey: .hasPassword)
        try c.encode(googleConnected, forKey: .googleConnected)
        try c.encode(needsHandleReview, forKey: .needsHandleReview)
        try c.encode(language, forKey: .language)
        try c.encode(privacy, forKey: .privacy)
    }
}

/// Il profilo come lo può vedere un altro: `GET /v1/users/:handle`.
@dynamicMemberLookup
public struct PublicUser: Codable, Hashable, Sendable, Identifiable {
    public var profile: UserProfile
    /// Nullo quando chi ha il profilo nasconde le visite.
    public var views: Int?
    /// Nullo se Discord non è collegato o se non vuole mostrarlo.
    public var discord: DiscordAccount?
    public var relation: Relation
    /// L'id della richiesta di amicizia aperta, per `requestSent` e `requestReceived`.
    public var requestID: String?
    /// Cosa sta ascoltando, solo per un amico che condivide (nulla anche per un server di prima).
    public var nowPlaying: NowPlaying?
    /// La stanza che ospita adesso, solo per un amico che condivide.
    public var jam: JamHint?
    /// Quante persone la seguono; nullo quando nasconde i numeri (e per i server di prima).
    public var followers: Int?
    /// Quante persone segue; nullo come sopra.
    public var following: Int?
    /// Cosa siamo l'uno per l'altro nel seguire; nullo per i server di prima, che non sanno cosa sia seguire.
    public var follow: FollowState?
    /// Vero se adesso posso seguire la sua sessione («Listen along»); falso anche per i server di prima.
    public var canListenAlong: Bool

    public var id: String { profile.id }

    public subscript<T>(dynamicMember keyPath: KeyPath<UserProfile, T>) -> T { profile[keyPath: keyPath] }

    enum CodingKeys: String, CodingKey {
        case views, discord, relation, jam, followers, following, follow
        case requestID = "request_id"
        case nowPlaying = "now_playing"
        case canListenAlong = "can_listen_along"
    }

    public init(from decoder: Decoder) throws {
        profile = try UserProfile(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        views = try c.decodeIfPresent(Int.self, forKey: .views)
        discord = try c.decodeIfPresent(DiscordAccount.self, forKey: .discord)
        relation = try c.decodeIfPresent(Relation.self, forKey: .relation) ?? .none
        requestID = try c.decodeIfPresent(String.self, forKey: .requestID)
        nowPlaying = try c.decodeIfPresent(NowPlaying.self, forKey: .nowPlaying)
        jam = try c.decodeIfPresent(JamHint.self, forKey: .jam)
        followers = try c.decodeIfPresent(Int.self, forKey: .followers)
        following = try c.decodeIfPresent(Int.self, forKey: .following)
        follow = try c.decodeIfPresent(FollowState.self, forKey: .follow)
        canListenAlong = try c.decodeIfPresent(Bool.self, forKey: .canListenAlong) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        try profile.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(views, forKey: .views)
        try c.encode(discord, forKey: .discord)
        try c.encode(relation, forKey: .relation)
        try c.encode(requestID, forKey: .requestID)
        try c.encodeIfPresent(nowPlaying, forKey: .nowPlaying)
        try c.encodeIfPresent(jam, forKey: .jam)
        try c.encode(followers, forKey: .followers)
        try c.encode(following, forKey: .following)
        try c.encodeIfPresent(follow, forKey: .follow)
        try c.encode(canListenAlong, forKey: .canListenAlong)
    }
}

/// I numeri che accompagnano il proprio profilo.
public struct MeCounts: Codable, Hashable, Sendable {
    public var friends: Int
    public var friendRequests: Int
    public var playlists: Int
    public var unreadNotifications: Int
    /// Quanto pesano tutte le immagini dell'account e quanto possono pesare.
    public var mediaBytes: Int
    public var mediaAllowanceBytes: Int
    public var viewsToday: Int
    /// Quante persone mi seguono e quante ne seguo.
    public var followers: Int
    public var following: Int

    enum CodingKeys: String, CodingKey {
        case friends, playlists, followers, following
        case friendRequests = "friend_requests"
        case unreadNotifications = "unread_notifications"
        case mediaBytes = "media_bytes"
        case mediaAllowanceBytes = "media_allowance_bytes"
        case viewsToday = "views_today"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        friends = try c.decodeIfPresent(Int.self, forKey: .friends) ?? 0
        friendRequests = try c.decodeIfPresent(Int.self, forKey: .friendRequests) ?? 0
        playlists = try c.decodeIfPresent(Int.self, forKey: .playlists) ?? 0
        unreadNotifications = try c.decodeIfPresent(Int.self, forKey: .unreadNotifications) ?? 0
        mediaBytes = try c.decodeIfPresent(Int.self, forKey: .mediaBytes) ?? 0
        mediaAllowanceBytes = try c.decodeIfPresent(Int.self, forKey: .mediaAllowanceBytes) ?? 0
        viewsToday = try c.decodeIfPresent(Int.self, forKey: .viewsToday) ?? 0
        followers = try c.decodeIfPresent(Int.self, forKey: .followers) ?? 0
        following = try c.decodeIfPresent(Int.self, forKey: .following) ?? 0
    }
}

/// `GET /v1/me` e la risposta di `PATCH /v1/me`.
public struct Me: Codable, Hashable, Sendable {
    public var user: PrivateUser
    public var counts: MeCounts
    /// Quanti cambi di handle restano nella finestra di 14 giorni.
    public var handleChangesLeft: Int
    /// I bonus dei membri come li dice il server; nullo per un server di prima (allora si leggono dai badge).
    public var perks: Perks?

    enum CodingKeys: String, CodingKey {
        case user, counts, perks
        case handleChangesLeft = "handle_changes_left"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user = try c.decode(PrivateUser.self, forKey: .user)
        counts = try c.decode(MeCounts.self, forKey: .counts)
        handleChangesLeft = try c.decode(Int.self, forKey: .handleChangesLeft)
        perks = try c.decodeIfPresent(Perks.self, forKey: .perks)
    }

    /// Vero se ho i bonus dei membri: quello che dice il server, se no i miei badge.
    public var isMember: Bool { perks?.member ?? user.profile.hasMemberPerks }

    /// Vero se posso aprire stanze pubbliche: quello che dice il server, se no i miei badge.
    public var canListRooms: Bool { perks?.rooms ?? Perks.fromBadges(user.profile.badges).rooms }
}

// MARK: - Account

/// La risposta alla registrazione: l'account aspetta il codice arrivato per email.
public struct PendingSignup: Codable, Hashable, Sendable {
    public var pending: Bool
    public var email: String
    /// Solo su un server di sviluppo (`DEV_RETURN_CODES`): il codice, senza passare dalla posta.
    public var devCode: String?

    enum CodingKeys: String, CodingKey {
        case pending, email
        case devCode = "dev_code"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pending = try c.decodeIfPresent(Bool.self, forKey: .pending) ?? true
        email = try c.decode(String.self, forKey: .email)
        devCode = try c.decodeIfPresent(String.self, forKey: .devCode)
    }
}

struct DevCode: Decodable, Sendable {
    var devCode: String?

    enum CodingKeys: String, CodingKey { case devCode = "dev_code" }
}

/// Una sessione appena aperta. `needsHandleReview` arriva solo dall'accesso dal browser.
struct OpenedSession: Decodable, Sendable {
    var sessionToken: String
    var user: PrivateUser

    enum CodingKeys: String, CodingKey {
        case user
        case sessionToken = "session_token"
    }
}

/// Una sessione dell'account (un dispositivo entrato).
public struct DeviceSession: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var device: String?
    public var createdAt: ServerTime
    public var lastUsedAt: ServerTime
    /// Vero per la sessione con cui è stata fatta la richiesta.
    public var current: Bool

    enum CodingKeys: String, CodingKey {
        case id, device, current
        case createdAt = "created_at"
        case lastUsedAt = "last_used_at"
    }
}

struct DeviceSessionList: Decodable, Sendable {
    var sessions: [DeviceSession]
}

/// Perché un handle non si può avere.
public struct HandleProblem: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let invalid = HandleProblem(rawValue: "invalid")
    public static let reserved = HandleProblem(rawValue: "reserved")
    public static let taken = HandleProblem(rawValue: "taken")
}

public struct HandleAvailability: Codable, Hashable, Sendable {
    public var available: Bool
    public var reason: HandleProblem?
}

/// Le regole degli handle, uguali a quelle del server: per dire subito «non va» senza una richiesta.
public enum HandleRules {
    public static let minLength = 1
    public static let maxLength = 24

    /// Come lo scrive il server: senza spazi ai bordi, senza `@` davanti, minuscolo.
    public static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("@") { text.removeFirst() }
        return text.lowercased()
    }

    /// Da 1 a 24 caratteri fra a-z, 0-9, `_` e punto; niente punto all'inizio, alla fine o due di fila.
    public static func isWellFormed(_ handle: String) -> Bool {
        let scalars = Array(handle.unicodeScalars)
        guard (minLength...maxLength).contains(scalars.count) else { return false }
        guard scalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "." }) else { return false }
        return !handle.hasPrefix(".") && !handle.hasSuffix(".") && !handle.contains("..")
    }
}
