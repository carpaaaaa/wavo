import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Il proprio profilo e le sue immagini; i profili degli altri e la ricerca.

/// Quale immagine del profilo.
public enum ProfileImageSlot: String, Sendable, Hashable, CaseIterable {
    /// La foto: al massimo 4 MB.
    case avatar
    /// Il banner in cima: al massimo 8 MB.
    case banner
    /// L'immagine dietro a tutta la pagina: al massimo 8 MB.
    case background

    public var maxBytes: Int { self == .avatar ? 4 * 1024 * 1024 : 8 * 1024 * 1024 }
}

extension APIClient {
    /// `GET /v1/me`: il proprio profilo, i conteggi e i cambi di handle che restano.
    public func me() async throws -> Me {
        let me: Me = try await json("GET", ["me"])
        remember(me.user)
        return me
    }

    /// `PATCH /v1/me`: cambia i campi messi in `patch`, tutti o nessuno. Risponde come `me()`.
    @discardableResult
    public func updateProfile(_ patch: ProfilePatch) async throws -> Me {
        let me: Me = try await json("PATCH", ["me"], body: patch)
        remember(me.user)
        return me
    }

    /// `PUT /v1/me/avatar`, `/banner`, `/background`: PNG, JPEG, WebP o GIF. Il server riconosce il tipo dai primi
    /// byte, non da `contentType`. Lancia `.payloadTooLarge` oltre il limite.
    @discardableResult
    public func uploadProfileImage(_ slot: ProfileImageSlot, data: Data, contentType: String) async throws -> MediaImage {
        let (body, response) = try await perform("PUT", ["me", slot.rawValue], body: .raw(data, contentType: contentType))
        let images = try Self.decode([String: MediaImage].self, from: body, status: response.statusCode)
        guard let image = images[slot.rawValue] else {
            throw APIError.invalidResponse(status: response.statusCode, reason: "missing \(slot.rawValue)")
        }
        return image
    }

    /// `DELETE /v1/me/avatar`, `/banner`, `/background`.
    public func deleteProfileImage(_ slot: ProfileImageSlot) async throws {
        try await send("DELETE", ["me", slot.rawValue])
    }

    /// `GET /v1/users/:handle`: il profilo di qualcuno come lo può vedere chi chiede. Guardarlo conta una visita
    /// al giorno. `.notFound` per chi non esiste, non è verificato o è bloccato.
    public func user(handle: String) async throws -> PublicUser {
        struct Envelope: Decodable, Sendable { var user: PublicUser }
        return try await json("GET", ["users", HandleRules.normalize(handle)], as: Envelope.self).user
    }

    /// `GET /v1/users/:handle/playlists`: le playlist pubbliche di un profilo, a pagine.
    public func userPlaylists(handle: String, cursor: String? = nil, limit: Int? = nil) async throws -> Page<Playlist> {
        try await json("GET", ["users", HandleRules.normalize(handle), "playlists"],
                       query: queryItems(["cursor": cursor, "limit": limit.map(String.init)]))
    }

    /// `GET /v1/users/search?q=`: per inizio dell'handle o del nome, al massimo 20. Con meno di 2 caratteri l'elenco
    /// è vuoto, quindi si può chiamare a ogni tasto.
    public func searchUsers(_ text: String) async throws -> [CompactUser] {
        try await json("GET", ["users", "search"], query: [URLQueryItem(name: "q", value: text)], as: ItemList<CompactUser>.self).items
    }

    /// `GET /v1/media/:key`: i byte di un'immagine e il suo tipo. Non serve una sessione.
    public func media(_ image: MediaImage) async throws -> (data: Data, contentType: String) {
        let (data, response) = try await perform("GET", ["media", image.key], authenticated: false)
        return (data, response.value(forHTTPHeaderField: "Content-Type") ?? image.type)
    }
}
