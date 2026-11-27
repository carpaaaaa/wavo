import Foundation
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

/// Gli stessi passaggi del lettore, ma fuori linea: qui la somma dei due deck si vede, e si controlla al campione.
extension OneAtATime {
    @Suite struct OfflineTests {
        static let rate = 44_100.0

        private func tone(_ frequency: Double, seconds: Double, amplitude: Double = 0.25) -> DecodedAudio {
            let s = sine(frequency: frequency, amplitude: amplitude, sampleRate: Self.rate, frames: Int(seconds * Self.rate))
            return DecodedAudio(sampleRate: Self.rate, channels: [s, s])
        }

        private func item(_ id: String, album: String? = nil) -> EngineItem {
            EngineItem(id: id, url: URL(fileURLWithPath: "/tmp/\(id).wav"), albumID: album)
        }

        @Test func laDissolvenzaTieneLaPotenzaCostante() throws {
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            let a = tone(440, seconds: 5), b = tone(880, seconds: 5)
            let plan = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: TrackTiming(duration: 5),
                                              incoming: item("b"), incomingTiming: TrackTiming(duration: 5))
            #expect(plan == TransitionPlan(kind: .crossfade, overlap: 2, outgoingStart: 3, outgoingEnd: 5, incomingStart: 0, curve: .equalPower))
            let mixed = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: plan, settings: settings)
            // Tre secondi del primo da solo, due insieme, tre del secondo da solo.
            #expect(mixed.frames == Int(8 * Self.rate))
            let out = mixed.channels[0]
            func levels(at seconds: Double) -> (Double, Double) {
                let start = Int(seconds * Self.rate)
                let window = out[start..<(start + 4410)]
                return (amplitude(of: window, frequency: 440, sampleRate: Self.rate) / 0.25,
                        amplitude(of: window, frequency: 880, sampleRate: Self.rate) / 0.25)
            }
            let before = levels(at: 2.0)
            #expect(abs(before.0 - 1) < 0.001 && before.1 < 0.001)
            let after = levels(at: 6.0)
            #expect(after.0 < 0.001 && abs(after.1 - 1) < 0.001)
            // Lungo tutta la sovrapposizione: chi scende e chi sale, sommati in potenza, fanno uno.
            for t in stride(from: 3.05, to: 4.85, by: 0.1) {
                let (down, up) = levels(at: t)
                #expect(abs(down * down + up * up - 1) < 0.01, "a \(t) s: \(down), \(up)")
            }
            let middle = levels(at: 3.95)
            #expect(abs(middle.0 - cos(0.5 * .pi / 2)) < 0.02)
            #expect(abs(middle.1 - sin(0.5 * .pi / 2)) < 0.02)
        }

        @Test func attaccatiSenzaCurvaÈIlFileContinuo() throws {
            // Un seno tagliato in due, senza dissolvenza: la resa è il seno intero, al bit.
            let settings = AudioSettings(normalization: .off)
            let whole = sine(frequency: 333, amplitude: 0.3, sampleRate: Self.rate, frames: 60_000)
            let a = DecodedAudio(sampleRate: Self.rate, channels: [Array(whole[..<25_000])])
            let b = DecodedAudio(sampleRate: Self.rate, channels: [Array(whole[25_000...])])
            let plan = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: TrackTiming(duration: a.duration),
                                              incoming: item("b"), incomingTiming: TrackTiming(duration: b.duration))
            #expect(plan.kind == .gapless && plan.overlap == 0)
            let out = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: plan, settings: settings)
            #expect(out.channels == [whole])
        }

        @Test func attaccatiConLaCurvaContinuanoComeUnFlussoSolo() throws {
            // Con l'equalizzatore acceso e la memoria dei filtri passata di mano, il risultato è quello di un flusso solo.
            var settings = AudioSettings(normalization: .off)
            settings.eq = EQSettings(enabled: true, gains: [9, 6, 3, 0, -2, 0, 2, 0, 3, 5], preampDB: -9, autoPreamp: false)
            var noise = Noise(seed: 31)
            let whole = noise.samples(50_000, amplitude: 0.3)
            let a = DecodedAudio(sampleRate: Self.rate, channels: [Array(whole[..<22_000]), Array(whole[..<22_000])])
            let b = DecodedAudio(sampleRate: Self.rate, channels: [Array(whole[22_000...]), Array(whole[22_000...])])
            let plan = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: TrackTiming(duration: a.duration),
                                              incoming: item("b"), incomingTiming: TrackTiming(duration: b.duration))
            let joined = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: plan, settings: settings)
            let single = OfflineRenderer.render(DecodedAudio(sampleRate: Self.rate, channels: [whole, whole]), settings: settings)
            let worst = zip(joined.channels[0], single.channels[0]).map { abs($0 - $1) }.max() ?? 1
            #expect(worst < 1e-6)
        }

        @Test func ilSilenzioSiTagliaSoloSeChiesto() throws {
            let rate = Self.rate
            func padded(_ frequency: Double) -> DecodedAudio {
                let silence = [Float](repeating: 0, count: Int(rate * 0.5))
                let body = sine(frequency: frequency, amplitude: 0.25, sampleRate: rate, frames: Int(rate * 2), phase: 1)
                return DecodedAudio(sampleRate: rate, channels: [silence + body + silence])
            }
            let a = padded(440), b = padded(880)
            let timing = TrackTiming(duration: 3, leadingSilence: 0.5, trailingSilence: 0.5)

            var settings = AudioSettings(normalization: .off)
            let keep = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: timing, incoming: item("b"), incomingTiming: timing)
            #expect(keep.outgoingEnd == 3 && keep.incomingStart == 0)
            let kept = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: keep, settings: settings)
            #expect(kept.frames == Int(rate * 6))
            // Fra i due toni resta un secondo di silenzio.
            #expect(kept.channels[0][Int(rate * 2.5)..<Int(rate * 3.5)].allSatisfy { $0 == 0 })

            settings.trimSilence = true
            let cut = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: timing, incoming: item("b"), incomingTiming: timing)
            #expect(cut.outgoingEnd == 2.5 && cut.incomingStart == 0.5 && cut.kind == .gapless)
            let trimmed = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: cut, settings: settings)
            #expect(trimmed.frames == Int(rate * 5))
            // Il secondo tono comincia dove finisce il primo, senza un campione di vuoto.
            let join = Int(rate * 2.5)
            #expect(trimmed.channels[0][join - 1] != 0)
            #expect(trimmed.channels[0][join] != 0)
            #expect(amplitude(of: trimmed.channels[0][(join - 4410)..<join], frequency: 440, sampleRate: rate) > 0.24)
            #expect(amplitude(of: trimmed.channels[0][join..<(join + 4410)], frequency: 880, sampleRate: rate) > 0.24)
        }

        @Test func ancheLaSommaDeiDueDeckRestaSottoIlTetto() throws {
            // Il caso peggiore: lo stesso segnale forte sui due deck, in fase, con una curva che alza.
            // Ogni deck ha il suo limitatore e non vede l'altro, ma durante la sovrapposizione si tiene sotto la
            // sua parte del tetto: la somma non lo supera.
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            settings.eq = EQSettings(enabled: true, gains: [0, 0, 0, 0, 6, 6, 6, 0, 0, 0], preampDB: 0, autoPreamp: false)
            let a = tone(1000, seconds: 4, amplitude: 0.9), b = tone(1000, seconds: 4, amplitude: 0.9)
            let ceiling = pow(10, -1.0 / 20)
            let alone = OfflineRenderer.render(a, settings: settings)
            let alonePeak = Double(alone.channels[0].map { abs($0) }.max() ?? 9)
            #expect(alonePeak <= ceiling + 1e-6)
            #expect(alonePeak > ceiling * 0.99)
            let plan = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: TrackTiming(duration: 4),
                                              incoming: item("b"), incomingTiming: TrackTiming(duration: 4))
            let mixed = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: plan, settings: settings)
            let peak = Double(mixed.channels[0].map { abs($0) }.max() ?? 0)
            #expect(peak <= ceiling + 1e-4, "la somma arriva a \(peak)")
            // E non è stata abbassata più del dovuto: a metà dissolvenza la somma tocca ancora il tetto.
            let middle = Int(3.0 * Self.rate)
            let midPeak = Double(mixed.channels[0][(middle - 2205)..<(middle + 2205)].map { abs($0) }.max() ?? 0)
            #expect(midPeak > ceiling * 0.97)
        }

        @Test func musicaSottoIlTettoNonVieneToccataDallaDivisione() throws {
            // Due brani a -12 dBFS: durante la dissolvenza il limitatore non deve fare niente.
            var settings = AudioSettings(normalization: .off)
            settings.crossfadeSeconds = 2
            let a = tone(440, seconds: 4), b = tone(880, seconds: 4)
            let plan = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: TrackTiming(duration: 4),
                                              incoming: item("b"), incomingTiming: TrackTiming(duration: 4))
            let limited = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: plan, settings: settings)
            settings.limiterEnabled = false
            let free = try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: plan, settings: settings)
            #expect(limited == free)
        }

        @Test func frequenzeDiverseNonSiPossonoSommareFuoriLinea() {
            let a = DecodedAudio(sampleRate: 44_100, channels: [[0, 0]]), b = DecodedAudio(sampleRate: 48_000, channels: [[0, 0]])
            let plan = TransitionPlan(kind: .gapless, overlap: 0, outgoingStart: 0, outgoingEnd: 0, incomingStart: 0, curve: .equalPower)
            #expect(throws: OfflineRenderer.RenderError.self) {
                try OfflineRenderer.renderTransition(outgoing: a, incoming: b, plan: plan, settings: AudioSettings())
            }
        }
    }
}

