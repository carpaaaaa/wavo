import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCloud
import PlayerModels

/// L'orologio è finto: va avanti solo quando la prova lo sposta, e le attese di chi manda l'ascolto si leggono
/// come sveglie (`clock.alarms`).
@Suite struct PresenceReporterTests {
    private let clock = ManualClock()
    private let http: FakeTransport
    private let path = "/v1/me/presence"

    init() {
        http = FakeTransport(clock: clock)
    }

    private func reporter() -> PresenceReporter {
        PresenceReporter(client: makeClient(http, token: testToken), clock: clock)
    }

    private func shared(_ value: Bool = true) {
        http.on("PUT", path, json: #"{"shared":\#(value)}"#)
    }

    private func puts() -> [URLRequest] { http.requests("PUT", path) }

    private func sent(_ index: Int) throws -> JSONValue { try body(puts()[index]) }

    @Test func subitoAlCambioPoiOgniTrentaSecondi() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 10_000, playing: true, context: PresenceContext(kind: .album, id: "a1"))
        await until("prima chiamata") { puts().count == 1 }
        #expect(try sent(0)["track"]?["key"] == .string("isrc:TEST00000001"))
        #expect(try sent(0)["position_ms"] == .number(10_000))
        #expect(try sent(0)["playing"] == .bool(true))
        #expect(try sent(0)["context"] == .object(["kind": .string("album"), "id": .string("a1")]))

        // Poi la sveglia è a trenta secondi, e la posizione va avanti da sola.
        await until("sveglia a 30") { clock.alarms == [30] }
        clock.advance(by: 29)
        await settle()
        #expect(puts().count == 1)
        clock.advance(by: 1)
        await until("seconda chiamata") { puts().count == 2 }
        #expect(try sent(1)["position_ms"] == .number(40_000))
        #expect(try sent(1)["playing"] == .bool(true))

