import Foundation
import PlayerModels

/// Le modifiche alla privacy: solo i campi messi partono.
public struct PrivacyPatch: Encodable, Sendable, Equatable {
    public var shareListening: ShareListening?
    /// Una sessione privata fino a quel momento; `.clear` la chiude subito.
    public var privateUntil: Field<Date>
    public var friendRequests: FriendRequestPolicy?
    public var discoverable: Bool?
    public var showPlaylists: Bool?
    public var leaderboard: Bool?
    public var showViews: Bool?
    public var showDiscord: Bool?
    /// Spegnerla cancella anche la sintesi dei gusti sul server.
    public var shareTaste: Bool?
    public var followPolicy: FollowPolicy?
    public var showFollowCounts: Bool?
    public var songReactions: ReactionPolicy?
    public var listenAlong: ListenAlongPolicy?
    public var tasteAudience: TasteAudience?

    public init(shareListening: ShareListening? = nil, privateUntil: Field<Date> = .unchanged, friendRequests: FriendRequestPolicy? = nil,
                discoverable: Bool? = nil, showPlaylists: Bool? = nil, leaderboard: Bool? = nil, showViews: Bool? = nil, showDiscord: Bool? = nil,
                shareTaste: Bool? = nil, followPolicy: FollowPolicy? = nil, showFollowCounts: Bool? = nil, songReactions: ReactionPolicy? = nil,
                listenAlong: ListenAlongPolicy? = nil, tasteAudience: TasteAudience? = nil) {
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

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(shareListening, forKey: .shareListening)
        switch privateUntil {
        case .unchanged: break
        case .clear: try c.encodeNil(forKey: .privateUntil)
        case .set(let date): try c.encode(ServerTime(date), forKey: .privateUntil)
        }
        try c.encodeIfPresent(friendRequests, forKey: .friendRequests)
        try c.encodeIfPresent(discoverable, forKey: .discoverable)
        try c.encodeIfPresent(showPlaylists, forKey: .showPlaylists)
        try c.encodeIfPresent(leaderboard, forKey: .leaderboard)
        try c.encodeIfPresent(showViews, forKey: .showViews)
        try c.encodeIfPresent(showDiscord, forKey: .showDiscord)
        try c.encodeIfPresent(shareTaste, forKey: .shareTaste)
        try c.encodeIfPresent(followPolicy, forKey: .followPolicy)
        try c.encodeIfPresent(showFollowCounts, forKey: .showFollowCounts)
        try c.encodeIfPresent(songReactions, forKey: .songReactions)
        try c.encodeIfPresent(listenAlong, forKey: .listenAlong)
        try c.encodeIfPresent(tasteAudience, forKey: .tasteAudience)
    }
}

/// Le modifiche al proprio profilo (`PATCH /v1/me`): solo i campi messi partono, e il server le applica tutte o
/// nessuna. I testi si svuotano con una stringa vuota, gli elenchi con un elenco vuoto, il resto con `.clear`.
public struct ProfilePatch: Encodable, Sendable, Equatable {
    public var displayName: String?
    public var bio: String?
    public var pronouns: String?
    public var location: String?
    public var accent: Field<String>
    public var bannerColor: Field<String>
    public var theme: Field<ProfileTheme>
    public var card: Field<ProfileCard>
    public var nameEffect: NameEffect?
    public var avatarRing: Field<AvatarRing>
    /// Il bordo della scheda (solo membri: 403 `members_only` senza il diritto); `.clear` lo toglie, sempre permesso.
    public var plate: Field<ProfilePlate> = .unchanged
    public var status: Field<ProfileStatus>
    public var showcase: [ShowcaseEntry]?
    public var anthem: Field<Track>
    /// Le canzoni del profilo, fino a 3: nil non le tocca, un elenco vuoto le toglie. Vince su `anthem`.
    public var anthems: [Track]?
    public var links: [ProfileLink]?
    public var featuredBadges: [FeaturedBadge]?
    public var handle: String?
    public var language: AccountLanguage?
    public var privacy: PrivacyPatch?
    /// La sintesi dei gusti condivisi: `.set` la pubblica (serve `privacy.shareTaste` acceso, anche nella stessa richiesta),
    /// `.clear` la toglie. Al massimo una volta al giorno.
    public var taste: Field<TasteSummary>

