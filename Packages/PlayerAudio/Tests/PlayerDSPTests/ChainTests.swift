import Testing
import Foundation
@testable import PlayerDSP

@Suite struct ChainTests {
    static let rates = [44_100.0, 48_000, 96_000]

    @Test func catenaNeutraÈTrasparente() {
        // Niente guadagno, niente dissolvenze, curva piatta, segnale sotto il tetto: esce quello che entra.
        for rate in Self.rates + [22_050, 192_000] {
            for channels in [1, 2] {
                var noise = Noise(seed: UInt64(rate) + UInt64(channels))
                let originalL = noise.samples(20_000, amplitude: 0.8), originalR = noise.samples(20_000, amplitude: 0.8)

                let direct = ProcessingChain(sampleRate: rate, channels: channels, limiterMode: .blockBounded)
                #expect(direct.latencyFrames == 0)
                var l = originalL, r = originalR
                runStereo(&l, &r, block: 3779) { lp, rp, n, pos in direct.process(lp, channels == 2 ? rp : nil, frames: n, position: pos) }
                #expect(l == originalL)
                #expect(r == originalR)

                let delayed = ProcessingChain(sampleRate: rate, channels: channels, limiterMode: .lookAhead)
                let d = delayed.latencyFrames
                #expect(d == Int((rate * 0.005).rounded()))
                l = originalL; r = originalR
                runStereo(&l, &r, block: 512) { lp, rp, n, pos in delayed.process(lp, channels == 2 ? rp : nil, frames: n, position: pos) }
                #expect(Array(l[d...]) == Array(originalL[..<(20_000 - d)]))
                if channels == 2 { #expect(Array(r[d...]) == Array(originalR[..<(20_000 - d)])) }
            }
        }
    }

    @Test func ilGuadagnoDiNormalizzazioneSiSente() {
        for rate in Self.rates {
            for channels in [1, 2] {
                let chain = ProcessingChain(sampleRate: rate, channels: channels, limiterMode: .blockBounded)
                chain.setGain(dB: -6)
                var l = sine(frequency: 1000, amplitude: 0.5, sampleRate: rate, frames: Int(rate))
                var r = l
                let before = rms(l[...])
                runStereo(&l, &r) { lp, rp, n, pos in chain.process(lp, channels == 2 ? rp : nil, frames: n, position: pos) }
                #expect(abs(decibels(rms(l[...]) / before) + 6) < 0.01)
                if channels == 2 { #expect(abs(decibels(rms(r[...]) / before) + 6) < 0.01) }
            }
        }
    }

    @Test func lEqualizzatoreDellaCatena() {
        for rate in Self.rates {
            for channels in [1, 2] {
                let chain = ProcessingChain(sampleRate: rate, channels: channels, limiterMode: .blockBounded)
                chain.isLimiterEnabled = false
                chain.setEQ(EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 0, autoPreamp: false))
                chain.reset()
                let frames = Int(rate) * 2
                var l = sine(frequency: 1000, amplitude: 0.3, sampleRate: rate, frames: frames)
                var r = l
                runStereo(&l, &r) { lp, rp, n, pos in chain.process(lp, channels == 2 ? rp : nil, frames: n, position: pos) }
                // Finestra di un secondo: mille cicli interi a qualunque frequenza di campionamento.
                let tail = l[(frames - Int(rate))...]
                #expect(abs(decibels(amplitude(of: tail, frequency: 1000, sampleRate: rate) / 0.3) - 6) < 0.2)
                if channels == 2 {
                    #expect(abs(decibels(amplitude(of: r[(frames - Int(rate))...], frequency: 1000, sampleRate: rate) / 0.3) - 6) < 0.2)
                }
            }
        }
    }

    @Test func ilLimitatoreChiudeLaCatena() {
        // Guadagno +12 su un segnale già forte, più una curva che alza: in fondo c'è il limitatore, e nulla passa il tetto.
        let ceiling = powf(10, -1.0 / 20)
        for rate in Self.rates {
            for mode in [ProcessingChain.LimiterMode.lookAhead, .blockBounded] {
                let chain = ProcessingChain(sampleRate: rate, channels: 2, limiterMode: mode)
                chain.setGain(dB: 12)
                chain.setEQ(EQSettings(enabled: true, gains: [6, 6, 6, 0, 0, 0, 0, 0, 6, 6], preampDB: 0, autoPreamp: false))
                chain.reset()
                var noise = Noise(seed: 77)
                var l = noise.samples(Int(rate), amplitude: 0.7), r = noise.samples(Int(rate), amplitude: 0.7)
                runStereo(&l, &r, block: 4096) { lp, rp, n, pos in chain.process(lp, rp, frames: n, position: pos) }
                #expect(peak(l[...]) <= ceiling)
                #expect(peak(r[...]) <= ceiling)
                #expect(peak(l[...]) > ceiling * 0.9)
            }
        }
    }

    @Test func lOrdineÈGuadagnoDissolvenzaEqualizzatoreLimitatore() {
        let rate = 48_000.0
        let ceiling = powf(10, -1.0 / 20)
        // L'equalizzatore sta prima del limitatore: una curva che porta il segnale sopra il tetto viene tenuta a bada.
        // (Se il limitatore stesse prima, 0,5 alzato di 12 dB uscirebbe a 1,99.)
        let boosted = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: .blockBounded)
        boosted.setEQ(EQSettings(enabled: true, gains: [12, 12], preampDB: 0, autoPreamp: false))
        boosted.reset()
        var x = sine(frequency: 40, amplitude: 0.5, sampleRate: rate, frames: 48_000)
        runMono(&x) { p, n, pos in boosted.process(p, nil, frames: n, position: pos) }
        #expect(peak(x[...]) <= ceiling)
        #expect(peak(x[24_000...]) > ceiling * 0.95)

        // Il guadagno sta in testa: +20 dB su un segnale a metà scala, e in fondo il tetto tiene lo stesso.
        let loud = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: .blockBounded)
        loud.setGain(dB: 20)
        var y = sine(frequency: 500, amplitude: 0.5, sampleRate: rate, frames: 24_000)
        runMono(&y) { p, n, pos in loud.process(p, nil, frames: n, position: pos) }
        #expect(peak(y[...]) <= ceiling)

