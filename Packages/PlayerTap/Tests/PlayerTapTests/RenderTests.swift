import CoreAudio
import Foundation
import PlayerDSP
import Testing
@testable import PlayerTap

private let stereo48 = StreamFormat(sampleRate: 48_000, channels: 2, interleaved: true)

private func plan(_ tap: StreamFormat = stereo48, inputs: Int = 0, out: [Int] = [2], rate: Double = 48_000,
                  stereo: (UInt32, UInt32)? = nil) throws -> IOLayout {
    try IOLayout.plan(deviceInputBuffers: inputs, tapFormat: tap, outputBuffers: out,
                      outputFormat: StreamFormat(sampleRate: rate, channels: out.reduce(0, +), interleaved: true),
                      preferredStereo: stereo, maxFrames: 512)
}

@Suite struct Layout {
    @Test func tapComesAfterTheDeviceOwnInputs() throws {
        let layout = try plan(inputs: 1)
        #expect(layout.inputLeft == ChannelSlot(buffer: 1, channel: 0, stride: 2))
        #expect(layout.inputRight == ChannelSlot(buffer: 1, channel: 1, stride: 2))
    }

    @Test func nonInterleavedTapUsesTwoBuffers() throws {
        let layout = try plan(StreamFormat(sampleRate: 48_000, channels: 2, interleaved: false), inputs: 2)
        #expect(layout.inputLeft == ChannelSlot(buffer: 2, channel: 0, stride: 1))
        #expect(layout.inputRight == ChannelSlot(buffer: 3, channel: 0, stride: 1))
    }

    @Test func preferredStereoPairAcrossBuffers() throws {
        let layout = try plan(out: [2, 2], stereo: (3, 4))
        #expect(layout.outputLeft == ChannelSlot(buffer: 1, channel: 0, stride: 2))
        #expect(layout.outputRight == ChannelSlot(buffer: 1, channel: 1, stride: 2))
    }

    @Test func nonsensePairFallsBackToFirstTwo() throws {
        for pair: (UInt32, UInt32) in [(0, 1), (5, 6), (2, 2)] {
            let layout = try plan(out: [4], stereo: pair)
            #expect(layout.outputLeft == ChannelSlot(buffer: 0, channel: 0, stride: 4))
            #expect(layout.outputRight == ChannelSlot(buffer: 0, channel: 1, stride: 4))
        }
    }

    @Test func monoOutputAndRejectedFormats() throws {
        let mono = try plan(out: [1])
        #expect(mono.outputRight == nil)
        #expect(throws: IOLayout.PlanError.tapNotFloat) {
            try plan(StreamFormat(sampleRate: 48_000, channels: 2, interleaved: true, isFloat32: false))
        }
        #expect(throws: IOLayout.PlanError.outputWithoutChannels) { try plan(out: []) }
        #expect(try plan(rate: 44_100).needsConversion)
    }
}

@Suite struct Ramp {
    @Test func risesAndFallsInStraightLines() {
        var ramp = OutputRamp(frames: 100)
        ramp.target = 1
        var l = [Float](repeating: 1, count: 150), r = l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in ramp.apply(lp.baseAddress!, rp.baseAddress!, frames: 150) } }
        #expect(abs(l[0] - 0.01) < 1e-6)
        #expect(abs(l[49] - 0.5) < 1e-5)
        #expect(l[99] == 1 && l[149] == 1)
        let steps = zip(l.dropFirst(), l).map { $0 - $1 }
        #expect(steps.allSatisfy { $0 <= 0.0100001 })

        ramp.target = 0
        l = [Float](repeating: 1, count: 150); r = l
        l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in ramp.apply(lp.baseAddress!, rp.baseAddress!, frames: 150) } }
        #expect(abs(l[0] - 0.99) < 1e-5)
        #expect(l[99] == 0 && l[149] == 0)
        #expect(ramp.isSilent)
    }
}

