import Testing
import Foundation
@testable import PlayerDSP

@Suite struct LimiterTests {
    static let ceiling = powf(10, -1.0 / 20)

    @Test func nessunCampioneSuperaIlTetto() {
        // Un seno spinto a +6 dB sopra il fondo scala, poi rumore forte: l'uscita non passa mai -1 dBFS.
        for rate in [44_100.0, 48_000, 96_000] {
            for channels in [1, 2] {
                let limiter = Limiter(sampleRate: rate, channels: channels)
                var l = sine(frequency: 220, amplitude: pow(10, 6.0 / 20), sampleRate: rate, frames: Int(rate))
                var noise = Noise(seed: 3)
                l += noise.samples(Int(rate / 2), amplitude: 3)
                var r = l.map { -$0 * 0.7 }
                runStereo(&l, &r, block: 441) { lp, rp, n, _ in limiter.process(lp, channels == 2 ? rp : nil, frames: n) }
                #expect(peak(l[...]) <= Self.ceiling)
                if channels == 2 { #expect(peak(r[...]) <= Self.ceiling) }
                // E lavora davvero: il livello che esce resta vicino al tetto, non è un taglio a zero.
                #expect(peak(l[Int(rate / 2)...]) > Self.ceiling * 0.95)
            }
        }
    }

    @Test func sottoIlTettoPassaIdenticoDopoIlRitardo() {
        let rate = 48_000.0
        let limiter = Limiter(sampleRate: rate, channels: 2)
        #expect(limiter.latencyFrames == 240)
        var noise = Noise(seed: 11)
        let originalL = noise.samples(30_000, amplitude: 0.85)
        let originalR = noise.samples(30_000, amplitude: 0.85)
        var l = originalL, r = originalR
        runStereo(&l, &r, block: 257) { lp, rp, n, _ in limiter.process(lp, rp, frames: n) }
        let d = limiter.latencyFrames
        #expect(Array(l[d...]) == Array(originalL[..<(30_000 - d)]))
        #expect(Array(r[d...]) == Array(originalR[..<(30_000 - d)]))
        #expect(l[..<d].allSatisfy { $0 == 0 })
        #expect(limiter.gainReductionDB == 0)
    }

    @Test func dopoUnPiccoTornaTrasparente() {
        // Un colpo forte, poi segnale normale: passato il rilascio l'uscita torna identica all'entrata ritardata.
        let rate = 48_000.0
        let limiter = Limiter(sampleRate: rate, channels: 1)
        var noise = Noise(seed: 5)
        var x = noise.samples(2000, amplitude: 4)
        let quiet = noise.samples(96_000, amplitude: 0.5)
        x += quiet
        let original = x
        runMono(&x) { p, n, _ in limiter.process(p, nil, frames: n) }
        let d = limiter.latencyFrames
        #expect(peak(x[...]) <= Self.ceiling)
        // Subito dopo il colpo il guadagno è ancora basso.
        #expect(abs(x[2000 + d + 100]) < abs(original[2000 + 100]) * 0.9 || original[2000 + 100] == 0)
        #expect(Array(x[(60_000 + d)...]) == Array(original[60_000..<(original.count - d)]))
    }

    @Test func ilGuadagnoScendePianoPrimaDelPicco() {
        // Segnale costante con un gradino più alto del tetto: guardando avanti, il guadagno comincia a scendere
        // prima del gradino e ci arriva senza salti.
        let rate = 48_000.0
        let limiter = Limiter(sampleRate: rate, channels: 1)
        let d = limiter.latencyFrames
        var x = [Float](repeating: 0.5, count: 4000) + [Float](repeating: 2.0, count: 4000)
        runMono(&x, block: 100) { p, n, _ in limiter.process(p, nil, frames: n) }
        // Uscita divisa per l'entrata ritardata: è il guadagno applicato.
        var gain = [Float](repeating: 1, count: 8000)
        for i in d..<8000 { gain[i] = x[i] / (i - d < 4000 ? 0.5 : 2.0) }
        let target = Self.ceiling / 2
        #expect(gain[4000 + d - 2 * d] == 1)                     // lontano dal gradino: intatto
        #expect(gain[4000 + d - d / 2] < 0.9)                    // a metà finestra: già in discesa
        #expect(abs(gain[4000 + d] - target) < 1e-4)             // sul gradino: arrivato
        let step = zip(gain[d...].dropFirst(), gain[d...]).map { abs($0 - $1) }.max() ?? 1
        #expect(step < (1 - target) / Float(d) * 1.2)            // discesa in linea retta lungo la finestra
    }

    @Test func iDueCanaliScendonoInsieme() {
        // Solo la sinistra supera il tetto: anche la destra viene abbassata della stessa quantità.
        let rate = 48_000.0
        let limiter = Limiter(sampleRate: rate, channels: 2)
        var l = [Float](repeating: 2.0, count: 6000)
        var r = [Float](repeating: 0.25, count: 6000)
        runStereo(&l, &r) { lp, rp, n, _ in limiter.process(lp, rp, frames: n) }
        #expect(abs(l[5000] - Self.ceiling) < 1e-5)
        #expect(abs(r[5000] - 0.25 * Self.ceiling / 2) < 1e-5)
    }

    @Test func spentoRitardaSoltanto() {
        let limiter = Limiter(sampleRate: 48_000, channels: 1)
        limiter.isEnabled = false
        let original = sine(frequency: 500, amplitude: 3, sampleRate: 48_000, frames: 5000)
        var x = original
        runMono(&x) { p, n, _ in limiter.process(p, nil, frames: n) }
        let d = limiter.latencyFrames
        #expect(Array(x[d...]) == Array(original[..<(5000 - d)]))
    }

    @Test func senzaRitardoNessunCampioneSuperaIlTetto() {
        for rate in [44_100.0, 48_000, 96_000] {
            for block in [64, 480, 3779, 8208] {
                let limiter = Limiter(sampleRate: rate, channels: 2, maxBlockFrames: 4096)
                var l = sine(frequency: 220, amplitude: pow(10, 6.0 / 20), sampleRate: rate, frames: Int(rate))
                var noise = Noise(seed: 3)
                l += noise.samples(Int(rate / 2), amplitude: 3)
                var r = l.map { $0 * 0.5 }
                runStereo(&l, &r, block: block) { lp, rp, n, _ in limiter.processWithoutLatency(lp, rp, frames: n) }
                #expect(peak(l[...]) <= Self.ceiling)
                #expect(peak(r[...]) <= Self.ceiling)
                #expect(peak(l[Int(rate / 2)...]) > Self.ceiling * 0.95)
            }
        }
    }

    @Test func senzaRitardoSottoIlTettoPassaIdenticoSubito() {
        let limiter = Limiter(sampleRate: 44_100, channels: 2)
        var noise = Noise(seed: 21)
        let originalL = noise.samples(20_000, amplitude: 0.89)
        let originalR = noise.samples(20_000, amplitude: 0.89)
        var l = originalL, r = originalR
        runStereo(&l, &r, block: 3779) { lp, rp, n, _ in limiter.processWithoutLatency(lp, rp, frames: n) }
        #expect(l == originalL)
        #expect(r == originalR)
    }

    @Test func senzaRitardoGuardaAvantiDentroIlBlocco() {
        // Gradino a metà blocco: il guadagno comincia a scendere prima, come nel modo con ritardo.
        let limiter = Limiter(sampleRate: 48_000, channels: 1)
        var x = [Float](repeating: 0.5, count: 2000) + [Float](repeating: 2.0, count: 2000)
        x.withUnsafeMutableBufferPointer { limiter.processWithoutLatency($0.baseAddress!, nil, frames: 4000) }
        #expect(x[1000] == 0.5)
        #expect(x[1990] < 0.5)
        #expect(abs(x[2000] - Self.ceiling) < 1e-5)
        let before = zip(x[..<2000].dropFirst(), x[..<2000]).map { abs($0 - $1) }.max() ?? 1
        #expect(before < 0.5 / 240 * 1.2)
        // Poi torna trasparente.
        var noise = Noise(seed: 2)
        let quiet = noise.samples(60_000, amplitude: 0.5)
        var y = quiet
        runMono(&y, block: 4096) { p, n, _ in limiter.processWithoutLatency(p, nil, frames: n) }
        #expect(Array(y[50_000...]) == Array(quiet[50_000...]))
    }

    @Test func ilTettoSiPuòDividere() {
        // Con una scala per campione il tetto vale solo in parte: serve quando due brani si sovrappongono.
        for delayed in [true, false] {
            let limiter = Limiter(sampleRate: 48_000, channels: 1)
            var x = [Float](repeating: 0.8, count: 6000)
            let scale = [Float](repeating: 0.5, count: 6000)
            x.withUnsafeMutableBufferPointer { p in
                scale.withUnsafeBufferPointer { s in
                    if delayed {
                        limiter.process(p.baseAddress!, nil, frames: 6000, ceilingScale: s.baseAddress!)
                    } else {
                        limiter.processWithoutLatency(p.baseAddress!, nil, frames: 6000, ceilingScale: s.baseAddress!)
                    }
                }
            }
            #expect(abs(x[5000] - Self.ceiling * 0.5) < 1e-5)
            #expect(peak(x[1000...]) <= Self.ceiling * 0.5 + 1e-6)
        }
    }

    @Test func resetDimenticaTutto() {
        let limiter = Limiter(sampleRate: 48_000, channels: 1)
        var loud = [Float](repeating: 3, count: 1000)
        runMono(&loud) { p, n, _ in limiter.process(p, nil, frames: n) }
        limiter.reset()
        var x = [Float](repeating: 0.5, count: 1000)
        runMono(&x) { p, n, _ in limiter.process(p, nil, frames: n) }
        #expect(x[..<240].allSatisfy { $0 == 0 })
        #expect(x[240...].allSatisfy { $0 == 0.5 })
    }
}

@Suite struct FadeTests {
    @Test func leCurveAPotenzaCostante() {
        // Chi esce e chi entra, sommati in potenza, fanno sempre uno.
        for i in 0...1000 {
            let t = Double(i) / 1000
            let a = Double(FadeCurve.equalPower.gainIn(t)), b = Double(FadeCurve.equalPower.gainOut(t))
            #expect(abs(a * a + b * b - 1) < 1e-6)
            // Le curve lineari sommano a uno in ampiezza.
            #expect(abs(Double(FadeCurve.linear.gainIn(t)) + Double(FadeCurve.linear.gainOut(t)) - 1) < 1e-6)
        }
        #expect(FadeCurve.equalPower.gainIn(0) == 0 && FadeCurve.equalPower.gainIn(1) == 1)
        #expect(FadeCurve.equalPower.gainOut(0) == 1 && abs(FadeCurve.equalPower.gainOut(1)) < 1e-7)
        #expect(FadeCurve.linear.gainIn(-3) == 0 && FadeCurve.linear.gainIn(9) == 1)
    }

