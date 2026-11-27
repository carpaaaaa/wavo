import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

/// Passaggi fra due brani col lettore vero, a volume zero.
///
/// Cosa si può controllare senza ascoltare: quello che esce da ogni tap (campione per campione, con la sua
/// posizione nel brano) e gli orologi dei due lettori rispetto all'ora della macchina. Quello che arriva alle
/// casse dopo il tap non si può catturare da qui: che il sistema rispetti gli orologi che dichiara è preso per buono.
extension OneAtATime {
    @MainActor
    @Suite(.serialized)
    struct TransitionTests {
        static let rate = 44_100.0

        @Test func dueBraniAttaccatiSiDannoIlCambioAlCampione() async throws {
            // Un seno solo, tagliato in due file: se il passaggio è giusto, in uscita torna il seno intero.
            let rig = Rig()
            let whole = sine(frequency: 440, amplitude: 0.25, sampleRate: Self.rate, frames: 88_200 * 2)
            let first = Array(whole[..<88_200]), second = Array(whole[88_200...])
            rig.scratch.writeWav("a.wav", channels: [first, first], sampleRate: Self.rate)
            rig.scratch.writeWav("b.wav", channels: [second, second], sampleRate: Self.rate)
            let a = rig.item("a.wav", album: "album"), b = rig.item("b.wav", album: "album")

            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.6 })
            let deckA = rig.engine.decks[0], deckB = rig.engine.decks[1]
            // L'ora della macchina in cui il primo brano arriverà in fondo, letta dal suo orologio mentre suona.
            let endOfA = try #require(deckA.hostTime(forMediaTime: 2.0))

