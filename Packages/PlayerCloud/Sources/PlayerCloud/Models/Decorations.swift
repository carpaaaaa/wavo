import Foundation

/// Una decorazione della foto: una figura piatta che il client disegna attorno alla foto del profilo. Il server
/// conosce solo gli id e le regole per sbloccarle (`docs/API.md`, «Photo decorations»); i nomi e il disegno sono
/// dei client. Le regole stanno anche qui, per mostrare cosa è aperto e cosa no, ma chi decide è il server: salvare una
/// decorazione chiusa è un `403 decoration_locked`.
public struct AvatarDecoration: OpenValue {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let stitch = AvatarDecoration(rawValue: "stitch")
    public static let beads = AvatarDecoration(rawValue: "beads")
    public static let dial = AvatarDecoration(rawValue: "dial")
    public static let grooves = AvatarDecoration(rawValue: "grooves")
    public static let seal = AvatarDecoration(rawValue: "seal")
    public static let rays = AvatarDecoration(rawValue: "rays")
    public static let spectrum = AvatarDecoration(rawValue: "spectrum")
    public static let laurel = AvatarDecoration(rawValue: "laurel")
    public static let crown = AvatarDecoration(rawValue: "crown")
    public static let gems = AvatarDecoration(rawValue: "gems")
    public static let orbit = AvatarDecoration(rawValue: "orbit")

    /// Il catalogo nell'ordine del server: prima quelle per tutti, poi quelle che si sbloccano.
    public static let catalogue: [AvatarDecoration] = [.stitch, .beads, .dial, .grooves, .seal, .rays, .spectrum, .laurel, .crown, .gems, .orbit]

    /// Falso per un id arrivato da un server più nuovo di questo client.
    public var isKnown: Bool { Self.catalogue.contains(self) }

    /// Cosa serve per averla: uno di questi badge. Nulla, e `isFree`, se è per tutti.
    public var needs: [Need] {
        switch self {
        case .seal: [Need(.founder), Need(.founderFriend), Need(.contributor), Need(.earlySupporter)]
        case .rays: [Need(.streak7), Need(.streak30), Need(.streak100)]
        case .spectrum: [Need(.minutes1k), Need(.minutes10k), Need(.minutes100k)]
        case .laurel: [Need(.seasonChampion), Need(.seasonPodium), Need(.seasonTop10)]
        case .crown: [Need(.seasonChampion)]
        case .gems: [Need(.supporter), Need(.member), Need(.founderFriend)]
        case .orbit: [Need(.member, minimumTier: 2), Need(.founderFriend)]
        default: []
        }
    }

    /// Per tutti, senza badge.
    public var isFree: Bool { needs.isEmpty }

    /// Vero se fra i badge dati ce n'è uno che la apre. Un id che questo client non conosce risulta chiuso.
    public func isUnlocked(by badges: [Badge]) -> Bool {
        guard isKnown else { return false }
        return isFree || needs.contains { need in badges.contains(where: need.accepts) }
    }

    /// Un badge che apre la decorazione; per `member` anche da quale livello in su.
    public struct Need: Hashable, Sendable {
        public var badge: BadgeID
        public var minimumTier: Int?

        public init(_ badge: BadgeID, minimumTier: Int? = nil) {
            self.badge = badge; self.minimumTier = minimumTier
        }

        /// Il badge dato soddisfa questa richiesta (stesso id, e il livello se serve; un member senza livello vale 1).
        public func accepts(_ owned: Badge) -> Bool {
            guard owned.id == badge else { return false }
            guard let minimumTier else { return true }
            return (owned.tier ?? 1) >= minimumTier
        }
    }
}
