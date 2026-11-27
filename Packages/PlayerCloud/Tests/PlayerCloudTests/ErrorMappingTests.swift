import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud

/// Dal corpo e dallo stato di un rifiuto all'errore col suo caso. I corpi sono quelli veri del server.
@Suite struct ErrorMappingTests {
    private func error(_ name: String, status: Int, headers: [String: String] = [:]) throws -> APIError {
        let response = try #require(HTTPURLResponse(url: testBase, statusCode: status, httpVersion: nil, headerFields: headers))
        return APIError.from(data: try fixture(name), response: response)
    }

    private func error(json: String, status: Int, headers: [String: String] = [:]) throws -> APIError {
        let response = try #require(HTTPURLResponse(url: testBase, statusCode: status, httpVersion: nil, headerFields: headers))
        return APIError.from(data: Data(json.utf8), response: response)
    }

    @Test func emailNonVerificataPortaLEmail() throws {
        let error = try error("login_unverified", status: 403)
        guard case .emailNotVerified(let email, let failure) = error else {
            Issue.record("caso sbagliato: \(error)")
            return
        }
        #expect(email == "dora19629@example.com")
        #expect(failure.code == "email_not_verified")
        #expect(failure.status == 403)
        #expect(failure.message == "Confirm your email address first: we sent you a code.")
        #expect(error.code == "email_not_verified")
        #expect(error.status == 403)
        #expect(error.errorDescription == failure.message)
    }

    @Test func codiciECredenziali() throws {
        guard case .invalidCode = try error("verify_wrong", status: 400) else { Issue.record("invalid_code"); return }
        guard case .invalidCredentials(let failure) = try error("login_wrong", status: 401) else { Issue.record("invalid_credentials"); return }
        // Un 401 che non è `unauthorized` non è una sessione scaduta.
        #expect(failure.status == 401)
        guard case .invalidTicket = try error("exchange", status: 401) else { Issue.record("invalid_ticket"); return }
        guard case .invalidTicket(let link) = try error(json: #"{"error":"invalid_ticket","message":"Missing, used or expired ticket."}"#, status: 400) else {
            Issue.record("invalid_ticket 400")
            return
        }
        #expect(link.status == 400)
    }

