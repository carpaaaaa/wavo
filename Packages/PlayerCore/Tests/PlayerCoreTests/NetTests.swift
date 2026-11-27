import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCore

@Suite struct NetTests {
    @Test func theIdentityBecomesAUserAgent() {
        #expect(testIdentity.userAgent == "ProvaLettore/1.0 (https://example.org/lettore)")
        #expect(ClientIdentity(name: "Prova", version: "2.1").userAgent == "Prova/2.1")
        // niente a capo dentro un'intestazione
        #expect(ClientIdentity(name: "Pro\r\nva", version: "1\n").userAgent == "Prova/1")
    }

    @Test func requestsCarryTheIdentity() async throws {
        let http = MockHTTP()
        http.on("example.org", body: #"{"ok":true}"#)
        let (data, response) = try await http.get(URL(string: "https://example.org/x")!, identity: testIdentity, headers: ["X-Prova": "1"])
        #expect(response.statusCode == 200 && !data.isEmpty)
        let request = try #require(http.requests.first)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent)
        #expect(request.value(forHTTPHeaderField: "X-Prova") == "1")
        #expect(request.httpMethod == "GET")
    }

    @Test func addressesEncodeWhatServersMisread() {
        // il «+» diventerebbe uno spazio, la «&» chiuderebbe il valore
        let url = Web.url("https://example.org/cerca", query: [("q", "A + B & C"), ("vuoto", nil), ("n", "2")])
        #expect(url?.absoluteString == "https://example.org/cerca?q=A%20%2B%20B%20%26%20C&n=2")
        #expect(Web.url("https://example.org/cerca")?.absoluteString == "https://example.org/cerca")
        // nei percorsi le barre restano e tutto il resto si codifica, anche un «%» che c'era già
        #expect(Web.path("cartella/01 Luce%3A bianca #1?.mp3") == "cartella/01%20Luce%253A%20bianca%20%231%3F.mp3")
        #expect(Web.segment("a/b") == "a%2Fb")
    }

    @Test func theLimiterLetsABurstThroughThenSpacesTheRest() async throws {
        let clock = FakeClock()
        let limiter = HostRateLimiter(now: clock.reader, sleep: clock.sleeper)
        let start = clock.now
        var times: [TimeInterval] = []
        for _ in 0..<20 {
            try await limiter.acquire("api.example.org", limit: .perSecond(8))
            times.append(clock.now - start)
        }
        // le prime otto subito, le otto dopo un secondo dopo, le ultime quattro due secondi dopo
        #expect(times[0..<8].allSatisfy { $0 == 0 })
        #expect(times[8..<16].allSatisfy { abs($0 - 1) < 1e-9 })
        #expect(times[16..<20].allSatisfy { abs($0 - 2) < 1e-9 })
        // in nessuna finestra di un secondo ne partono più di otto
        for t in times { #expect(times.filter { $0 > t - 1 && $0 <= t }.count <= 8) }
    }

    @Test func eachHostHasItsOwnLimit() async throws {
        let clock = FakeClock()
        let limiter = HostRateLimiter(limits: ["lento.example.org": .perMinute(2)], now: clock.reader, sleep: clock.sleeper)
        for _ in 0..<3 { try await limiter.acquire("lento.example.org") }
        #expect(abs(clock.slept.reduce(0, +) - 60) < 1e-9)
        // un altro servizio non aspetta: non ha un limite, e non paga quello degli altri
        let before = clock.now
        for _ in 0..<50 { try await limiter.acquire("altro.example.org") }
        #expect(clock.now == before)
        // il tempo che passa libera i posti
        clock.advance(120)
        let later = clock.now
        try await limiter.acquire("lento.example.org")
        #expect(clock.now == later)
    }

    @Test func callersArrivingTogetherQueueUp() async throws {
        // l'orologio resta fermo: è come se arrivassero tutti nello stesso istante
        let clock = FakeClock(frozen: true)
        let limiter = HostRateLimiter(now: clock.reader, sleep: clock.sleeper)
        // sei insieme con due al secondo: i posti si prenotano prima di dormire, quindi 0, 0, 1, 1, 2, 2
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 { group.addTask { try await limiter.acquire("api.example.org", limit: .perSecond(2)) } }
            try await group.waitForAll()
        }
        #expect(clock.slept.sorted() == [1, 1, 2, 2])
    }

    @Test func aCallerWhoGivesUpFreesItsPlace() async throws {
        // uno al secondo; il secondo che arriva rinuncia mentre aspetta (la sua attesa viene annullata)
        let clock = FakeClock(frozen: true)
        let naps = Counter()
        let limiter = HostRateLimiter(now: clock.reader, sleep: { seconds in
            if naps.hit() == 1 { throw CancellationError() }
            try await clock.sleeper(seconds)
        })
        try await limiter.acquire("api.example.org", limit: .perSecond(1))
        await #expect(throws: CancellationError.self) { try await limiter.acquire("api.example.org", limit: .perSecond(1)) }
        // il terzo prende il posto lasciato libero: aspetta un secondo, non due
        try await limiter.acquire("api.example.org", limit: .perSecond(1))
        #expect(clock.slept == [1])
    }

    @Test func aTooManyRequestsAnswerWaitsWhatTheServerAsksPlusJitter() async throws {
        let http = MockHTTP()
        http.on("example.org", status: 429, body: "piano", headers: ["Retry-After": "2"])
        http.on("example.org", status: 200, body: "ecco")
        let clock = FakeClock()
        let polite = PoliteHTTPClient(http, sleep: clock.sleeper, jitter: { 0.5 })
        let (data, response) = try await polite.send(URLRequest(url: URL(string: "https://example.org/x")!))
        #expect(response.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "ecco")
        #expect(http.requests.count == 2)
        // quanto chiesto più metà del margine (il 20% dell'attesa): mai meno di quanto chiesto
        #expect(clock.slept == [2 + 0.5 * 0.4])
    }

    @Test func theJitterNeverShortensTheWait() async throws {
        for jitter in [0.0, 0.3, 1.0] {
            let http = MockHTTP()
            http.on("example.org", status: 429, headers: ["Retry-After": "3"])
            http.on("example.org", status: 200)
            let clock = FakeClock()
            _ = try await PoliteHTTPClient(http, sleep: clock.sleeper, jitter: { jitter }).send(URLRequest(url: URL(string: "https://example.org/x")!))
            #expect(clock.slept.count == 1)
            #expect(clock.slept[0] >= 3 && clock.slept[0] <= 3.6 + 1e-9)
        }
    }

    @Test func itGivesUpPolitely() async throws {
        // riprova una volta sola: se il servizio insiste, la risposta 429 torna a chi ha chiesto
        let http = MockHTTP()
        http.on("example.org", status: 429, headers: ["Retry-After": "1"])
        let clock = FakeClock()
        let (_, response) = try await PoliteHTTPClient(http, sleep: clock.sleeper, jitter: { 0 }).send(URLRequest(url: URL(string: "https://example.org/x")!))
        #expect(response.statusCode == 429)
        #expect(http.requests.count == 2)

        // un'attesa troppo lunga non si fa nemmeno
        let slow = MockHTTP()
        slow.on("example.org", status: 429, headers: ["Retry-After": "3600"])
        let other = FakeClock()
        let (_, late) = try await PoliteHTTPClient(slow, sleep: other.sleeper).send(URLRequest(url: URL(string: "https://example.org/x")!))
        #expect(late.statusCode == 429)
        #expect(slow.requests.count == 1 && other.slept.isEmpty)

        // senza `Retry-After` si aspetta un secondo
        let bare = MockHTTP()
        bare.on("example.org", status: 429)
        bare.on("example.org", status: 200)
        let third = FakeClock()
        _ = try await PoliteHTTPClient(bare, sleep: third.sleeper, jitter: { 0 }).send(URLRequest(url: URL(string: "https://example.org/x")!))
        #expect(third.slept == [1])
    }

    @Test func retryAfterCanBeADate() throws {
        let url = URL(string: "https://example.org/x")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func response(_ value: String) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": value])!
        }
        #expect(PoliteHTTPClient.retryAfter(response("7"), now: now) == 7)
        // 1 800 000 000 è il 15 gennaio 2027, 08:00:00 GMT
        #expect(PoliteHTTPClient.retryAfter(response("Fri, 15 Jan 2027 08:00:30 GMT"), now: now) == 30)
        // una data già passata: si riprova subito
        #expect(PoliteHTTPClient.retryAfter(response("Fri, 15 Jan 2027 07:00:00 GMT"), now: now) == 0)
        #expect(PoliteHTTPClient.retryAfter(response("presto"), now: now) == nil)
        #expect(PoliteHTTPClient.retryAfter(HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: [:])!, now: now) == nil)
    }

