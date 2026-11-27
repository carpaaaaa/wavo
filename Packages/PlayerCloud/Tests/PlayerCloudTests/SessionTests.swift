import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud

/// Raccoglie gli eventi di sessione di un client, da un delegato o da un flusso.
final class SessionLog: APIClientDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [SessionEvent] = []

    func apiClient(_ client: APIClient, sessionDidChange event: SessionEvent) {
        add(event)
    }

    func add(_ event: SessionEvent) {
        lock.lock()
        log.append(event)
        lock.unlock()
    }

    var events: [SessionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return log
    }

    /// Solo il tipo dell'evento, per confronti corti.
    var kinds: [String] {
        events.map { event in
            switch event {
            case .signedIn(let user): return "in:\(user.handle)"
            case .signedOut: return "out"
            case .expired: return "expired"
            }
        }
    }
}

@Suite struct SessionStoreTests {
    @Test func inMemoria() {
        let store = InMemorySessionStore()
        #expect(store.load() == nil)
        store.save(testToken)
        #expect(store.load() == testToken)
        store.clear()
        #expect(store.load() == nil)
        #expect(InMemorySessionStore(token: "x").load() == "x")
    }

    @Test func suFileConPermessiStretti() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSessionStore(directory: directory)
        // La cartella non esiste ancora: leggere non la crea e non fallisce.
        #expect(try store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))

        try store.save(testToken)
        #expect(try store.load() == testToken)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect((folder[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        // Un'altra istanza sulla stessa cartella trova lo stesso token: è questo che sopravvive al riavvio.
        #expect(try FileSessionStore(directory: directory).load() == testToken)

        // Sovrascrivere resta atomico e stretto, e non lascia file di passaggio.
        try store.save("ses_secondo")
        #expect(try store.load() == "ses_secondo")
        #expect((try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["session"])

        try store.clear()
        #expect(try store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        // Togliere due volte non è un errore.
        try store.clear()
    }

    @Test func permessiAllargatiTornanoStretti() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileSessionStore(directory: directory, fileName: "token")
        try store.save(testToken)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.fileURL.path)
        #expect(try store.load() == testToken)
        #expect((try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test func fileVuotoValeComeNiente() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = FileSessionStore(directory: directory)
        try Data(" \n".utf8).write(to: store.fileURL)
        #expect(try store.load() == nil)
        try Data("  \(testToken)\n".utf8).write(to: store.fileURL)
        #expect(try store.load() == testToken)
    }
}

@Suite struct SessionTests {
    private let http = FakeTransport()