        // La dissolvenza sta prima dell'equalizzatore: un taglio netto dell'inviluppo esce arrotondato dai filtri,
        // non come gradino. E finita la dissolvenza il deck tace del tutto.
        let faded = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: .blockBounded)
        faded.isLimiterEnabled = false
        faded.setEQ(EQSettings(enabled: true, gains: [12], preampDB: 0, autoPreamp: false))
        faded.reset()
        faded.fade = FadeEnvelope(fadeIn: FadeSegment(start: 24_000, length: 1, curve: .linear))
        var z = [Float](repeating: 0.2, count: 96_000)
        runMono(&z) { p, n, pos in faded.process(p, nil, frames: n, position: pos) }
        #expect(z[..<24_000].allSatisfy { $0 == 0 })
        // Subito dopo il taglio lo scaffale basso non ha ancora alzato niente; a regime alza di 12 dB.
        #expect(abs(z[24_002] - 0.2) < 0.02)
        #expect(abs(z[95_999] - 0.2 * powf(10, 12.0 / 20)) < 0.005)
        #expect(z[24_480] > z[24_002] && z[24_480] < z[95_999])

        let ending = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: .blockBounded)
        ending.setEQ(EQSettings(enabled: true, gains: [12], preampDB: 0, autoPreamp: false))
        ending.reset()
        ending.fade = FadeEnvelope(fadeOut: FadeSegment(start: 48_000, length: 4800, curve: .equalPower))
        var w = sine(frequency: 40, amplitude: 0.2, sampleRate: rate, frames: 96_000)
        runMono(&w) { p, n, pos in ending.process(p, nil, frames: n, position: pos) }
        #expect(peak(w[40_000..<48_000]) > 0.3)
        #expect(w[52_800...].allSatisfy { $0 == 0 })
    }

    @Test func dueCateneInDissolvenzaNonSuperanoIlTettoNemmenoSommate() {
        // Due deck, ognuno con la sua catena, lo stesso segnale troppo forte e in fase: è il caso peggiore
        // per una somma fatta a valle. Sommando le due uscite il tetto tiene.
        let rate = 48_000.0
        let ceiling = powf(10, -1.0 / 20)
        for mode in [ProcessingChain.LimiterMode.blockBounded, .lookAhead] {
            let length: Int64 = 96_000
            let a = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: mode)
            let b = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: mode)
            a.setGain(dB: 9); b.setGain(dB: 9)
            a.reset(); b.reset()
            a.fade = FadeEnvelope(fadeOut: FadeSegment(start: 24_000, length: length, curve: .equalPower))
            b.fade = FadeEnvelope(fadeIn: FadeSegment(start: 0, length: length, curve: .equalPower))
            let source = sine(frequency: 300, amplitude: 0.9, sampleRate: rate, frames: 24_000 + Int(length) + 24_000)
            var outA = source
            var outB = Array(source[24_000...])
            runMono(&outA, block: 4096) { p, n, pos in a.process(p, nil, frames: n, position: pos) }
            runMono(&outB, block: 4096) { p, n, pos in b.process(p, nil, frames: n, position: pos) }
            var sum = outA
            for i in 0..<outB.count { sum[24_000 + i] += outB[i] }
            #expect(peak(sum[...]) <= ceiling + 1e-4, "somma a \(peak(sum[...]))")
            // Prima e dopo la sovrapposizione ogni deck usa tutto il tetto.
            #expect(peak(outA[10_000..<20_000]) > ceiling * 0.99)
            #expect(peak(outB[(Int(length) + 10_000)...]) > ceiling * 0.99)
        }
    }

    @Test func ilGuadagnoScivolaInCinqueSecondi() {
        // Il volume di un brano si scopre a metà ascolto: ci si arriva in cinque secondi, senza gradini.
        let rate = 44_100.0
        let chain = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: .blockBounded)
        var x = [Float](repeating: 0.5, count: Int(rate * 7))
        var asked = false
        runMono(&x, block: 3779) { p, n, pos in
            if pos >= 44_100 && !asked { chain.setGain(dB: -8, glideSeconds: 5); asked = true }
            chain.process(p, nil, frames: n, position: pos)
        }
        #expect(x[40_000] == 0.5)
        let final = 0.5 * powf(10, -8.0 / 20)
        #expect(abs(x[x.count - 1] - final) < 1e-6)
        // A metà strada è a metà dei dB.
        let startIndex = x.firstIndex { $0 != 0.5 }!
        let mid = startIndex + Int(rate * 2.5)
        #expect(abs(decibels(Double(x[mid]) / 0.5) + 4) < 0.05)
        let jump = zip(x.dropFirst(), x).map { abs($0 - $1) }.max() ?? 1
        #expect(jump < 1e-5)
        #expect(chain.gainCurrentDB == -8)
    }

    @Test func intrecciatoEPlanareDannoLoStessoRisultato() {
        for rate in Self.rates {
            let settings = EQSettings(enabled: true, gains: [4, 2, 0, -3, 0, 5, 0, 2, 0, 3], preampDB: -1, autoPreamp: true)
            let planar = ProcessingChain(sampleRate: rate, channels: 2, limiterMode: .blockBounded)
            let inter = ProcessingChain(sampleRate: rate, channels: 2, limiterMode: .blockBounded)
            for chain in [planar, inter] {
                chain.setEQ(settings); chain.setGain(dB: 3); chain.reset()
                chain.fade = FadeEnvelope(fadeIn: FadeSegment(start: 0, length: 5000), fadeOut: FadeSegment(start: 12_000, length: 3000))
            }
            var noise = Noise(seed: 1234)
            let srcL = noise.samples(16_384, amplitude: 0.9), srcR = noise.samples(16_384, amplitude: 0.9)
            var l = srcL, r = srcR
            runStereo(&l, &r, block: 4096) { lp, rp, n, pos in
                planar.process(left: UnsafeMutableBufferPointer(start: lp, count: n), right: UnsafeMutableBufferPointer(start: rp, count: n), position: pos)
            }
            var mixed = [Float](repeating: 0, count: 32_768)
            for i in 0..<16_384 { mixed[2 * i] = srcL[i]; mixed[2 * i + 1] = srcR[i] }
            mixed.withUnsafeMutableBufferPointer { m in
                var offset = 0
                while offset < 16_384 {
                    inter.process(interleaved: UnsafeMutableBufferPointer(start: m.baseAddress! + offset * 2, count: 4096 * 2), position: Int64(offset))
                    offset += 4096
                }
            }
            #expect((0..<16_384).map { mixed[2 * $0] } == l)
            #expect((0..<16_384).map { mixed[2 * $0 + 1] } == r)
        }
    }

    @Test func ilMonoSommaIDueCanali() {
        let chain = ProcessingChain(sampleRate: 48_000, channels: 2, limiterMode: .blockBounded)
        chain.isMono = true
        chain.reset()
        var l = [Float](repeating: 0.6, count: 4000), r = [Float](repeating: -0.2, count: 4000)
        runStereo(&l, &r) { lp, rp, n, pos in chain.process(lp, rp, frames: n, position: pos) }
        #expect(l.allSatisfy { abs($0 - 0.2) < 1e-6 })
        #expect(r.allSatisfy { abs($0 - 0.2) < 1e-6 })
        // Spegnerlo a metà ascolto non fa gradini: torna stereo in 20 ms.
        chain.isMono = false
        var l2 = [Float](repeating: 0.6, count: 4000), r2 = [Float](repeating: -0.2, count: 4000)
        runStereo(&l2, &r2) { lp, rp, n, pos in chain.process(lp, rp, frames: n, position: pos) }
        #expect((zip(l2.dropFirst(), l2).map { abs($0 - $1) }.max() ?? 1) < 0.4 / 960 * 1.1)
        #expect(l2[3999] == 0.6 && r2[3999] == -0.2)
    }

    @Test func resetERampaControIClic() {
        let rate = 48_000.0
        let chain = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: .lookAhead)
        chain.setEQ(EQSettings(enabled: true, gains: [10, 10], preampDB: 0, autoPreamp: false))
        chain.reset()
        var loud = sine(frequency: 50, amplitude: 0.9, sampleRate: rate, frames: 48_000)
        runMono(&loud) { p, n, pos in chain.process(p, nil, frames: n, position: pos) }
        chain.reset()
        // Dopo il reset il silenzio resta silenzio: niente code dei filtri né del ritardo.
        var silence = [Float](repeating: 0, count: 4800)
        runMono(&silence) { p, n, pos in chain.process(p, nil, frames: n, position: pos) }
        #expect(silence.allSatisfy { $0 == 0 })

        // La ripartenza dopo un salto: da zero al pieno in 10 ms.
        let plain = ProcessingChain(sampleRate: rate, channels: 1, limiterMode: .blockBounded)
        #expect(plain.antiClickFrames == 480)
        plain.beginAntiClickFadeIn()
        var ones = [Float](repeating: 0.5, count: 2000)
        runMono(&ones, block: 128) { p, n, pos in plain.process(p, nil, frames: n, position: pos) }
        #expect(ones[0] < 0.01)
        #expect(ones[480...].allSatisfy { $0 == 0.5 })
        #expect((zip(ones.dropFirst(), ones).map { abs($0 - $1) }.max() ?? 1) < 0.5 / 480 * 1.01)
    }

    @Test func leImpostazioniArrivanoAncheDaUnAltroThread() async {
        // `setEQ` è l'unica porta aperta agli altri thread: la si usa mentre la catena elabora.
        let chain = ProcessingChain(sampleRate: 48_000, channels: 2, limiterMode: .blockBounded)
        let done = Box(false)
        let control = Task.detached {
            for i in 0..<500 {
                chain.setEQ(EQSettings(enabled: true, gains: [Float(i % 12)], preampDB: 0, autoPreamp: true))
            }
            chain.setEQ(.flat)
            done.value = true
        }
        let audio = Task.detached { () -> Bool in
            var ok = true
            var l = [Float](repeating: 0.25, count: 4096), r = [Float](repeating: 0.25, count: 4096)
            var position: Int64 = 0
            while !done.value {
                for i in 0..<4096 { l[i] = 0.25; r[i] = 0.25 }
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    chain.process(lp.baseAddress!, rp.baseAddress!, frames: 4096, position: position)
                } }
                position += 4096
                if !l.allSatisfy({ $0.isFinite && abs($0) <= 1 }) { ok = false }
            }
            return ok
        }
        await control.value
        #expect(await audio.value)
    }
}