    @Test func handle() throws {
        guard case .handleTaken(let taken) = try error("signup_taken", status: 409) else { Issue.record("handle_taken"); return }
        #expect(taken.status == 409)
        guard case .handleReserved = try error("signup_reserved", status: 400) else { Issue.record("handle_reserved"); return }
        guard case .handleInvalid = try error("signup_invalid", status: 400) else { Issue.record("invalid_handle"); return }
        guard case .emailTaken = try error(json: #"{"error":"email_taken","message":"x"}"#, status: 409) else { Issue.record("email_taken"); return }
    }

    @Test func troppeRichieste() throws {
        let limited = try error(json: #"{"error":"rate_limited","message":"Too many requests: try again shortly."}"#, status: 429, headers: ["Retry-After": "60"])
        guard case .rateLimited(let retryAfter, let failure) = limited else { Issue.record("rate_limited"); return }
        #expect(retryAfter == 60)
        #expect(failure.retryAfter == 60)
        #expect(limited.isTransient)

        // I blocchi dopo troppi tentativi e il limite dei cambi di handle non dicono quando riprovare.
        guard case .rateLimited(let none, let attempts) = try error(json: #"{"error":"too_many_attempts","message":"x"}"#, status: 429) else {
            Issue.record("too_many_attempts")
            return
        }
        #expect(none == nil)
        #expect(attempts.code == "too_many_attempts")
        guard case .rateLimited(_, let handle) = try error(json: #"{"error":"handle_change_limit","message":"x"}"#, status: 429) else {
            Issue.record("handle_change_limit")
            return
        }
        #expect(handle.code == "handle_change_limit")
    }

    @Test func sessioneNonTrovataVietatoENonAcceso() throws {
        guard case .unauthorized = try error("unauthorized", status: 401) else { Issue.record("unauthorized"); return }
        guard case .notFound(let missing) = try error("user_404", status: 404) else { Issue.record("not_found"); return }
        #expect(missing.message == "No one has this handle.")
        guard case .notFound(let item) = try error(json: #"{"error":"item_not_found","message":"x"}"#, status: 404) else { Issue.record("item_not_found"); return }
        #expect(item.code == "item_not_found")
        guard case .forbidden(let owner) = try error("playlist_forbidden", status: 403) else { Issue.record("forbidden"); return }
        #expect(owner.code == "forbidden")
        guard case .forbidden(let admin) = try error("admin_badge", status: 403) else { Issue.record("forbidden admin"); return }
        #expect(admin.message == "Only administrators can do this.")
        guard case .forbidden(let closed) = try error(json: #"{"error":"requests_closed","message":"x"}"#, status: 403) else { Issue.record("requests_closed"); return }
        #expect(closed.code == "requests_closed")
        guard case .notConfigured = try error("discord_link", status: 404) else { Issue.record("not_configured"); return }
    }

    @Test func troppoGrande() throws {
        guard case .payloadTooLarge(let body) = try error(json: #"{"error":"too_large","message":"The request body is too large."}"#, status: 413) else {
            Issue.record("too_large")
            return
        }
        #expect(body.status == 413)
        guard case .payloadTooLarge(let snapshot) = try error(json: #"{"error":"snapshot_too_large","message":"x"}"#, status: 400) else {
            Issue.record("snapshot_too_large")
            return
        }
        #expect(snapshot.code == "snapshot_too_large")
    }

    @Test func tuttoIlRestoTieneIlCodice() throws {
        let theme = try error("patch_bad", status: 400)
        guard case .server(let failure) = theme else { Issue.record("server"); return }
        #expect(failure.code == "invalid_theme")
        #expect(failure.message == "theme.colors must be a list of 1 to 3 colors.")
        #expect(theme.isTransient == false)
        guard case .server(let image) = try error("image_invalid", status: 400) else { Issue.record("invalid_image"); return }
        #expect(image.code == "invalid_image")

        // I campi in più restano nei dettagli: qui il codice della stanza già aperta.
        let hosting = try error("jam_again", status: 409)
        #expect(hosting.code == "already_hosting")
        #expect(hosting.hostedJamCode == "T9UKK8")
        #expect(hosting.failure?.details == ["code": .string("T9UKK8")])
        #expect(theme.hostedJamCode == nil)

        let broken = try error(json: #"{"error":"server_error","message":"Internal server error: try again later."}"#, status: 500)
        #expect(broken.isTransient)
    }

    @Test func rispostaCheNonÈDelServer() throws {
        let html = try error(json: "<html>502 Bad Gateway</html>", status: 502)
        guard case .invalidResponse(let status, let reason) = html else { Issue.record("invalid_response"); return }
        #expect(status == 502)
        #expect(reason.contains("Bad Gateway"))
        #expect(html.isTransient)
        #expect(html.code == nil)
        guard case .invalidResponse(404, "empty body") = try error(json: "", status: 404) else { Issue.record("empty"); return }
    }

    @Test func reteGiù() {
        #expect(APIError.from(transport: URLError(.notConnectedToInternet)) as? APIError == .networkDown(.notConnectedToInternet))
        #expect(APIError.from(transport: URLError(.timedOut)) as? APIError == .networkDown(.timedOut))
        #expect((APIError.from(transport: URLError(.timedOut)) as? APIError)?.isTransient == true)
        // Un lavoro annullato non è un errore di rete.
        #expect(APIError.from(transport: URLError(.cancelled)) is CancellationError)
        #expect(APIError.from(transport: CancellationError()) is CancellationError)
        #expect(APIError.networkDown(.timedOut).code == nil)
        #expect(APIError.notSignedIn.status == nil)
    }

    @Test func gliErroriArrivanoDalleChiamate() async throws {
        let http = FakeTransport()
        try http.on("POST", "/v1/auth/login", status: 403, fixture: "login_unverified")
        http.fail("GET", "/v1/handles/check")
        http.on("GET", "/v1/users/ada", status: 200, json: #"{"user":"non è un utente"}"#)
        http.on("PUT", "/v1/me/avatar", status: 413, json: #"{"error":"too_large","message":"The request body is too large."}"#)
        let client = makeClient(http, token: testToken)

        await #expect(throws: APIError.self) { try await client.login("dora", password: "password-lunga") }
        do {
            try await client.login("dora", password: "password-lunga")
        } catch APIError.emailNotVerified(let email, _) {
            #expect(email == "dora19629@example.com")
        }
        await #expect(throws: APIError.networkDown(.notConnectedToInternet)) { _ = try await client.checkHandle("ada") }
        do {
            _ = try await client.user(handle: "ada")
            Issue.record("doveva fallire")
        } catch APIError.invalidResponse(let status, _) {
            #expect(status == 200)
        }
        do {
            _ = try await client.uploadProfileImage(.avatar, data: Data(count: 10), contentType: "image/png")
            Issue.record("doveva fallire")
        } catch APIError.payloadTooLarge(let failure) {
            #expect(failure.status == 413)
        }
        // Nessuno di questi rifiuti tocca la sessione.
        #expect(await client.isSignedIn)
    }
}

@Test func ilLimiteAiCambiDiNomeNonPassaDaSolo() {
    let limite = APIError.rateLimited(retryAfter: nil, APIFailure(code: "handle_change_limit", status: 429, message: "x"))
    let troppe = APIError.rateLimited(retryAfter: 3, APIFailure(code: "rate_limited", status: 429, message: "x"))
    #expect(!limite.isTransient)
    #expect(troppe.isTransient)
}