    @Test func thePoliteClientUsesTheLimiter() async throws {
        let http = MockHTTP()
        http.on("example.org")
        let clock = FakeClock()
        let limiter = HostRateLimiter(now: clock.reader, sleep: clock.sleeper)
        let polite = PoliteHTTPClient(http, limiter: limiter, limit: .perSecond(2), sleep: clock.sleeper)
        for _ in 0..<5 { _ = try await polite.send(URLRequest(url: URL(string: "https://example.org/x")!)) }
        // due subito, due un secondo dopo, la quinta dopo due: due attese in tutto
        #expect(clock.slept == [1, 1])
        #expect(http.requests.count == 5)
    }

    @Test func aDeadlineCutsSlowWork() async throws {
        // il lavoro lento non finisce in tempo
        await #expect(throws: TimeoutError.self) {
            try await Deadline.run(seconds: 0.05) {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return 1
            }
        }
        // quello svelto sì, e i suoi errori passano come sono
        #expect(try await Deadline.run(seconds: 5) { 7 } == 7)
        await #expect(throws: HTTPError.status(500)) {
            try await Deadline.run(seconds: 5) { () -> Int in throw HTTPError.status(500) }
        }
        // anche un lavoro che non si lascia annullare non tiene fermo chi aspetta
        let began = Date()
        await #expect(throws: TimeoutError.self) {
            try await Deadline.run(seconds: 0.05) { () -> Int in
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) { continuation.resume() }
                }
                return 1
            }
        }
        #expect(Date().timeIntervalSince(began) < 0.8)
    }

    @Test func diskJSONWritesAndReads() {
        struct Note: Codable, Equatable { var text: String; var when: Date }
        let file = temporaryDirectory().appendingPathComponent("a/b/nota.json")
        #expect(DiskJSON.read(Note.self, at: file) == nil)
        let note = Note(text: "luce", when: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(DiskJSON.write(note, to: file))
        #expect(DiskJSON.read(Note.self, at: file) == note)
        DiskJSON.remove(file)
        #expect(DiskJSON.read(Note.self, at: file) == nil)
        // i nomi dei file vengono da un'impronta che non cambia
        #expect(StableHash.fnv1a("") == "cbf29ce484222325")
        #expect(StableHash.fnv1a("a") == "af63dc4c8601ec8c")
        #expect(StableHash.fnv1a("leonde|lucebianca|125").count == 16)
    }
}

