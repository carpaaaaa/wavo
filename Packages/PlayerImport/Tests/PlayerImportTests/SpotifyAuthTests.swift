import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerImport
#if canImport(CryptoKit)
import CryptoKit
#endif

@Suite struct SpotifyAuthTests {
    let auth = SpotifyAuth(clientID: "my-own-client-id", redirectURI: "player-test://callback/spotify")

    func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(UInt($0), radix: 16).leftPadded(2) }.joined()
    }

    // MARK: PKCE

    @Test func sfidaS256ConIlVettoreDellaRFC() {
        // RFC 7636, appendice B
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func verificatoreCasualeEAmmesso() {
        let first = PKCE.makeVerifier(), second = PKCE.makeVerifier()
        #expect(first != second && first.count == 64)
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        #expect(first.allSatisfy { allowed.contains($0) })
        #expect(PKCE.makeState() != PKCE.makeState())
        #expect(PKCE.base64URL(Data([0xfb, 0xff, 0xfe])) == "-__-")
    }

    @Test func sha256ScrittoAManoConIVettoriNoti() {
        #expect(hex(PureSHA256.hash([])) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(PureSHA256.hash(Array("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(hex(PureSHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        // un milione di «a»
        #expect(hex(PureSHA256.hash([UInt8](repeating: 0x61, count: 1_000_000))) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        // la sfida PKCE esce uguale anche passando dal calcolo scritto a mano
        let digest = PureSHA256.hash(Array("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk".utf8))
        #expect(PKCE.base64URL(Data(digest)) == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    #if canImport(CryptoKit)
    @Test func sha256ScrittoAManoUgualeAQuelloDiSistema() {
        // tutte le lunghezze attorno ai confini di blocco
        for length in Array(0...130) + [255, 256, 257, 1000] {
            let message = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
            #expect(PureSHA256.hash(message) == Array(SHA256.hash(data: Data(message))), "length \(length)")
        }
    }
    #endif

    // MARK: Il giro di autorizzazione

    @Test func indirizzoDiConsenso() throws {
        let request = try #require(auth.makeRequest(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "state-123"))
        let components = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https" && components.host == "accounts.spotify.com" && components.path == "/authorize")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items == [
            "client_id": "my-own-client-id", "response_type": "code", "redirect_uri": "player-test://callback/spotify",
            "code_challenge_method": "S256", "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            "scope": "playlist-read-private playlist-read-collaborative user-library-read user-follow-read", "state": "state-123",
        ])
        // l'indirizzo di ritorno viaggia codificato per intero
        #expect(request.url.absoluteString.contains("redirect_uri=player-test%3A%2F%2Fcallback%2Fspotify"))
        #expect(request.url.absoluteString.contains("scope=playlist-read-private%20playlist-read-collaborative"))
        #expect(request.verifier == "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk" && request.state == "state-123")
        // solo permessi di lettura
        #expect(SpotifyAuth.readScopes.allSatisfy { $0.contains("read") })
    }

    @Test func codiceDalRitorno() throws {
        let good = try #require(URL(string: "player-test://callback/spotify?code=AQD-abc_123&state=state-123"))
        #expect(try auth.code(fromCallback: good, expectedState: "state-123") == "AQD-abc_123")
        #expect(throws: ImportError.oauth("the answer does not belong to this request")) {
            _ = try auth.code(fromCallback: good, expectedState: "another")
        }
        let denied = try #require(URL(string: "player-test://callback/spotify?error=access_denied&state=state-123"))
        #expect(throws: ImportError.oauth("access was not granted")) { _ = try auth.code(fromCallback: denied, expectedState: "state-123") }
        let empty = try #require(URL(string: "player-test://callback/spotify?state=state-123"))
        #expect(throws: ImportError.oauth("the answer carries no code")) { _ = try auth.code(fromCallback: empty, expectedState: "state-123") }
    }

    @Test func scambioDelCodice() async throws {
        let http = FakeHTTP()
        http.on("https://accounts.spotify.com/api/token", .json("""
        {"access_token":"access-1","token_type":"Bearer","scope":"playlist-read-private user-library-read","expires_in":3600,"refresh_token":"refresh-1"}
        """))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let token = try await auth.exchange(code: "AQD abc/+", verifier: "the-verifier", http: http, identity: testIdentity, now: now)
        #expect(token == SpotifyToken(accessToken: "access-1", refreshToken: "refresh-1", expiresAt: now.addingTimeInterval(3600),
                                      scope: "playlist-read-private user-library-read"))
        #expect(!token.isExpired(at: now) && token.isExpired(at: now.addingTimeInterval(3550)))

        let request = try #require(http.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        // nessun segreto: nella richiesta ci sono solo l'identificativo dell'app e il verificatore
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body == "grant_type=authorization_code&code=AQD%20abc%2F%2B&redirect_uri=player-test%3A%2F%2Fcallback%2Fspotify"
                + "&client_id=my-own-client-id&code_verifier=the-verifier")
    }

    @Test func rinnovo() async throws {
        let http = FakeHTTP()
        // la risposta non porta un nuovo codice di rinnovo: resta quello vecchio
        http.on("https://accounts.spotify.com/api/token", .json("{\"access_token\":\"access-2\",\"token_type\":\"Bearer\",\"expires_in\":1800}"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let old = SpotifyToken(accessToken: "access-1", refreshToken: "refresh-1", expiresAt: now)
        let fresh = try await auth.refresh(old, http: http, identity: testIdentity, now: now)
        #expect(fresh.accessToken == "access-2" && fresh.refreshToken == "refresh-1" && fresh.expiresAt == now.addingTimeInterval(1800))
        let body = String(decoding: http.requests[0].httpBody ?? Data(), as: UTF8.self)
        #expect(body == "grant_type=refresh_token&refresh_token=refresh-1&client_id=my-own-client-id")

        await #expect(throws: ImportError.unauthorized) {
            _ = try await auth.refresh(SpotifyToken(accessToken: "x", expiresAt: now), http: http, identity: testIdentity)
        }
    }

    @Test func erroreDelServizioDiAccesso() async throws {
        let http = FakeHTTP()
        http.on("https://accounts.spotify.com/api/token", .json("{\"error\":\"invalid_grant\",\"error_description\":\"Invalid authorization code\"}", status: 400))
        await #expect(throws: ImportError.oauth("invalid_grant: Invalid authorization code")) {
            _ = try await auth.exchange(code: "bad", verifier: "v", http: http, identity: testIdentity)
        }
    }

    @Test func sessioneRinnovaAllaScadenza() async throws {
        let http = FakeHTTP()
        http.on("https://accounts.spotify.com/api/token", .json("{\"access_token\":\"access-2\",\"expires_in\":3600}"))
        let saved = Saved()
        let expired = SpotifyToken(accessToken: "access-1", refreshToken: "refresh-1", expiresAt: Date().addingTimeInterval(-10))
        let session = SpotifySession(auth: auth, token: expired, http: http, identity: testIdentity) { await saved.set($0) }
        #expect(try await session.accessToken(forceRefresh: false) == "access-2")
        // ancora buono: nessuna nuova richiesta
        #expect(try await session.accessToken(forceRefresh: false) == "access-2")
        #expect(http.requests.count == 1)
        #expect(await saved.token?.accessToken == "access-2")
        #expect(await session.token.refreshToken == "refresh-1")
    }
}

private actor Saved {
    var token: SpotifyToken?
    func set(_ token: SpotifyToken) { self.token = token }
}

private extension String {
    func leftPadded(_ width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
