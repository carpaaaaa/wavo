import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// Una stanza con il socket finto e l'orologio finto: la prova fa la parte del server.
@Suite struct JamClientTests {
    private let clock = ManualClock()
    private let http = FakeTransport()
    private let sockets = FakeSocketTransport()
    private let ticketPath = "/v1/jams/T9UKK8/ticket"

    /// L'ora del server quando qui è l'ora di partenza dell'orologio finto: il server è avanti di 2 secondi.
    private let serverStart: Int64 = 1_800_000_002_000

    private func ticket(_ name: String = "tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa") {
        http.on("POST", ticketPath, json: #"{"ticket":"\#(name)","expires_at":1800000030000}"#)
    }

    private func makeJam(_ configuration: JamClient.Configuration = .init()) -> JamClient {
        JamClient(client: makeClient(http, token: testToken), socket: sockets, clock: clock, configuration: configuration)
    }

    /// Entra e riceve il primo stato; restituisce il socket aperto.
    private func joined(_ jam: JamClient, state: String? = nil) async throws -> FakeSocket {
        let joining = Task { try await jam.join(code: "t9ukk8") }
        await until("socket aperto") { sockets.sockets.count == 1 }
        let socket = sockets.sockets[0]
        socket.push(state ?? stateMessage(rev: 1, serverTime: serverStart))
        try await joining.value
        return socket
    }

    // MARK: Entrare

    @Test func entraConUnBigliettoERiceveLoStato() async throws {
        ticket()
        let jam = makeJam()
        let statuses = await jam.events()
        let socket = try await joined(jam)

        // Il codice parte maiuscolo; il biglietto sta nell'indirizzo del socket, il token no.
        #expect(http.count("POST", ticketPath) == 1)
        #expect(http.requests("POST", ticketPath).first?.value(forHTTPHeaderField: "Authorization") == "Bearer \(testToken)")
        #expect(sockets.urls.map(\.absoluteString) == ["wss://server.test/v1/jams/T9UKK8/ws?ticket=tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"])
        #expect(await jam.status == .connected)
        #expect(await jam.code == "T9UKK8")
        #expect(await jam.state?.rev == 1)
        #expect(await jam.state?.hostID == adaID)

        var seen: [JamClient.Event] = []
        for await event in statuses {
            seen.append(event)
            if seen.count == 3 { break }
        }
        #expect(seen[0] == .status(.connecting))
        guard case .state(let first) = seen[1] else { Issue.record("atteso lo stato"); return }
        #expect(first.rev == 1)
        #expect(seen[2] == .status(.connected))
        _ = socket
        await jam.leave()
    }

    @Test func apreUnaStanzaNuova() async throws {
        try http.on("POST", "/v1/jams", status: 201, fixture: "jam_create")
        ticket()
        let jam = makeJam()
        let opening = Task { try await jam.open(guestsCanAdd: true, guestsCanControl: false) }
        await until { sockets.sockets.count == 1 }
        sockets.sockets[0].push(stateMessage(rev: 1, serverTime: serverStart))
        let created = try await opening.value
        #expect(created.code == "T9UKK8")
        #expect(try body(try #require(http.requests("POST", "/v1/jams").first)) == .object(["guests_can_add": .bool(true), "guests_can_control": .bool(false)]))
        #expect(await jam.code == "T9UKK8")
        await jam.leave()
    }

    @Test func gliStatiArrivanoSulFlusso() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        // Chi comincia a guardare dopo riceve subito l'ultimo stato, poi i nuovi.
        let states = await jam.states()
        var iterator = states.makeAsyncIterator()
        #expect(await iterator.next()?.rev == 1)
        socket.push(stateMessage(rev: 2, serverTime: serverStart + 100, queue: [("a", 180_000)]))
        let second = await iterator.next()
        #expect(second?.rev == 2)
        #expect(second?.queue.map(\.id) == ["a"])

        // Uno stato arrivato tardi, con una revisione più bassa, non sostituisce quello nuovo.
        socket.push(stateMessage(rev: 5, serverTime: serverStart + 300))
        #expect(await iterator.next()?.rev == 5)
        socket.push(stateMessage(rev: 4, serverTime: serverStart + 200))
        socket.push(#"{"t":"reaction","user_id":"u1","emoji":"🔥"}"#)
        await settle()
        #expect(await jam.state?.rev == 5)

        // Quando la stanza finisce il flusso finisce.
        socket.push(#"{"t":"ended"}"#)
        #expect(await iterator.next() == nil)
        #expect(await jam.status == .closed(.ended))
    }

    @Test func reazioniERifiutiArrivanoFraGliEventi() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        let events = await jam.events()
        socket.push(#"{"t":"reaction","user_id":"\#(benID)","emoji":"🔥"}"#)
        socket.push(#"{"t":"error","code":"forbidden"}"#)
        socket.push(#"{"t":"novità","x":1}"#)
        socket.push("non è json")
        socket.push(#"{"t":"error","code":"end_of_queue"}"#)
        var seen: [JamClient.Event] = []
        for await event in events {
            seen.append(event)
            if seen.count == 3 { break }
        }
        #expect(seen == [.reaction(userID: benID, emoji: "🔥"), .error(.forbidden), .error(.endOfQueue)])
        #expect(await jam.status == .connected)
        await jam.leave()
    }

    // MARK: Comandi

    @Test func comandi() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        try await jam.add(tracks: [track(1)])
        try await jam.add(tracks: [track(2)], next: true)
        try await jam.remove(id: "i1")
        try await jam.move(id: "i2")
        try await jam.move(id: "i2", after: "i3")
        try await jam.play()
        try await jam.play(position: 12.5)
        try await jam.pause()
        try await jam.seek(to: 61.2504)
        try await jam.skip(.next)
        try await jam.skip(.previous)
        try await jam.skip(.item("i9"))
        try await jam.settings(guestsCanControl: true)
        try await jam.kick(userID: benID)
        try await jam.transferHost(to: benID)
        try await jam.react("🔥")
        try await jam.end()

        let sent = socket.commands
        #expect(sent.map { $0["t"]?.stringValue } == ["queue.add", "queue.add", "queue.remove", "queue.move", "queue.move", "play", "play", "pause", "seek",
                                                       "skip", "skip", "skip", "settings", "kick", "host", "react", "end"])
        #expect(sent[0]["tracks"]?.arrayValue?.first?["key"] == .string("isrc:TEST00000001"))
        #expect(sent[0]["next"] == nil)
        #expect(sent[1]["next"] == .bool(true))
        #expect(sent[2]["id"] == .string("i1"))
        #expect(sent[3] == .object(["t": .string("queue.move"), "id": .string("i2")]))
        #expect(sent[4]["after"] == .string("i3"))
        #expect(sent[5] == .object(["t": .string("play")]))
        #expect(sent[6]["position_ms"] == .number(12_500))
        #expect(sent[8]["position_ms"] == .number(61_250))
        #expect(sent[9]["to"] == .string("next"))
        #expect(sent[10]["to"] == .string("prev"))
        #expect(sent[11]["to"] == .string("i9"))
        #expect(sent[12] == .object(["t": .string("settings"), "guests_can_control": .bool(true)]))
        #expect(sent[13]["user_id"] == .string(benID))
        #expect(sent[14]["user_id"] == .string(benID))
        #expect(sent[15]["emoji"] == .string("🔥"))
        await jam.leave()
    }

    @Test func tantiBraniPartonoAPezziDaCinquanta() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        try await jam.add(tracks: (0..<120).map { track($0) })
        let end = socket.commands
        #expect(end.map { $0["tracks"]?.arrayValue?.count } == [50, 50, 20])
        #expect(end[0]["tracks"]?.arrayValue?.first?["key"] == .string("isrc:TEST00000000"))

        // Subito dopo il brano in corso: i pezzi partono al contrario, così in coda restano nell'ordine dato.
        try await jam.add(tracks: (0..<70).map { track($0) }, next: true)
        let next = Array(socket.commands.dropFirst(3))
        #expect(next.map { $0["tracks"]?.arrayValue?.count } == [20, 50])
        #expect(next[0]["tracks"]?.arrayValue?.first?["key"] == .string("isrc:TEST00000050"))
        #expect(next[1]["tracks"]?.arrayValue?.first?["key"] == .string("isrc:TEST00000000"))
        #expect(next.allSatisfy { $0["next"] == .bool(true) })
        await jam.leave()
    }

    @Test func consigliatiPochiPerVolta() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        // Al massimo dieci, dopo l'elemento visto in fondo; senza brani non parte niente.
        try await jam.autoplay(tracks: (0..<14).map { track($0) }, after: "i3")
        try await jam.autoplay(tracks: [], after: "i3")
        let sent = socket.commands
        #expect(sent.count == 1)
        #expect(sent[0]["t"] == .string("queue.autoplay"))
        #expect(sent[0]["after"] == .string("i3"))
        #expect(sent[0]["tracks"]?.arrayValue?.count == 10)
        #expect(sent[0]["tracks"]?.arrayValue?.first?["key"] == .string("isrc:TEST00000000"))
        await jam.leave()
    }