/// Fa girare il renderer su blocchi stereo intrecciati e raccoglie l'uscita.
private func run(_ renderer: TapRenderer, input: [Float], right: [Float]? = nil, block: Int, outChannels: [Int] = [2],
                 inputBuffers: [Int] = [2]) -> (BufferList, [[Float]]) {
    var collected = [[Float]](repeating: [], count: 2)
    var last = BufferList(channels: outChannels, frames: block)
    var offset = 0
    while offset + block <= input.count {
        let inList = BufferList(channels: inputBuffers, frames: block)
        let tapBuffer = inputBuffers.count - 1
        inList.set(buffer: tapBuffer, channel: 0, Array(input[offset..<offset + block]))
        if inputBuffers[tapBuffer] > 1 { inList.set(buffer: tapBuffer, channel: 1, Array((right ?? input)[offset..<offset + block])) }
        let outList = BufferList(channels: outChannels, frames: block)
        outList.fill(9)   // spazzatura: il renderer deve scrivere tutto
        renderer.render(input: UnsafePointer(inList.list), output: outList.list)
        collected[0] += outList.get(buffer: 0, channel: 0)
        collected[1] += outList.get(buffer: 0, channel: min(1, outChannels[0] - 1))
        last = outList
        offset += block
    }
    return (last, collected)
}

@Suite struct Rendering {
    @Test func outputStaysSilentUntilTurnedOnButSignalIsSeen() throws {
        let renderer = TapRenderer(layout: try plan())
        let input = sine(frequency: 440, rate: 48_000, start: 0, count: 4800)
        let (_, out) = run(renderer, input: input, block: 480)
        #expect(out[0].allSatisfy { $0 == 0 } && out[1].allSatisfy { $0 == 0 })
        let stats = renderer.latestStats()
        #expect(stats.callbacks == 10)
        #expect(stats.signalCallbacks == 10)
        #expect(stats.outputGain == 0)
    }

    @Test func zerosAreNotSignal() throws {
        let renderer = TapRenderer(layout: try plan())
        _ = run(renderer, input: [Float](repeating: 0, count: 4800), block: 480)
        #expect(renderer.latestStats().signalCallbacks == 0)
        #expect(renderer.latestStats().callbacks == 10)
    }

    @Test func matchesPlayerDSPChainForTheSameSettings() throws {
        let layout = try plan()
        var settings = EQSettings(enabled: true, gains: [6, 4, 2, 0, -2, -3, 0, 2, 4, 5], preampDB: 0, autoPreamp: true)
        settings.autoPreamp = true
        let renderer = TapRenderer(layout: layout, rampSeconds: 0.005, initial: RenderControl(outputOn: true, limiterEnabled: true))
        renderer.setEQ(settings)
        let reference = ProcessingChain(sampleRate: 48_000, channels: 2, maxFrames: max(layout.maxFrames, 512), limiterMode: .blockBounded)
        reference.setEQ(settings)
        reference.isLimiterEnabled = true

        var noise = Noise(state: 7)
        let block = 512
        let count = block * 40
        let left = (0..<count).map { _ in noise.next() * 2 }    // abbastanza forte da far lavorare il limitatore
        let right = (0..<count).map { _ in noise.next() * 2 }
        let (_, out) = run(renderer, input: left, right: right, block: block)

        var refL = left, refR = right
        var offset = 0
        while offset < count {
            refL.withUnsafeMutableBufferPointer { l in
                refR.withUnsafeMutableBufferPointer { r in
                    reference.process(l.baseAddress! + offset, r.baseAddress! + offset, stride: 1, frames: block, position: Int64(offset))
                }
            }
            offset += block
        }
        // dopo la rampa (5 ms = 240 campioni, dentro il primo blocco) deve essere identico, bit per bit
        let start = block
        #expect(Array(out[0][start...]) == Array(refL[start...]))
        #expect(Array(out[1][start...]) == Array(refR[start...]))
        #expect(out[0][start...].allSatisfy { abs($0) <= Decibels.toLinear(Float(-1)) + 1e-6 })
    }