        await until("sveglia a 30") { clock.alarms == [30] }
        clock.advance(by: 30)
        await until("terza chiamata") { puts().count == 3 }
        #expect(try sent(2)["position_ms"] == .number(70_000))
        #expect(await reporter.isShared == true)
        #expect(await reporter.callCount == 3)
        #expect(http.times.map { $0.timeIntervalSince(http.times[0]) } == [0, 30, 60])
    }

    @Test func laPosizioneNonEsceDalBrano() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1, durationMs: 25_000), positionMs: 10_000, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }
        clock.advance(by: 30)
        await until { puts().count == 2 }
        #expect(try sent(1)["position_ms"] == .number(25_000))
    }

    @Test func maiDueChiamateInMenoDiCinqueSecondi() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }

        // Un secondo dopo cambia brano: non parte subito, aspetta che passino i cinque secondi.
        clock.advance(by: 1)
        await reporter.update(track: track(2), positionMs: 0, playing: true)
        await until("sveglia a 4") { clock.alarms == [4] }
        // Un altro cambio nel frattempo: resta una sveglia sola, e partirà solo l'ultimo stato.
        clock.advance(by: 1)
        await reporter.update(track: track(3), positionMs: 500, playing: true)
        await until("sveglia a 3") { clock.alarms == [3] }
        // Mezzi secondi: numeri che l'orologio finto somma senza resti.
        clock.advance(by: 2.5)
        await settle()
        #expect(puts().count == 1)
        clock.advance(by: 0.5)
        await until("seconda chiamata") { puts().count == 2 }
        #expect(try sent(1)["track"]?["key"] == .string("isrc:TEST00000003"))
        #expect(try sent(1)["position_ms"] == .number(3500))
        #expect(http.times[1].timeIntervalSince(http.times[0]) == 5)
        // Il brano 2 non è mai partito verso il server.
        #expect(try puts().allSatisfy { try body($0)["track"]?["key"] != .string("isrc:TEST00000002") })
    }

    @Test func rafficaDiCambiRestaSottoIlLimite() async throws {
        shared()
        let reporter = reporter()
        // Un cambio di brano al secondo per un minuto.
        for second in 0..<60 {
            await reporter.update(track: track(second), positionMs: 0, playing: true)
            await settle(0.004)
            clock.advance(by: 1)
            await settle(0.004)
        }
        await settle()
        let times = http.times
        #expect(times.count >= 3)
        #expect(times.count <= 13)
        for (earlier, later) in zip(times, times.dropFirst()) {
            #expect(later.timeIntervalSince(earlier) >= 5)
        }
    }

    @Test func aggiornamentiSenzaCambiNonChiamano() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }
        // L'app dice la posizione a ogni secondo: è solo il brano che va avanti.
        for second in 1...20 {
            clock.advance(by: 1)
            await reporter.update(track: track(1), positionMs: second * 1000, playing: true)
        }
        await until("sveglia ancora quella dei 30") { clock.alarms == [10] }
        #expect(puts().count == 1)
    }

    @Test func unSaltoParteSubito() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }
        clock.advance(by: 10)
        // Dovrebbe essere a 10 secondi: 12 è ancora lui, 90 è un salto.
        await reporter.update(track: track(1), positionMs: 12_000, playing: true)
        await until { clock.alarms == [20] }
        #expect(puts().count == 1)
        await reporter.update(track: track(1), positionMs: 90_000, playing: true)
        await until("chiamata del salto") { puts().count == 2 }
        #expect(try sent(1)["position_ms"] == .number(90_000))
    }

    @Test func inPausaUnaChiamataEPoiSilenzio() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }
        clock.advance(by: 12)
        await reporter.update(track: track(1), positionMs: 12_000, playing: false)
        await until("chiamata della pausa") { puts().count == 2 }
        #expect(try sent(1)["playing"] == .bool(false))
        #expect(try sent(1)["position_ms"] == .number(12_000))

        // Da fermi non c'è più nessuna sveglia: l'orologio del server è fermo, non serve altro.
        await until("nessuna sveglia") { clock.alarms.isEmpty }
        clock.advance(by: 600)
        await settle()
        #expect(puts().count == 2)
        #expect(clock.alarms.isEmpty)

        // Si riprende: di nuovo subito, e ripartono i trenta secondi.
        await reporter.update(track: track(1), positionMs: 12_000, playing: true)
        await until("chiamata della ripresa") { puts().count == 3 }
        #expect(try sent(2)["playing"] == .bool(true))
        await until { clock.alarms == [30] }
    }

    @Test func pausaBreveDentroICinqueSecondiNonArrivaAlServer() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }
        clock.advance(by: 1)
        await reporter.update(track: track(1), positionMs: 1000, playing: false)
        await until { clock.alarms == [4] }
        clock.advance(by: 1)
        await reporter.update(track: track(1), positionMs: 1000, playing: true)
        await until { clock.alarms == [3] }
        clock.advance(by: 3)
        await until { puts().count == 2 }
        #expect(try sent(1)["playing"] == .bool(true))
        #expect(try puts().allSatisfy { try body($0)["playing"] == .bool(true) })
    }

    @Test func nienteInRiproduzioneFermaLOrologioColBranoDiPrima() async throws {
        shared()
        let reporter = reporter()
        // Senza un brano di prima non c'è niente da dire.
        await reporter.update(track: nil, positionMs: 0, playing: false)
        await settle()
        #expect(puts().isEmpty)

        await reporter.update(track: track(4), positionMs: 1000, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }
        clock.advance(by: 8)
        await reporter.update(track: nil, positionMs: 0, playing: false)
        await until { puts().count == 2 }
        #expect(try sent(1)["track"]?["key"] == .string("isrc:TEST00000004"))
        #expect(try sent(1)["playing"] == .bool(false))
        #expect(try sent(1)["position_ms"] == .number(9000))
        await until { clock.alarms.isEmpty }
    }

    @Test func gliErroriDiReteSiRiprovanoConAtteseCheRaddoppiano() async throws {
        http.fail("PUT", path)
        http.fail("PUT", path, .timedOut)
        http.on("PUT", path, status: 500, json: #"{"error":"server_error","message":"x"}"#)
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 }
        await until("riprova fra 5") { clock.alarms == [5] }
        #expect(await reporter.lastError == .networkDown(.notConnectedToInternet))
        clock.advance(by: 5)
        await until { puts().count == 2 }
        await until("riprova fra 10") { clock.alarms == [10] }
        clock.advance(by: 10)
        await until { puts().count == 3 }
        await until("riprova fra 20") { clock.alarms == [20] }
        clock.advance(by: 20)
        await until { puts().count == 4 }
        // Andata: si torna al ritmo normale, e la posizione è quella di adesso.
        await until("ritmo normale") { clock.alarms == [30] }
        #expect(try sent(3)["position_ms"] == .number(35_000))
        #expect(await reporter.lastError == nil)
        #expect(await reporter.isShared == true)
    }

    @Test func lAttesaDopoGliErroriHaUnTetto() {
        let backoff = PresenceReporter.Configuration().backoff
        #expect((1...8).map { backoff.delay(afterFailures: $0) } == [5, 10, 20, 40, 60, 60, 60, 60])
        #expect(backoff.delay(afterFailures: 0) == 0)
        #expect(backoff.delay(afterFailures: 500) == 60)
        // Il battito non può essere più fitto del limite fra due chiamate.
        #expect(PresenceReporter.Configuration(heartbeat: 1, minimumGap: 5).heartbeat == 5)
    }

    @Test func troppeRichiesteAspettaQuantoDiceIlServer() async throws {
        http.on("PUT", path, status: 429, json: #"{"error":"rate_limited","message":"x"}"#, headers: ["Retry-After": "90"])
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 }
        await until("riprova fra 90") { clock.alarms == [90] }
        clock.advance(by: 90)
        await until { puts().count == 2 }
    }

    @Test func sessioneScadutaSiFerma() async throws {
        try http.on("PUT", path, status: 401, fixture: "unauthorized")
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 }
        await until("errore visto") { await reporter.lastError?.code == "unauthorized" }
        #expect(clock.alarms.isEmpty)
        clock.advance(by: 120)
        await settle()
        #expect(puts().count == 1)
    }

    @Test func statoRifiutatoNonSiRipeteFinchéNonCambia() async throws {
        http.on("PUT", path, status: 400, json: #"{"error":"invalid_track","message":"x"}"#)
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 }
        await until { await reporter.lastError?.code == "invalid_track" }
        // Lo stesso brano, ripetuto: niente.
        clock.advance(by: 40)
        await reporter.update(track: track(1), positionMs: 40_000, playing: true)
        await settle()
        #expect(puts().count == 1)
        #expect(clock.alarms.isEmpty)
        // Un altro brano: si riparte.
        await reporter.update(track: track(2), positionMs: 0, playing: true)
        await until { puts().count == 2 }
        await until { clock.alarms == [30] }
    }

    @Test func condivisioneSpentaSiContaLoStesso() async throws {
        shared(false)
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 }
        await until { await reporter.isShared == false }
        // Il tempo di ascolto lo conta comunque il server: il battito continua.
        await until { clock.alarms == [30] }
    }

    @Test func smettereDiCondividere() async throws {
        shared()
        http.on("DELETE", path, status: 204, json: "")
        let reporter = reporter()
        await reporter.update(track: track(1), positionMs: 0, playing: true)
        await until { puts().count == 1 && clock.alarms == [30] }
        clock.advance(by: 2)
        await reporter.clear()
        // Parte subito, senza aspettare i cinque secondi, e poi non c'è più nessuna sveglia.
        #expect(http.count("DELETE", path) == 1)
        await until { clock.alarms.isEmpty }
        clock.advance(by: 100)
        await settle()
        #expect(puts().count == 1)
        #expect(await reporter.isShared == nil)
    }

    @Test func posizioneInSecondi() async throws {
        shared()
        let reporter = reporter()
        await reporter.update(track: track(1), position: 12.3456, playing: true)
        await until { puts().count == 1 }
        #expect(try sent(0)["position_ms"] == .number(12_346))
    }
}
