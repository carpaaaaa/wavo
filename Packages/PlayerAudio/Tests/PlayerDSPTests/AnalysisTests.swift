import Testing
import Foundation
@testable import PlayerDSP

@Suite struct SpectrumTests {
    @Test func laTrasformataTrovaLaRigaDelSeno() {
        let fft = FFT(size: 1024)
        for bin in [1, 17, 100, 300, 511] {
            // Un seno con un numero intero di cicli nella finestra cade tutto in una riga.
            var re = (0..<1024).map { Float(sin(2 * Double.pi * Double(bin) * Double($0) / 1024)) }
            var im = [Float](repeating: 0, count: 1024)
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in fft.forward(real: r.baseAddress!, imag: i.baseAddress!) } }
            let magnitude = (0..<512).map { (re[$0] * re[$0] + im[$0] * im[$0]).squareRoot() }
            let strongest = magnitude.indices.max { magnitude[$0] < magnitude[$1] }
            #expect(strongest == bin)
            #expect(abs(magnitude[bin] - 512) < 0.05)
            let others = magnitude.enumerated().filter { $0.offset != bin }.map(\.element).max() ?? 0
            #expect(others < 0.01)
        }
    }

    @Test func unImpulsoHaTutteLeRigheUguali() {
        let fft = FFT(size: 256)
        var re = [Float](repeating: 0, count: 256)
        var im = [Float](repeating: 0, count: 256)
        re[0] = 1
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in fft.forward(real: r.baseAddress!, imag: i.baseAddress!) } }
        #expect(re.allSatisfy { abs($0 - 1) < 1e-5 })
        #expect(im.allSatisfy { abs($0) < 1e-5 })
    }

    @Test func lEnergiaSiConserva() {
        // Teorema di Parseval: la somma dei quadrati nel tempo è quella in frequenza divisa per la misura.
        let fft = FFT(size: 512)
        var noise = Noise(seed: 42)
        var re = noise.samples(512)
        var im = [Float](repeating: 0, count: 512)
        let energy = re.reduce(0.0) { $0 + Double($1) * Double($1) }
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in fft.forward(real: r.baseAddress!, imag: i.baseAddress!) } }
        let spectral = zip(re, im).reduce(0.0) { $0 + Double($1.0) * Double($1.0) + Double($1.1) * Double($1.1) } / 512
        #expect(abs(energy - spectral) / energy < 1e-4)
    }

    @Test func loSpettroAccendeLaBandaDelSeno() {
        for rate in [44_100.0, 48_000, 96_000] {
            let analyzer = SpectrumAnalyzer(sampleRate: rate)
            #expect(analyzer.bandCount == 32 && analyzer.fftSize == 1024)
            #expect(analyzer.bandFrequencies.count == 32)
            #expect(zip(analyzer.bandFrequencies.dropFirst(), analyzer.bandFrequencies).allSatisfy { $0 > $1 })
            for f in [1000.0, 4000, 250] {
                let bands = analyzer.analyze(sine(frequency: f, amplitude: 0.5, sampleRate: rate, frames: 1024))
                let strongest = bands.indices.max { bands[$0] < bands[$1] }!
                let nearest = analyzer.bandFrequencies.indices.min { abs(log(analyzer.bandFrequencies[$0] / f)) < abs(log(analyzer.bandFrequencies[$1] / f)) }!
                #expect(abs(strongest - nearest) <= 1, "\(f) Hz a \(rate): banda \(strongest), attesa \(nearest)")
                // Un seno a metà scala legge circa -6 dB.
                #expect(abs(bands[strongest] + 6.02) < 2.5)
                // Lontano dal seno non c'è niente.
                let far = bands.enumerated().filter { abs($0.offset - nearest) > 10 }.map(\.element).max() ?? -200
                if f >= 1000 { #expect(far < -45) }
            }
            let silent = analyzer.analyze([Float](repeating: 0, count: 1024))
            #expect(silent.allSatisfy { $0 == Decibels.floor })
        }
    }
}

@Suite struct LevelTests {
    @Test func piccoELivelloMedioDiUnSeno() {
        var meter = LevelMeter(sampleRate: 48_000)
        var x = sine(frequency: 440, amplitude: 0.5, sampleRate: 48_000, frames: 96_000)
        runMono(&x, block: 1600) { p, n, _ in meter.process(UnsafePointer(p), count: n) }
        let level = meter.level
        #expect(abs(level.peakDB + 6.02) < 0.2)
        #expect(abs(level.rmsDB + 9.03) < 0.2)
    }