    @Test func writesOnlyThePreferredPairAndZeroesTheRest() throws {
        let layout = try plan(out: [4], stereo: (3, 4))
        let renderer = TapRenderer(layout: layout, initial: RenderControl(outputOn: true, limiterEnabled: false))
        let input = [Float](repeating: 0.25, count: 4800)
        let (last, _) = run(renderer, input: input, block: 480, outChannels: [4])
        #expect(last.get(buffer: 0, channel: 0).allSatisfy { $0 == 0 })
        #expect(last.get(buffer: 0, channel: 1).allSatisfy { $0 == 0 })
        #expect(last.get(buffer: 0, channel: 2).allSatisfy { abs($0 - 0.25) < 1e-6 })
        #expect(last.get(buffer: 0, channel: 3).allSatisfy { abs($0 - 0.25) < 1e-6 })
    }

    @Test func readsTheTapAfterTheDeviceInputsAndDuplicatesMono() throws {
        // il dispositivo ha un'entrata sua (buffer 0, rumore), il tap è mono nel buffer 1
        let layout = try plan(StreamFormat(sampleRate: 48_000, channels: 1, interleaved: true), inputs: 1)
        let renderer = TapRenderer(layout: layout, initial: RenderControl(outputOn: true, limiterEnabled: false))
        let block = 480
        var lastOut: BufferList?
        for _ in 0..<10 {
            let inList = BufferList(channels: [2, 1], frames: block)
            inList.set(buffer: 0, channel: 0, [Float](repeating: 0.9, count: block))
            inList.set(buffer: 1, channel: 0, [Float](repeating: 0.1, count: block))
            let outList = BufferList(channels: [2], frames: block)
            renderer.render(input: UnsafePointer(inList.list), output: outList.list)
            lastOut = outList
        }
        #expect(lastOut!.get(buffer: 0, channel: 0).allSatisfy { abs($0 - 0.1) < 1e-6 })
        #expect(lastOut!.get(buffer: 0, channel: 1).allSatisfy { abs($0 - 0.1) < 1e-6 })
    }

    @Test func missingTapBufferIsSilenceAndCounted() throws {
        let layout = try plan(inputs: 1)   // aspetta il tap nel buffer 1, ma ne arriva uno solo
        let renderer = TapRenderer(layout: layout, initial: RenderControl(outputOn: true))
        let (_, out) = run(renderer, input: [Float](repeating: 0.5, count: 960), block: 480, inputBuffers: [2])
        #expect(out[0].allSatisfy { $0 == 0 })
        #expect(renderer.latestStats().missingInput == 2)
        #expect(renderer.latestStats().signalCallbacks == 0)
    }

    @Test func parametersArriveThroughTheHandoff() throws {
        let renderer = TapRenderer(layout: try plan(), initial: RenderControl(outputOn: true, limiterEnabled: true))
        let quiet = [Float](repeating: 0.1, count: 4800)
        _ = run(renderer, input: quiet, block: 480)
        // +6 dB prima dell'equalizzatore: dopo i 50 ms di scivolata l'uscita è il doppio
        renderer.send(RenderControl(outputOn: true, limiterEnabled: true, preampDB: 6.0206))
        let (_, out) = run(renderer, input: quiet, block: 480)
        #expect(abs(out[0].last! - 0.2) < 1e-3)
        // forte: col limitatore acceso non supera il tetto, spento sì
        let loud = [Float](repeating: 0.8, count: 48_00)
        let (_, limited) = run(renderer, input: loud, block: 480)
        #expect(limited[0].last! <= Decibels.toLinear(Float(-1)) + 1e-6)
        renderer.send(RenderControl(outputOn: true, limiterEnabled: false, preampDB: 6.0206))
        // il guadagno già ridotto risale col rilascio del limitatore (costante 100 ms, chiude a 0,9999): un secondo e mezzo
        let (_, free) = run(renderer, input: [Float](repeating: 0.8, count: 72_000), block: 480)
        #expect(free[0].last! > 1.5)
        // spenta: scende a zero con la rampa
        renderer.send(RenderControl(outputOn: false, limiterEnabled: false, preampDB: 0))
        let (_, off) = run(renderer, input: loud, block: 480)
        #expect(off[0].last! == 0)
        #expect(renderer.latestStats().outputGain == 0)
    }

