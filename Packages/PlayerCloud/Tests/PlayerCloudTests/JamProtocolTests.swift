import Foundation
import Testing
@testable import PlayerCloud
import PlayerModels

/// Il protocollo delle stanze: quello che parte deve essere quello che `room.js` legge, e quello che arriva (qui i
/// messaggi veri di una stanza locale) deve leggersi tutto.
@Suite struct JamProtocolTests {
    private func json(_ command: JamCommand) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(try command.text().utf8))
    }

    @Test func messaggiDalClient() throws {
        #expect(try json(.ping(7)) == .object(["t": .string("ping"), "c": .number(7)]))
        #expect(try json(.pause) == .object(["t": .string("pause")]))
        #expect(try json(.end) == .object(["t": .string("end")]))
        #expect(try json(.play(positionMs: nil)) == .object(["t": .string("play")]))
        #expect(try json(.play(positionMs: 1500)) == .object(["t": .string("play"), "position_ms": .number(1500)]))
        #expect(try json(.seek(positionMs: 60_000)) == .object(["t": .string("seek"), "position_ms": .number(60_000)]))
        #expect(try json(.skip(.next)) == .object(["t": .string("skip"), "to": .string("next")]))
        #expect(try json(.skip(.previous)) == .object(["t": .string("skip"), "to": .string("prev")]))
        #expect(try json(.skip(.item("abc"))) == .object(["t": .string("skip"), "to": .string("abc")]))
        #expect(try json(.queueRemove(id: "abc")) == .object(["t": .string("queue.remove"), "id": .string("abc")]))
        // Senza `after` va in cima: il campo non parte.
        #expect(try json(.queueMove(id: "abc", after: nil)) == .object(["t": .string("queue.move"), "id": .string("abc")]))
        #expect(try json(.queueMove(id: "abc", after: "def")) == .object(["t": .string("queue.move"), "id": .string("abc"), "after": .string("def")]))
        #expect(try json(.settings(guestsCanAdd: false, guestsCanControl: nil)) == .object(["t": .string("settings"), "guests_can_add": .bool(false)]))
        #expect(try json(.settings(guestsCanAdd: nil, guestsCanControl: true)) == .object(["t": .string("settings"), "guests_can_control": .bool(true)]))
        #expect(try json(.kick(userID: "u1")) == .object(["t": .string("kick"), "user_id": .string("u1")]))
        #expect(try json(.host(userID: "u1")) == .object(["t": .string("host"), "user_id": .string("u1")]))
        #expect(try json(.react(emoji: "🔥")) == .object(["t": .string("react"), "emoji": .string("🔥")]))
    }

    @Test func aggiuntaInCoda() throws {
        let end = try json(.queueAdd(tracks: [track(1), track(2)], next: false))
        #expect(end["t"] == .string("queue.add"))
        #expect(end["tracks"]?.arrayValue?.count == 2)
        #expect(end["tracks"]?.arrayValue?[0]["key"] == .string("isrc:TEST00000001"))
        #expect(end["tracks"]?.arrayValue?[0]["duration_ms"] == .number(180_000))
        #expect(end["next"] == nil)
        #expect(try json(.queueAdd(tracks: [track(1)], next: true))["next"] == .bool(true))
        #expect(JamCommand.maxTracksPerAdd == 50)
    }

    @Test func consigliatiDellaRiproduzioneAutomatica() throws {
        let sent = try json(.queueAutoplay(tracks: [track(1), track(2)], after: "i9"))
        #expect(sent["t"] == .string("queue.autoplay"))
        #expect(sent["after"] == .string("i9"))
        #expect(sent["tracks"]?.arrayValue?.count == 2)
        #expect(sent["next"] == nil)
        #expect(JamCommand.maxAutoplayTracks == 10)
        #expect(JamCommand.autoplayLowWater == 2)
        // I rifiuti della riproduzione automatica si riconoscono dal nome; gli altri no.
        #expect(JamErrorCode.autoplayStale.isAutoplay)
        #expect(JamErrorCode(rawValue: "autoplay_not_host").isAutoplay)
        #expect(!JamErrorCode.forbidden.isAutoplay)
        #expect(!JamErrorCode.endOfQueue.isAutoplay)
    }

    @Test func elementoMessoDallaRiproduzioneAutomatica() throws {
        let auto = try JSONDecoder().decode(PlaylistItem.self, from: Data(
            #"{"id":"a1","track":{"key":"dz:1","title":"Uno","duration_ms":1000},"added_by":null,"added_at":5,"autoplay":true}"#.utf8))
        #expect(auto.autoplay)
        #expect(auto.addedBy == nil)
        let hand = try JSONDecoder().decode(PlaylistItem.self, from: Data(
            #"{"id":"a2","track":{"key":"dz:2","title":"Due"},"added_by":"u1","added_at":5}"#.utf8))
        #expect(!hand.autoplay)
        // Scritto come il server: `autoplay` solo quando è vero.
        let written = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(hand))
        #expect(written["autoplay"] == nil)
        #expect(written["added_by"] == .string("u1"))
        #expect(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(auto))["autoplay"] == .bool(true))
    }

    @Test func aChiToccaContinuareLaMusica() throws {
        func state(host: String = adaID, queue: [String], current: String?) throws -> JamState {
            try JSONDecoder().decode(JamState.self, from: Data(stateMessage(
                rev: 1, serverTime: 5000, host: host, queue: queue.map { ($0, 1000) },
                current: current.map { ($0, 0, 5000, true) }).utf8))
        }
        // Il penultimo in corso: tocca all'ospite, dopo l'ultimo elemento.
        #expect(try state(queue: ["a", "b", "c"], current: "b").autoplayAnchor(for: adaID)?.id == "c")
        #expect(try state(queue: ["a", "b", "c"], current: "c").autoplayAnchor(for: adaID)?.id == "c")
        #expect(try state(queue: ["a", "b", "c"], current: "c").upcomingCount == 0)
        // Due davanti: non serve ancora.
        #expect(try state(queue: ["a", "b", "c"], current: "a").autoplayAnchor(for: adaID) == nil)
        #expect(try state(queue: ["a", "b", "c"], current: "a").upcomingCount == 2)
        // Niente in corso (o coda vuota): non si continua da soli.
        #expect(try state(queue: ["a"], current: nil).autoplayAnchor(for: adaID) == nil)
        #expect(try state(queue: [], current: nil).upcomingCount == nil)
        // Non tocca agli invitati: solo a chi ospita, anche quando la stanza passa a un altro.
        #expect(try state(queue: ["a"], current: "a").autoplayAnchor(for: benID) == nil)
        #expect(try state(host: benID, queue: ["a"], current: "a").autoplayAnchor(for: benID)?.id == "a")
    }

    private struct Logged: Decodable {
        var msg: JSONValue?
        var closed: Int?
    }

    /// I messaggi arrivati a un ospite in una stanza vera, in ordine.
    private func log() throws -> [JamMessage] {
        try decodeFixture("jam_socket_log", as: [Logged].self).compactMap(\.msg).map { message in
            try JamMessage(text: String(decoding: JSONEncoder().encode(message), as: UTF8.self))
        }
    }

    @Test func messaggiVeriDelServer() throws {
        let messages = try log()
        let kinds = messages.map { message -> String in
            switch message {
            case .pong: return "pong"
            case .state(let state): return "state\(state.rev)"
            case .reaction: return "reaction"
            case .error(let code): return "error:\(code)"
            case .ended: return "ended"
            case .unknown(let type): return "?\(type)"
            }
        }
        #expect(kinds == ["state2", "pong", "state3", "state4", "state5", "state6", "error:forbidden", "reaction", "error:unknown_type", "state7", "ended"])
        // Il socket dopo `ended` si chiude col codice 4000.
        #expect(try decodeFixture("jam_socket_log", as: [Logged].self).last?.closed == JamCloseCode.ended)
    }

    @Test func statoDiUnaStanzaVera() throws {
        let states = try log().compactMap { message -> JamState? in
            if case .state(let state) = message { return state } else { return nil }
        }
        // Rev 2: entra il secondo. Coda vuota, niente in corso.
        let joined = states[0]
        #expect(joined.rev == 2)
        #expect(joined.hostID == adaID)
        #expect(joined.people.map(\.handle) == ["ada19629", "ben19629"])
        #expect(joined.people[0].avatar?.type == "image/png")
        #expect(joined.people[0].joinedAt < joined.people[1].joinedAt)
        #expect(joined.settings == JamSettings(guestsCanAdd: true, guestsCanControl: false))
        #expect(joined.queue.isEmpty)
        #expect(joined.current == nil)
        #expect(joined.currentItem == nil)
        #expect(joined.isHost(adaID))
        #expect(joined.canControl(benID) == false)
        #expect(joined.canAdd(benID))

        // Rev 3: l'ospite aggiunge un brano. Rev 4: parte.
        #expect(states[1].queue.count == 1)
        #expect(states[1].queue[0].addedBy == benID)
        #expect(states[1].current == nil)
        let playing = states[2]
        #expect(playing.current == JamCurrent(itemID: "2z62zehqbpr52tp7rok4", positionMs: 0, at: ServerTime(milliseconds: 1_795_769_597_373), playing: true))
        #expect(playing.serverTime.milliseconds == 1_795_769_597_373)
        #expect(playing.currentItem?.track.title == "A track")
        #expect(playing.currentItem?.track.durationMs == 180_000)

        // Rev 5: pausa dopo 301 ms. Rev 6: salto a un minuto, da fermi.
        #expect(states[3].current?.playing == false)
        #expect(states[3].current?.positionMs == 301)
        #expect(states[4].current?.positionMs == 60_000)
        #expect(states[4].current?.playing == false)

        // Rev 7: chi ospitava è uscito, la stanza è passata all'altro.
        #expect(states[5].hostID == benID)
        #expect(states[5].people.map(\.userID) == [benID])
        #expect(states[5].isHost(benID))
    }

    @Test func altriMessaggiDelServer() throws {
        #expect(try JamMessage(text: #"{"t":"pong","c":1,"s":1795769597122}"#) == .pong(c: 1, serverTime: ServerTime(milliseconds: 1_795_769_597_122)))
        // Il server rimanda `c` com'è arrivato: se non era un numero, qui non serve a niente ma non rompe.
        #expect(try JamMessage(text: #"{"t":"pong","c":"abc","s":5}"#) == .pong(c: nil, serverTime: ServerTime(milliseconds: 5)))
        #expect(try JamMessage(text: #"{"t":"pong","c":null,"s":5}"#) == .pong(c: nil, serverTime: ServerTime(milliseconds: 5)))
        #expect(try JamMessage(text: #"{"t":"reaction","user_id":"u1","emoji":"🔥"}"#) == .reaction(userID: "u1", emoji: "🔥"))
        #expect(try JamMessage(text: #"{"t":"error","code":"end_of_queue"}"#) == .error(.endOfQueue))
        #expect(try JamMessage(text: #"{"t":"error","code":"kicked"}"#) == .error(.kicked))
        #expect(try JamMessage(text: #"{"t":"error","code":"qualcosa_di_nuovo"}"#) == .error(JamErrorCode(rawValue: "qualcosa_di_nuovo")))
        #expect(try JamMessage(text: #"{"t":"ended"}"#) == .ended)
        // Un tipo che non si conosce ancora si ignora, non fa cadere niente.
        #expect(try JamMessage(text: #"{"t":"typing","user_id":"u1"}"#) == .unknown("typing"))
        #expect(throws: (any Error).self) { try JamMessage(text: "non è json") }
        #expect(throws: (any Error).self) { try JamMessage(text: #"{"senza":"tipo"}"#) }
    }

    @Test func fineDiUnBranoConNumeriConLaVirgola() throws {
        // Finita la coda la stanza si ferma in fondo all'ultimo: posizione e istante possono non essere interi.
        let state = try JSONDecoder().decode(JamState.self, from: Data(stateMessage(rev: 9, serverTime: 5000).replacingOccurrences(
            of: #""current":null"#, with: #""current":{"item_id":"x","position_ms":215000.5,"at":4999.5,"playing":false}"#).utf8))
        #expect(state.current?.positionMs == 215_001)
        #expect(state.current?.at.milliseconds == 5000)
    }
}

@Suite struct ClockSyncTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func server(_ local: Date, offset: TimeInterval) -> ServerTime {
        ServerTime(local.addingTimeInterval(offset))
    }

    @Test func unGiro() {
        var sync = ClockSync()
        #expect(sync.offset == nil)
        #expect(sync.serverTime(at: base) == nil)
        // Mandato a 0, tornato a 100 ms; il server (avanti di 2 secondi) ha letto la sua ora a metà viaggio.
        sync.record(sentAt: base, receivedAt: base.addingTimeInterval(0.1), serverTime: server(base.addingTimeInterval(0.05), offset: 2))
        #expect(sync.samples.count == 1)
        #expect(abs(sync.samples[0].roundTrip - 0.1) < 0.000_001)
        #expect(abs(sync.offset! - 2) < 0.000_001)
        #expect(abs(sync.serverTime(at: base)!.timeIntervalSince(base) - 2) < 0.000_001)
    }

    @Test func orologioDiQuiAvanti() {
        var sync = ClockSync()
        sync.record(sentAt: base, receivedAt: base.addingTimeInterval(0.04), serverTime: server(base.addingTimeInterval(0.02), offset: -3.5))
        #expect(abs(sync.offset! + 3.5) < 0.000_001)
    }

    @Test func valeIlGiroColViaggioPiùCorto() {
        var sync = ClockSync()
        // Un giro lento e sbilanciato (andata lunga): dà uno scarto sbagliato di 150 ms.
        sync.record(sentAt: base, receivedAt: base.addingTimeInterval(0.4), serverTime: server(base.addingTimeInterval(0.35), offset: 1))
        #expect(abs(sync.offset! - 1.15) < 0.000_001)
        // Uno veloce: sbaglia al massimo di metà del suo viaggio, e vince.
        let later = base.addingTimeInterval(1)
        sync.record(sentAt: later, receivedAt: later.addingTimeInterval(0.02), serverTime: server(later.addingTimeInterval(0.01), offset: 1))
        #expect(abs(sync.offset! - 1) < 0.000_001)
        // Un altro lento dopo non lo scalza.
        let last = base.addingTimeInterval(2)
        sync.record(sentAt: last, receivedAt: last.addingTimeInterval(0.3), serverTime: server(last.addingTimeInterval(0.05), offset: 1))
        #expect(abs(sync.offset! - 1) < 0.000_001)
        #expect(abs(sync.best!.roundTrip - 0.02) < 0.000_001)
    }

    @Test func siTengonoSoloGliUltimiOtto() {
        var sync = ClockSync()
        // Il primo è il più veloce di tutti, ma dopo altri otto giri è uscito dalla finestra.
        sync.record(sentAt: base, receivedAt: base.addingTimeInterval(0.01), serverTime: server(base.addingTimeInterval(0.005), offset: 9))
        for i in 1...8 {
            let at = base.addingTimeInterval(Double(i))
            let trip = 0.05 + Double(i) * 0.01
            sync.record(sentAt: at, receivedAt: at.addingTimeInterval(trip), serverTime: server(at.addingTimeInterval(trip / 2), offset: 1 + Double(i) / 100))
        }
        #expect(sync.samples.count == ClockSync.window)
        #expect(ClockSync.window == 8)
        // Fra gli otto rimasti il più veloce è il primo di loro (60 ms), col suo scarto.
        #expect(abs(sync.best!.roundTrip - 0.06) < 0.000_001)
        #expect(abs(sync.offset! - 1.01) < 0.000_001)
    }

    @Test func aParitàValeIlPiùRecente() {
        var sync = ClockSync()
        sync.record(sentAt: base, receivedAt: base.addingTimeInterval(0.5), serverTime: server(base.addingTimeInterval(0.25), offset: 1))
        let later = base.addingTimeInterval(10)
        sync.record(sentAt: later, receivedAt: later.addingTimeInterval(0.5), serverTime: server(later.addingTimeInterval(0.25), offset: 1.5))
        #expect(abs(sync.offset! - 1.5) < 0.000_001)
    }

    @Test func unViaggioNegativoSiScarta() {
        var sync = ClockSync()
        sync.record(sentAt: base, receivedAt: base.addingTimeInterval(-1), serverTime: ServerTime(base))
        #expect(sync.samples.isEmpty)
    }

    @Test func posizioneComeLaCalcolaIlServer() {
        let playing = JamCurrent(itemID: "a", positionMs: 10_000, at: ServerTime(milliseconds: 1_000_000), playing: true)
        #expect(JamTimeline.positionMs(of: playing, durationMs: 180_000, serverNowMs: 1_000_000) == 10_000)
        #expect(JamTimeline.positionMs(of: playing, durationMs: 180_000, serverNowMs: 1_004_500) == 14_500)
        // Mai oltre la fine del brano, se la durata si sa; senza durata va avanti.
        #expect(JamTimeline.positionMs(of: playing, durationMs: 180_000, serverNowMs: 2_000_000) == 180_000)
        #expect(JamTimeline.positionMs(of: playing, durationMs: nil, serverNowMs: 2_000_000) == 1_010_000)
        // Un orologio stimato male, un attimo indietro: mai sotto zero.
        let fresh = JamCurrent(itemID: "a", positionMs: 0, at: ServerTime(milliseconds: 1_000_000), playing: true)
        #expect(JamTimeline.positionMs(of: fresh, durationMs: nil, serverNowMs: 999_900) == 0)
        // Da fermi la posizione non si muove.
        let paused = JamCurrent(itemID: "a", positionMs: 10_000, at: ServerTime(milliseconds: 1_000_000), playing: false)
        #expect(JamTimeline.positionMs(of: paused, durationMs: 180_000, serverNowMs: 5_000_000) == 10_000)

        let item = PlaylistItem(id: "a", track: track(1, durationMs: 0), addedBy: nil, addedAt: ServerTime(milliseconds: 1))
        #expect(JamTimeline.duration(of: item) == nil)
        #expect(JamTimeline.duration(of: PlaylistItem(id: "a", track: track(1), addedBy: nil, addedAt: ServerTime(milliseconds: 1))) == 180_000)
        #expect(JamTimeline.duration(of: nil) == nil)
        #expect(JamPlayhead(itemID: "a", positionMs: 14_500, playing: true).position == 14.5)
    }
}

@Suite struct SyncAdviceTests {
    private func rate(_ advice: SyncAdvice) -> Double? {
        if case .nudge(let rate) = advice { return rate } else { return nil }
    }

    @Test func sottoIQuarantaMillisecondiSiÈATempo() {
        #expect(SyncAdvice.advise(local: 10, expected: 10) == .inSync)
        #expect(SyncAdvice.advise(local: 10, expected: 10.039) == .inSync)
        #expect(SyncAdvice.advise(local: 10.039, expected: 10) == .inSync)
        #expect(SyncAdvice.advise(local: 100, expected: 100.0399) == .inSync)
    }

    @Test func daQuarantaMillisecondiAUnSecondoEMezzoSiRincorre() throws {
        // Proprio 40 ms è già fuori tempo; proprio 1,5 s è ancora un ritocco.
        #expect(rate(SyncAdvice.advise(local: 10, expected: 10.040)) != nil)
        #expect(rate(SyncAdvice.advise(local: 10.040, expected: 10)) != nil)
        #expect(rate(SyncAdvice.advise(local: 10, expected: 11.5)) != nil)
        #expect(rate(SyncAdvice.advise(local: 11.5, expected: 10)) != nil)

        // Indietro: più veloce. Avanti: più lento.
        let behind = try #require(rate(SyncAdvice.advise(local: 10, expected: 10.5)))
        let ahead = try #require(rate(SyncAdvice.advise(local: 10.5, expected: 10)))
        #expect(behind > 1)
        #expect(ahead < 1)
        #expect(abs(behind - 1.04) < 1e-9)
        #expect(abs(ahead - 0.96) < 1e-9)

        // Uno scarto piccolo si recupera piano: 40 ms in due secondi vuol dire il 2 %.
        let small = try #require(rate(SyncAdvice.advise(local: 10, expected: 10.040)))
        #expect(abs(small - 1.02) < 1e-9)
        let middle = try #require(rate(SyncAdvice.advise(local: 10, expected: 10.060)))
        #expect(abs(middle - 1.03) < 1e-9)
    }

    @Test func laVelocitàNonCambiaMaiPiùDelQuattroPerCento() throws {
        for step in 0...1460 {
            let drift = 0.040 + Double(step) / 1000
            for sign in [1.0, -1.0] {
                let advice = SyncAdvice.advise(local: 50, expected: 50 + sign * drift)
                let value = try #require(rate(advice), "scarto \(sign * drift)")
                #expect(value >= 0.96 - 1e-12 && value <= 1.04 + 1e-12)
                #expect(sign > 0 ? value > 1 : value < 1)
            }
        }
    }

    @Test func oltreUnSecondoEMezzoSiSalta() {
        #expect(SyncAdvice.advise(local: 10, expected: 11.501) == .seek(to: 11.501))
        #expect(SyncAdvice.advise(local: 11.501, expected: 10) == .seek(to: 10))
        #expect(SyncAdvice.advise(local: 0, expected: 125.25) == .seek(to: 125.25))
    }

    @Test func daFermiNonSiRincorre() {
        #expect(SyncAdvice.advise(local: 10, expected: 10.01, playing: false) == .inSync)
        #expect(SyncAdvice.advise(local: 10, expected: 10.5, playing: false) == .seek(to: 10.5))
        #expect(SyncAdvice.advise(local: 10, expected: 60, playing: false) == .seek(to: 60))
    }

    @Test func leSoglieSonoQuelleDelContratto() {
        #expect(SyncAdvice.tolerance == 0.040)
        #expect(SyncAdvice.seekThreshold == 1.5)
        #expect(SyncAdvice.maxRateChange == 0.04)
    }
}