    @Test func dueBraniInDissolvenzaTengonoLaPotenza() {
        // Il primo esce negli ultimi 3 secondi, il secondo entra nei suoi primi 3: campione per campione,
        // la somma dei quadrati dei due guadagni resta uno.
        let rate = 48_000.0
        let length = Int64(3 * rate)
        let endOfFirst = Int64(10 * rate)
        let out = FadeEnvelope(fadeOut: FadeSegment(start: endOfFirst - length, length: length, curve: .equalPower))
        let incoming = FadeEnvelope(fadeIn: FadeSegment(start: 0, length: length, curve: .equalPower))
        var worst = 0.0
        for i in stride(from: Int64(0), to: length, by: 7) {
            let a = Double(out.gain(at: endOfFirst - length + i)), b = Double(incoming.gain(at: i))
            worst = max(worst, abs(a * a + b * b - 1))
        }
        #expect(worst < 1e-6)
        #expect(out.gain(at: 0) == 1)
        #expect(out.gain(at: endOfFirst + 5) == 0)
        #expect(incoming.gain(at: length + 1) == 1)
        #expect(incoming.gain(at: -1) == 0)
    }

    @Test func laParteDelTettoDuranteUnaSovrapposizione() {
        // Chi esce e chi entra si dividono il tetto in proporzione ai loro guadagni: le due parti sommate fanno
        // sempre uno, e a metà di una dissolvenza a potenza costante ognuno è a metà tetto (3 dB sotto il suo livello).
        let length: Int64 = 48_000
        for curve in [FadeCurve.equalPower, .linear] {
            let out = FadeEnvelope(fadeOut: FadeSegment(start: 100_000, length: length, curve: curve))
            let incoming = FadeEnvelope(fadeIn: FadeSegment(start: 0, length: length, curve: curve))
            for i in stride(from: Int64(0), to: length, by: 97) {
                let a = out.overlapShare(at: 100_000 + i), b = incoming.overlapShare(at: i)
                #expect(abs(a + b - 1) < 1e-6)
                // La parte non supera mai il guadagno: il limitatore non lascia passare più di quanto la dissolvenza concede.
                #expect(a <= out.gain(at: 100_000 + i) + 1e-6)
            }
            #expect(abs(out.overlapShare(at: 100_000 + length / 2) - 0.5) < 1e-4)
            #expect(out.overlapShare(at: 50_000) == 1)
            #expect(out.overlapShare(at: 100_000 + length + 1) == 0)
            #expect(incoming.overlapShare(at: length + 5) == 1)
        }
        #expect(FadeEnvelope.unity.overlapShare(at: 123) == 1)
        let mid = FadeEnvelope(fadeOut: FadeSegment(start: 0, length: length, curve: .equalPower))
        // A metà: guadagno 0,707, parte 0,5. La differenza sono i 3 dB di margine.
        #expect(abs(20 * log10(Double(mid.gain(at: length / 2)) / Double(mid.overlapShare(at: length / 2))) - 3.01) < 0.01)
    }