    @Test func convertsBetweenRatesKeepingPitchAndLevel() throws {
        // tap a 44,1 kHz, uscita a 48 kHz: 10 ms per chiamata da tutte e due le parti
        let layout = try plan(StreamFormat(sampleRate: 44_100, channels: 2, interleaved: true), rate: 48_000)
        let renderer = TapRenderer(layout: layout, initial: RenderControl(outputOn: true, limiterEnabled: false))
        #expect(renderer.latencySeconds > 0)
        var output: [Float] = []
        for call in 0..<300 {
            let inList = BufferList(channels: [2], frames: 441)
            let s = sine(frequency: 1000, rate: 44_100, start: call * 441, count: 441, amplitude: 0.5)
            inList.set(buffer: 0, channel: 0, s)
            inList.set(buffer: 0, channel: 1, s)
            let outList = BufferList(channels: [2], frames: 480)
            renderer.render(input: UnsafePointer(inList.list), output: outList.list)
            output += outList.get(buffer: 0, channel: 0)
        }
        let tail = Array(output.suffix(48_000))     // l'ultimo secondo, a regime
        var crossings = 0
        for i in 1..<tail.count where tail[i - 1] < 0 && tail[i] >= 0 { crossings += 1 }
        #expect(abs(crossings - 1000) <= 2)
        let peak = tail.map(abs).max() ?? 0
        #expect(abs(peak - 0.5) < 0.02)
        #expect(renderer.converter?.underruns ?? 99 <= 1)
    }
}

@Suite struct Converter {
    @Test func unityIsADelayAndNothingElse() {
        let c = RateConverter(inputRate: 48_000, outputRate: 48_000, maxFrames: 1024, cushion: 128)
        var noise = Noise(state: 3)
        let input = (0..<48_000).map { _ in noise.next() }
        var out: [Float] = []
        var l = [Float](repeating: 0, count: 480), r = l
        for block in 0..<100 {
            let piece = Array(input[block * 480..<(block + 1) * 480])
            piece.withUnsafeBufferPointer { p in c.push(p.baseAddress!, p.baseAddress!, frames: 480) }
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in c.pull(lp.baseAddress!, rp.baseAddress!, frames: 480) } }
            out += l
        }
        // il primo blocco è silenzio (la scorta non c'è ancora), poi l'uscita è l'entrata ritardata di 128 campioni
        #expect(out[0..<480].allSatisfy { $0 == 0 })
        #expect(Array(out[480..<40_000]) == Array(input[(480 - 128)..<(40_000 - 128)]))
        #expect(abs(c.latencySeconds - 128.0 / 48_000) < 1e-12)
        #expect(c.underruns == 0)
    }

    @Test func steadyFlowWithUnevenBlocksHasNoHoles() {
        let c = RateConverter(inputRate: 44_100, outputRate: 48_000, maxFrames: 4096)
        var l = [Float](repeating: 0, count: 2048), r = l
        let ones = [Float](repeating: 0.5, count: 2048)
        var produced: [Float] = []
        // blocchi d'uscita di lunghezza variabile, entrata nella giusta proporzione in media
        var inDebt = 0.0
        for call in 0..<2000 {
            let outFrames = [256, 512, 384, 448][call % 4]
            inDebt += Double(outFrames) * 44_100 / 48_000
            let inFrames = Int(inDebt)
            inDebt -= Double(inFrames)
            ones.withUnsafeBufferPointer { p in c.push(p.baseAddress!, p.baseAddress!, frames: inFrames) }
            l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in c.pull(lp.baseAddress!, rp.baseAddress!, frames: outFrames) } }
            produced += l.prefix(outFrames)
        }
        #expect(c.underruns <= 1)          // al massimo il buco della partenza
        #expect(c.overruns == 0)
        let settled = produced.suffix(100_000)
        // un livello costante esce costante (ogni riga del filtro somma a uno)
        #expect(settled.allSatisfy { abs($0 - 0.5) < 1e-3 })
    }
}