@Suite struct PlannerTests {
    private func item(_ id: String, album: String? = nil) -> EngineItem {
        EngineItem(id: id, url: URL(fileURLWithPath: "/tmp/\(id)"), albumID: album)
    }

    private func plan(_ settings: AudioSettings, a: EngineItem? = nil, b: EngineItem? = nil, durationA: Double = 200, durationB: Double = 180,
                      earliest: Double? = nil) -> TransitionPlan {
        TransitionPlanner.plan(settings: settings, outgoing: a ?? item("a"), outgoingTiming: TrackTiming(duration: durationA),
                               incoming: b ?? item("b"), incomingTiming: TrackTiming(duration: durationB), earliestOutgoingStart: earliest)
    }

    @Test func zeroÈSpentoDavvero() {
        let p = plan(AudioSettings(crossfadeSeconds: 0))
        #expect(p.kind == .gapless)
        #expect(p.overlap == 0)
        #expect(p.outgoingStart == 200 && p.outgoingEnd == 200 && p.incomingStart == 0)
        #expect(p.outgoingEnvelope(sampleRate: 48_000) == .unity)
        #expect(p.incomingEnvelope(sampleRate: 48_000) == .unity)
    }

    @Test func laDissolvenzaVaDaZeroADodici() {
        #expect(plan(AudioSettings(crossfadeSeconds: 5)).overlap == 5)
        #expect(plan(AudioSettings(crossfadeSeconds: 12)).overlap == 12)
        #expect(plan(AudioSettings(crossfadeSeconds: 40)).overlap == 12)
        #expect(plan(AudioSettings(crossfadeSeconds: -3)).overlap == 0)
        #expect(AudioSettings(crossfadeSeconds: 99).crossfadeSeconds == 12)
        var s = AudioSettings()
        s.crossfadeSeconds = .nan
        #expect(s.crossfadeSeconds == 0)
        let p = plan(AudioSettings(crossfadeSeconds: 8))
        #expect(p.kind == .crossfade && p.outgoingStart == 192 && p.outgoingEnd == 200)
        let out = p.outgoingEnvelope(sampleRate: 44_100), incoming = p.incomingEnvelope(sampleRate: 44_100)
        #expect(out.fadeOut == FadeSegment(start: 192 * 44_100, length: 8 * 44_100, curve: .equalPower))
        #expect(incoming.fadeIn == FadeSegment(start: 0, length: 8 * 44_100, curve: .equalPower))
    }

