import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud

@Suite struct PaginationTests {
    private func playlistPage(_ names: [String], next: String?) -> String {
        let items = names.map { name in
            #"{"id":"\#(name)","name":"\#(name)","description":"","visibility":"private","collaborative":false,"accent":null,"cover":null,"owner":{"id":"u","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"item_count":0,"followers":0,"role":"owner","pinned":false,"created_at":1,"updated_at":2}"#
        }.joined(separator: ",")
        return #"{"items":[\#(items)],"next_cursor":\#(next.map { "\"\($0)\"" } ?? "null")}"#
    }

    @Test func tutteLePagineInFila() async throws {
        let http = FakeTransport()
        http.on("GET", "/v1/playlists", json: playlistPage(["a", "b"], next: "c1"))
        http.on("GET", "/v1/playlists", json: playlistPage(["c", "d"], next: "c2"))
        http.on("GET", "/v1/playlists", json: playlistPage(["e"], next: nil))
        let client = makeClient(http, token: testToken)
        let all = try await Pagination.collect { cursor in try await client.playlists(cursor: cursor, limit: 2) }
        #expect(all.map(\.id) == ["a", "b", "c", "d", "e"])
        // La prima senza cursore, poi quello ricevuto, così com'è.
        #expect(http.requests.map { FakeTransport.query(of: $0)["cursor"] } == [nil, "c1", "c2"])
        #expect(http.requests.allSatisfy { FakeTransport.query(of: $0)["limit"] == "2" })
    }

    @Test func siFermaAlMassimoChiesto() async throws {
        let http = FakeTransport()
        http.on("GET", "/v1/playlists", json: playlistPage(["a", "b"], next: "c1"))
        http.on("GET", "/v1/playlists", json: playlistPage(["c", "d"], next: "c2"))
        let client = makeClient(http, token: testToken)
        let some = try await Pagination.collect(maxItems: 3) { cursor in try await client.playlists(cursor: cursor) }
        #expect(some.map(\.id) == ["a", "b", "c"])
        #expect(http.requests.count == 2)
    }

    @Test func unCursoreCheNonAvanzaNonGiraPerSempre() async throws {
        let http = FakeTransport()
        http.on("GET", "/v1/playlists", json: playlistPage(["a"], next: "fermo"))
        let client = makeClient(http, token: testToken)
        let all = try await Pagination.collect { cursor in try await client.playlists(cursor: cursor) }
        #expect(all.map(\.id) == ["a", "a"])
        #expect(http.requests.count == 2)
    }

    @Test func pagineUnaAllaVolta() async throws {
        let http = FakeTransport()
        http.on("GET", "/v1/playlists", json: playlistPage(["a"], next: "c1"))
        http.on("GET", "/v1/playlists", json: playlistPage(["b"], next: nil))
        let client = makeClient(http, token: testToken)
        var sizes: [Int] = []
        for try await page in Pagination.pages({ cursor in try await client.playlists(cursor: cursor) }) {
            sizes.append(page.items.count)
        }
        #expect(sizes == [1, 1])
    }

