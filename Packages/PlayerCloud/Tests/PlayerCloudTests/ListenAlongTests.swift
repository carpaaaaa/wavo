import Foundation
import Testing
@testable import PlayerCloud
import PlayerModels

/// «Listen along»: la sessione di un'altra persona, chi mi ascolta (nel pulse e nell'elenco), le scelte di privacy
/// `listen_along` e `taste_audience`, `can_listen_along` sul profilo e la jam dove aggiungono solo gli amici. Le risposte
/// hanno la forma di quelle del server (server/test/session.test.mjs); quello che manca vale come per un server di prima.
@Suite struct ListenAlongTests {
    private let http = FakeTransport()
    private struct UserEnvelope<U: Decodable>: Decodable { var user: U }

    private static let brano = #"{"key":"isrc:TEST00000007","title":"Brano 7","artists":[{"name":"Artista di prova"}],"album":{"title":"Album di prova"},"duration_ms":200000}"#
    private static let ben = #"{"id":"u-ben","handle":"ben","display_name":"Ben","avatar":null,"accent":null}"#

    // MARK: La sessione

    @Test func laSessioneSiChiedeSiLasciaEDiceQuantiAscoltano() async throws {
        http.on("GET", "/v1/users/ben/session", status: 200, json: #"{"host":\#(Self.ben),"track":\#(Self.brano),"playing":true,"position_ms":15000,"context":null,"updated_at":1795875001000,"listeners":2}"#)
        http.on("DELETE", "/v1/users/ben/session", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        let sessione = try await client.listeningSession(handle: "@Ben")
        #expect(sessione.host.handle == "ben")
        #expect(sessione.track.key == "isrc:TEST00000007")
        #expect(sessione.playing)
        #expect(sessione.positionMs == 15000)
        #expect(sessione.listeners == 2)
        try await client.leaveListeningSession(handle: "ben")
        #expect(http.requests.map { "\($0.httpMethod ?? "") \(FakeTransport.path(of: $0))" } == ["GET /v1/users/ben/session", "DELETE /v1/users/ben/session"])
    }

    @Test func unaSessioneCheNonCeEUnNotFound() async throws {
        http.on("GET", "/v1/users/ben/session", status: 404, json: #"{"error":"not_found","message":"Not found."}"#)
        let client = makeClient(http, token: testToken)
        do {
            _ = try await client.listeningSession(handle: "ben")
            Issue.record("doveva rispondere 404")
        } catch let errore as APIError {
            guard case .notFound = errore else { Issue.record("non è un notFound: \(errore)"); return }
        }
    }

    // MARK: Chi mi ascolta

    @Test func chiMiAscoltaArrivaColPulseEConLElenco() async throws {
        let persona = #"{"user":\#(Self.ben),"since":1795875000000}"#
        let pulse = #"{"notifications":{"items":[],"next_cursor":null},"activity":{"items":[]},"reactions":null,"listeners":{"count":3,"people":[\#(persona)]},"pulse_seconds":120,"presence_seconds":300}"#
        let letto = try JSONDecoder().decode(Pulse.self, from: Data(pulse.utf8))
        #expect(letto.listeners.count == 3, "il numero vero, anche se le persone mandate sono meno")
        #expect(letto.listeners.people.map(\.user.handle) == ["ben"])
        #expect(letto.listeners.people.first?.since.milliseconds == 1795875000000)
        // un server di prima non manda il campo: nessuno
        let vecchio = #"{"notifications":{"items":[],"next_cursor":null},"activity":{"items":[]},"reactions":null,"pulse_seconds":120,"presence_seconds":300}"#
        #expect(try JSONDecoder().decode(Pulse.self, from: Data(vecchio.utf8)).listeners == .none)

        http.on("GET", "/v1/me/listeners", status: 200, json: #"{"count":1,"items":[\#(persona)]}"#)
        let client = makeClient(http, token: testToken)
        let elenco = try await client.myListeners()
        #expect(elenco.count == 1)
        #expect(elenco.people.first?.id == "u-ben", "in GET /v1/me/listeners le persone stanno in items")
    }

    // MARK: Privacy e profilo

    @Test func leDueScelteNuoveSiLeggonoESiMandanoSoloSeCambiano() throws {
        let scelte = #"{"share_listening":"friends","listen_along":"friends_followers","taste_audience":"everyone"}"#
        let p = try JSONDecoder().decode(PrivacySettings.self, from: Data(scelte.utf8))
        #expect(p.listenAlong == .friendsAndFollowers)
        #expect(p.tasteAudience == .everyone)
        // da un server di prima: solo amici, per tutte e due
        let vecchie = try JSONDecoder().decode(PrivacySettings.self, from: Data(#"{"share_listening":"friends"}"#.utf8))
        #expect(vecchie.listenAlong == .friends)
        #expect(vecchie.tasteAudience == .friends)

        let mandata = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PrivacyPatch(listenAlong: .everyone, tasteAudience: .friends))) as? [String: String]
        #expect(mandata == ["listen_along": "everyone", "taste_audience": "friends"])
        let vuota = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PrivacyPatch(songReactions: .off))) as? [String: String]
        #expect(vuota == ["song_reactions": "off"], "quello che non si tocca non parte")
    }

    @Test func ilProfiloDiceSePossoSeguireLaSessione() throws {
        let utente = #"{"id":"u-ben","handle":"ben","display_name":"Ben","created_at":1,"relation":"none","can_listen_along":true,"now_playing":{"track":\#(Self.brano),"playing":true,"position_ms":1000,"updated_at":1795875001000}}"#
        let letto = try JSONDecoder().decode(UserEnvelope<PublicUser>.self, from: Data(#"{"user":\#(utente)}"#.utf8)).user
        #expect(letto.canListenAlong)
        #expect(letto.nowPlaying?.track.key == "isrc:TEST00000007", "anche a chi non è amico, se lo permette")
        let vecchio = try JSONDecoder().decode(UserEnvelope<PublicUser>.self, from: Data(#"{"user":{"id":"u-ben","handle":"ben","display_name":"Ben","created_at":1}}"#.utf8)).user
        #expect(!vecchio.canListenAlong)
    }

    // MARK: Jam: aggiungono solo gli amici

    @Test func soloGliAmiciAggiungono() throws {
        let impostazioni = try JSONDecoder().decode(JamSettings.self, from: Data(#"{"guests_can_add":true,"guests_can_control":false,"only_friends_add":true}"#.utf8))
        #expect(impostazioni == JamSettings(guestsCanAdd: true, guestsCanControl: false, onlyFriendsAdd: true))
        #expect(try JSONDecoder().decode(JamSettings.self, from: Data(#"{"guests_can_add":true}"#.utf8)).onlyFriendsAdd == false, "un server di prima: no")

        let comando = try JSONSerialization.jsonObject(with: JSONEncoder().encode(JamCommand.settings(guestsCanAdd: nil, guestsCanControl: nil, onlyFriendsAdd: true))) as? [String: AnyHashable]
        #expect(comando == ["t": "settings", "only_friends_add": true])
    }

    @Test func chiPuoAggiungereConSoloAmici() throws {
        let raw = stateMessage(rev: 1, serverTime: 1000, host: "host").replacingOccurrences(
            of: #""guests_can_control":false}"#, with: #""guests_can_control":false,"only_friends_add":true}"#)
        let stato = try JSONDecoder().decode(JamState.self, from: Data(raw.utf8))
        #expect(stato.settings.onlyFriendsAdd)
        #expect(stato.canAdd("host"), "chi ospita sempre")
        #expect(stato.canAdd("amico", friendOfHost: true))
        #expect(!stato.canAdd("altro", friendOfHost: false))
        #expect(!stato.canAdd("altro"), "chi non sa se è amico non prova")
    }

    @Test func aprireUnaJamConSoloAmici() async throws {
        http.on("POST", "/v1/jams", status: 201, json: #"{"code":"K7RM2X","host":\#(Self.ben),"settings":{"guests_can_add":true,"guests_can_control":false,"only_friends_add":true},"title":null,"description":"","public":false}"#)
        let client = makeClient(http, token: testToken)
        let creata = try await client.createJam(onlyFriendsAdd: true)
        #expect(creata.settings.onlyFriendsAdd)
        #expect(try body(try #require(http.requests("POST", "/v1/jams").first)) == .object(["only_friends_add": .bool(true)]))
    }
}