    @Test func lInviluppoNonFaGradini() {
        // Su un segnale costante il passo fra due campioni non supera quello della curva.
        let rate = 44_100.0
        let length = Int64(0.15 * rate)
        for curve in [FadeCurve.linear, .equalPower] {
            let env = FadeEnvelope(fadeIn: FadeSegment(start: 1000, length: length, curve: curve),
                                   fadeOut: FadeSegment(start: 20_000, length: length, curve: curve))
            var x = [Float](repeating: 1, count: 30_000)
            runMono(&x, block: 777) { p, n, position in env.apply(p, nil, frames: n, position: position) }
            let jump = zip(x.dropFirst(), x).map { abs($0 - $1) }.max() ?? 1
            #expect(Double(jump) < Double.pi / 2 / Double(length) * 1.05)
            #expect(x[..<1000].allSatisfy { $0 == 0 })
            #expect(x[(1000 + Int(length))..<20_000].allSatisfy { $0 == 1 })
            #expect(x[(20_000 + Int(length))...].allSatisfy { $0 == 0 })
        }
    }

    @Test func fuoriDalleDissolvenzeNonToccaNiente() {
        let env = FadeEnvelope(fadeIn: FadeSegment(start: 0, length: 100), fadeOut: FadeSegment(start: 5000, length: 100))
        #expect(env.isUnity(from: 100, count: 4900))
        #expect(!env.isUnity(from: 99, count: 10))
        #expect(!env.isUnity(from: 4990, count: 20))
        #expect(FadeEnvelope.unity.isUnity(from: -50, count: 1_000_000))
        var noise = Noise()
        let original = noise.samples(2000)
        var x = original
        runMono(&x) { p, n, position in env.apply(p, nil, frames: n, position: 1000 + position) }
        #expect(x == original)
    }