    @Test func unErroreAMetàArrivaAChiLegge() async throws {
        let http = FakeTransport()
        http.on("GET", "/v1/playlists", json: playlistPage(["a"], next: "c1"))
        http.fail("GET", "/v1/playlists")
        let client = makeClient(http, token: testToken)
        await #expect(throws: APIError.networkDown(.notConnectedToInternet)) {
            _ = try await Pagination.collect { cursor in try await client.playlists(cursor: cursor) }
        }
    }

    @Test func playlistInteraECambiDellaLibreria() async throws {
        let http = FakeTransport()
        try http.on("GET", "/v1/playlists/p1", fixture: "playlist_get_page")
        try http.on("GET", "/v1/playlists/p1", fixture: "playlist_get")
        let client = makeClient(http, token: testToken)
        let whole = try await client.fullPlaylist(id: "p1")
        // Due brani dalla prima pagina e tre dalla seconda (le risposte salvate sono due letture della stessa playlist).
        #expect(whole.items.count == 5)
        #expect(whole.nextCursor == nil)
        #expect(FakeTransport.query(of: http.requests[1])["cursor"] == "WzEwMjQsInJvdHhiZGkyY2g2Y2F0cG1xZGNlIl0")

        try http.on("GET", "/v1/library", fixture: "library_page")
        try http.on("GET", "/v1/library", fixture: "library_since")
        let changes = try await client.libraryChanges(since: ServerTime(milliseconds: 5))
        #expect(changes.entries.count == 3)
        // Il prossimo `since` è l'ultimo `updated_at` ricevuto.
        #expect(changes.since?.milliseconds == 1_795_769_582_234)
        #expect(FakeTransport.query(of: http.requests[2])["since"] == "5")

        // Niente di cambiato: si riparte da dove si era.
        let quiet = FakeTransport()
        quiet.on("GET", "/v1/library", json: #"{"items":[],"next_cursor":null}"#)
        let none = try await makeClient(quiet, token: testToken).libraryChanges(since: ServerTime(milliseconds: 9))
        #expect(none.entries.isEmpty)
        #expect(none.since?.milliseconds == 9)
    }
}

@Suite struct PKCETests {
    @Test func sha256SuVettoriNoti() {
        // FIPS 180-4, esempi ufficiali.
        #expect(SHA256.hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256.hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        // Un milione di «a»: tanti blocchi di fila.
        #expect(SHA256.hex(Data(repeating: 0x61, count: 1_000_000)) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        // Le lunghezze attorno al bordo del riempimento (55, 56 e 64 byte).
        #expect(SHA256.hex(Data(repeating: 0x61, count: 55)) == "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318")
        #expect(SHA256.hex(Data(repeating: 0x61, count: 56)) == "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a")
        #expect(SHA256.hex(Data(repeating: 0x61, count: 64)) == "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb")
    }

    @Test func challengeDelVettoreDiPKCE() {
        // RFC 7636, appendice B.
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(Base64URL.encode([0xfb, 0xff, 0xfe]) == "-__-")
        #expect(Base64URL.encode([0x00]) == "AA")
    }

    @Test func segretoNuovoHaLaFormaCheVuoleIlServer() {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var all: Set<String> = []
        for _ in 0..<50 {
            let pkce = PKCE()
            #expect(pkce.verifier.count == 43)
            #expect(pkce.verifier.allSatisfy { allowed.contains($0) })
            #expect(pkce.challenge.count == 43)
            #expect(pkce.challenge.allSatisfy { allowed.contains($0) })
            all.insert(pkce.verifier)
        }
        #expect(all.count == 50)
    }
}

@Suite struct DiscordTests {
    private let http = FakeTransport()
    private let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
    private let ticket = "atk_abcdefghijklmnopqrstuvwxyz234567"