    @Test func stessoAlbumNienteDissolvenza() {
        let a = item("a", album: "x"), b = item("b", album: "x"), c = item("c", album: "y")
        #expect(plan(AudioSettings(crossfadeSeconds: 6, smartCrossfade: true), a: a, b: b).kind == .gapless)
        #expect(plan(AudioSettings(crossfadeSeconds: 6, smartCrossfade: true), a: a, b: c).overlap == 6)
        #expect(plan(AudioSettings(crossfadeSeconds: 6, smartCrossfade: false), a: a, b: b).overlap == 6)
        // Senza album dichiarato non si può dire che siano lo stesso.
        #expect(plan(AudioSettings(crossfadeSeconds: 6, smartCrossfade: true)).overlap == 6)
        #expect(!TransitionPlanner.isSameAlbum(item("a", album: ""), item("b", album: "")))
    }

    @Test func braniCortiNonSiSciolgonoPerIntero() {
        // Mai più di metà di un brano.
        #expect(plan(AudioSettings(crossfadeSeconds: 12), durationA: 10, durationB: 200).overlap == 5)
        #expect(plan(AudioSettings(crossfadeSeconds: 12), durationA: 200, durationB: 8).overlap == 4)
    }

    @Test func seÈTardiLaDissolvenzaSiAccorcia() {
        // Mancano 3 secondi alla fine e ne servono 0,5 per programmare: restano 2,5 secondi di dissolvenza, non 8.
        let p = plan(AudioSettings(crossfadeSeconds: 8), earliest: 197.5)
        #expect(abs(p.overlap - 2.5) < 1e-9)
        #expect(abs(p.outgoingStart - 197.5) < 1e-9)
        // Troppo tardi per qualunque dissolvenza: si attacca alla fine.
        let late = plan(AudioSettings(crossfadeSeconds: 8), earliest: 199.995)
        #expect(late.kind == .gapless && late.outgoingStart == 200)
    }