    /// La nota veloce: `.set(testo)` la scrive (24 ore da adesso, la scadenza la mette il server), `.clear` la toglie.
    /// Un salvataggio qualunque la lascia com'è (`.unchanged`), così non si rimette a correre da capo.
    public var note: Field<String> = .unchanged

    public init(displayName: String? = nil, bio: String? = nil, pronouns: String? = nil, location: String? = nil,
                accent: Field<String> = .unchanged, bannerColor: Field<String> = .unchanged, theme: Field<ProfileTheme> = .unchanged,
                card: Field<ProfileCard> = .unchanged, nameEffect: NameEffect? = nil, avatarRing: Field<AvatarRing> = .unchanged,
                status: Field<ProfileStatus> = .unchanged, showcase: [ShowcaseEntry]? = nil, anthem: Field<Track> = .unchanged,
                anthems: [Track]? = nil, links: [ProfileLink]? = nil, featuredBadges: [FeaturedBadge]? = nil, handle: String? = nil,
                language: AccountLanguage? = nil, privacy: PrivacyPatch? = nil, taste: Field<TasteSummary> = .unchanged) {
        self.displayName = displayName; self.bio = bio; self.pronouns = pronouns; self.location = location
        self.accent = accent; self.bannerColor = bannerColor; self.theme = theme; self.card = card
        self.nameEffect = nameEffect; self.avatarRing = avatarRing; self.status = status; self.showcase = showcase
        self.anthem = anthem; self.anthems = anthems; self.links = links; self.featuredBadges = featuredBadges; self.handle = handle
        self.language = language; self.privacy = privacy; self.taste = taste
    }

    enum CodingKeys: String, CodingKey {
        case bio, pronouns, location, accent, theme, card, status, showcase, anthem, anthems, links, handle, language, privacy, taste
        case note, plate
        case displayName = "display_name"
        case bannerColor = "banner_color"
        case nameEffect = "name_effect"
        case avatarRing = "avatar_ring"
        case featuredBadges = "featured_badges"
    }

    /// `{ "text": "…" }`: com'è scritta una nota nella richiesta.
    private struct NoteBody: Encodable { var text: String }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(displayName, forKey: .displayName)
        try c.encodeIfPresent(bio, forKey: .bio)
        try c.encodeIfPresent(pronouns, forKey: .pronouns)
        try c.encodeIfPresent(location, forKey: .location)
        try c.encode(accent, forKey: .accent)
        try c.encode(bannerColor, forKey: .bannerColor)
        try c.encode(theme, forKey: .theme)
        try c.encode(card, forKey: .card)
        try c.encodeIfPresent(nameEffect, forKey: .nameEffect)
        try c.encode(avatarRing, forKey: .avatarRing)
        try c.encode(plate, forKey: .plate)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(showcase, forKey: .showcase)
        switch anthem {
        case .unchanged: break
        case .clear: try c.encodeNil(forKey: .anthem)
        case .set(let track): try c.encode(Snapshot.fitting(track), forKey: .anthem)
        }
        try c.encodeIfPresent(anthems.map { $0.prefix(3).map(Snapshot.fitting) }, forKey: .anthems)
        try c.encodeIfPresent(links, forKey: .links)
        try c.encodeIfPresent(featuredBadges, forKey: .featuredBadges)
        try c.encodeIfPresent(handle, forKey: .handle)
        try c.encodeIfPresent(language, forKey: .language)
        try c.encodeIfPresent(privacy, forKey: .privacy)
        // il server vuole solo nome e peso: `updated_at` lo mette lui
        switch taste {
        case .unchanged: break
        case .clear: try c.encodeNil(forKey: .taste)
        case .set(let summary): try c.encode(TasteSummary(topArtists: summary.topArtists, topGenres: summary.topGenres), forKey: .taste)
        }
        switch note {
        case .unchanged: break
        case .clear: try c.encodeNil(forKey: .note)
        case .set(let text): try c.encode(NoteBody(text: text), forKey: .note)
        }
    }
}
