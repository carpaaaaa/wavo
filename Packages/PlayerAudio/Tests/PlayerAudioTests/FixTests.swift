import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

/// Prove scritte prima delle correzioni: ognuna falliva sul codice di prima (vedi NOTES.md).
extension OneAtATime {
    @MainActor
    @Suite(.serialized)
    struct FixTests {
        static let rate = 44_100.0

        /// Gli eventi senza le richieste del seguito, che possono arrivare in qualunque momento.
        private func ordered(_ rig: Rig) -> [AudioEngineEvent] {
            rig.events.filter { if case .needsNext = $0 { return false } else { return true } }
        }

        /// Il livello intorno a un istante del brano, su 50 ms, rispetto a `full`.
        private func level(_ capture: TapCapture, at seconds: Double, frequency: Double, full: Double) -> Double {
            guard let segment = capture.segments.first else { return -1 }
            let center = Int(seconds * Self.rate) - Int(segment.position) + segment.index
            let samples = capture.leftSamples
            guard center - 1100 >= 0, center + 1105 <= samples.count else { return -1 }
            return amplitude(of: samples[(center - 1100)..<(center + 1105)], frequency: frequency, sampleRate: Self.rate) / full
        }

        // MARK: 1. Un salto dentro la finestra di programmazione

        @Test func unSaltoDentroLaFinestraRifàIlPassaggio() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 3
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 10)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 6)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            var switchedAt: Double?
            let recordTransition = rig.engine.onTransition
            rig.engine.onTransition = { from, to in
                switchedAt = rig.engine.decks[0].currentTime
                recordTransition?(from, to)
            }
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            // La partenza di B è programmata: il compito che l'ha programmata dorme fino al punto di passaggio.
            #expect(await waitUntil(timeout: 9) { rig.engine.decks[1].isStarted })
            rig.engine.seek(to: 8.0)
            #expect(await waitUntil(timeout: 8) { rig.engine.currentItem == b && !rig.endings.isEmpty })
            // Una dissolvenza accorciata (comincia appena si fa in tempo dopo gli 8 s), non una fine naturale
            // seguita da una partenza.
            #expect(ordered(rig) == [.transition(from: a, to: b), .itemEnded(a)])
            let at = try #require(switchedAt)
            #expect(at > 8.2 && at < 9.5, "passaggio a \(at) s del primo brano")
            rig.engine.shutdown()
        }

        @Test func cambiareLaDissolvenzaDentroLaFinestraLaRifàSubito() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 12)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 8)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            var switchedAt: Double?
            let recordTransition = rig.engine.onTransition
            rig.engine.onTransition = { from, to in
                switchedAt = rig.engine.decks[0].currentTime
                recordTransition?(from, to)
            }
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            // Programmato per 10 s; la finestra si apre a 7.
            #expect(await waitUntil(timeout: 10) { rig.engine.decks[1].isStarted })
            rig.engine.settings.crossfadeSeconds = 5
            #expect(await waitUntil(timeout: 8) { rig.engine.currentItem == b })
            // Rifatto subito con le regole nuove: parte appena si fa in tempo, non alle 10 di prima.
            let at = try #require(switchedAt)
            #expect(at < 9, "passaggio a \(at) s del primo brano")
            #expect(ordered(rig).first == .transition(from: a, to: b))
            rig.engine.shutdown()
        }

        // MARK: 2. Annullare mentre si arma

        @Test func annullareMentreSiArmaToglieLeDissolvenze() async throws {
            // Si cerca l'istante in cui le dissolvenze sono armate ma B non è ancora partito.
            var caughtWhileArming = false
            for _ in 1...4 where !caughtWhileArming {
                var settings = AudioSettings(normalization: .off)
                settings.crossfadeSeconds = 4
                let rig = Rig(settings: settings)
                rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 9)
                rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 6)
                let a = rig.item("a.wav"), b = rig.item("b.wav")
                rig.engine.load(a, autoplay: true)
                rig.engine.prepareNext(b)
                let deckA = rig.engine.decks[0], deckB = rig.engine.decks[1]
                let start = Date()
                while Date().timeIntervalSince(start) < 8 {
                    if deckA.control.fadeOutLength > 0 {
                        caughtWhileArming = !deckB.isStarted
                        break
                    }
                    try? await Task.sleep(nanoseconds: 500_000)
                }
                guard caughtWhileArming else {
                    rig.engine.shutdown()
                    continue
                }
                rig.engine.prepareNext(nil)
                #expect(deckA.control.fadeOutLength == 0)
                #expect(await waitUntil(timeout: 12) { rig.engine.state == .ended })
                await pause(0.3)
                #expect(ordered(rig) == [.itemEnded(a)])
                // A resta pieno dove sarebbe cominciata la dissolvenza (5 s) e oltre.
                let capture = try #require(rig.capture(deck: 0))
                let full = pow(10, -12.0 / 20)
                for t in [6.0, 7.0, 8.5] {
                    let l = level(capture, at: t, frequency: 440, full: full)
                    #expect(abs(l - 1) < 0.01, "livello di A a \(t) s: \(l)")
                }
                rig.engine.shutdown()
            }
            #expect(caughtWhileArming, "non si è mai riusciti a cogliere il motore mentre armava")
        }

        // MARK: 3. Gli errori arrivano a chi usa le chiamate

        @Test func gliErroriArrivanoAncheAllaChiamata() async throws {
            let rig = Rig()
            var failures: [(EngineItem?, String)] = []
            rig.engine.onFailed = { item, message in failures.append((item, message)) }
            let missing = rig.item("missing.wav")
            rig.engine.load(missing, autoplay: true)
            #expect(await waitUntil(timeout: 5) { !failures.isEmpty })
            #expect(failures.first?.0 == missing)
            #expect(!(failures.first?.1.isEmpty ?? true))
            rig.engine.shutdown()
        }

        @Test func dopoUnSeguitoRottoIlSeguitoVieneChiestoDiNuovo() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 3)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 3)
            let a = rig.item("a.wav"), b = rig.item("b.wav"), missing = rig.item("missing.wav")
            var failed: [EngineItem?] = []
            var asks = 0
            rig.engine.onFailed = { item, _ in failed.append(item) }
            rig.engine.onNeedsNext = { after in
                guard after == a else { return }
                asks += 1
                // La prima volta l'app dà un brano che non si apre, la seconda uno buono.
                rig.engine.prepareNext(asks == 1 ? missing : b)
            }
            rig.engine.load(a, autoplay: true)
            #expect(await waitUntil(timeout: 8) { rig.engine.currentItem == b && rig.engine.position > 0.3 })
            #expect(asks == 2)
            #expect(failed == [missing])
            #expect(rig.transitions == [.transition(from: a, to: b)])
            rig.engine.shutdown()
        }

        // MARK: 7. Salto verso un seguito che poi non si apre

        @Test func unSaltoVersoUnSeguitoRottoNonFermaIlBrano() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 10)
            let missing = rig.item("missing.wav")
            var failed: [EngineItem?] = []
            rig.engine.onFailed = { item, _ in failed.append(item) }
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 1.0 })
            rig.engine.prepareNext(missing)
            #expect(rig.engine.skipToPrepared())
            #expect(await waitUntil(timeout: 3) { !failed.isEmpty })
            let before = rig.engine.position
            await pause(0.6)
            // Il brano di prima suona ancora, e lo stato lo dice.
            #expect(rig.engine.state == .playing)
            #expect(rig.engine.decks[0].isStarted)
            #expect(rig.engine.position > before + 0.3)
            #expect(failed == [missing])
            rig.engine.shutdown()
        }

        // MARK: 8. Salto durante la dissolvenza

        @Test func unSaltoDuranteLaDissolvenzaPortaSuIlNuovoBranoConUnaRampa() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 4
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 8)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 8)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 8) { rig.engine.currentItem == b })
            #expect(await waitUntil(timeout: 3) { rig.engine.position > 1.0 })
            #expect(rig.engine.skipToPrepared())
            await pause(1.5)
            rig.engine.pause()
            await pause(0.3)
            let capture = try #require(rig.capture(deck: 1))
            let out = capture.leftSamples
            let full = pow(10, -12.0 / 20)
            var levels: [Double] = []
            var i = 0
            while i + 441 <= out.count {
                levels.append(amplitude(of: out[i..<(i + 441)], frequency: 880, sampleRate: Self.rate) / full)
                i += 441
            }
            var worst = 0.0
            for k in 1..<levels.count { worst = max(worst, abs(levels[k] - levels[k - 1])) }
            print("salto durante la dissolvenza: gradino più grande in 10 ms \(worst)")
            // Una rampa di 150 ms: al più un decimo del pieno ogni 10 ms, mai un gradino.
            #expect(worst < 0.15, "gradino più grande in 10 ms: \(worst)")
            // E arriva davvero al pieno (finestra di 2205 campioni: 44 cicli interi a 880 Hz).
            let end = out.count - 30 * 441
            let reached = amplitude(of: out[(end - 2205)..<end], frequency: 880, sampleRate: Self.rate) / full
            #expect(abs(reached - 1) < 0.01, "livello finale \(reached)")
            rig.engine.shutdown()
        }

        // MARK: 5. L'uscente si ferma durante la dissolvenza

        @Test func seLUscenteSiFermaLaDissolvenzaFinisceELaCodaRiparte() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 4
            let rig = Rig(settings: settings)
            // A da 8 s servito solo fino a 5,5 s (più gli ultimi 64 KB, che il lettore chiede all'apertura): ogni
            // risposta si tronca lì e oltre si rifiuta, quindi A si ferma in mezzo alla dissolvenza (da 4 a 8 s).
            let local = rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 8)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 8)
            rig.scratch.writeTone("c.wav", frequency: 660, dBFS: -12, seconds: 8)
            let server = try CuttingServer()
            let port = try await server.start()
            defer { server.stop() }
            server.set(data: try Data(contentsOf: local))
            server.set(cap: 44 + Int(5.5 * Self.rate) * 8, freeTail: 65_536)
            let a = EngineItem(id: "a", url: try #require(URL(string: "http://127.0.0.1:\(port)/a.wav")))
            let b = rig.item("b.wav"), c = rig.item("c.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 10) { rig.engine.currentItem == b })
            // Durante la dissolvenza la coda aspetta che i deck si liberino.
            rig.engine.prepareNext(c)
            #expect(rig.engine.preparedItem == nil)
            // Prima della fine naturale di A (4 s dopo il passaggio): ha chiuso la fermata, non la fine del brano.
            #expect(await waitUntil(timeout: 3) { rig.engine.preparedItem == c && rig.engine.decks.contains { $0.item == c && $0.isReady } })
            #expect(rig.endings == [.itemEnded(a)])
            #expect(rig.engine.state == .playing)
            #expect(rig.engine.currentItem == b)
            rig.engine.shutdown()
        }

        /// Simulato: il lettore uscente si ferma senza avvisare (gli si toglie la velocità alle spalle del motore).
        @Test func seLUscenteSiFermaSenzaAvvisareLaDissolvenzaFinisceLoStesso() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 4
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 9)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 9)
            rig.scratch.writeTone("c.wav", frequency: 660, dBFS: -12, seconds: 9)
            let a = rig.item("a.wav"), b = rig.item("b.wav"), c = rig.item("c.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 10) { rig.engine.currentItem == b })
            await pause(0.3)
            rig.engine.decks[0].player.rate = 0
            rig.engine.prepareNext(c)
            let stopped = Date()
            #expect(await waitUntil(timeout: 4) { rig.engine.preparedItem == c && rig.engine.decks.contains { $0.item == c && $0.isReady } })
            // Prima della fine naturale di A (fra quasi 4 s), dopo il limite di 1,5 s senza progressi.
            #expect(Date().timeIntervalSince(stopped) < 3)
            #expect(rig.endings == [.itemEnded(a)])
            #expect(rig.engine.state == .playing)
            rig.engine.shutdown()
        }

        /// Simulato: il sistema dice che l'uscente non arriverà in fondo (la notifica vera, su un brano che sta bene).
        @Test func seLUscenteSiRompeLaDissolvenzaFinisceEAvvisa() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 4
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 9)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 9)
            rig.scratch.writeTone("c.wav", frequency: 660, dBFS: -12, seconds: 9)
            let a = rig.item("a.wav"), b = rig.item("b.wav"), c = rig.item("c.wav")
            var failed: [EngineItem?] = []
            rig.engine.onFailed = { item, _ in failed.append(item) }
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 10) { rig.engine.currentItem == b })
            await pause(0.3)
            rig.engine.prepareNext(c)
            let outgoingItem = try #require(rig.engine.decks[0].playerItem)
            let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: outgoingItem,
                                            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
            #expect(await waitUntil(timeout: 1.5) { rig.engine.preparedItem == c && rig.engine.decks.contains { $0.item == c && $0.isReady } })
            #expect(failed == [a])
            #expect(rig.endings == [.itemEnded(a)])
            #expect(rig.engine.state == .playing)
            #expect(rig.engine.currentItem == b)
            rig.engine.shutdown()
        }

        @Test func unSeguitoChiestoAlPassaggioAspettaLaFineDellaDissolvenza() async throws {
            // L'app prepara il brano dopo appena sente il passaggio: la dissolvenza in corso non va interrotta.
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 5)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 8)
            rig.scratch.writeTone("c.wav", frequency: 660, dBFS: -12, seconds: 8)
            let a = rig.item("a.wav"), b = rig.item("b.wav"), c = rig.item("c.wav")
            let record = rig.engine.onTransition
            rig.engine.onTransition = { from, to in
                record?(from, to)
                if to == b { rig.engine.prepareNext(c) }
            }
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 8) { rig.engine.currentItem == b })
            await pause(0.5)
            // A sfuma ancora: suona e ha il suo brano.
            #expect(rig.engine.decks[0].item == a && rig.engine.decks[0].isStarted)
            #expect(await waitUntil(timeout: 4) { rig.engine.preparedItem == c && rig.engine.decks[0].item == c && rig.engine.decks[0].isReady })
            #expect(ordered(rig) == [.transition(from: a, to: b), .itemEnded(a)])
            rig.engine.shutdown()
        }

        /// Simulato: il sistema dice che il brano corrente non arriverà in fondo.
        @Test func seIlBranoCorrenteSiRompeArrivaLErrore() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 6)
            let a = rig.item("a.wav")
            var failures: [(EngineItem?, String)] = []
            rig.engine.onFailed = { item, message in failures.append((item, message)) }
            rig.engine.load(a, autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.5 })
            let playing = try #require(rig.engine.decks[0].playerItem)
            let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: playing,
                                            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
            #expect(await waitUntil(timeout: 1) { if case .failed = rig.engine.state { return true } else { return false } })
            #expect(failures.count == 1)
            #expect(failures.first?.0 == a)
            #expect(failures.first?.1 == error.localizedDescription)
            #expect(!rig.engine.decks[0].isStarted)
            rig.engine.shutdown()
        }

        // MARK: 4. La rete che non torna

        @Test func unRifiutoAMetàBranoDiventaUnErroreDopoLAttesa() async throws {
            let rig = Rig()
            rig.engine.bufferingTimeout = 2
            let local = rig.scratch.writeTone("tone.wav", frequency: 1000, dBFS: -20, seconds: 40)
            let server = try CuttingServer()
            let port = try await server.start()
            defer { server.stop() }
            server.set(data: try Data(contentsOf: local))
            // Circa i primi 3 secondi, poi "403".
            server.set(cap: 44 + 3 * 44_100 * 8)
            let item = EngineItem(id: "remote", url: try #require(URL(string: "http://127.0.0.1:\(port)/tone.wav")))
            var failures: [(EngineItem?, String)] = []
            rig.engine.onFailed = { item, message in failures.append((item, message)) }
            rig.engine.load(item, autoplay: true)
            #expect(await waitUntil(timeout: 20) { if case .failed = rig.engine.state { return true } else { return false } })
            #expect(failures.count == 1)
            #expect(failures.first?.0 == item)
            let message = failures.first?.1 ?? ""
            print("messaggio per il 403 a metà brano: \(message)")
            rig.engine.shutdown()
        }

        // MARK: 6. Un deck dopo un errore

        /// Solo la cucitura: un `AVPlayer` davvero fallito non si riesce a produrre, e uno il cui brano è fallito
        /// suona ancora (provato). Qui si controlla che dopo un errore il deck rifaccia il lettore senza perdere
        /// volume, muto e regole, e che suoni.
        @Test func dopoUnErroreIlDeckRifàIlLettoreESuona() async throws {
            let rig = Rig()
            rig.engine.isMuted = true
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 4)
            let deck = rig.engine.decks[0]
            let first = deck.player
            // Un errore vero del brano: un'uscita che non esiste (il motore non la accetta, il deck sì).
            await #expect(throws: EngineError.self) {
                try await deck.load(rig.item("a.wav"), eq: .flat, control: DeckControl(), outputDeviceUID: "nessun-dispositivo")
            }
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.5 })
            #expect(deck.player !== first)
            #expect(deck.playerRebuilds == 1)
            #expect(deck.player.volume == 0)
            #expect(deck.player.isMuted)
            #expect(!deck.player.automaticallyWaitsToMinimizeStalling)
            #expect(deck.player.actionAtItemEnd == .pause)
            #expect(!deck.player.allowsExternalPlayback)
            // Il tap del lettore nuovo lavora.
            #expect((rig.capture(deck: 0, load: 1)?.frames ?? 0) > 10_000)
            rig.engine.shutdown()
        }

        // MARK: Tap che non nasce

        @Test func seIlTapNonNasceIlContestoNonResta() {
            weak var leaked: TapContext?
            do {
                let context = TapContext(control: DeckControl(), eq: .flat, handoffOut: nil, handoffIn: nil)
                leaked = context
                // Flag impossibili: la creazione fallisce.
                #expect(context.makeTap(flags: 0) == nil)
            }
            #expect(leaked == nil)
        }

        // MARK: Formato che il tap non tratta

        @Test func unBranoASeiCanaliSfumaColVolumeDelLettore() async throws {
            // Sei canali: il tap lascia passare l'audio com'è e non può sfumare. La dissolvenza la fa il lettore.
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("six.wav", frequency: 440, dBFS: -12, seconds: 5, channels: 6)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 5)
            let a = rig.item("six.wav"), b = rig.item("b.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 0.5 })
            #expect(rig.engine.decks[0].context?.currentFormat?.channels == 6)
            #expect(rig.engine.isProcessingUnavailable)
            #expect(await waitUntil(timeout: 6) { rig.engine.currentItem == b })
            #expect(!rig.engine.isProcessingUnavailable)
            let deckA = rig.engine.decks[0]
            await pause(1.0)
            // A metà dissolvenza (potenza costante) il lettore uscente è intorno a 0,7.
            let middle = deckA.rampFactor
            #expect(middle > 0.5 && middle < 0.9, "a metà: \(middle)")
            await pause(0.7)
            #expect(deckA.item == nil || deckA.rampFactor < 0.35, "verso la fine: \(deckA.rampFactor)")
            #expect(await waitUntil(timeout: 2) { rig.endings == [.itemEnded(a)] })
            // Il brano entrante, che il tap tratta, sale nel tap come sempre.
            let captureB = try #require(rig.capture(deck: 1))
            #expect(captureB.frames > 30_000)
            #expect(rig.engine.decks[1].rampFactor == 1)
            rig.engine.shutdown()
        }

        // MARK: Guadagno d'album

        private func albumGain(_ tracks: [(lufs: Double, duration: Double)], peak: Double) throws -> Double {
            let lufs = try #require(NormalizationGain.albumLUFS(tracks: tracks))
            return NormalizationGain.gainDB(measuredLUFS: lufs, truePeakDB: peak, target: .normal, limiterAvailable: true)
        }

        private func measure(_ lufs: Double, album: String) -> TrackAnalysis {
            TrackAnalysis(integratedLUFS: lufs, truePeakDB: -8, samplePeakDB: -8, leadingSilence: 0, trailingSilence: 0,
                          duration: 3, albumID: album)
        }

        @Test func accendereIlModoAlbumUsaLeMisureGiàFatte() async throws {
            let rig = Rig(settings: AudioSettings(normalization: .normal))
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 3)
            await rig.engine.analyzer.store(measure(-8, album: "X"), for: "a.wav")
            await rig.engine.analyzer.store(measure(-20, album: "X"), for: "b.wav")
            rig.engine.load(rig.item("a.wav", album: "X"), autoplay: false)
            #expect(await waitUntil(timeout: 3) { rig.engine.currentNormalizationGainDB == -6 })
            rig.engine.settings.albumMode = true
            let expected = try albumGain([(-8, 3), (-20, 3)], peak: -8)
            #expect(await waitUntil(timeout: 3) { abs(rig.engine.currentNormalizationGainDB - expected) < 0.001 },
                    "guadagno \(rig.engine.currentNormalizationGainDB), atteso \(expected)")
            rig.engine.shutdown()
        }

        @Test func laStimaDAlbumSiAggiornaConIBraniNuovi() async throws {
            var settings = AudioSettings(normalization: .normal)
            settings.albumMode = true
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 3)
            rig.scratch.writeTone("b.wav", frequency: 440, dBFS: -12, seconds: 3)
            await rig.engine.analyzer.store(measure(-8, album: "X"), for: "a.wav")
            rig.engine.load(rig.item("a.wav", album: "X"), autoplay: false)
            // Un brano solo: l'album vale quanto lui.
            #expect(await waitUntil(timeout: 3) { rig.engine.currentNormalizationGainDB == -6 })
            // Si misura un altro brano dello stesso album: la stima cambia, e il guadagno del corrente con lei.
            await rig.engine.analyzer.store(measure(-20, album: "X"), for: "b.wav")
            rig.engine.prepareNext(rig.item("b.wav", album: "X"))
            let expected = try albumGain([(-8, 3), (-20, 3)], peak: -8)
            #expect(await waitUntil(timeout: 3) { abs(rig.engine.currentNormalizationGainDB - expected) < 0.001 },
                    "guadagno \(rig.engine.currentNormalizationGainDB), atteso \(expected)")
            // Un volume d'album dato a mano vince sulla stima.
            rig.engine.setAlbumLoudness(-10, truePeakDB: -8, forAlbumID: "X")
            #expect(rig.engine.currentNormalizationGainDB == -4)
            rig.engine.prepareNext(nil)
            rig.engine.prepareNext(rig.item("b.wav", album: "X"))
            await pause(0.5)
            #expect(rig.engine.currentNormalizationGainDB == -4)
            rig.engine.shutdown()
        }

        @Test func unBranoASeiCanaliEntraColVolumeDelLettore() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 5)
            rig.scratch.writeTone("six.wav", frequency: 880, dBFS: -12, seconds: 5, channels: 6)
            let a = rig.item("a.wav"), b = rig.item("six.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 6) { rig.engine.currentItem == b })
            let deckB = rig.engine.decks[1]
            // Parte muto e sale: a un quarto di dissolvenza sin(π/8) ≈ 0,38.
            await pause(0.5)
            let early = deckB.rampFactor
            #expect(early > 0.15 && early < 0.65, "a un quarto: \(early)")
            await pause(1.8)
            #expect(deckB.rampFactor == 1)
            #expect(rig.engine.isProcessingUnavailable)
            rig.engine.shutdown()
        }

        // MARK: 7 bis. Lo stesso mentre il brano corrente sta ancora caricando

        @Test func unSaltoVersoUnSeguitoRottoMentreCaricaNonFermaNiente() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 6)
            let missing = rig.item("missing.wav")
            var failed: [EngineItem?] = []
            var states: [EngineState] = []
            rig.engine.onFailed = { item, _ in
                failed.append(item)
                states.append(rig.engine.state)
            }
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            rig.engine.prepareNext(missing)
            #expect(rig.engine.skipToPrepared())
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.5 })
            #expect(failed == [missing])
            #expect(!states.contains(.ended))
            rig.engine.shutdown()
        }

        // MARK: Stato HTTP nei messaggi

        @Test func unIndirizzoCheNonCÈDiceIlSuoStatoHTTP() async throws {
            let rig = Rig()
            let server = try LoopbackServer()
            let port = try await server.start()
            defer { server.stop() }
            var messages: [String] = []
            rig.engine.onFailed = { _, message in messages.append(message) }
            rig.engine.load(EngineItem(id: "missing", url: try #require(URL(string: "http://127.0.0.1:\(port)/nothing.wav"))), autoplay: true)
            #expect(await waitUntil(timeout: 10) { !messages.isEmpty })
            #expect(messages.first?.contains("HTTP 404") ?? false, "messaggio: \(messages)")
            rig.engine.shutdown()
        }

        // MARK: 9. La posizione subito dopo un passaggio

        @Test func subitoDopoIlPassaggioPosizioneEDurataSonoDelNuovoBrano() async throws {
            // Con una dissolvenza il brano uscente suona ancora dopo il passaggio: è lì che si leggeva il deck vecchio.
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 1
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 5)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 3)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            var seen: (position: Double, duration: Double)?
            rig.engine.onTransition = { _, _ in
                // Gira appena finisce il giro del battito che ha fatto il passaggio.
                Task { @MainActor in seen = (rig.engine.position, rig.engine.duration) }
            }
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            #expect(await waitUntil(timeout: 8) { seen != nil })
            let after = try #require(seen)
            #expect(after.position < 0.2, "posizione \(after.position)")
            #expect(abs(after.duration - 3) < 0.01, "durata \(after.duration)")
            rig.engine.shutdown()
        }
    }
}