    @Test func intrecciatoEStereo() {
        let env = FadeEnvelope(fadeIn: FadeSegment(start: 0, length: 100, curve: .linear))
        var inter = [Float](repeating: 1, count: 400)
        inter.withUnsafeMutableBufferPointer { env.apply($0.baseAddress!, $0.baseAddress! + 1, stride: 2, frames: 200, position: 0) }
        #expect(inter[0] == 0 && inter[1] == 0)
        #expect(abs(inter[100] - 0.5) < 1e-6 && abs(inter[101] - 0.5) < 1e-6)
        #expect(inter[398] == 1 && inter[399] == 1)
    }

    @Test func laRampaControIClicDuraDieciMillisecondi() {
        var ramp = AntiClickRamp(sampleRate: 48_000)
        #expect(ramp.rampFrames == 480)
        #expect(ramp.isIdle)
        var noise = Noise()
        let original = noise.samples(1000)
        var x = original
        runMono(&x) { p, n, _ in ramp.process(p, nil, frames: n) }
        #expect(x == original)

        ramp.fadeIn()
        var ones = [Float](repeating: 1, count: 2000)
        runMono(&ones, block: 100) { p, n, _ in ramp.process(p, nil, frames: n) }
        #expect(ones[0] < 0.01)
        #expect(abs(ones[239] - 0.5) < 0.01)
        #expect(ones[480...].allSatisfy { $0 == 1 })
        #expect((zip(ones.dropFirst(), ones).map { abs($0 - $1) }.max() ?? 1) < 1.0 / 480 * 1.01)
        #expect(ramp.isIdle)

        ramp.fadeOut()
        var more = [Float](repeating: 1, count: 1000)
        runMono(&more, block: 64) { p, n, _ in ramp.process(p, nil, frames: n) }
        #expect(more[600...].allSatisfy { $0 == 0 })
        #expect((zip(more.dropFirst(), more).map { abs($0 - $1) }.max() ?? 1) < 1.0 / 480 * 1.01)
    }

    @Test func laCodaSfumaAZero() {
        let ramp = AntiClickRamp(sampleRate: 44_100)
        var x = [Float](repeating: 1, count: 2000)
        x.withUnsafeMutableBufferPointer { ramp.fadeOutTail($0.baseAddress!, nil, frames: 2000) }
        #expect(x[..<(2000 - 441)].allSatisfy { $0 == 1 })
        #expect(x[1999] == 0)
        #expect((zip(x.dropFirst(), x).map { abs($0 - $1) }.max() ?? 1) < 1.0 / 441 * 1.01)
        // Tratto più corto della rampa: sfuma lo stesso, su quello che c'è.
        var short = [Float](repeating: 1, count: 50)
        short.withUnsafeMutableBufferPointer { ramp.fadeOutTail($0.baseAddress!, nil, frames: 50) }
        #expect(short[49] == 0 && short[0] < 1 && short[0] > 0.9)
    }
}
