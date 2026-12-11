import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// I bonus dei membri: bordo della scheda, temi dell'anello, peso dei due colori, immagine dietro la scheda, stanze col
/// titolo e consigliate. Le forme sono quelle del contratto (`docs/API.md`); un server di prima non le manda e non le vuole.
@Suite struct MembersTests {
    private let http = FakeTransport()

    private func last() throws -> URLRequest { try #require(http.last) }

    // MARK: Profilo

    @Test func profiloDiUnMembroConBordoAnelloEPeso() throws {
        let me = try decodeFixture("me_members", as: Me.self)
        #expect(me.perks == Perks(member: true))
        #expect(me.isMember)
        let user = me.user
        #expect(user.plate == ProfilePlate(style: .gold))
        #expect(user.avatarRing == AvatarRing(color: "#F2C14E", style: .shadow))
        #expect(user.avatarRing?.style.isMembersOnly == true)
        #expect(user.theme?.mix == 64)
        #expect(user.theme?.effectiveMix == 64)
        #expect(user.background?.animated == true)
        #expect(user.card == ProfileCard(opacity: 0.7, blur: 18))
        #expect(user.hasMemberPerks, "founder basta")
    }

    @Test func unServerDiPrimaNonDiceNiente() throws {
        // `me.json` è di un server di prima: niente perks, niente plate, niente mix
        let me = try decodeFixture("me", as: Me.self)
        #expect(me.perks == nil)
        #expect(!me.isMember, "early_supporter e mover non danno i bonus")
        #expect(me.user.plate == nil)
        #expect(me.user.theme?.mix == nil)
        #expect(me.user.theme?.effectiveMix == 50)
    }

    @Test func diritto() {
        func badge(_ id: BadgeID) -> Badge { Badge(id: id, awardedAt: ServerTime(milliseconds: 0)) }
        #expect(Perks.fromBadges([badge(.member)]).member)
        #expect(Perks.fromBadges([badge(.founder)]).member)
        #expect(Perks.fromBadges([badge(.founderFriend)]).member)
        #expect(!Perks.fromBadges([badge(.supporter), badge(.earlySupporter)]).member)
        #expect(!Perks.fromBadges([]).member)
        // `perks` del server vince sui badge: un membro scaduto ha ancora il badge? lo decide il server
        let json = ##"{"perks":{"member":false},"counts":{},"handle_changes_left":0,"user":{"id":"u","handle":"x","created_at":0,"privacy":{},"badges":[{"id":"member","awarded_at":0,"tier":1}]}}"##
        let me = try? JSONDecoder().decode(Me.self, from: Data(json.utf8))
        #expect(me?.isMember == false)
        #expect(me?.user.hasMemberPerks == true)
    }

    @Test func stanzePubblicheConQualsiasiSostegno() throws {
        func badge(_ id: BadgeID) -> Badge { Badge(id: id, awardedAt: ServerTime(milliseconds: 0)) }
        // dai badge: supporter e contributor aprono le stanze, non il profilo; founder_friend («GOAT») tutto; early_supporter niente
        #expect(Perks.fromBadges([badge(.supporter)]) == Perks(member: false, rooms: true))
        #expect(Perks.fromBadges([badge(.contributor)]) == Perks(member: false, rooms: true))
        #expect(Perks.fromBadges([badge(.member)]) == Perks(member: true, rooms: true))
        #expect(Perks.fromBadges([badge(.founderFriend)]) == Perks(member: true, rooms: true))
        #expect(Perks.fromBadges([badge(.earlySupporter)]) == Perks(member: false, rooms: false))
        #expect(AvatarDecoration.gems.isUnlocked(by: [badge(.founderFriend)]))
        #expect(AvatarDecoration.orbit.isUnlocked(by: [badge(.founderFriend)]))
        // dal server: un donatore
        func me(_ perks: String, badges: String = "[]") throws -> Me {
            let json = ##"{"perks":\##(perks),"counts":{},"handle_changes_left":0,"user":{"id":"u","handle":"x","created_at":0,"privacy":{},"badges":\##(badges)}}"##
            return try JSONDecoder().decode(Me.self, from: Data(json.utf8))
        }
        let donatore = try me(##"{"member":false,"rooms":true}"##)
        #expect(!donatore.isMember)
        #expect(donatore.canListRooms)
        // un server di prima manda solo member: allora le stanze erano dei membri
        #expect(try me(##"{"member":true}"##).perks == Perks(member: true, rooms: true))
        #expect(try me(##"{"member":false}"##).canListRooms == false)
        // senza perks si guardano i badge
        let senza = try JSONDecoder().decode(Me.self, from: Data(##"{"counts":{},"handle_changes_left":0,"user":{"id":"u","handle":"x","created_at":0,"privacy":{},"badges":[{"id":"supporter","awarded_at":0}]}}"##.utf8))
        #expect(senza.canListRooms)
        #expect(!senza.isMember)
    }

    @Test func bordoSconosciutoValeComeNessuno() throws {
        let json = ##"{"id":"u","handle":"x","created_at":0,"plate":{"style":"aurora"}}"##
        let profilo = try JSONDecoder().decode(UserProfile.self, from: Data(json.utf8))
        #expect(profilo.plate == nil)
        let anello = try JSONDecoder().decode(AvatarRing.self, from: Data(##"{"color":"#FFFFFF","style":"neon"}"##.utf8))
        #expect(anello.style == .neon)
        #expect(!RingStyle.double.isMembersOnly)
        #expect(RingStyle.gold.isMembersOnly)
        #expect(RingStyle.neon.isMembersOnly)
    }

    @Test func ditherSiLeggeNeon() throws {
        // `dither` è il nome di prima di `neon`: un server di prima o una risposta salvata lo mandano ancora
        let json = ##"{"id":"u","handle":"x","created_at":0,"plate":{"style":"dither"},"avatar_ring":{"color":"#FF8800","style":"dither","decoration":"beads"}}"##
        let profilo = try JSONDecoder().decode(UserProfile.self, from: Data(json.utf8))
        #expect(profilo.plate?.style == .neon)
        #expect(profilo.plate?.style.isKnown == true)
        #expect(profilo.avatarRing?.style == .neon)
        #expect(profilo.avatarRing?.style.isMembersOnly == true)
        #expect(profilo.avatarRing?.decoration?.rawValue == "beads")
        // e quello che parte dice sempre neon
        let anello = String(decoding: try JSONEncoder().encode(AvatarRing(color: "#FF8800", style: RingStyle(rawValue: "dither"))), as: UTF8.self)
        #expect(anello.contains(#""style":"neon""#))
        #expect(!anello.contains("dither"))
        #expect(PlateStyle(rawValue: "dither") == .neon)
    }

    @Test func pesoDelPrimoColore() throws {
        // 50 è il valore di base: non parte, così un server che non conosce `mix` accetta il tema
        let base = String(decoding: try JSONEncoder().encode(ProfileTheme(colors: ["#F71735", "#FFFFFF"], angle: 135, mix: 50)), as: UTF8.self)
        #expect(!base.contains("mix"))
        let pesato = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ProfileTheme(colors: ["#F71735"], mix: 20))) as? [String: Any]
        #expect(pesato?["mix"] as? Int == 20)
        // fuori misura si stringe dentro 0...100
        #expect(ProfileTheme(colors: [], mix: 140).mix == 100)
        #expect(ProfileTheme(colors: [], mix: -3).mix == 0)
        let letto = try JSONDecoder().decode(ProfileTheme.self, from: Data(##"{"colors":["#000000"],"angle":90,"mix":250}"##.utf8))
        #expect(letto.mix == 100)
    }

    @Test func modificaDelBordo() throws {
        var patch = ProfilePatch()
        #expect(try campi(patch)["plate"] == nil, "non toccato: non parte")
        patch.plate = .set(ProfilePlate(style: .neon))
        #expect(try campi(patch)["plate"] as? [String: String] == ["style": "neon"])
        patch.plate = .clear
        let tolto = try campi(patch)
        #expect(tolto.keys.contains("plate"))
        #expect(tolto["plate"] is NSNull)
    }

    private func campi(_ patch: ProfilePatch) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any] ?? [:]
    }

    @Test func rifiutoDeiMembri() throws {
        let response = try #require(HTTPURLResponse(url: testBase, statusCode: 403, httpVersion: nil, headerFields: nil))
        let errore = APIError.from(data: Data(##"{"error":"members_only","message":"The profile card border is for members."}"##.utf8), response: response)
        #expect(errore.isMembersOnly)
        guard case .forbidden = errore else { Issue.record("caso sbagliato: \(errore)"); return }
        let altro = APIError.from(data: try fixture("admin_badge"), response: response)
        #expect(!altro.isMembersOnly)
        let stanza = APIError.from(data: Data(##"{"error":"supporters_only","message":"A public room comes with any support."}"##.utf8), response: response)
        #expect(stanza.isSupportersOnly)
        #expect(!stanza.isMembersOnly)
        #expect(!errore.isSupportersOnly)
    }

    @Test func personeDellaStanzaConLAnello() throws {
        let json = ##"""
        {"code":"T9UKK8","settings":{},"people":[
          {"user_id":"a","handle":"ada","display_name":"Ada","avatar":null,"accent":"#FF8800","avatar_ring":{"color":"#F71735","style":"gold","decoration":"orbit"},"joined_at":1},
          {"user_id":"b","handle":"ben","display_name":"Ben","avatar":null,"accent":null,"avatar_ring":null,"joined_at":2},
          {"user_id":"c","handle":"cy","display_name":"Cy","avatar":null,"accent":null,"avatar_ring":{"colour":"strano"},"joined_at":3},
          {"user_id":"d","handle":"di","display_name":"Di","avatar":null,"accent":null,"avatar_ring":{"color":"#6E7FD8","style":"dither"},"joined_at":4}
        ],"track":null,"playing":false}
        """##
        let info = try JSONDecoder().decode(JamInfo.self, from: Data(json.utf8))
        #expect(info.people.map(\.handle) == ["ada", "ben", "cy", "di"])
        #expect(info.people[0].avatarRing == AvatarRing(color: "#F71735", style: .gold, decoration: AvatarDecoration(rawValue: "orbit")))
        #expect(info.people[1].avatarRing == nil)
        #expect(info.people[2].avatarRing == nil, "un anello che non si sa leggere vale come nessuno, la persona resta")
        #expect(info.people[3].avatarRing?.style == .neon, "dither si legge neon anche qui")
        // un server di prima non lo manda
        let vecchia = try decodeFixture("jam_get_people", as: JamInfo.self)
        #expect(vecchia.people.allSatisfy { $0.avatarRing == nil })
        // e si riscrive uguale
        let riscritta = try JSONDecoder().decode(JamInfo.self, from: JSONEncoder().encode(info))
        #expect(riscritta.people.map(\.avatarRing) == info.people.map(\.avatarRing))
    }

    // MARK: Stanze

    @Test func stanzaColTitolo() async throws {
        try http.on("POST", "/v1/jams", status: 201, json: ##"{"code":"K7RM2X","host":{"id":"u","handle":"c","display_name":"carpa"},"settings":{"guests_can_add":true,"guests_can_control":false},"title":"Late night synths","description":"","public":true}"##)
        let client = makeClient(http, token: testToken)
        let creata = try await client.createJam(listing: JamListing(title: "Late night synths", isPublic: true))
        #expect(creata.listing == JamListing(title: "Late night synths", description: "", isPublic: true))
        // la riga vuota non parte; il titolo e la pubblica sì
        #expect(try body(last()) == .object(["title": .string("Late night synths"), "public": .bool(true)]))
    }

    @Test func stanzaSenzaTitoloSiApreComePrima() async throws {
        try http.on("POST", "/v1/jams", status: 201, fixture: "jam_create")
        let client = makeClient(http, token: testToken)
        let creata = try await client.createJam(listing: JamListing())
        #expect(creata.listing.isEmpty, "un server di prima non manda il titolo")
        #expect(try body(last()) == .object([:]))
    }

    @Test func cambiareTitoloRigaEPubblica() async throws {
        try http.on("PATCH", "/v1/jams/K7RM2X", fixture: "jam_get_listing")
        let client = makeClient(http, token: testToken)
        let stanza = try await client.updateJam(code: "k7rm2x", listing: JamListing(title: "  Late night synths ", description: "Slow and shiny", isPublic: true))
        #expect(stanza.listing.title == "Late night synths")
        #expect(stanza.listing.isPublic)
        #expect(try last().httpMethod == "PATCH")
        #expect(try body(last()) == .object(["title": .string("Late night synths"), "description": .string("Slow and shiny"), "public": .bool(true)]))
        // senza titolo: il titolo si toglie (null) e la stanza esce dai consigliati
        _ = try await client.updateJam(code: "K7RM2X", listing: JamListing(title: " ", description: "", isPublic: false))
        #expect(try body(last()) == .object(["title": .null, "description": .string(""), "public": .bool(false)]))
    }

    @Test func cambiareSoloQuelloCheSiTogli() async throws {
        try http.on("PATCH", "/v1/jams/K7RM2X", fixture: "jam_get_listing")
        let client = makeClient(http, token: testToken)
        // solo fuori dai consigliati: titolo e riga non partono (chi non è membro non può rimandarli)
        _ = try await client.updateJam(code: "k7rm2x", isPublic: false)
        #expect(try body(last()) == .object(["public": .bool(false)]))
        // togliere il titolo, e un titolo di soli spazi vale lo stesso
        _ = try await client.updateJam(code: "K7RM2X", title: .clear)
        #expect(try body(last()) == .object(["title": .null]))
        _ = try await client.updateJam(code: "K7RM2X", title: .set("   "), description: "", isPublic: false)
        #expect(try body(last()) == .object(["title": .null, "description": .string(""), "public": .bool(false)]))
        _ = try await client.updateJam(code: "K7RM2X", title: .set(" Notte "))
        #expect(try body(last()) == .object(["title": .string("Notte")]))
        // niente: un PATCH vuoto
        _ = try await client.updateJam(code: "K7RM2X")
        #expect(try body(last()) == .object([:]))
    }

    @Test func taglioComeLoContaIlServer() {
        // lettere semplici: uno scalare ciascuna
        #expect(JamListing.clipped(String(repeating: "a", count: 45), to: 40) == String(repeating: "a", count: 40))
        #expect(JamListing.clipped("corto", to: 40) == "corto")
        // la famiglia con lo ZWJ è un carattere solo ma 7 scalari: 38 lettere più lei sono 45 scalari, non 39 caratteri;
        // non entra intera, e a metà non si taglia
        let famiglia = "👨‍👩‍👧‍👦"
        #expect(famiglia.count == 1 && famiglia.unicodeScalars.count == 7)
        let lungo = String(repeating: "a", count: 38) + famiglia
        #expect(lungo.count == 39, "in caratteri starebbe nei 40")
        #expect(JamListing.clipped(lungo, to: 40) == String(repeating: "a", count: 38))
        #expect(JamListing.clipped(String(repeating: "a", count: 33) + famiglia, to: 40) == String(repeating: "a", count: 33) + famiglia)
        // la bandiera: due scalari
        let bandiera = "🇮🇹"
        #expect(JamListing.clipped(String(repeating: "b", count: 39) + bandiera, to: 40) == String(repeating: "b", count: 39))
        #expect(JamListing.clipped(String(repeating: "b", count: 38) + bandiera + "c", to: 40) == String(repeating: "b", count: 38) + bandiera)
        // una lettera con l'accento scritto a parte (e + accento combinante) sono due scalari
        let accento = "e\u{301}"
        #expect(JamListing.clipped(String(repeating: accento, count: 21), to: 40).unicodeScalars.count == 40)
        #expect(JamListing.clipped(String(repeating: accento, count: 21), to: 40).count == 20)
        // il risultato non supera mai il massimo
        for testo in [lungo, String(repeating: bandiera, count: 30), String(repeating: famiglia, count: 9)] {
            #expect(JamListing.clipped(testo, to: 80).unicodeScalars.count <= 80)
        }
    }

    @Test func titoloLettoDalCodice() throws {
        let info = try decodeFixture("jam_get_listing", as: JamInfo.self)
        #expect(info.listing == JamListing(title: "Late night synths", description: "Slow and shiny", isPublic: true))
        // una stanza di un server di prima: niente titolo
        let vecchia = try decodeFixture("jam_get_people", as: JamInfo.self)
        #expect(vecchia.listing.isEmpty)
        // la riscrittura tiene il titolo
        let riscritta = try JSONDecoder().decode(JamInfo.self, from: JSONEncoder().encode(info))
        #expect(riscritta.listing == info.listing)
    }

    @Test func stanzePubbliche() async throws {
        try http.on("GET", "/v1/jams", fixture: "jams_public")
        let client = makeClient(http, token: testToken)
        let stanze = try await client.publicRooms()
        #expect(stanze.map(\.code) == ["K7RM2X", "P3QW8N"])
        #expect(stanze[0].title == "Late night synths")
        #expect(stanze[0].listeners == 14)
        #expect(stanze[0].host.handle == "mia")
        #expect(stanze[0].nowPlaying == PublicRoom.NowPlaying(title: "Midnight City", artist: "M83",
                                                             artwork: "https://e-cdns-images.dzcdn.net/images/cover/abc/500x500-000000-80-0-0.jpg"))
        #expect(stanze[1].nowPlaying == nil)
        #expect(stanze[1].description == "")
        // la musica: artisti contati (senza quelli senza nome) e album; un server di prima non la manda
        #expect(stanze[0].music == PublicRoom.Music(artists: [.init(name: "M83", tracks: 3), .init(name: "Kavinsky", tracks: 1)],
                                                    albumIDs: ["302127", "11205422"]))
        #expect(stanze[1].music.isEmpty)
        #expect(try last().httpMethod == "GET")
        // senza stanze l'elenco è vuoto, anche se il campo manca
        try http.on("GET", "/v1/jams", json: "{}")
        #expect(try await client.publicRooms().isEmpty)
    }
}