    @Test func indirizzoDiPartenza() {
        let attempt = makeClient(http).startDiscordSignIn(pkce: pkce)
        #expect(attempt.kind == .signIn)
        #expect(attempt.verifier == pkce.verifier)
        let components = URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)
        #expect(components?.scheme == "https")
        #expect(components?.host == "server.test")
        #expect(components?.path == "/v1/auth/discord/start")
        #expect(components?.queryItems?.first { $0.name == "challenge" }?.value == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(components?.queryItems?.first { $0.name == "device" }?.value == testIdentity.device)
        // Nessuna richiesta parte: l'indirizzo lo apre il browser.
        #expect(http.requests.isEmpty)
        // Il segreto non sta mai nell'indirizzo.
        #expect(!attempt.url.absoluteString.contains(pkce.verifier))
    }

    @Test func indirizzoDiPartenzaGoogle() {
        let attempt = makeClient(http).startGoogleSignIn(pkce: pkce)
        #expect(attempt.kind == .signIn)
        let components = URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)
        #expect(components?.path == "/v1/auth/google/start")
        #expect(components?.queryItems?.first { $0.name == "challenge" }?.value == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(components?.queryItems?.first { $0.name == "device" }?.value == testIdentity.device)
        #expect(http.requests.isEmpty)
        #expect(!attempt.url.absoluteString.contains(pkce.verifier))
    }

    @Test func indirizzoDiRitorno() throws {
        #expect(try DiscordCallback.parse(URL(string: "lettore://accesso?ticket=\(ticket)")!) == .signIn(ticket: ticket))
        #expect(try DiscordCallback.parse(URL(string: "lettore://discord?ticket=\(ticket)")!) == .link(ticket: ticket))
        #expect(try DiscordCallback.parse(URL(string: "LETTORE://accesso?ticket=\(ticket)&altro=1")!, scheme: "lettore") == .signIn(ticket: ticket))
        #expect(try DiscordCallback.parse(URL(string: "lettore:///accesso?ticket=\(ticket)")!) == .signIn(ticket: ticket))
        #expect(try DiscordCallback.parse(URL(string: "lettore:discord?ticket=\(ticket)")!) == .link(ticket: ticket))

        #expect(throws: DiscordCallback.ParseError.notACallback) { try DiscordCallback.parse(URL(string: "altro://accesso?ticket=\(ticket)")!, scheme: "lettore") }
        #expect(throws: DiscordCallback.ParseError.notACallback) { try DiscordCallback.parse(URL(string: "lettore://playlist/abc")!) }
        #expect(throws: DiscordCallback.ParseError.missingTicket) { try DiscordCallback.parse(URL(string: "lettore://accesso")!) }
        #expect(throws: DiscordCallback.ParseError.missingTicket) { try DiscordCallback.parse(URL(string: "lettore://accesso?ticket=tkt_abc")!) }
        #expect(throws: DiscordCallback.ParseError.missingTicket) { try DiscordCallback.parse(URL(string: "lettore://accesso?ticket=atk_TROPPOCORTO")!) }
        // La vecchia forma senza biglietto non collega più niente.
        #expect(throws: DiscordCallback.ParseError.missingTicket) { try DiscordCallback.parse(URL(string: "lettore://accesso?discord=linked")!) }
    }

    @Test func scambioDelBiglietto() async throws {
        // La risposta di un accesso, più il campo che solo lo scambio aggiunge.
        let opened = String(decoding: try fixture("login_handle"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        http.on("POST", "/v1/auth/exchange", json: String(opened.dropLast()) + #","needs_handle_review":true}"#)
        let store = InMemorySessionStore()
        let client = makeClient(http, store: store)
        let log = SessionLog()
        await client.setDelegate(log)
        let attempt = client.startDiscordSignIn(pkce: pkce)

        let result = try await client.finishDiscordSignIn(callback: URL(string: "lettore://accesso?ticket=\(ticket)")!, attempt: attempt, scheme: "lettore")
        #expect(result.user.handle == "ada19629")
        #expect(result.needsHandleReview)
        let request = try #require(http.last)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(try body(request) == .object(["ticket": .string(ticket), "verifier": .string(pkce.verifier), "device": .string(testIdentity.device)]))
        #expect(store.load()?.hasPrefix("ses_") == true)
        #expect(log.kinds == ["in:ada19629"])
    }

    @Test func bigliettoScadutoNonToccaLaSessione() async throws {
        try http.on("POST", "/v1/auth/exchange", status: 401, fixture: "exchange")
        let store = InMemorySessionStore(token: testToken)
        let client = makeClient(http, store: store)
        do {
            try await client.exchangeDiscordTicket(ticket, verifier: pkce.verifier)
            Issue.record("doveva fallire")
        } catch APIError.invalidTicket(let failure) {
            #expect(failure.status == 401)
        }
        #expect(store.load() == testToken)
    }

    @Test func ritornoDelGiroSbagliato() async throws {
        let client = makeClient(http, token: testToken)
        let attempt = client.startDiscordSignIn(pkce: pkce)
        await #expect(throws: DiscordCallback.ParseError.unexpectedKind) {
            _ = try await client.finishDiscordSignIn(callback: URL(string: "lettore://discord?ticket=\(ticket)")!, attempt: attempt)
        }
        await #expect(throws: DiscordCallback.ParseError.unexpectedKind) {
            _ = try await client.finishDiscordLink(callback: URL(string: "lettore://discord?ticket=\(ticket)")!, attempt: attempt)
        }
        #expect(http.requests.isEmpty)
    }

    @Test func collegamentoAUnAccountAperto() async throws {
        try http.on("GET", "/v1/me", fixture: "me")
        http.on("POST", "/v1/me/discord/link/start", json: #"{"url":"https://discord.com/oauth2/authorize?response_type=code&client_id=1&scope=identify+email&state=abc.def"}"#)
        http.on("POST", "/v1/me/discord/link/finish", json: #"{"discord":{"username":"ada_d"}}"#)
        http.on("DELETE", "/v1/me/discord", status: 204, json: "")
        let client = makeClient(http, token: testToken)
        _ = try await client.me()

        let attempt = try await client.startDiscordLink(pkce: pkce)
        #expect(attempt.kind == .link)
        #expect(attempt.url.host == "discord.com")
        #expect(attempt.verifier == pkce.verifier)
        let start = try #require(http.last)
        #expect(start.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")
        #expect(try body(start) == .object(["challenge": .string("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")]))

        let account = try await client.finishDiscordLink(callback: URL(string: "lettore://discord?ticket=\(ticket)")!, attempt: attempt)
        #expect(account.username == "ada_d")
        let finish = try #require(http.last)
        #expect(FakeTransport.path(of: finish) == "/v1/me/discord/link/finish")
        #expect(finish.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")
        #expect(try body(finish) == .object(["ticket": .string(ticket), "verifier": .string(pkce.verifier)]))
        #expect(await client.currentUser?.discord?.username == "ada_d")

        try await client.unlinkDiscord()
        #expect(http.last?.httpMethod == "DELETE")
        #expect(await client.currentUser?.discord == nil)
    }

    @Test func collegamentoRifiutato() async throws {
        http.on("POST", "/v1/me/discord/link/finish", status: 400, json: #"{"error":"invalid_ticket","message":"Missing, used or expired ticket."}"#)
        http.on("POST", "/v1/me/discord/link/finish", status: 409, json: #"{"error":"discord_taken","message":"This Discord account is connected to another account."}"#)
        try http.on("POST", "/v1/me/discord/link/start", status: 404, fixture: "discord_link")
        http.on("DELETE", "/v1/me/discord", status: 409, json: #"{"error":"last_sign_in_method","message":"x"}"#)
        let client = makeClient(http, token: testToken)
        do {
            try await client.finishDiscordLink(ticket: ticket, verifier: pkce.verifier)
            Issue.record("doveva fallire")
        } catch APIError.invalidTicket(let failure) {
            // 400 e non 401: la sessione è buona, è il biglietto che non vale.
            #expect(failure.status == 400)
        }
        do {
            try await client.finishDiscordLink(ticket: ticket, verifier: pkce.verifier)
            Issue.record("doveva fallire")
        } catch let error as APIError {
            #expect(error.code == "discord_taken")
            #expect(error.status == 409)
        }
        do {
            _ = try await client.startDiscordLink()
            Issue.record("doveva fallire")
        } catch APIError.notConfigured {}
        do {
            try await client.unlinkDiscord()
            Issue.record("doveva fallire")
        } catch let error as APIError {
            #expect(error.code == "last_sign_in_method")
        }
        #expect(await client.isSignedIn)
    }
}