    @Test func senzaSocketIComandiNonPartono() async throws {
        let jam = makeJam()
        await #expect(throws: JamError.notConnected) { try await jam.pause() }
        #expect(await jam.expectedPosition() == nil)
        #expect(await jam.advice(localPosition: 3) == nil)
    }

    // MARK: Orologio

    @Test func pingAllIngressoPoiOgniTanto() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        // Il primo subito, poi altri quattro a un quarto di secondo, poi uno ogni 45 secondi (ogni ping sveglia la
        // stanza sul server, e si paga).
        await until("primo ping") { socket.pings == [1] }
        for expected in 2...5 {
            await until("attesa breve") { clock.alarms == [0.25] }
            clock.advance(by: 0.25)
            await until("ping \(expected)") { socket.pings.count == expected }
        }
        await until("attesa lunga") { clock.alarms == [45] }
        clock.advance(by: 45)
        await until("ping 6") { socket.pings == [1, 2, 3, 4, 5, 6] }
        await until { clock.alarms == [45] }
        await jam.leave()
        await until("ping fermati") { clock.alarms.isEmpty }
    }

    @Test func loScartoVieneDaiGiriDiPing() async throws {
        ticket()
        let jam = makeJam(.init(initialPings: 1, pingInterval: 10))
        let socket = try await joined(jam)
        // Prima di un giro finito vale lo scarto a occhio dal primo stato: 2 secondi.
        #expect(abs((await jam.clockOffset ?? 0) - 2) < 0.001)

        await until { socket.pings == [1] && clock.alarms == [10] }
        // Il pong torna dopo 250 ms; il server ha letto la sua ora a metà viaggio.
        clock.advance(by: 0.25)
        socket.push(#"{"t":"pong","c":1,"s":\#(serverStart + 125)}"#)
        await until("primo giro") { await jam.clockSync.samples.count == 1 }
        let first = try #require(await jam.clockSync.best)
        #expect(abs(first.roundTrip - 0.25) < 0.001)
        #expect(abs(first.offset - 2) < 0.001)

        // Un secondo giro più lento e sbilanciato (darebbe 2,2) non sposta lo scarto: vale il viaggio più corto.
        clock.advance(by: 9.75)
        await until { socket.pings == [1, 2] }
        clock.advance(by: 0.5)
        socket.push(#"{"t":"pong","c":2,"s":\#(serverStart + 10_000 + 450)}"#)
        await until("secondo giro") { await jam.clockSync.samples.count == 2 }
        #expect(abs((await jam.clockSync.samples.last?.offset ?? 0) - 2.2) < 0.001)
        #expect(abs((await jam.clockOffset ?? 0) - 2) < 0.001)

        // Un pong con un numero mai mandato non conta.
        socket.push(#"{"t":"pong","c":99,"s":5}"#)
        await settle()
        #expect(await jam.clockSync.samples.count == 2)
        await jam.leave()
    }

    @Test func posizioneAttesaSegueIlServer() async throws {
        ticket()
        let jam = makeJam(.init(initialPings: 1, pingInterval: 1000))
        let socket = try await joined(jam)
        // Un giro di ping istantaneo fissa lo scarto: il server è avanti di 2 secondi esatti.
        await until { socket.pings == [1] }
        socket.push(#"{"t":"pong","c":1,"s":\#(serverStart)}"#)
        await until { await jam.clockSync.samples.count == 1 }
        let start = clock.now()

        // Il brano è partito da 10 secondi, 5 secondi fa (per il server).
        socket.push(stateMessage(rev: 2, serverTime: serverStart, queue: [("a", 180_000)], current: ("a", 10_000, serverStart - 5000, true)))
        await until { await jam.state?.rev == 2 }
        #expect(await jam.expectedPosition() == JamPlayhead(itemID: "a", positionMs: 15_000, playing: true))
        #expect(await jam.expectedPosition(now: start.addingTimeInterval(3)) == JamPlayhead(itemID: "a", positionMs: 18_000, playing: true))
        // L'orologio di qui va avanti: la posizione attesa va avanti con lui.
        clock.advance(by: 0.125)
        #expect(await jam.expectedPosition()?.positionMs == 15_125)
        // Mai oltre la fine del brano.
        #expect(await jam.expectedPosition(now: start.addingTimeInterval(3600))?.positionMs == 180_000)

        // Dove deve andare il lettore di qui.
        #expect(await jam.advice(localPosition: 15.125) == .inSync)
        #expect(await jam.advice(localPosition: 15.0) == .nudge(rate: 1.04))
        #expect(await jam.advice(localPosition: 30) == .seek(to: 15.125))

        // Pausa: la posizione resta ferma dov'era, anche se il tempo passa.
        socket.push(stateMessage(rev: 3, serverTime: serverStart + 200, queue: [("a", 180_000)], current: ("a", 15_200, serverStart + 200, false)))
        await until { await jam.state?.rev == 3 }
        clock.advance(by: 50)
        #expect(await jam.expectedPosition() == JamPlayhead(itemID: "a", positionMs: 15_200, playing: false))
        #expect(await jam.advice(localPosition: 15.6) == .seek(to: 15.2))

        // Salto a un minuto e mezzo e ripresa, adesso (qui sono passati 50,125 secondi): da lì si riparte.
        let at = serverStart + 50_125
        socket.push(stateMessage(rev: 4, serverTime: at, queue: [("a", 180_000)], current: ("a", 90_000, at, true)))
        await until { await jam.state?.rev == 4 }
        #expect(await jam.expectedPosition()?.positionMs == 90_000)
        clock.advance(by: 0.125)
        #expect(await jam.expectedPosition()?.positionMs == 90_125)
        clock.advance(by: 10)
        #expect(await jam.expectedPosition()?.positionMs == 100_125)

        // Niente in corso: niente posizione.
        socket.push(stateMessage(rev: 5, serverTime: at + 11_000))
        await until { await jam.state?.rev == 5 }
        #expect(await jam.expectedPosition() == nil)
        await jam.leave()
    }

    @Test func branoSenzaDurataVaAvantiSenzaTetto() async throws {
        ticket()
        let jam = makeJam()
        _ = try await joined(jam, state: stateMessage(rev: 1, serverTime: serverStart, queue: [("a", nil)], current: ("a", 0, serverStart, true)))
        #expect(await jam.expectedPosition(now: clock.now().addingTimeInterval(7200))?.positionMs == 7_200_000)
        await jam.leave()
    }

    // MARK: Cadute e riconnessioni

    @Test func seIlSocketCadeSiRiconnetteConUnBigliettoNuovo() async throws {
        ticket("tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        ticket("tkt_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        let jam = makeJam()
        let socket = try await joined(jam)
        socket.push(stateMessage(rev: 7, serverTime: serverStart + 500))
        await until { await jam.state?.rev == 7 }

        socket.drop(SocketClose(code: 1006))
        await until("in riconnessione") { await jam.status == .reconnecting(attempt: 1) }
        // Da disconnessi i comandi non partono, ma l'ultimo stato resta.
        await #expect(throws: JamError.notConnected) { try await jam.pause() }
        #expect(await jam.state?.rev == 7)

        // Primo tentativo dopo un secondo.
        await until("attesa di 1 secondo") { clock.alarms == [1] }
        clock.advance(by: 1)
        await until("secondo socket") { sockets.sockets.count == 2 }
        #expect(http.count("POST", ticketPath) == 2)
        #expect(sockets.urls.last?.absoluteString.hasSuffix("ticket=tkt_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb") == true)
        // Finché non arriva lo stato non si è ancora dentro.
        #expect(await jam.status == .reconnecting(attempt: 1))

        // Dopo una riapertura il primo stato vale sempre, anche con una revisione più bassa (una stanza ricreata).
        sockets.sockets[1].push(stateMessage(rev: 3, serverTime: serverStart + 2000))
        await until("di nuovo dentro") { await jam.status == .connected }
        #expect(await jam.state?.rev == 3)
        try await jam.pause()
        #expect(sockets.sockets[1].commands.count == 1)
        await jam.leave()
    }

    @Test func iTentativiSiDiradano() async throws {
        ticket()
        let jam = makeJam(.init(backoff: Backoff(base: 1, maximum: 5)))
        let socket = try await joined(jam)
        // Quattro tentativi vanno male: tre volte la rete, una il server.
        sockets.refuseNext(URLError(.notConnectedToInternet), SocketRefused(status: 502), URLError(.timedOut), SocketRefused(status: 401))
        socket.drop(URLError(.networkConnectionLost))
        for (attempt, wait) in [(1, 1.0), (2, 2.0), (3, 4.0), (4, 5.0), (5, 5.0)] {
            await until("tentativo \(attempt)") { await jam.status == .reconnecting(attempt: attempt) }
            await until("attesa di \(wait)") { clock.alarms == [wait] }
            clock.advance(by: wait)
        }
        await until("socket nuovo") { sockets.sockets.count == 2 }
        // Un biglietto nuovo a ogni tentativo: quello di prima è già speso o scaduto.
        #expect(http.count("POST", ticketPath) == 6)
        sockets.sockets[1].push(stateMessage(rev: 9, serverTime: serverStart + 20_000))
        await until { await jam.status == .connected }

        // Dopo essere rientrati il conto riparte da capo.
        sockets.sockets[1].drop()
        await until { await jam.status == .reconnecting(attempt: 1) }
        await until { clock.alarms == [1] }
        await jam.leave()
        await until { clock.alarms.isEmpty }
    }

    @Test func socketMutoSiRiapre() async throws {
        ticket()
        let jam = makeJam(.init(initialPings: 1, pingInterval: 10, staleAfter: 35))
        let socket = try await joined(jam)
        // Nessun messaggio per più di 35 secondi, nemmeno i pong: al ping dopo il socket si chiude da qui.
        for _ in 0..<4 {
            await until { clock.alarms == [10] }
            clock.advance(by: 10)
        }
        await until("chiuso da qui") { socket.closedWith?.code == 1001 }
        await until("in riconnessione") { await jam.status == .reconnecting(attempt: 1) }
        #expect(socket.pings.count == 4)
        await jam.leave()
    }

    @Test func coiPongIlSocketRestaVivo() async throws {
        ticket()
        let jam = makeJam(.init(initialPings: 1, pingInterval: 10, staleAfter: 35))
        let socket = try await joined(jam)
        for round in 1...6 {
            await until { clock.alarms == [10] }
            socket.push(#"{"t":"pong","c":\#(round),"s":\#(serverStart + Int64(round) * 10_000)}"#)
            await until { await jam.clockSync.samples.count == min(round, 8) }
            clock.advance(by: 10)
        }
        await until { socket.pings.count == 7 }
        #expect(socket.closedWith == nil)
        #expect(await jam.status == .connected)
        await jam.leave()
    }

    // MARK: Chiusure

    @Test func uscire() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        await jam.leave()
        #expect(socket.closedWith == SocketClose(code: 1000, reason: "leave"))
        #expect(await jam.status == .closed(.left))
        #expect(await jam.code == nil)
        #expect(await jam.state == nil)
        // Nessun tentativo di rientrare.
        await settle()
        #expect(http.count("POST", ticketPath) == 1)
        #expect(sockets.sockets.count == 1)
    }

    @Test func toltiDallaStanza() async throws {
        ticket()
        let jam = makeJam()
        let socket = try await joined(jam)
        // Il server manda il congedo e poi chiude col codice 4003.
        socket.push(#"{"t":"error","code":"kicked"}"#)
        socket.drop(SocketClose(code: JamCloseCode.kicked, reason: "kicked"))
        await until { await jam.status == .closed(.kicked) }
        await settle()
        #expect(http.count("POST", ticketPath) == 1)
    }

    @Test func chiusureDalCodiceDelSocket() async throws {
        for (code, closure) in [(JamCloseCode.ended, JamClosure.ended), (JamCloseCode.kicked, .kicked), (JamCloseCode.removed, .accountRemoved)] {
            let http = FakeTransport()
            http.on("POST", ticketPath, json: #"{"ticket":"tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expires_at":1}"#)
            let sockets = FakeSocketTransport()
            let jam = JamClient(client: makeClient(http, token: testToken), socket: sockets, clock: clock)
            let joining = Task { try await jam.join(code: "T9UKK8") }
            await until { sockets.sockets.count == 1 }
            sockets.sockets[0].push(stateMessage(rev: 1, serverTime: serverStart))
            try await joining.value
            sockets.sockets[0].drop(SocketClose(code: code))
            await until("chiusura \(code)") { await jam.status == .closed(closure) }
            #expect(http.count("POST", ticketPath) == 1)
        }
    }

    @Test func stanzaSparitaDuranteUnaCaduta() async throws {
        ticket()
        http.on("POST", ticketPath, status: 404, json: #"{"error":"not_found","message":"Room not found."}"#)
        let jam = makeJam()
        let socket = try await joined(jam)
        socket.drop()
        await until { clock.alarms == [1] }
        clock.advance(by: 1)
        // Si era dentro e ora la stanza non c'è più: è finita.
        await until { await jam.status == .closed(.ended) }
    }

    @Test func sessioneScadutaDuranteUnaCaduta() async throws {
        ticket()
        try http.on("POST", ticketPath, status: 401, fixture: "unauthorized")
        let jam = makeJam()
        let socket = try await joined(jam)
        socket.drop()
        await until { clock.alarms == [1] }
        clock.advance(by: 1)
        await until { await jam.status == .closed(.sessionExpired) }
    }

    @Test func primoIngressoRifiutatoNonRiprova() async throws {
        // La stanza non c'è.
        http.on("POST", ticketPath, status: 404, json: #"{"error":"not_found","message":"Room not found."}"#)
        let missing = makeJam()
        do {
            try await missing.join(code: "T9UKK8")
            Issue.record("doveva fallire")
        } catch APIError.notFound {}
        #expect(await missing.status == .closed(.notFound))
        #expect(http.count("POST", ticketPath) == 1)
        #expect(clock.alarms.isEmpty)
    }

    @Test func primoIngressoConStanzaPienaOTolti() async throws {
        ticket()
        sockets.refuseNext(SocketRefused(status: 409))
        let full = makeJam()
        await #expect(throws: JamError.closed(.roomFull)) { try await full.join(code: "T9UKK8") }
        #expect(await full.status == .closed(.roomFull))

        sockets.refuseNext(SocketRefused(status: 403))
        let kicked = makeJam()
        await #expect(throws: JamError.closed(.kicked)) { try await kicked.join(code: "T9UKK8") }

        sockets.refuseNext(SocketRefused(status: 404))
        let hidden = makeJam()
        await #expect(throws: JamError.closed(.notFound)) { try await hidden.join(code: "T9UKK8") }
    }

    @Test func primoIngressoSenzaReteLoDiceAChiHaChiamato() async throws {
        http.fail("POST", ticketPath)
        let jam = makeJam()
        await #expect(throws: APIError.networkDown(.notConnectedToInternet)) { try await jam.join(code: "T9UKK8") }
        guard case .closed(.failed) = await jam.status else {
            Issue.record("doveva essere chiusa")
            return
        }
        #expect(clock.alarms.isEmpty)

        // Biglietto rifiutato all'apertura del socket, al primo colpo: non si insiste.
        let other = FakeTransport()
        other.on("POST", ticketPath, json: #"{"ticket":"tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expires_at":1}"#)
        sockets.refuseNext(SocketRefused(status: 401))
        let refused = JamClient(client: makeClient(other, token: testToken), socket: sockets, clock: clock)
        await #expect(throws: SocketRefused(status: 401)) { try await refused.join(code: "T9UKK8") }
    }

    @Test func rientrareDopoEssereUsciti() async throws {
        ticket()
        let jam = makeJam()
        _ = try await joined(jam)
        await jam.leave()
        let again = Task { try await jam.join(code: "T9UKK8") }
        await until { sockets.sockets.count == 2 }
        sockets.sockets[1].push(stateMessage(rev: 1, serverTime: serverStart))
        try await again.value
        #expect(await jam.status == .connected)
        await jam.leave()
    }

    @Test func comeSiChiudeDaOgniErrore() {
        #expect(JamClient.closure(for: SocketClose(code: 4000), everConnected: true) == .ended)
        #expect(JamClient.closure(for: SocketClose(code: 4003), everConnected: true) == .kicked)
        #expect(JamClient.closure(for: SocketClose(code: 4004), everConnected: true) == .accountRemoved)
        // Una chiusura qualunque (rete, server che si riavvia) non è una fine: si riprova.
        for code in [1000, 1001, 1006, 1011, 1012] {
            #expect(JamClient.closure(for: SocketClose(code: code), everConnected: true) == nil)
        }
        #expect(JamClient.closure(for: SocketRefused(status: 401), everConnected: true) == nil)
        #expect(JamClient.closure(for: SocketRefused(status: 500), everConnected: true) == nil)
        #expect(JamClient.closure(for: SocketRefused(status: 404), everConnected: true) == .ended)
        #expect(JamClient.closure(for: SocketRefused(status: 404), everConnected: false) == .notFound)
        #expect(JamClient.closure(for: APIError.networkDown(.timedOut), everConnected: true) == nil)
        #expect(JamClient.closure(for: APIError.notSignedIn, everConnected: true) == .sessionExpired)
        #expect(JamClient.closure(for: URLError(.networkConnectionLost), everConnected: true) == nil)
        let limited = APIError.rateLimited(retryAfter: 60, APIFailure(code: "rate_limited", status: 429, message: ""))
        #expect(JamClient.closure(for: limited, everConnected: true) == nil)
        let broken = APIError.server(APIFailure(code: "server_error", status: 500, message: ""))
        #expect(JamClient.closure(for: broken, everConnected: true) == nil)
        let refused = APIError.forbidden(APIFailure(code: "forbidden", status: 403, message: ""))
        #expect(JamClient.closure(for: refused, everConnected: true) == .failed("forbidden"))
    }
}