    @Test func leLancetteScendonoPiano() {
        var meter = LevelMeter(sampleRate: 48_000, peakFallDBPerSecond: 20, rmsSeconds: 0.3)
        var x = sine(frequency: 440, amplitude: 1, sampleRate: 48_000, frames: 48_000)
        runMono(&x) { p, n, _ in meter.process(UnsafePointer(p), count: n) }
        #expect(meter.level.peakDB > -0.5)
        // Mezzo secondo di silenzio: il picco scende di 10 dB, non di colpo.
        var silence = [Float](repeating: 0, count: 24_000)
        runMono(&silence) { p, n, _ in meter.process(UnsafePointer(p), count: n) }
        #expect(abs(meter.level.peakDB + 10) < 0.3)
        #expect(meter.level.rmsDB < -9 && meter.level.rmsDB > -20)
        // Senza audio (pausa) scendono lo stesso.
        meter.decay(frames: 24_000)
        #expect(abs(meter.level.peakDB + 20) < 0.3)
        meter.decay(frames: 48_000 * 20)
        #expect(meter.level == .silent)
        // Il picco sale subito.
        var click: [Float] = [0.9]
        click.withUnsafeMutableBufferPointer { meter.process(UnsafePointer($0.baseAddress!), count: 1) }
        #expect(abs(meter.level.peakDB + 0.915) < 0.01)
    }

    @Test func conPassoDue() {
        var meter = LevelMeter(sampleRate: 48_000)
        var inter = [Float](repeating: 0, count: 2000)
        for i in 0..<1000 { inter[2 * i] = 0.25; inter[2 * i + 1] = 1 }
        inter.withUnsafeBufferPointer { meter.process($0.baseAddress!, count: 1000, stride: 2) }
        #expect(abs(meter.peak - 0.25) < 1e-6)
    }
}

@Suite struct SilenceTests {
    @Test func trovaIlSilenzioInTestaEInCoda() {
        var detector = SilenceDetector()
        let quiet = [Float](repeating: 0.0005, count: 3000)            // -66 dBFS: sotto soglia
        let loud = sine(frequency: 440, amplitude: 0.3, sampleRate: 48_000, frames: 5000)
        var x = quiet + loud + [Float](repeating: 0, count: 2000) + quiet
        runMono(&x, block: 700) { p, n, _ in detector.process(UnsafePointer(p), nil, frames: n) }
        #expect(detector.totalFrames == 13_000)
        // Il seno parte da zero: i primi campioni sono ancora sotto soglia.
        #expect(detector.leadingFrames >= 3000 && detector.leadingFrames < 3010)
        #expect(detector.trailingFrames >= 5000 && detector.trailingFrames < 5010)
        #expect(!detector.isAllSilent)
    }

    @Test func tuttoSilenzio() {
        var detector = SilenceDetector(thresholdDB: -60)
        let x = [Float](repeating: 0.0009, count: 4000)
        x.withUnsafeBufferPointer { detector.process($0.baseAddress!, nil, frames: 4000) }
        #expect(detector.isAllSilent)
        #expect(detector.leadingFrames == 4000)
        #expect(detector.trailingFrames == 0)
        detector.reset()
        #expect(detector.totalFrames == 0)
    }

    @Test func laSogliaÈAMeno60() {
        // Appena sopra -60 dBFS è suono, appena sotto è silenzio.
        let above = [Float](repeating: 0.00101, count: 10), below = [Float](repeating: 0.00099, count: 10)
        #expect(above.withUnsafeBufferPointer { SilenceDetector.leadingSilence($0.baseAddress!, nil, frames: 10) } == 0)
        #expect(below.withUnsafeBufferPointer { SilenceDetector.leadingSilence($0.baseAddress!, nil, frames: 10) } == 10)
        let mixed: [Float] = [0, 0, 0.5, 0, 0.5, 0, 0, 0]
        #expect(mixed.withUnsafeBufferPointer { SilenceDetector.leadingSilence($0.baseAddress!, nil, frames: 8) } == 2)
        #expect(mixed.withUnsafeBufferPointer { SilenceDetector.trailingSilence($0.baseAddress!, nil, frames: 8) } == 3)
        // Basta un canale sopra soglia.
        let left = [Float](repeating: 0, count: 6), right: [Float] = [0, 0, 0, 0.2, 0, 0]
        let lead = left.withUnsafeBufferPointer { l in right.withUnsafeBufferPointer { r in
            SilenceDetector.leadingSilence(l.baseAddress!, r.baseAddress!, frames: 6) } }
        #expect(lead == 3)
    }
}

@Suite struct AtomicsTests {
    @Test func siPrendeSoloIlValorePiùNuovo() {
        for fallback in [false, true] {
            let box = LatestValue<Int>(0, forceFallback: fallback)
            #expect(box.usesFallback == fallback || box.usesFallback)
            var value = -1
            #expect(!box.take(into: &value))
            #expect(value == -1)
            box.publish(1)
            box.publish(2)
            box.publish(3)
            #expect(box.take(into: &value))
            #expect(value == 3)
            #expect(!box.take(into: &value))
            #expect(box.tryPublish(4))
            #expect(box.take(into: &value) && value == 4)
        }
    }