    @Test func ilSilenzioTagliato() {
        var settings = AudioSettings(crossfadeSeconds: 4, trimSilence: true)
        let timingA = TrackTiming(duration: 100, leadingSilence: 1, trailingSilence: 3)
        let timingB = TrackTiming(duration: 50, leadingSilence: 0.8, trailingSilence: 2)
        let p = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: timingA, incoming: item("b"), incomingTiming: timingB)
        #expect(p.outgoingEnd == 97 && p.outgoingStart == 93 && p.incomingStart == 0.8 && p.overlap == 4)
        settings.trimSilence = false
        let q = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: timingA, incoming: item("b"), incomingTiming: timingB)
        #expect(q.outgoingEnd == 100 && q.incomingStart == 0)
        // Un brano tutto silenzio non finisce prima di cominciare.
        settings.trimSilence = true
        let empty = TransitionPlanner.plan(settings: settings, outgoing: item("a"), outgoingTiming: TrackTiming(duration: 10, leadingSilence: 10, trailingSilence: 0),
                                           incoming: item("b"), incomingTiming: TrackTiming(duration: 10, leadingSilence: 10, trailingSilence: 0))
        #expect(empty.outgoingEnd > 0 && empty.incomingStart < 10 && empty.outgoingStart >= 0)
    }

    @Test func quandoChiedereIlSeguito() {
        #expect(TransitionPlanner.needsNextLead(crossfadeSeconds: 0) == 30)
        #expect(TransitionPlanner.needsNextLead(crossfadeSeconds: 12) == 30)
        #expect(TransitionPlanner.needsNextLead(crossfadeSeconds: 25) == 30)
        #expect(TransitionPlanner.manualSkipFade == 0.15)
    }
}

/// Rumore ripetibile per le prove.
struct Noise {
    private var state: UInt64
    init(seed: UInt64 = 0x9E37_79B9_7F4A_7C15) { state = seed }
    mutating func next() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int32(truncatingIfNeeded: state >> 32)) / Float(Int32.max)
    }
    mutating func samples(_ count: Int, amplitude: Float = 1) -> [Float] {
        (0..<count).map { _ in next() * amplitude }
    }
}
