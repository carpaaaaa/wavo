import Foundation
import PlayerModels

// I gusti condivisi (impostazione «Share my taste», accesa di base per gli account nuovi): la sintesi si pubblica con `updateProfile`
// (`ProfilePatch.taste` e `PrivacyPatch.shareTaste`), quella degli altri arriva nel loro profilo (`PublicUser.taste`) o,
// per tutti gli amici insieme, da qui.

/// I gusti condivisi di un amico.
public struct FriendTaste: Codable, Hashable, Sendable, Identifiable {
    public var userID: String
    public var taste: TasteSummary

    public var id: String { userID }

    public init(userID: String, taste: TasteSummary) {
        self.userID = userID; self.taste = taste
    }

    enum CodingKeys: String, CodingKey {
        case taste
        case userID = "user_id"
    }
}

extension APIClient {
    /// `GET /v1/friends/taste`: i gusti degli amici che li condividono, a pagine (di base 50, al massimo 100).
    public func friendsTaste(cursor: String? = nil, limit: Int? = nil) async throws -> Page<FriendTaste> {
        try await json("GET", ["friends", "taste"], query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// Tutti gli amici che condividono i gusti, pagina dopo pagina (fino a `maxItems`).
    public func allFriendsTaste(maxItems: Int = 300) async throws -> [FriendTaste] {
        try await Pagination.collect(maxItems: maxItems) { cursor in try await self.friendsTaste(cursor: cursor, limit: 100) }
    }

    /// Pubblica la propria sintesi (serve la condivisione accesa: `setSharingTaste(true)`). Il server ordina, arrotonda e
    /// mette l'ora; risponde con il profilo com'è adesso. Da fare al massimo una volta al giorno, e solo a condivisione accesa.
    @discardableResult
    public func publishTaste(_ taste: TasteSummary) async throws -> Me {
        try await updateProfile(ProfilePatch(taste: .set(taste)))
    }

    /// Accende o spegne la condivisione dei gusti. Spegnendola il server cancella la sintesi pubblicata; accendendola, se
    /// c'è già una sintesi da pubblicare, può partire nella stessa richiesta.
    @discardableResult
    public func setSharingTaste(_ on: Bool, publishing taste: TasteSummary? = nil) async throws -> Me {
        try await updateProfile(ProfilePatch(privacy: PrivacyPatch(shareTaste: on), taste: on ? taste.map { .set($0) } ?? .unchanged : .unchanged))
    }
}
