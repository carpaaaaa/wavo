import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud

@Suite struct NotificationsPollerTests {
    private let clock = ManualClock()
    private let http = FakeTransport()
    private let path = "/v1/notifications"

    private func poller(_ configuration: NotificationsPoller.Configuration = .init()) -> NotificationsPoller {
        NotificationsPoller(client: makeClient(http, token: testToken), clock: clock, configuration: configuration)
    }

    private func item(_ id: String, at: Int64, kind: String = "friend_accepted") -> String {
        #"{"id":"\#(id)","kind":"\#(kind)","from":null,"data":{},"created_at":\#(at),"read":false}"#
    }

    private func page(_ items: [String], unread: Int, next: String? = nil) {
        http.on("GET", path, json: #"{"items":[\#(items.joined(separator: ","))],"next_cursor":\#(next.map { "\"\($0)\"" } ?? "null"),"unread":\#(unread)}"#)
    }

    private func queries() -> [[String: String]] { http.requests("GET", path).map(FakeTransport.query(of:)) }

    /// Raccoglie quello che esce dal flusso.
    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ id: String) { lock.lock(); items.append(id); lock.unlock() }
        var ids: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private func listen(_ poller: NotificationsPoller) async -> Inbox {
        let inbox = Inbox()
        let stream = await poller.notifications()
        Task {
            for await notification in stream { inbox.add(notification.id) }
        }
        return inbox
    }

    @Test func ilPrimoGiroSegnaDoveSiÈ() async throws {
        // Due notifiche c'erano già: non sono «nuove».
        page([item("n2", at: 2000), item("n1", at: 1000)], unread: 2)
        let poller = poller()
        let inbox = await listen(poller)
        await poller.start()
        await until("primo giro") { await poller.since?.milliseconds == 2000 }
        #expect(await poller.unread == 2)
        #expect(await poller.isRunning)
        #expect(queries() == [["limit": "50"]])
        await until("attesa di un minuto") { clock.alarms == [60] }
        #expect(inbox.ids.isEmpty)

        // Un minuto dopo ne sono arrivate due: escono dalla più vecchia, e si chiede da un millisecondo prima
        // dell'ultima vista (che torna, e si scarta).
        page([item("n4", at: 4000, kind: "badge"), item("n3", at: 3000), item("n2", at: 2000)], unread: 4)
        clock.advance(by: 60)
        await until("nuove notifiche") { inbox.ids == ["n3", "n4"] }
        #expect(queries().last == ["since": "1999", "limit": "100"])
        #expect(await poller.since?.milliseconds == 4000)
        #expect(await poller.unread == 4)

        // Niente di nuovo: non esce niente, e il punto resta quello.
        page([item("n4", at: 4000, kind: "badge")], unread: 0)
        await until { clock.alarms == [60] }
        clock.advance(by: 60)
        await until("terzo giro") { queries().count == 3 }
        await until { await poller.unread == 0 }
        #expect(queries().last == ["since": "3999", "limit": "100"])
        #expect(inbox.ids == ["n3", "n4"])
        await poller.stop()
        await until { clock.alarms.isEmpty }
        #expect(await poller.isRunning == false)
    }

    @Test func senzaNotifichePrimaTuttoQuelloCheArrivaÈNuovo() async throws {
        page([], unread: 0)
        page([item("n1", at: 1_795_769_564_192)], unread: 1)
        let poller = poller()
        let inbox = await listen(poller)
        await poller.start()
        await until { await poller.since?.milliseconds == 0 }
        await until { clock.alarms == [60] }
        clock.advance(by: 60)
        await until { inbox.ids == ["n1"] }
        #expect(queries().last?["since"] == "0")
        await poller.stop()
    }

    @Test func dueNotificheNelloStessoMillisecondoNonSiPerdono() async throws {
        page([item("a", at: 5000)], unread: 1)
        // La seconda è nata nello stesso millisecondo, ma il server l'ha scritta un attimo dopo la prima lettura.
        page([item("b", at: 5000), item("a", at: 5000)], unread: 2)
        page([item("b", at: 5000), item("a", at: 5000)], unread: 2)
        let poller = poller()
        let inbox = await listen(poller)
        await poller.start()
        await until { clock.alarms == [60] }
        clock.advance(by: 60)
        await until { inbox.ids == ["b"] }
        await until { clock.alarms == [60] }
        clock.advance(by: 60)
        await until { queries().count == 3 }
        await settle()
        // Rilette tutte e due: nessuna esce una seconda volta.
        #expect(inbox.ids == ["b"])
        await poller.stop()
    }