            #expect(await waitUntil(timeout: 5) { rig.engine.currentItem == b })
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 0.5 })
            #expect(rig.engine.state == .playing)
            // L'ora in cui il secondo brano era al suo inizio, letta dal suo orologio mentre suona.
            let startOfB = try #require(deckB.hostTime(forMediaTime: 0))
            let gap = CMTimeSubtract(startOfB, endOfA).seconds
            #expect(abs(gap) < 0.002, "fra la fine del primo e l'inizio del secondo ci sono \(gap * 1000) ms")

            rig.engine.pause()
            await pause(0.3)
            #expect(rig.transitions == [.transition(from: a, to: b)])
            #expect(rig.endings == [.itemEnded(a)])

            // Il primo tap ha elaborato tutto il suo file (meno il primo campione, che è zero e passa per rincorsa).
            // Dopo la fine il tap riceve ancora qualche blocco di zeri, e zeri restano.
            let outA = try #require(rig.capture(deck: 0)).leftSamples
            #expect(outA.count >= 88_199)
            #expect(Array(outA.prefix(88_199)) == Array(first[1...]))
            #expect(outA.dropFirst(88_199).allSatisfy { $0 == 0 })
            // Il secondo è partito dal suo primo campione, senza perderne e senza rampa.
            let captureB = try #require(rig.capture(deck: 1))
            let segmentB = try #require(captureB.segments.first)
            #expect(segmentB.clean)
            #expect(abs(segmentB.position) <= 2)
            let outB = captureB.leftSamples
            #expect(outB.count > 20_000)
            #expect(Array(outB[..<20_000]) == Array(second[..<20_000]))
            rig.engine.shutdown()
        }

        @Test func attaccatiConLEqualizzatoreAcceso() async throws {
            // Con una curva accesa i filtri hanno memoria. Se il tap del primo brano finisce prima che parta quello
            // del secondo, la memoria passa di mano e l'uscita è quella di un flusso solo; se no, il secondo parte
            // da zero. Il motore mette l'ordine dalla parte giusta ma non può garantirlo (nelle prove è riuscito 23
            // volte su 23, ma non è una promessa): qui si controlla che il passaggio avvenga comunque e, quando la memoria passa, che il
            // risultato sia quello giusto. Che passi sempre non si può pretendere, e la prova non lo finge.
            var settings = AudioSettings(normalization: .off)
            settings.eq = EQSettings(enabled: true, gains: [9, 6, 3, 0, 0, 0, 0, 0, 0, 0], preampDB: -9, autoPreamp: false)
            let rig = Rig(settings: settings)
            let whole = sine(frequency: 55, amplitude: 0.25, sampleRate: Self.rate, frames: 66_150 * 2)
            let first = Array(whole[..<66_150]), second = Array(whole[66_150...])
            rig.scratch.writeWav("a.wav", channels: [first, first], sampleRate: Self.rate)
            rig.scratch.writeWav("b.wav", channels: [second, second], sampleRate: Self.rate)
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            rig.engine.prepareNext(rig.item("b.wav"))
            #expect(await waitUntil(timeout: 6) { rig.engine.currentItem?.id == "b.wav" && rig.engine.position > 0.6 })
            rig.engine.pause()
            await pause(0.3)

            let captureB = try #require(rig.capture(deck: 1))
            let segment = try #require(captureB.segments.first)
            let outB = captureB.leftSamples
            #expect(outB.count > 20_000)

            // Riferimento: lo stesso seno intero dentro una catena sola.
            var reference = DecodedAudio(sampleRate: Self.rate, channels: [whole, whole])
            reference = OfflineRenderer.render(reference, settings: settings)
            let expected = Array(reference.channels[0][66_150..<(66_150 + 8000)])
            let worst = zip(outB[..<8000], expected).map { abs($0 - $1) }.max() ?? 1
            if segment.tookHandoff {
                #expect(worst < 1e-4, "memoria passata ma uscita diversa di \(worst)")
            } else {
                // Partenza a freddo: i bassi alzati ripartono e nei primi millisecondi l'uscita si scosta.
                #expect(worst > 1e-4)
            }
            print("passaggio della memoria dei filtri: \(segment.tookHandoff ? "riuscito" : "non riuscito (il secondo tap è partito prima)")")
            rig.engine.shutdown()
        }

        @Test func laDissolvenzaSovrapponeIDueBraniComeChiesto() async throws {
            // Due toni di 4 secondi, dissolvenza di 2: il secondo parte quando al primo mancano 2 secondi.
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 4)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 4)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.6 })
            let deckA = rig.engine.decks[0], deckB = rig.engine.decks[1]
            let overlapStart = try #require(deckA.hostTime(forMediaTime: 2.0))

            #expect(await waitUntil(timeout: 5) { rig.engine.currentItem == b })
            // Il motore passa al secondo brano all'inizio della sovrapposizione, non alla fine.
            #expect(deckA.isStarted && deckB.isStarted)
            #expect(await waitUntil(timeout: 2) { rig.engine.position > 0.4 })
            let startOfB = try #require(deckB.hostTime(forMediaTime: 0))
            let offset = CMTimeSubtract(startOfB, overlapStart).seconds
            #expect(abs(offset) < 0.002, "il secondo brano è partito a \(offset * 1000) ms dal punto previsto")

            #expect(await waitUntil(timeout: 5) { rig.endings == [.itemEnded(a)] })
            #expect(await waitUntil(timeout: 2) { rig.engine.position > 2.6 })
            rig.engine.pause()
            await pause(0.3)
            #expect(rig.transitions == [.transition(from: a, to: b)])

            let full = pow(10, -12.0 / 20)
            func level(_ capture: TapCapture, at seconds: Double, frequency: Double) -> Double {
                // Il livello intorno a un istante del brano, su 50 ms.
                let segment = capture.segments[0]
                let center = Int(seconds * Self.rate) - Int(segment.position) + segment.index
                let samples = capture.leftSamples
                guard center - 1100 >= 0, center + 1105 <= samples.count else { return -1 }
                return amplitude(of: samples[(center - 1100)..<(center + 1105)], frequency: frequency, sampleRate: Self.rate) / full
            }
            let captureA = try #require(rig.capture(deck: 0)), captureB = try #require(rig.capture(deck: 1))
            // Il primo: pieno fino a 2 s, poi scende col coseno, muto alla fine.
            #expect(abs(level(captureA, at: 1.0, frequency: 440) - 1) < 0.01)
            #expect(abs(level(captureA, at: 1.9, frequency: 440) - 1) < 0.01)
            #expect(abs(level(captureA, at: 2.5, frequency: 440) - cos(0.25 * .pi / 2)) < 0.03)
            #expect(abs(level(captureA, at: 3.0, frequency: 440) - cos(0.5 * .pi / 2)) < 0.03)
            #expect(abs(level(captureA, at: 3.5, frequency: 440) - cos(0.75 * .pi / 2)) < 0.03)
            #expect(level(captureA, at: 3.9, frequency: 440) < 0.12)
            // Il secondo: sale col seno nei suoi primi 2 s, poi pieno.
            #expect(abs(level(captureB, at: 0.5, frequency: 880) - sin(0.25 * .pi / 2)) < 0.03)
            #expect(abs(level(captureB, at: 1.0, frequency: 880) - sin(0.5 * .pi / 2)) < 0.03)
            #expect(abs(level(captureB, at: 1.5, frequency: 880) - sin(0.75 * .pi / 2)) < 0.03)
            #expect(abs(level(captureB, at: 2.4, frequency: 880) - 1) < 0.01)
            // A metà i due livelli, sommati in potenza, fanno uno.
            let la = level(captureA, at: 3.0, frequency: 440), lb = level(captureB, at: 1.0, frequency: 880)
            #expect(abs(la * la + lb * lb - 1) < 0.05)
            rig.engine.shutdown()
        }

        @Test func nelloStessoAlbumNienteDissolvenza() async throws {
            // Dissolvenza accesa, ma i due brani sono dello stesso album: si attaccano e basta.
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 1.5
            settings.smartCrossfade = true
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 2)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 2)
            let a = rig.item("a.wav", album: "x"), b = rig.item("b.wav", album: "x")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 0.6 })
            let endOfA = try #require(rig.engine.decks[0].hostTime(forMediaTime: 2.0))
            #expect(await waitUntil(timeout: 5) { rig.engine.currentItem == b && rig.engine.position > 0.4 })
            let startOfB = try #require(rig.engine.decks[1].hostTime(forMediaTime: 0))
            #expect(abs(CMTimeSubtract(startOfB, endOfA).seconds) < 0.002)
            rig.engine.pause()
            await pause(0.3)
            // Nessuna discesa: il primo brano è uscito a livello pieno fino in fondo.
            let outA = try #require(rig.capture(deck: 0)).leftSamples
            #expect(outA.count >= 88_199)
            // Gli ultimi 50 ms del file (il primo campione, zero, non è registrato: l'ultimo sta a 88.198).
            let tail = amplitude(of: outA[(88_199 - 2205)..<88_199], frequency: 440, sampleRate: Self.rate)
            #expect(abs(tail / pow(10, -12.0 / 20) - 1) < 0.01)
            rig.engine.shutdown()
        }

        @Test func unSaltoAManoPassaSubitoAlBranoPronto() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 6
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 20)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 20)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            #expect(!rig.engine.skipToPrepared())
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.5 })
            #expect(await waitUntil(timeout: 5) { rig.engine.decks[1].isReady })
            let before = Date()
            #expect(rig.engine.skipToPrepared())
            #expect(rig.engine.currentItem == b)
            #expect(rig.engine.preparedItem == nil)
            #expect(await waitUntil(timeout: 3) { rig.engine.position > 0.2 && rig.engine.decks[1].isStarted })
            // Non ha aspettato i 6 secondi di dissolvenza: il brano nuovo suona entro un secondo.
            #expect(Date().timeIntervalSince(before) < 1.5)
            // Il vecchio è stato sfumato e scaricato.
            #expect(await waitUntil(timeout: 2) { rig.engine.decks[0].item == nil })
            #expect(rig.transitions == [.transition(from: a, to: b)])
            // Un salto non è una fine naturale.
            #expect(rig.endings.isEmpty)
            rig.engine.shutdown()
        }

        @Test func aBranoFinitoSenzaSeguitoSiFermaEAvvisa() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 1.2)
            let a = rig.item("a.wav")
            rig.engine.load(a, autoplay: true)
            #expect(await waitUntil(timeout: 6) { rig.engine.state == .ended })
            #expect(rig.endings == [.itemEnded(a)])
            // Brano più corto di 30 secondi: il seguito viene chiesto subito, una volta sola.
            #expect(rig.events.filter { $0 == .needsNext(after: a) }.count == 1)
            #expect(abs(rig.engine.position - rig.engine.duration) < 0.01)
            // Si può riascoltare.
            rig.engine.play()
            #expect(await waitUntil(timeout: 3) { rig.engine.state == .playing && rig.engine.position > 0.2 && rig.engine.position < 1.0 })
            rig.engine.stop()
            #expect(rig.engine.state == .idle)
            #expect(rig.engine.currentItem == nil)
            rig.engine.shutdown()
        }

        @Test func seIlSeguitoArrivaTardiParteLoStesso() async throws {
            // Il brano successivo viene dato solo a brano finito: non può essere attaccato, ma deve partire.
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 1.0)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 3.0)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            rig.engine.onNeedsNext = nil
            rig.engine.load(a, autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .ended })
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 3) { rig.engine.decks.contains { $0.item == b && $0.isReady } })
            #expect(rig.engine.skipToPrepared())
            // Era fermo a fine brano: il salto lascia il brano nuovo pronto, e `play` lo fa partire.
            rig.engine.play()
            #expect(await waitUntil(timeout: 3) { rig.engine.currentItem == b && rig.engine.state == .playing && rig.engine.position > 0.3 })
            rig.engine.shutdown()
        }
    }
}