@Suite struct MD5Tests {
    @Test func knownVectors() {
        // RFC 1321
        #expect(MD5.hex("") == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(MD5.hex("a") == "0cc175b9c0f1b6a831c399e269772661")
        #expect(MD5.hex("abc") == "900150983cd24fb0d6963f7d28e17f72")
        #expect(MD5.hex("message digest") == "f96b697d7cb7938d525a2f31aaf161d0")
        #expect(MD5.hex("abcdefghijklmnopqrstuvwxyz") == "c3fcd3d76192e4007dfb496cca67e13b")
        #expect(MD5.hex("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789") == "d174ab98d277d9f5a5611c2c9f419d9f")
        #expect(MD5.hex("12345678901234567890123456789012345678901234567890123456789012345678901234567890") == "57edf4a22be3c955ac49da2e2107b67a")
        #expect(MD5.hex("The quick brown fox jumps over the lazy dog") == "9e107d9d372bb6826bd81d3542a419d6")
    }

    @Test func theServerHandshakeExample() {
        // l'esempio della documentazione del protocollo: password «sesame», sale «c19b2d»
        #expect(MD5.hex("sesame" + "c19b2d") == "26719a1196d2a940705a59634eb18eab")
    }

    @Test func lengthsAroundTheBlockEdge() {
        // 55, 56 e 64 byte: i punti in cui il riempimento cambia forma
        #expect(MD5.hex(String(repeating: "a", count: 55)) == "ef1772b6dff9a122358552954ad0df65")
        #expect(MD5.hex(String(repeating: "a", count: 56)) == "3b0c8ac703f828b04c6c197006d17218")
        #expect(MD5.hex(String(repeating: "a", count: 64)) == "014842d480b571495a4a0363793f7367")
        // lettere accentate: contano i byte, non i caratteri
        #expect(MD5.hex("città") == MD5.hex(Array("città".utf8)))
    }
}