    @Test func unoScriveUnoLeggeSenzaPerdersi() async {
        // Lo scrittore pubblica numeri crescenti; il lettore non deve mai vederne uno più vecchio dell'ultimo
        // visto, né un valore spezzato a metà, e alla fine deve arrivare l'ultimo.
        struct Pair: BitwiseCopyable { var a: Int; var b: Int }
        for fallback in [false, true] {
            let box = LatestValue(Pair(a: 0, b: 0), forceFallback: fallback)
            let done = Box(false)
            let reader = Task.detached { () -> (Bool, Int) in
                var ok = true
                var last = 0
                var value = Pair(a: 0, b: 0)
                while true {
                    let finished = done.value
                    if box.take(into: &value) {
                        if value.a != -value.b || value.a < last { ok = false }
                        last = value.a
                    }
                    if finished { break }
                }
                return (ok, last)
            }
            let writer = Task.detached {
                for i in 1...200_000 { box.publish(Pair(a: i, b: -i)) }
                done.value = true
            }
            await writer.value
            let (ok, last) = await reader.value
            #expect(ok)
            #expect(last == 200_000)
        }
    }

    @Test func ilByteAtomico() {
        for fallback in [false, true] {
            let cell = AtomicByte.make(5, forceFallback: fallback)
            #expect(cell.tryLoad() == 5)
            #expect(cell.exchange(9) == 5)
            #expect(cell.tryExchange(2) == 9)
            #expect(cell.tryLoad() == 2)
            #expect(cell.usesFallback == fallback)
        }
    }
}

@Suite struct TapeRingTests {
    @Test func siRileggeQuelloCheÈStatoScritto() {
        let ring = TapeRing(minimumFrames: 4000, channels: 2)
        #expect(ring.capacity == 4096)
        let ramp = (0..<3000).map { Float($0) }
        let negative = ramp.map { -$0 }
        ramp.withUnsafeBufferPointer { l in negative.withUnsafeBufferPointer { r in
            ring.write(l.baseAddress!, r.baseAddress!, frames: 3000, endPosition: 13_000)
        } }
        var l = [Float](repeating: 0, count: 100), r = [Float](repeating: 0, count: 100)
        // La posizione 12.500 del brano è il campione 2500 del nastro.
        let ok = l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
            ring.read(endingAt: 12_500, frames: 100, left: lp.baseAddress!, right: rp.baseAddress!)
        } }
        #expect(ok)
        #expect(l == (2400..<2500).map { Float($0) })
        #expect(r == (2400..<2500).map { -Float($0) })
        // Un tratto che non è ancora stato scritto, o mai scritto, non si legge.
        #expect(!l.withUnsafeMutableBufferPointer { ring.read(endingAt: 13_001, frames: 100, left: $0.baseAddress!, right: nil) })
        #expect(!l.withUnsafeMutableBufferPointer { ring.read(endingAt: 10_050, frames: 100, left: $0.baseAddress!, right: nil) })
        #expect(ring.latestHead().written == 3000)
    }

    @Test func ilNastroGiraEIlVecchioSparisce() {
        let ring = TapeRing(minimumFrames: 1024, channels: 1)
        var position: Int64 = 0
        for chunk in 0..<10 {
            let data = (0..<700).map { Float(chunk * 700 + $0) }
            position += 700
            data.withUnsafeBufferPointer { ring.write($0.baseAddress!, nil, frames: 700, endPosition: position) }
        }
        var out = [Float](repeating: 0, count: 512)
        let end = out.withUnsafeMutableBufferPointer { ring.readLatest(frames: 512, left: $0.baseAddress!, right: nil) }
        #expect(end == 7000)
        #expect(out == (6488..<7000).map { Float($0) })
        // Troppo indietro: è già stato sovrascritto.
        #expect(!out.withUnsafeMutableBufferPointer { ring.read(endingAt: 5000, frames: 512, left: $0.baseAddress!, right: nil) })
        #expect(out.withUnsafeMutableBufferPointer { ring.read(endingAt: 6900, frames: 512, left: $0.baseAddress!, right: nil) })
        #expect(out.last == 6899)
    }

    @Test func scrittoreELettoreInsieme() async {
        // Mentre uno scrive una rampa, l'altro prende fotografie: quelle accettate devono essere pezzi di rampa interi.
        for fallback in [false, true] {
            let ring = TapeRing(minimumFrames: 8192, channels: 1, forceFallbackAtomics: fallback)
            let done = Box(false)
            let reader = Task.detached { () -> (Int, Int) in
                var good = 0, bad = 0
                var out = [Float](repeating: 0, count: 256)
                while !done.value {
                    let end = out.withUnsafeMutableBufferPointer { ring.readLatest(frames: 256, left: $0.baseAddress!, right: nil) }
                    guard let end else { continue }
                    var whole = out[255] == Float(end - 1)
                    for i in 1..<256 where out[i] != out[i - 1] + 1 { whole = false }
                    if whole { good += 1 } else { bad += 1 }
                }
                return (good, bad)
            }
            let writer = Task.detached {
                var next: Int64 = 0
                var chunk = [Float](repeating: 0, count: 480)
                // Fino a 2^24 un numero intero sta esatto in un Float.
                while next < 8_000_000 {
                    for i in 0..<480 { chunk[i] = Float(next + Int64(i)) }
                    next += 480
                    chunk.withUnsafeBufferPointer { ring.write($0.baseAddress!, nil, frames: 480, endPosition: next) }
                }
                done.value = true
            }
            await writer.value
            let (good, bad) = await reader.value
            #expect(bad == 0)
            #expect(good > 0)
        }
    }
}