    @Test func partireDaUnPuntoPreciso() async throws {
        // L'app sa qual è l'ultima che ha visto: tutto quello che c'è dopo esce subito, anche a pagine.
        page([item("n5", at: 5000), item("n4", at: 4000)], unread: 3, next: "c1")
        page([item("n3", at: 3000)], unread: 3)
        let poller = poller()
        let inbox = await listen(poller)
        await poller.start(since: ServerTime(milliseconds: 2000))
        await until { inbox.ids == ["n3", "n4", "n5"] }
        #expect(queries() == [["since": "1999", "limit": "100"], ["since": "1999", "limit": "100", "cursor": "c1"]])
        #expect(await poller.since?.milliseconds == 5000)
        await poller.stop()
    }

    @Test func gliErroriAllunganoLAttesa() async throws {
        http.fail("GET", path)
        http.fail("GET", path, .timedOut)
        http.on("GET", path, status: 500, json: #"{"error":"server_error","message":"x"}"#)
        page([], unread: 0)
        page([], unread: 0)
        let poller = poller(.init(interval: 60, maximumInterval: 300))
        await poller.start()
        // 120, 240, poi il tetto: 300.
        for wait in [120.0, 240.0, 300.0] {
            await until("attesa di \(wait)") { clock.alarms == [wait] }
            #expect(await poller.lastError != nil)
            clock.advance(by: wait)
        }
        // Andata: si torna al minuto.
        await until("ritmo normale") { clock.alarms == [60] }
        #expect(await poller.lastError == nil)
        #expect(queries().count == 4)
        await poller.stop()
    }

    @Test func troppeRichiesteAspettaQuantoDiceIlServer() async throws {
        http.on("GET", path, status: 429, json: #"{"error":"rate_limited","message":"x"}"#, headers: ["Retry-After": "600"])
        page([], unread: 0)
        let poller = poller()
        await poller.start()
        await until { clock.alarms == [600] }
        await poller.stop()
    }

    @Test func sessioneScadutaSiFerma() async throws {
        try http.on("GET", path, status: 401, fixture: "unauthorized")
        let poller = poller()
        await poller.start()
        await until { await poller.isRunning == false }
        #expect(await poller.lastError?.code == "unauthorized")
        #expect(clock.alarms.isEmpty)
        #expect(queries().count == 1)
    }

    @Test func unGiroSubitoFuoriDalRitmo() async throws {
        page([item("n1", at: 1000)], unread: 1)
        page([item("n2", at: 2000), item("n1", at: 1000)], unread: 2)
        let poller = poller()
        let inbox = await listen(poller)
        try await poller.pollNow()
        #expect(await poller.since?.milliseconds == 1000)
        try await poller.pollNow()
        await until { inbox.ids == ["n2"] }
        #expect(await poller.unread == 2)
        #expect(clock.alarms.isEmpty)
    }

    @Test func ilNumeroDaLeggereArrivaSulFlusso() async throws {
        page([item("n1", at: 1000)], unread: 3)
        page([item("n1", at: 1000)], unread: 0)
        let poller = poller()
        var counts = await poller.unreadCounts().makeAsyncIterator()
        #expect(await counts.next() == 0)
        try await poller.pollNow()
        #expect(await counts.next() == 3)
        try await poller.pollNow()
        #expect(await counts.next() == 0)
        await poller.reset()
        #expect(await poller.since == nil)
    }

    @Test func arretratoLungoSiTaglia() async throws {
        page([item("n9", at: 9000), item("n8", at: 8000)], unread: 9, next: "c1")
        page([item("n7", at: 7000), item("n6", at: 6000)], unread: 9, next: "c2")
        page([item("n5", at: 5000)], unread: 9)
        let poller = poller(.init(maximumPerPoll: 3))
        let inbox = await listen(poller)
        await poller.start(since: ServerTime(milliseconds: 1))
        // Lette due pagine (quattro notifiche, oltre il massimo di tre) ci si ferma: la terza pagina non si chiede.
        await until { inbox.ids == ["n6", "n7", "n8", "n9"] }
        #expect(queries().count == 2)
        #expect(await poller.since?.milliseconds == 9000)
        await poller.stop()
    }
}
