import Testing
import Foundation
@testable import PlayerDSP

@Suite struct LoudnessTests {
    /// Misura un seno uguale sui due canali, consegnato a pezzi di misura strana.
    private func measure(frequency: Double, dBFS: Double, rate: Double, seconds: Double, channels: Int = 2,
                         dualMono: Bool = true, chunk: Int = 1000) -> LoudnessMeter {
        let meter = LoudnessMeter(sampleRate: rate, channels: channels, dualMono: dualMono)
        let frames = Int(rate * seconds)
        var x = sine(frequency: frequency, amplitude: pow(10, dBFS / 20), sampleRate: rate, frames: frames)
        runMono(&x, block: chunk) { p, n, _ in
            meter.process(UnsafePointer(p), channels == 2 ? UnsafePointer(p) : nil, frames: n)
        }
        return meter
    }

    @Test func iFiltriA48kSonoQuelliDellaNorma() {
        // I coefficienti che ITU-R BS.1770 dà per 48 kHz: dai prototipi analogici devono uscire gli stessi.
        let s = KWeighting.shelf(sampleRate: 48_000)
        #expect(abs(s.b0 - 1.53512485958697) < 1e-9)
        #expect(abs(s.b1 + 2.69169618940638) < 1e-9)
        #expect(abs(s.b2 - 1.19839281085285) < 1e-9)
        #expect(abs(s.a1 + 1.69065929318241) < 1e-9)
        #expect(abs(s.a2 - 0.73248077421585) < 1e-9)
        let h = KWeighting.highPass(sampleRate: 48_000)
        #expect(h.b0 == 1 && h.b1 == -2 && h.b2 == 1)
        #expect(abs(h.a1 + 1.99004745483398) < 1e-9)
        #expect(abs(h.a2 - 0.99007225036621) < 1e-9)
    }

    @Test func laPesaturaÈLaStessaAOgniFrequenzaDiCampionamento() {
        // A 997 Hz la pesatura vale +0,691 dB: è il numero che la formula poi toglie.
        // Fra 22 e 192 kHz resta entro tre centesimi di dB (la piega dello scaffale vicino a Nyquist).
        #expect(abs(KWeighting.responseDB(at: 997, sampleRate: 48_000) - 0.691) < 0.001)
        for rate in [22_050.0, 32_000, 44_100, 48_000, 88_200, 96_000, 192_000] {
            #expect(abs(KWeighting.responseDB(at: 997, sampleRate: rate) - 0.691) < 0.03, "a \(rate)")
            #expect(abs(KWeighting.responseDB(at: 100, sampleRate: rate) - KWeighting.responseDB(at: 100, sampleRate: 48_000)) < 0.02)
            #expect(abs(KWeighting.responseDB(at: 5000, sampleRate: rate) - KWeighting.responseDB(at: 5000, sampleRate: 48_000)) < 0.05)
        }
        #expect(KWeighting.responseDB(at: 20, sampleRate: 48_000) < -10)
        #expect(abs(KWeighting.responseDB(at: 10_000, sampleRate: 48_000) - 4) < 0.2)
    }

    @Test func senoAMeno23LeggeMeno23() {
        for rate in [44_100.0, 48_000, 96_000] {
            for f in [997.0, 1000] {
                let m = measure(frequency: f, dBFS: -23, rate: rate, seconds: 5)
                #expect(abs(m.integrated + 23) < 0.1, "\(f) Hz a \(rate): \(m.integrated)")
                #expect(abs(m.momentary + 23) < 0.1)
                #expect(abs(m.shortTerm + 23) < 0.1)
            }
        }
    }

    @Test func senoAMeno20LeggeMeno20() {
        for rate in [44_100.0, 48_000] {
            let m = measure(frequency: 1000, dBFS: -20, rate: rate, seconds: 4)
            #expect(abs(m.integrated + 20) < 0.1, "a \(rate): \(m.integrated)")
        }
        // Altri livelli, stessa regola: tanto in dBFS, tanto in LUFS.
        #expect(abs(measure(frequency: 997, dBFS: -33, rate: 48_000, seconds: 3).integrated + 33) < 0.1)
        #expect(abs(measure(frequency: 997, dBFS: -1, rate: 44_100, seconds: 3).integrated + 1) < 0.1)
    }

    @Test func ilSilenzioRestaSottoLaSoglia() {
        let meter = LoudnessMeter(sampleRate: 48_000, channels: 2)
        var x = [Float](repeating: 0, count: 96_000)
        runMono(&x) { p, n, _ in meter.process(UnsafePointer(p), UnsafePointer(p), frames: n) }
        #expect(meter.integrated < LoudnessMeter.absoluteGate)
        #expect(meter.integrated == -.infinity)
        // Anche un fruscio a -80 dBFS: sotto -70 LUFS non conta.
        let quiet = measure(frequency: 1000, dBFS: -80, rate: 48_000, seconds: 3)
        #expect(quiet.integrated == -.infinity)
        #expect(quiet.momentary < -70)
    }

