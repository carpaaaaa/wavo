import Foundation
import Testing
@testable import PlayerCloud

/// Il controllo periodico (`GET /v1/me/pulse`): una risposta sola con notifiche, amici in ascolto e tempi.
@Suite struct PulseTests {
    @Test func leggeNotificheAmiciETempi() async throws {
        let http = FakeTransport()
        let notifiche = String(decoding: try fixture("notifications_jam"), as: UTF8.self)
        let amici = String(decoding: try fixture("activity"), as: UTF8.self)
        http.on("GET", "/v1/me/pulse", json: #"{"notifications":\#(notifiche),"activity":\#(amici),"pulse_seconds":120,"presence_seconds":300}"#)
        let pulse = try await makeClient(http, token: testToken).pulse()
        #expect(pulse.pulseSeconds == 120)
        #expect(pulse.presenceSeconds == 300)
        #expect(!pulse.notifications.items.isEmpty)
        #expect(!pulse.activity.isEmpty)
        let richiesta = try #require(http.requests("GET", "/v1/me/pulse").first)
        #expect(richiesta.url?.query?.contains("limit=20") == true)
    }

    @Test func senzaTempiValgonoQuelliDiBase() async throws {
        let http = FakeTransport()
        http.on("GET", "/v1/me/pulse", json: #"{"notifications":{"items":[],"next_cursor":null,"unread":0},"activity":{"items":[]}}"#)
        let pulse = try await makeClient(http, token: testToken).pulse()
        #expect(pulse.pulseSeconds == 120)
        #expect(pulse.presenceSeconds == 300)
    }

    @Test func ilReporterPrendeIlTempoDelServer() async {
        let reporter = PresenceReporter(client: makeClient(FakeTransport(), token: testToken))
        #expect(await reporter.heartbeat == 30)
        await reporter.setHeartbeat(300)
        #expect(await reporter.heartbeat == 300)
        await reporter.setHeartbeat(1)
        #expect(await reporter.heartbeat == 5, "mai sotto la distanza minima fra due chiamate")
    }
}

/// Collegare e scollegare Google all'account aperto.
@Suite struct GoogleLinkTests {
    @Test func collegaEScollega() async throws {
        let http = FakeTransport()
        http.on("POST", "/v1/me/google/link/start", json: #"{"url":"https://accounts.google.com/o/oauth2/v2/auth?state=x"}"#)
        http.on("POST", "/v1/me/google/link/finish", json: #"{"google":true}"#)
        http.on("DELETE", "/v1/me/google", status: 204)
        let client = makeClient(http, token: testToken)
        let attempt = try await client.startGoogleLink(returnPort: 53130)
        #expect(attempt.kind == .link)
        let start = try body(try #require(http.requests("POST", "/v1/me/google/link/start").first))
        #expect(start["return_port"] == .number(53130))
        try await client.finishGoogleLink(ticket: "atk_abcdefghijklmnopqrstuvwxyz234567", verifier: attempt.verifier)
        try await client.unlinkGoogle()
        #expect(http.requests("DELETE", "/v1/me/google").count == 1)
    }

    @Test func ilProfiloDiceSeGoogleECollegato() throws {
        let base = String(decoding: try fixture("me"), as: UTF8.self)
        let con = base.replacingOccurrences(of: #""has_password":"#, with: #""google":true,"has_password":"#)
        #expect(try JSONDecoder().decode(MeWrapper.self, from: Data(con.utf8)).user.googleConnected == true)
        #expect(try JSONDecoder().decode(MeWrapper.self, from: Data(base.utf8)).user.googleConnected == false)
    }

    private struct MeWrapper: Decodable { var user: PrivateUser }
}
