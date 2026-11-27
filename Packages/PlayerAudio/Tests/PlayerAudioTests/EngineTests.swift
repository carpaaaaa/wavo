import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

/// Il comportamento del motore visto da fuori, col lettore vero a volume zero.
extension OneAtATime {
    @MainActor
    @Suite(.serialized)
    struct EngineTests {
        static let rate = 44_100.0

        @Test func caricaSuonaFermaSalta() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 6)
            let a = rig.item("a.wav")
            #expect(rig.engine.state == .idle)
            rig.engine.load(a, autoplay: false)
            #expect(rig.engine.state == .loading)
            #expect(rig.engine.currentItem == a)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .paused })
            #expect(abs(rig.engine.duration - 6) < 0.01)
            #expect(rig.engine.position == 0)

            rig.engine.play()
            #expect(await waitUntil(timeout: 3) { rig.engine.position > 0.5 })
            #expect(rig.engine.state == .playing)
            #expect(abs(rig.engine.livePosition - rig.engine.position) < 0.3)
            #expect(!rig.engine.bufferedRanges.isEmpty)

            rig.engine.pause()
            #expect(rig.engine.state == .paused)
            await pause(0.2)
            let held = rig.engine.livePosition
            await pause(0.3)
            #expect(abs(rig.engine.livePosition - held) < 0.001)

            rig.engine.seek(to: 4)
            #expect(rig.engine.position == 4)
            await pause(0.2)
            #expect(abs(rig.engine.livePosition - 4) < 0.01)
            rig.engine.play()
            #expect(await waitUntil(timeout: 3) { rig.engine.position > 4.3 })

            // Salto mentre suona.
            rig.engine.seek(to: 1)
            #expect(await waitUntil(timeout: 3) { rig.engine.livePosition > 1.2 && rig.engine.livePosition < 2 })
            #expect(rig.engine.state == .playing)