    @Test func lePartiPianoNonAbbassanoLaMisura() {
        // Dieci secondi a -23 e dieci a -40: la soglia relativa (10 LU sotto la media) scarta la parte piano.
        let rate = 48_000.0
        let meter = LoudnessMeter(sampleRate: rate, channels: 2)
        var loud = sine(frequency: 1000, amplitude: pow(10, -23.0 / 20), sampleRate: rate, frames: 480_000)
        var soft = sine(frequency: 1000, amplitude: pow(10, -40.0 / 20), sampleRate: rate, frames: 480_000)
        runMono(&loud, block: 4096) { p, n, _ in meter.process(UnsafePointer(p), UnsafePointer(p), frames: n) }
        runMono(&soft, block: 4096) { p, n, _ in meter.process(UnsafePointer(p), UnsafePointer(p), frames: n) }
        #expect(abs(meter.integrated + 23) < 0.1, "\(meter.integrated)")
        #expect(abs(meter.momentary + 40) < 0.1)
    }

    @Test func dueLivelliViciniFannoLaMediaDelleEnergie() {
        // -20 e -26 per lo stesso tempo, tutti e due dentro la soglia: media delle energie, cioè -22,03.
        let rate = 48_000.0
        let meter = LoudnessMeter(sampleRate: rate, channels: 2)
        var a = sine(frequency: 1000, amplitude: pow(10, -20.0 / 20), sampleRate: rate, frames: 480_000)
        var b = sine(frequency: 1000, amplitude: pow(10, -26.0 / 20), sampleRate: rate, frames: 480_000)
        runMono(&a, block: 4096) { p, n, _ in meter.process(UnsafePointer(p), UnsafePointer(p), frames: n) }
        runMono(&b, block: 4096) { p, n, _ in meter.process(UnsafePointer(p), UnsafePointer(p), frames: n) }
        let expected = 10 * log10((pow(10, -2.0) + pow(10, -2.6)) / 2)
        #expect(abs(meter.integrated - expected) < 0.1, "\(meter.integrated) contro \(expected)")
    }

    @Test func laMisuraNonDipendeDaComeArrivanoIPezzi() {
        let a = measure(frequency: 997, dBFS: -18, rate: 44_100, seconds: 3, chunk: 1)
        let b = measure(frequency: 997, dBFS: -18, rate: 44_100, seconds: 3, chunk: 7919)
        let c = measure(frequency: 997, dBFS: -18, rate: 44_100, seconds: 3, chunk: 132_300)
        #expect(a.integrated == b.integrated)
        #expect(b.integrated == c.integrated)
        #expect(a.framesProcessed == 132_300)
    }

    @Test func ilMonoContaComeDueCasseUguali() {
        let dual = measure(frequency: 997, dBFS: -23, rate: 48_000, seconds: 3, channels: 1, dualMono: true)
        #expect(abs(dual.integrated + 23) < 0.1)
        let single = measure(frequency: 997, dBFS: -23, rate: 48_000, seconds: 3, channels: 1, dualMono: false)
        #expect(abs(single.integrated + 26.01) < 0.1)
    }

    @Test func bufferIntrecciato() {
        let rate = 48_000.0
        let meter = LoudnessMeter(sampleRate: rate, channels: 2)
        let mono = sine(frequency: 1000, amplitude: pow(10, -20.0 / 20), sampleRate: rate, frames: 144_000)
        var inter = [Float](repeating: 0, count: 288_000)
        for i in 0..<144_000 { inter[2 * i] = mono[i]; inter[2 * i + 1] = mono[i] }
        inter.withUnsafeBufferPointer { meter.process(interleaved: $0.baseAddress!, frames: 144_000) }
        #expect(abs(meter.integrated + 20) < 0.1)
    }

    @Test func resetRicominciaDaCapo() {
        let m = measure(frequency: 1000, dBFS: -10, rate: 48_000, seconds: 2)
        #expect(m.integrated > -11)
        m.reset()
        #expect(m.integrated == -.infinity)
        #expect(m.framesProcessed == 0)
        #expect(m.samplePeakDB <= Double(Decibels.floor))
    }

    @Test func ilPiccoVeroVedeFraICampioni() {
        // Un seno a un quarto della frequenza di campionamento, sfasato di 45 gradi: i campioni toccano solo
        // 0,707 del picco, ma l'onda vera arriva a 1. Il picco vero deve accorgersene.
        for rate in [44_100.0, 48_000] {
            var x = sine(frequency: rate / 4, amplitude: 1, sampleRate: rate, frames: 8000, phase: Double.pi / 4)
            var meter = TruePeakMeter()
            x.withUnsafeMutableBufferPointer { meter.process(UnsafePointer($0.baseAddress!), count: 8000) }
            #expect(abs(decibels(Double(meter.samplePeak)) + 3.01) < 0.01)
            #expect(abs(decibels(Double(meter.truePeak))) < 0.2, "picco vero \(decibels(Double(meter.truePeak))) dB")
        }
        // Alle frequenze basse i due picchi coincidono, e il picco vero non è mai sotto quello dei campioni.
        var low = sine(frequency: 100, amplitude: 0.5, sampleRate: 48_000, frames: 9600)
        var meter = TruePeakMeter()
        low.withUnsafeMutableBufferPointer { meter.process(UnsafePointer($0.baseAddress!), count: 9600) }
        #expect(abs(decibels(Double(meter.truePeak)) + 6.02) < 0.05)
        #expect(meter.truePeak >= meter.samplePeak)
    }

