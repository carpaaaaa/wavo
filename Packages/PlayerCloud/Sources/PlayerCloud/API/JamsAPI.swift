import Foundation

// Ascoltare insieme: la parte HTTP. Lo stato vivo passa dal WebSocket (JamClient).

extension APIClient {
    /// Il corpo di `POST /v1/jams`: solo i campi messi partono (un server di prima non conosce titolo, riga e pubblica).
    struct CreateJamBody: Encodable, Sendable {
        var guestsCanAdd: Bool?
        var guestsCanControl: Bool?
        var onlyFriendsAdd: Bool? = nil
        var listing: JamListing?

        enum CodingKeys: String, CodingKey {
            case title, description
            case guestsCanAdd = "guests_can_add"
            case guestsCanControl = "guests_can_control"
            case onlyFriendsAdd = "only_friends_add"
            case isPublic = "public"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(guestsCanAdd, forKey: .guestsCanAdd)
            try c.encodeIfPresent(guestsCanControl, forKey: .guestsCanControl)
            try c.encodeIfPresent(onlyFriendsAdd, forKey: .onlyFriendsAdd)
            // una stanza senza niente da dire si apre come prima: nessun campo dei membri
            guard let listing, !listing.isEmpty else { return }
            try c.encodeIfPresent(listing.title, forKey: .title)
            if !listing.description.isEmpty { try c.encode(listing.description, forKey: .description) }
            if listing.isPublic { try c.encode(true, forKey: .isPublic) }
        }
    }

    /// Il corpo di `PATCH /v1/jams/:code`: titolo (nullo lo toglie), riga (vuota la toglie) e pubblica, solo quelli messi.
    struct JamPatchBody: Encodable, Sendable {
        var title: Field<String> = .unchanged
        var description: String?
        var isPublic: Bool?

        enum CodingKeys: String, CodingKey {
            case title, description
            case isPublic = "public"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(title, forKey: .title)
            try c.encodeIfPresent(description, forKey: .description)
            try c.encodeIfPresent(isPublic, forKey: .isPublic)
        }
    }

    private struct InviteBody: Encodable, Sendable {
        var user_ids: [String]
    }

    /// `POST /v1/jams`: apre una stanza. Se ne ospiti già una il server risponde `already_hosting` col suo codice:
    /// lo si legge con `APIError.hostedJamCode`. `listing` (titolo, riga, pubblica) è dei membri: senza il diritto il
    /// server risponde 403 `members_only` (`APIError.isMembersOnly`); una stanza pubblica vuole un titolo.
    public func createJam(guestsCanAdd: Bool? = nil, guestsCanControl: Bool? = nil, onlyFriendsAdd: Bool? = nil, listing: JamListing? = nil) async throws -> JamCreated {
        try await json("POST", ["jams"], body: CreateJamBody(guestsCanAdd: guestsCanAdd, guestsCanControl: guestsCanControl, onlyFriendsAdd: onlyFriendsAdd, listing: listing))
    }

    /// `PATCH /v1/jams/:code`: cambia titolo, riga e pubblica (solo chi ospita: 403 `not_host` agli altri). Risponde come
    /// `GET`. Toglierli si può sempre, sceglierli è dei membri.
    public func updateJam(code: String, listing: JamListing) async throws -> JamInfo {
        let titolo = listing.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let body = JamPatchBody(title: titolo.isEmpty ? .clear : .set(titolo), description: listing.description, isPublic: listing.isPublic)
        return try await json("PATCH", ["jams", Self.jamCode(code)], body: body)
    }

    /// `PATCH /v1/jams/:code` con solo i campi dati: quelli lasciati a `.unchanged`/`nil` non partono e il server non li
    /// tocca. Serve a chi non è (più) membro per togliere senza rimandare il resto: `isPublic: false` da solo toglie la
    /// stanza dai consigliati tenendo titolo e riga (il server rifiuterebbe un titolo rimandato, `members_only`);
    /// `title: .clear` toglie il titolo. Un titolo `.set` vuoto (dopo gli spazi) vale `.clear`.
    public func updateJam(code: String, title: Field<String> = .unchanged, description: String? = nil, isPublic: Bool? = nil) async throws -> JamInfo {
        var titolo = title
        if case .set(let testo) = title {
            let pulito = testo.trimmingCharacters(in: .whitespacesAndNewlines)
            titolo = pulito.isEmpty ? .clear : .set(pulito)
        }
        let body = JamPatchBody(title: titolo, description: description, isPublic: isPublic)
        return try await json("PATCH", ["jams", Self.jamCode(code)], body: body)
    }

    /// `GET /v1/jams`: le stanze pubbliche aperte da altri (al massimo 20), le più piene prima.
    public func publicRooms() async throws -> [PublicRoom] {
        try await json("GET", ["jams"], as: PublicRoomList.self).rooms
    }

    /// `GET /v1/jams/:code`: chi ospita, chi c'è e cosa suona.
    public func jam(code: String) async throws -> JamInfo {
        try await json("GET", ["jams", Self.jamCode(code)])
    }

    /// `POST /v1/jams/:code/invite`: invita degli amici (chi non è amico si salta in silenzio). Restituisce chi è
    /// stato invitato davvero. `.forbidden` con codice `not_in_room` se chi invita non è nella stanza.
    @discardableResult
    public func inviteToJam(code: String, userIDs: [String]) async throws -> [String] {
        try await json("POST", ["jams", Self.jamCode(code), "invite"], body: InviteBody(user_ids: userIDs), as: JamInvited.self).invited
    }

    /// `POST /v1/jams/:code/ticket`: un biglietto monouso, valido 30 secondi, per aprire il WebSocket.
    public func jamTicket(code: String) async throws -> JamTicket {
        try await json("POST", ["jams", Self.jamCode(code), "ticket"])
    }

    /// L'indirizzo del WebSocket di una stanza (`GET /v1/jams/:code/ws?ticket=`): `ws` o `wss` secondo il server.
    /// Senza token: la credenziale è il biglietto.
    public nonisolated func jamSocketURL(code: String, ticket: String) -> URL {
        let http = Self.url(baseURL: baseURL, segments: ["jams", Self.jamCode(code), "ws"], query: [URLQueryItem(name: "ticket", value: ticket)])
        var components = URLComponents(url: http, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        return components.url ?? http
    }

    /// Il codice come lo vuole il server: maiuscolo, senza spazi.
    nonisolated static func jamCode(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}

extension APIError {
    /// Vero per il 403 `members_only`: una scelta riservata ai membri (bordo, anello dei temi, immagine dietro la scheda;
    /// da un server di prima del 30 novembre 2026 anche la stanza col titolo) fatta da chi non ha il diritto.
    public var isMembersOnly: Bool { code == "members_only" }

    /// Vero per il 403 `supporters_only`: titolo, riga o «Rooms for you» di una stanza chiesti da chi non ha mai
    /// sostenuto il progetto (le stanze pubbliche vengono con qualsiasi sostegno).
    public var isSupportersOnly: Bool { code == "supporters_only" }

    /// Il codice della stanza che si sta già ospitando, quando `createJam` risponde `already_hosting`.
    public var hostedJamCode: String? {
        guard code == "already_hosting" else { return nil }
        return failure?.details["code"]?.stringValue
    }
}