            rig.engine.stop()
            #expect(rig.engine.state == .idle)
            #expect(rig.engine.position == 0)
            rig.engine.shutdown()
        }

        @Test func unSaltoChiestoMentreCaricaValeComePuntoDiPartenza() async throws {
            // Riprendere da dove si era rimasti: si carica il brano e si chiede subito il punto.
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 8)
            rig.engine.load(rig.item("a.wav"), autoplay: false)
            rig.engine.seek(to: 5)
            #expect(rig.engine.position == 5)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .paused })
            await pause(0.2)
            #expect(abs(rig.engine.livePosition - 5) < 0.01)
            rig.engine.play()
            #expect(await waitUntil(timeout: 3) { rig.engine.livePosition > 5.3 && rig.engine.livePosition < 6.5 })
            rig.engine.pause()
            await pause(0.3)
            // Partenza a metà brano: non è l'inizio, quindi il tap entra con la rampa.
            let segment = try #require(rig.capture(deck: 0)?.segments.first)
            #expect(abs(Double(segment.position) / Self.rate - 5) < 0.002)
            #expect(!segment.clean)

            // Lo stesso con la partenza automatica.
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            rig.engine.seek(to: 3)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.livePosition > 3.2 && rig.engine.livePosition < 4.5 })
            rig.engine.shutdown()
        }

        @Test func unBranoNuovoMentreUnAltroSuona() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 8)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 8)
            rig.scratch.writeTone("c.wav", frequency: 660, dBFS: -12, seconds: 8)
            let a = rig.item("a.wav"), b = rig.item("b.wav"), c = rig.item("c.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(c)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 0.5 })
            // Carico diretto: il vecchio sfuma, il preparato viene scartato, il nuovo suona.
            rig.engine.load(b, autoplay: true)
            #expect(rig.engine.currentItem == b)
            #expect(rig.engine.preparedItem == nil)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.4 })
            #expect(await waitUntil(timeout: 2) { rig.engine.decks.filter { $0.item != nil }.count == 1 })
            #expect(rig.engine.decks.first { $0.item != nil }?.item == b)
            // Due carichi di fila: vale l'ultimo.
            rig.engine.load(a, autoplay: true)
            rig.engine.load(c, autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.currentItem == c && rig.engine.position > 0.3 })
            await pause(0.3)
            #expect(rig.engine.decks.filter { $0.isStarted }.count == 1)
            #expect(rig.engine.decks.first { $0.isStarted }?.item == c)
            rig.engine.shutdown()
        }

        @Test func allaRipresaLaPosizioneNonTornaIndietro() async throws {
            // Fra il via e la partenza vera passa un terzo di secondo: in quel tempo la posizione resta ferma
            // al punto della pausa, non scivola all'indietro.
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 6)
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 1.0 })
            rig.engine.pause()
            await pause(0.3)
            let pausedAt = rig.engine.livePosition
            rig.engine.play()
            var lowest = pausedAt
            let started = Date()
            while Date().timeIntervalSince(started) < 0.7 {
                lowest = min(lowest, rig.engine.livePosition, rig.engine.position)
                await pause(0.005)
            }
            #expect(lowest >= pausedAt - 0.001, "la posizione è scesa a \(lowest) dalla pausa a \(pausedAt)")
            #expect(rig.engine.livePosition > pausedAt + 0.2)
            rig.engine.shutdown()
        }

        @Test func inPausaInFondoAlBranoPlayLoDàPerFinito() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 3)
            let a = rig.item("a.wav")
            rig.engine.load(a, autoplay: false)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .paused })
            rig.engine.seek(to: 3)
            await pause(0.3)
            rig.engine.play()
            #expect(await waitUntil(timeout: 3) { rig.engine.state == .ended })
            #expect(rig.endings == [.itemEnded(a)])
            rig.engine.shutdown()
        }

        @Test func unSaltoDuranteLaDissolvenzaLaChiude() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 3
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 6)
            rig.scratch.writeTone("b.wav", frequency: 880, dBFS: -12, seconds: 6)
            let a = rig.item("a.wav"), b = rig.item("b.wav")
            rig.engine.load(a, autoplay: true)
            rig.engine.prepareNext(b)
            // La sovrapposizione comincia a 3 secondi: da lì il brano corrente è il secondo e suonano tutti e due.
            #expect(await waitUntil(timeout: 8) { rig.engine.currentItem == b })
            #expect(rig.engine.decks.filter(\.isStarted).count == 2)
            await pause(0.5)
            #expect(rig.engine.skipToPrepared())
            #expect(await waitUntil(timeout: 2) { rig.engine.decks.filter { $0.item != nil }.count == 1 })
            #expect(rig.engine.decks.first { $0.item != nil }?.item == b)
            #expect(rig.engine.state == .playing)
            let before = rig.engine.livePosition
            await pause(0.3)
            #expect(rig.engine.livePosition > before + 0.2)
            // Senza un brano pronto e senza dissolvenza in corso non c'è dove saltare.
            #expect(!rig.engine.skipToPrepared())
            rig.engine.shutdown()
        }

        @Test func dopoUnaPausaRiprendeDaDovEraConUnaRampa() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 6)
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 0.7 })
            rig.engine.pause()
            await pause(0.4)
            let pausedAt = rig.engine.livePosition
            rig.engine.play()
            #expect(await waitUntil(timeout: 3) { rig.engine.livePosition > pausedAt + 0.5 })
            rig.engine.pause()
            await pause(0.3)

            let capture = try #require(rig.capture(deck: 0))
            let segments = capture.segments
            #expect(segments.count == 2)
            // La seconda partenza comincia dal punto della pausa, al campione (qualche campione di scarto nella stima).
            let resumed = segments[1]
            #expect(abs(Double(resumed.position) / Self.rate - pausedAt) < 0.002, "ripresa a \(Double(resumed.position) / Self.rate), pausa a \(pausedAt)")
            #expect(!resumed.clean)
            // E sale in 10 ms invece di partire di colpo a metà onda.
            let out = capture.leftSamples
            let full = pow(10, -12.0 / 20)
            let start = resumed.index
            #expect(abs(out[start]) < 0.01)
            let early = out[start..<(start + 110)].map { abs($0) }.max() ?? 1
            #expect(Double(early) < full * 0.3)
            let later = amplitude(of: out[(start + 882)..<(start + 882 + 2205)], frequency: 440, sampleRate: Self.rate)
            #expect(abs(later / full - 1) < 0.01)
            rig.engine.shutdown()
        }

        @Test func ilGuadagnoDiNormalizzazioneValeDallInizio() async throws {
            // La sorgente dichiara -8 LUFS, il traguardo è -14: il tap abbassa di 6 dB dal primo campione.
            let rig = Rig(settings: AudioSettings(normalization: .normal))
            rig.scratch.writeTone("a.wav", frequency: 1000, dBFS: -8, seconds: 2.5)
            rig.engine.load(rig.item("a.wav", lufs: -8), autoplay: true)
            #expect(rig.engine.currentNormalizationGainDB == -6)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 1.2 })
            rig.engine.pause()
            await pause(0.3)
            let out = try #require(rig.capture(deck: 0)).leftSamples
            let first = amplitude(of: out[0..<4410], frequency: 1000, sampleRate: Self.rate)
            #expect(abs(decibels(first / pow(10, -8.0 / 20)) + 6) < 0.05)
            rig.engine.shutdown()
        }

        @Test func unVolumeScopertoAMetàAscoltoArrivaPiano() async throws {
            // Il volume del brano si viene a sapere mentre suona: il guadagno ci arriva in 5 secondi, senza gradini.
            let rig = Rig(settings: AudioSettings(normalization: .normal))
            rig.scratch.writeTone("a.wav", frequency: 1000, dBFS: -6, seconds: 8)
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            #expect(rig.engine.currentNormalizationGainDB == 0)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 0.5 })
            rig.engine.setLoudness(-6, truePeakDB: -6, forItemID: "a.wav")
            #expect(rig.engine.currentNormalizationGainDB == -8)
            #expect(await waitUntil(timeout: 8) { rig.engine.position > 6.3 })
            rig.engine.pause()
            await pause(0.3)
            let out = try #require(rig.capture(deck: 0)).leftSamples
            let full = pow(10, -6.0 / 20)
            func level(_ index: Int) -> Double {
                decibels(amplitude(of: out[index..<(index + 441)], frequency: 1000, sampleRate: Self.rate) / full)
            }
            #expect(abs(level(4410)) < 0.05)
            #expect(abs(level(out.count - 2000) + 8) < 0.05)
            // Dove comincia a scendere, e che dopo 2,5 secondi è a metà strada (in dB).
            let start = try #require(stride(from: 0, to: out.count - 441, by: 441).first { level($0) < -0.05 })
            #expect(abs(level(start + Int(2.5 * Self.rate)) + 4) < 0.25)
            #expect(abs(level(start + Int(5.2 * Self.rate)) + 8) < 0.05)
            // Nessun gradino: fra una finestra e la successiva il livello cambia di pochissimo.
            var worst = 0.0
            var previous = level(0)
            for index in stride(from: 441, to: out.count - 441, by: 441) {
                let now = level(index)
                worst = max(worst, abs(now - previous))
                previous = now
            }
            #expect(worst < 0.05)
            rig.engine.shutdown()
        }

        @Test func cambiareLEqualizzatoreMentreSuona() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 1000, dBFS: -20, seconds: 5)
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 0.8 })
            rig.engine.settings.eq = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 9, 0, 0, 0, 0], preampDB: 0, autoPreamp: false)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 2.5 })
            rig.engine.pause()
            await pause(0.3)
            let out = try #require(rig.capture(deck: 0)).leftSamples
            let full = pow(10, -20.0 / 20)
            #expect(abs(decibels(amplitude(of: out[4410..<8820], frequency: 1000, sampleRate: Self.rate) / full)) < 0.05)
            let end = out.count - 2000
            #expect(abs(decibels(amplitude(of: out[(end - 4410)..<end], frequency: 1000, sampleRate: Self.rate) / full) - 9) < 0.3)
            // Il cambio non fa clic: la curvatura dell'onda resta quella di un seno, mai un salto.
            let w = 2 * Double.pi * 1000 / Self.rate
            let natural = full * pow(10, 9.0 / 20) * w * w
            var worst = 0.0
            for i in 2..<out.count { worst = max(worst, abs(Double(out[i]) - 2 * Double(out[i - 1]) + Double(out[i - 2]))) }
            #expect(worst < natural * 1.25)
            rig.engine.shutdown()
        }

        @Test func leListeHLSVengonoRifiutate() async throws {
            let rig = Rig()
            let item = EngineItem(id: "hls", url: URL(string: "https://example.invalid/stream/master.m3u8")!)
            rig.engine.load(item, autoplay: true)
            #expect(await waitUntil(timeout: 3) { if case .failed = rig.engine.state { return true } else { return false } })
            guard case .failed(let message) = rig.engine.state else { return }
            #expect(message.contains("unsupported"))
            rig.engine.shutdown()
        }

        @Test func unFileCheNonCÈFallisceSenzaBloccare() async throws {
            let rig = Rig()
            rig.engine.load(rig.item("missing.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { if case .failed = rig.engine.state { return true } else { return false } })
            // Dopo un errore il motore accetta un altro brano.
            rig.scratch.writeTone("ok.wav", frequency: 440, dBFS: -12, seconds: 2)
            rig.engine.load(rig.item("ok.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 0.3 })
            rig.engine.shutdown()
        }

        @Test func unFileSenzaAudioÈRifiutato() async throws {
            let rig = Rig()
            try Data("non sono un file audio".utf8).write(to: rig.scratch.url("text.wav"))
            rig.engine.load(rig.item("text.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { if case .failed = rig.engine.state { return true } else { return false } })
            rig.engine.shutdown()
        }

        @Test func monoETantiFormati() async throws {
            // Un file mono a 48 kHz: il tap lo riceve con il suo formato e la catena lo tratta.
            var settings = AudioSettings(normalization: .off)
            settings.eq = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 0, autoPreamp: false)
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("mono.wav", frequency: 1000, dBFS: -20, seconds: 2.5, sampleRate: 48_000, channels: 1)
            rig.engine.load(rig.item("mono.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 1.5 })
            rig.engine.pause()
            await pause(0.3)
            let capture = try #require(rig.capture(deck: 0))
            #expect(capture.sampleRate == 48_000)
            #expect((1...2).contains(capture.channels))
            let out = capture.leftSamples
            let level = amplitude(of: out[24_000..<48_000], frequency: 1000, sampleRate: 48_000)
            #expect(abs(decibels(level / pow(10, -20.0 / 20)) - 6) < 0.3)
            rig.engine.shutdown()
        }

        @Test func livelliESpettro() async throws {
            let rig = Rig()
            rig.engine.isMeteringEnabled = true
            rig.scratch.writeTone("a.wav", frequency: 1000, dBFS: -12, seconds: 4)
            rig.engine.load(rig.item("a.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 1.5 })
            let levels = rig.engine.levels
            #expect(abs(levels.left.peakDB + 12) < 1.5, "picco \(levels.left.peakDB)")
            #expect(abs(levels.left.rmsDB + 15) < 2.0, "medio \(levels.left.rmsDB)")
            #expect(abs(levels.right.peakDB + 12) < 1.5)
            let spectrum = rig.engine.spectrum
            #expect(spectrum.count == 32)
            let strongest = try #require(spectrum.indices.max { spectrum[$0] < spectrum[$1] })
            let frequencies = SpectrumAnalyzer(sampleRate: 44_100).bandFrequencies
            #expect(abs(log2(frequencies[strongest] / 1000)) < 0.5, "banda più forte a \(frequencies[strongest]) Hz")
            #expect(abs(spectrum[strongest] + 12) < 3)
            // In pausa le lancette scendono.
            rig.engine.pause()
            #expect(await waitUntil(timeout: 4) { rig.engine.levels.left.peakDB < -40 })
            rig.engine.isMeteringEnabled = false
            #expect(rig.engine.spectrum.isEmpty)
            rig.engine.shutdown()
        }

        @Test func leUsciteAudioSiElencanoSenzaRompersi() async throws {
            let devices = OutputDeviceCatalog.devices()
            for device in devices {
                #expect(!device.uid.isEmpty)
                #expect(!device.name.isEmpty)
            }
            #expect(Set(devices.map(\.uid)).count == devices.count)
            #expect(devices.filter(\.isDefault).count <= 1)
            if let current = OutputDeviceCatalog.defaultDeviceUID() {
                #expect(devices.contains { $0.uid == current && $0.isDefault })
            }
            let latency = OutputDeviceCatalog.latency(forUID: nil)
            #expect(latency.isFinite && latency >= 0 && latency < 2)
            #expect(OutputDeviceCatalog.latency(forUID: "un'uscita che non esiste") == 0)

            let rig = Rig()
            #expect(rig.engine.outputDevices == devices)
            #expect(rig.engine.outputLatency == latency)
            #expect(rig.engine.outputDeviceUID == nil)
            // Un'uscita che non c'è non viene tenuta: si torna a quella di sistema.
            rig.engine.outputDeviceUID = "un'uscita che non esiste"
            #expect(rig.engine.outputDeviceUID == nil)
            if let first = devices.first {
                rig.engine.outputDeviceUID = first.uid
                #expect(rig.engine.outputDeviceUID == first.uid)
                #expect(rig.engine.outputLatency == OutputDeviceCatalog.latency(forUID: first.uid))
                rig.engine.outputDeviceUID = nil
            }
            rig.engine.shutdown()
        }

        @Test func laCurvaPerUscitaVieneRicordata() async throws {
            let rig = Rig()
            guard let current = OutputDeviceCatalog.defaultDeviceUID() else { return }
            let curve = EQSettings(enabled: true, gains: [3, 2, 1], preampDB: 0, autoPreamp: true)
            rig.engine.settings.rememberEQPerDevice = true
            rig.engine.settings.eq = curve
            #expect(rig.engine.settings.deviceEQ[current] == curve)
            // Spento, i cambi non toccano più la memoria.
            rig.engine.settings.rememberEQPerDevice = false
            rig.engine.settings.eq = .flat
            #expect(rig.engine.settings.deviceEQ[current] == curve)
            rig.engine.shutdown()
        }

        @Test func gliEventiArrivanoAncheComeFlusso() async throws {
            let rig = Rig()
            rig.scratch.writeTone("a.wav", frequency: 440, dBFS: -12, seconds: 1.0)
            let a = rig.item("a.wav")
            let stream = rig.engine.events
            let collector = Task { @MainActor () -> [AudioEngineEvent] in
                var seen: [AudioEngineEvent] = []
                for await event in stream {
                    seen.append(event)
                    if case .itemEnded = event { break }
                }
                return seen
            }
            rig.engine.load(a, autoplay: true)
            let seen = await collector.value
            #expect(seen.contains(.needsNext(after: a)))
            #expect(seen.last == .itemEnded(a))
            rig.engine.shutdown()
        }
    }
}