    @Test func iPicchiDelMisuratore() {
        let m = measure(frequency: 1000, dBFS: -6, rate: 48_000, seconds: 1)
        #expect(abs(m.samplePeakDB + 6) < 0.05)
        #expect(abs(m.truePeakDB + 6) < 0.1)
    }
}

@Suite struct NormalizationTests {
    @Test func iTraguardi() {
        #expect(NormalizationTarget.quiet.lufs == -19)
        #expect(NormalizationTarget.normal.lufs == -14)
        #expect(NormalizationTarget.loud.lufs == -11)
        #expect(NormalizationTarget.off.lufs == nil)
        #expect(NormalizationTarget.loud.allowsLimiter)
        #expect(!NormalizationTarget.normal.allowsLimiter)
    }

    @Test func guadagnoUgualeTraguardoMenoMisura() {
        #expect(NormalizationGain.gainDB(measuredLUFS: -8, truePeakDB: 0.5, target: .normal) == -6)
        #expect(NormalizationGain.gainDB(measuredLUFS: -8, truePeakDB: nil, target: .quiet) == -11)
        #expect(NormalizationGain.gainDB(measuredLUFS: -8, truePeakDB: nil, target: .off) == 0)
        #expect(NormalizationGain.gainDB(measuredLUFS: -.infinity, truePeakDB: nil, target: .normal) == 0)
    }

    @Test func gliAumentiSiFermanoSottoIlPicco() {
        // Brano piano con picco a -4 dBTP: per arrivare a -14 servirebbero +6, ma oltre +3 il picco passerebbe -1.
        #expect(NormalizationGain.gainDB(measuredLUFS: -20, truePeakDB: -4, target: .normal) == 3)
        // Con molto margine l'aumento è pieno.
        #expect(NormalizationGain.gainDB(measuredLUFS: -20, truePeakDB: -12, target: .normal) == 6)
        // Picco già sopra -1: nessun aumento, ma nemmeno un taglio non chiesto.
        #expect(NormalizationGain.gainDB(measuredLUFS: -20, truePeakDB: -0.2, target: .normal) == 0)
        // Picco sconosciuto: si suppone a zero, quindi nessun aumento.
        #expect(NormalizationGain.gainDB(measuredLUFS: -20, truePeakDB: nil, target: .normal) == 0)
        // Il livello forte lascia fare al limitatore.
        #expect(NormalizationGain.gainDB(measuredLUFS: -20, truePeakDB: -0.2, target: .loud) == 9)
        // I tagli non hanno limiti di picco.
        #expect(NormalizationGain.gainDB(measuredLUFS: -6, truePeakDB: 1, target: .loud) == -5)
    }

    @Test func leMisureAssurdeNonSiInseguono() {
        #expect(NormalizationGain.gainDB(measuredLUFS: -70, truePeakDB: -60, target: .loud) == 20)
        #expect(NormalizationGain.gainDB(measuredLUFS: 40, truePeakDB: nil, target: .quiet) == -30)
    }

    @Test func replayGain() {
        // Un guadagno di -7 rispetto a -18 LUFS vuol dire un brano a -11.
        #expect(NormalizationGain.lufs(fromReplayGainDB: -7) == -11)
        #expect(NormalizationGain.replayGainDB(fromLUFS: -11) == -7)
        #expect(NormalizationGain.lufs(fromReplayGainDB: NormalizationGain.replayGainDB(fromLUFS: -23.4)) == -23.4)
        #expect(abs(NormalizationGain.peakDB(fromLinear: 0.5) + 6.02) < 0.01)
    }

    @Test func unAlbumHaUnGuadagnoSolo() throws {
        // Un brano forte e uno piano dello stesso album: stesso guadagno per tutti e due, così il piano resta piano.
        let album = try #require(NormalizationGain.albumLUFS(tracks: [(-8, 200), (-20, 200)]))
        #expect(abs(album - 10 * log10((pow(10, -0.8) + pow(10, -2.0)) / 2)) < 1e-9)
        let gain = NormalizationGain.gainDB(measuredLUFS: album, truePeakDB: 0, target: .normal)
        #expect(gain < 0)
        #expect(NormalizationGain.gainDB(measuredLUFS: -8, truePeakDB: 0, target: .normal) != gain)
        // Le durate pesano: un brano lungo conta di più.
        let longLoud = try #require(NormalizationGain.albumLUFS(tracks: [(-8, 900), (-20, 100)]))
        #expect(longLoud > album)
        #expect(NormalizationGain.albumLUFS(tracks: []) == nil)
        #expect(NormalizationGain.albumLUFS(tracks: [(-.infinity, 100)]) == nil)
    }
}
