import Testing
import Foundation
@testable import PlayerDSP

@Suite struct BiquadTests {
    @Test func campanaAlCentroDàIlGuadagnoChiesto() {
        for rate in [22_050.0, 44_100, 48_000, 96_000, 192_000] {
            for (f, g) in [(100.0, 6.0), (1000, -9), (5000, 12), (250, -12), (60, 3.5)] {
                let c = BiquadCoefficients.peaking(frequency: f, gainDB: g, q: 1.414, sampleRate: rate)
                #expect(abs(c.frequencyResponse(at: f, sampleRate: rate) - g) < 0.001)
                // Lontano dal centro la campana non tocca niente.
                #expect(abs(c.frequencyResponse(at: f / 64, sampleRate: rate)) < 0.1)
            }
        }
    }

    @Test func scaffaliPienoDaUnaParteNullaDallAltra() {
        let rate = 48_000.0
        let low = BiquadCoefficients.lowShelf(frequency: 200, gainDB: 8, sampleRate: rate)
        #expect(abs(low.frequencyResponse(at: 5, sampleRate: rate) - 8) < 0.05)
        #expect(abs(low.frequencyResponse(at: 200, sampleRate: rate) - 4) < 0.05)
        #expect(abs(low.frequencyResponse(at: 15_000, sampleRate: rate)) < 0.05)
        let high = BiquadCoefficients.highShelf(frequency: 4000, gainDB: -6, sampleRate: rate)
        #expect(abs(high.frequencyResponse(at: 23_900, sampleRate: rate) + 6) < 0.05)
        #expect(abs(high.frequencyResponse(at: 4000, sampleRate: rate) + 3) < 0.05)
        #expect(abs(high.frequencyResponse(at: 40, sampleRate: rate)) < 0.05)
    }

    @Test func passaBassoEPassaAltoTaglianoATreDecibel() {
        let rate = 44_100.0
        let lp = BiquadCoefficients.lowPass(frequency: 1000, sampleRate: rate)
        #expect(abs(lp.frequencyResponse(at: 1000, sampleRate: rate) + 3.0103) < 0.01)
        #expect(abs(lp.frequencyResponse(at: 20, sampleRate: rate)) < 0.01)
        #expect(lp.frequencyResponse(at: 10_000, sampleRate: rate) < -35)
        let hp = BiquadCoefficients.highPass(frequency: 1000, sampleRate: rate)
        #expect(abs(hp.frequencyResponse(at: 1000, sampleRate: rate) + 3.0103) < 0.01)
        #expect(abs(hp.frequencyResponse(at: 20_000, sampleRate: rate)) < 0.01)
        #expect(hp.frequencyResponse(at: 100, sampleRate: rate) < -35)
    }

    @Test func ilFiltroVeroFaQuelloCheDiceLaCurva() {
        // Un seno passa nel filtro: l'ampiezza che esce deve essere quella promessa dalla risposta calcolata.
        let rate = 48_000.0
        for (f, g) in [(1000.0, 6.0), (125, -8), (8000, 10)] {
            let c = BiquadCoefficients.peaking(frequency: f, gainDB: g, q: 1.414, sampleRate: rate)
            for probe in [f, f * 2, f / 2] {
                var x = sine(frequency: probe, amplitude: 0.25, sampleRate: rate, frames: 48_000)
                var filter = Biquad(c)
                x.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, count: $0.count) }
                // Tratto con un numero intero di cicli per tutte le frequenze provate.
                let measured = decibels(amplitude(of: x[24_000..<47_040], frequency: probe, sampleRate: rate) / 0.25)
                #expect(abs(measured - c.frequencyResponse(at: probe, sampleRate: rate)) < 0.02)
            }
        }
    }

    @Test func dueCanaliHannoMemorieSeparate() {
        let c = BiquadCoefficients.lowPass(frequency: 500, sampleRate: 48_000)
        var filter = Biquad(c)
        var a = sine(frequency: 300, amplitude: 0.5, sampleRate: 48_000, frames: 2000)
        var silence = [Float](repeating: 0, count: 2000)
        a.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, count: 2000, channel: 0) }
        silence.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, count: 2000, channel: 1) }
        #expect(silence.allSatisfy { $0 == 0 })
        #expect(peak(a[1000...]) > 0.3)
        filter.reset()
        var again = [Float](repeating: 0, count: 100)
        again.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, count: 100, channel: 0) }
        #expect(again.allSatisfy { $0 == 0 })
    }

    @Test func passoIntrecciato() {
        // Con passo 2 il filtro tocca solo un canale di un buffer intrecciato.
        let c = BiquadCoefficients.peaking(frequency: 1000, gainDB: 6, q: 1, sampleRate: 48_000)
        let mono = sine(frequency: 1000, amplitude: 0.3, sampleRate: 48_000, frames: 4800)
        var interleaved = [Float](repeating: 0, count: 9600)
        for i in 0..<4800 { interleaved[2 * i] = mono[i]; interleaved[2 * i + 1] = 0.123 }
        var f1 = Biquad(c), f2 = Biquad(c)
        var plain = mono
        plain.withUnsafeMutableBufferPointer { f1.process($0.baseAddress!, count: 4800) }
        interleaved.withUnsafeMutableBufferPointer { f2.process($0.baseAddress!, count: 4800, stride: 2) }
        let even = (0..<4800).map { interleaved[2 * $0] }
        let odd = (0..<4800).map { interleaved[2 * $0 + 1] }
        #expect(even == plain)
        #expect(odd.allSatisfy { $0 == 0.123 })
    }
}