    @Test func registrazioneVerificaESessioneSalvata() async throws {
        try http.on("POST", "/v1/auth/signup", status: 202, fixture: "signup_ada")
        try http.on("POST", "/v1/auth/verify", fixture: "verify_ada")
        let store = InMemorySessionStore()
        let client = makeClient(http, store: store)
        let log = SessionLog()
        await client.setDelegate(log)

        let pending = try await client.signUp(email: "ada19629@example.com", password: "password-lunga-1", handle: "ada19629")
        // La registrazione da sola non apre niente.
        #expect(await client.isSignedIn == false)
        #expect(store.load() == nil)

        let user = try await client.verify(email: pending.email, code: try #require(pending.devCode))
        #expect(user.handle == "ada19629")
        #expect(try body(try #require(http.last)) == .object(["email": .string("ada19629@example.com"), "code": .string(try #require(pending.devCode)),
                                                               "device": .string(testIdentity.device)]))
        #expect(store.load()?.hasPrefix("ses_") == true)
        #expect(await client.isSignedIn)
        #expect(await client.currentUser?.id == user.id)
        #expect(log.kinds == ["in:ada19629"])

        // Da qui le richieste portano il token appena ricevuto.
        try http.on("GET", "/v1/me", fixture: "me")
        _ = try await client.me()
        #expect(http.last?.value(forHTTPHeaderField: "Authorization") == "Bearer \(try #require(store.load()))")
    }

    @Test func accessoConHandleEUscita() async throws {
        try http.on("POST", "/v1/auth/login", fixture: "login_handle")
        http.on("POST", "/v1/auth/logout", status: 204, json: "")
        let store = InMemorySessionStore()
        let client = makeClient(http, store: store)
        let events = await client.sessionEvents()

        try await client.login("@ada19629", password: "password-lunga-1")
        #expect(try body(try #require(http.last)) == .object(["login": .string("@ada19629"), "password": .string("password-lunga-1"),
                                                               "device": .string(testIdentity.device)]))
        let token = try #require(store.load())

        await client.logout()
        let logout = try #require(http.last)
        #expect(FakeTransport.path(of: logout) == "/v1/auth/logout")
        #expect(logout.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
        #expect(store.load() == nil)
        #expect(await client.currentUser == nil)

        var seen: [SessionEvent] = []
        for await event in events {
            seen.append(event)
            if seen.count == 2 { break }
        }
        guard case .signedIn(let user) = seen[0] else { Issue.record("primo evento"); return }
        #expect(user.handle == "ada19629")
        #expect(seen[1] == .signedOut)
    }

    @Test func uscitaAncheSenzaRete() async throws {
        http.fail("POST", "/v1/auth/logout")
        let store = InMemorySessionStore(token: testToken)
        let client = makeClient(http, store: store)
        let log = SessionLog()
        await client.setDelegate(log)
        await client.logout()
        #expect(store.load() == nil)
        #expect(log.kinds == ["out"])
        // Uscire quando si è già fuori non manda niente e non avvisa nessuno.
        await client.logout()
        #expect(http.count("POST", "/v1/auth/logout") == 1)
        #expect(log.kinds == ["out"])
    }

    @Test func uscitaConTokenGiàScadutoRestaUnUscita() async throws {
        try http.on("POST", "/v1/auth/logout", status: 401, fixture: "unauthorized")
        let client = makeClient(http, token: testToken)
        let log = SessionLog()
        await client.setDelegate(log)
        await client.logout()
        #expect(log.kinds == ["out"])
    }

    @Test func sessioneScadutaSiToglieEAvvisa() async throws {
        try http.on("GET", "/v1/friends", status: 401, fixture: "unauthorized")
        let store = InMemorySessionStore(token: testToken)
        let client = makeClient(http, store: store)
        let log = SessionLog()
        await client.setDelegate(log)
        let events = await client.sessionEvents()

        do {
            _ = try await client.friends()
            Issue.record("doveva fallire")
        } catch APIError.unauthorized(let failure) {
            #expect(failure.status == 401)
        }
        #expect(store.load() == nil)
        #expect(await client.isSignedIn == false)
        #expect(log.kinds == ["expired"])
        for await event in events {
            #expect(event == .expired)
            break
        }
        // Dopo, senza sessione, non parte più niente.
        await #expect(throws: APIError.notSignedIn) { _ = try await client.friends() }
        #expect(http.count("GET", "/v1/friends") == 1)
    }

    @Test func credenzialiSbagliateNonToccanoLaSessione() async throws {
        try http.on("POST", "/v1/auth/login", status: 401, fixture: "login_wrong")
        let store = InMemorySessionStore(token: testToken)
        let client = makeClient(http, store: store)
        let log = SessionLog()
        await client.setDelegate(log)
        await #expect(throws: APIError.self) { try await client.login("ada", password: "sbagliata") }
        #expect(store.load() == testToken)
        #expect(log.events.isEmpty)
    }

    @Test func sessioneRitrovataAllAvvio() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileSessionStore(directory: directory).save(testToken)
        try http.on("GET", "/v1/me", fixture: "me")

        // Un client nuovo, come dopo un riavvio dell'app.
        let client = makeClient(http, store: FileSessionStore(directory: directory))
        let log = SessionLog()
        await client.setDelegate(log)
        #expect(await client.currentUser == nil)
        let user = try await client.restoreSession()
        #expect(user?.handle == "ada19629")
        #expect(http.last?.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")
        #expect(await client.currentUser?.handle == "ada19629")
        #expect(log.kinds == ["in:ada19629"])
    }

    @Test func avvioSenzaSessioneOConSessioneScaduta() async throws {
        let empty = makeClient(http)
        #expect(try await empty.restoreSession() == nil)
        #expect(http.requests.isEmpty)

        try http.on("GET", "/v1/me", status: 401, fixture: "unauthorized")
        let store = InMemorySessionStore(token: testToken)
        let expired = makeClient(http, store: store)
        let log = SessionLog()
        await expired.setDelegate(log)
        #expect(try await expired.restoreSession() == nil)
        #expect(store.load() == nil)
        #expect(log.kinds == ["expired"])
    }

    @Test func avvioSenzaReteTieneIlToken() async throws {
        http.fail("GET", "/v1/me", .timedOut)
        let store = InMemorySessionStore(token: testToken)
        let client = makeClient(http, store: store)
        await #expect(throws: APIError.networkDown(.timedOut)) { _ = try await client.restoreSession() }
        #expect(store.load() == testToken)
        #expect(await client.isSignedIn)
    }

    @Test func piùOsservatoriRicevonoGliStessiEventi() async throws {
        try http.on("POST", "/v1/auth/login", fixture: "login_handle")
        let client = makeClient(http)
        let first = await client.sessionEvents()
        let second = await client.sessionEvents()
        try await client.login("ada19629", password: "password-lunga-1")
        for stream in [first, second] {
            for await event in stream {
                guard case .signedIn = event else { Issue.record("evento sbagliato"); break }
                break
            }
        }
    }
}
