import Foundation
import PlayerDSP

/// Rende l'audio senza suonarlo, con la stessa catena e gli stessi piani di passaggio del motore.
/// Serve alle prove (qui i conti si possono controllare al campione) e a chi vuole un'anteprima di un passaggio.
public enum OfflineRenderer {
    public enum RenderError: Error, Sendable { case sampleRateMismatch }

    /// La misura di blocco con cui lavora: la stessa che il sistema dà al tap a 44,1 kHz.
    public static let defaultBlock = 3779

    /// Un brano solo attraverso la catena di un deck.
    public static func render(_ audio: DecodedAudio, settings: AudioSettings, gainDB: Double = 0,
                              envelope: FadeEnvelope = .unity, block: Int = defaultBlock) -> DecodedAudio {
        var out = audio
        let chain = makeChain(sampleRate: audio.sampleRate, channels: audio.channels.count, settings: settings, gainDB: gainDB, block: block)
        chain.fade = envelope
        process(&out, with: chain, from: 0, block: block)
        return out
    }

    /// Il passaggio fra due brani: il primo dall'inizio, il secondo che parte dove dice il piano.
    /// L'uscita comincia all'inizio del primo brano e finisce con la fine del secondo.
    public static func renderTransition(outgoing: DecodedAudio, incoming: DecodedAudio, plan: TransitionPlan,
                                        settings: AudioSettings, outgoingGainDB: Double = 0, incomingGainDB: Double = 0,
                                        block: Int = defaultBlock) throws -> DecodedAudio {
        guard outgoing.sampleRate == incoming.sampleRate else { throw RenderError.sampleRateMismatch }
        let rate = outgoing.sampleRate
        let outEnd = min(Int((plan.outgoingEnd * rate).rounded()), outgoing.frames)
        let overlapStart = min(Int((plan.outgoingStart * rate).rounded()), outEnd)
        let inStart = min(Int((plan.incomingStart * rate).rounded()), incoming.frames)

        // Ogni deck la sua catena, come nel lettore: stessi parametri, memoria separata.
        var a = DecodedAudio(sampleRate: rate, channels: outgoing.channels.map { Array($0[..<outEnd]) })
        let chainA = makeChain(sampleRate: rate, channels: a.channels.count, settings: settings, gainDB: outgoingGainDB, block: block)
        chainA.fade = plan.outgoingEnvelope(sampleRate: rate)
        process(&a, with: chainA, from: 0, block: block)

        var b = DecodedAudio(sampleRate: rate, channels: incoming.channels.map { Array($0[inStart...]) })
        let chainB = makeChain(sampleRate: rate, channels: b.channels.count, settings: settings, gainDB: incomingGainDB, block: block)
        chainB.fade = plan.incomingEnvelope(sampleRate: rate)
        if plan.kind == .gapless, a.channels.count == b.channels.count {
            // Attaccati: la memoria dei filtri passa dal primo al secondo, come fa il lettore quando ci riesce.
            var state = [Double](repeating: 0, count: GraphicEQ.stateCount)
            state.withUnsafeMutableBufferPointer { chainA.equalizer.copyState(to: $0.baseAddress!) }
            state.withUnsafeBufferPointer { chainB.equalizer.loadState(from: $0.baseAddress!) }
            chainB.limiter.heldGain = chainA.limiter.heldGain
        }
        process(&b, with: chainB, from: Int64(inStart), block: block)

        // La somma la fa il sistema nel lettore; qui la si fa a mano.
        let channelCount = max(a.channels.count, b.channels.count)
        let total = overlapStart + b.frames
        var mixed = [[Float]](repeating: [Float](repeating: 0, count: max(total, a.frames)), count: channelCount)
        for c in 0..<channelCount {
            let sourceA = a.channels[min(c, a.channels.count - 1)]
            for i in 0..<a.frames { mixed[c][i] = sourceA[i] }
            let sourceB = b.channels[min(c, b.channels.count - 1)]
            for i in 0..<b.frames { mixed[c][overlapStart + i] += sourceB[i] }
        }
        return DecodedAudio(sampleRate: rate, channels: mixed)
    }

    static func makeChain(sampleRate: Double, channels: Int, settings: AudioSettings, gainDB: Double, block: Int) -> ProcessingChain {
        let chain = ProcessingChain(sampleRate: sampleRate, channels: channels, maxFrames: max(block, 64), limiterMode: .blockBounded)
        chain.setEQ(settings.eq)
        chain.setGain(dB: gainDB)
        chain.isLimiterEnabled = settings.limiterEnabled
        chain.isMono = settings.mono
        chain.reset()
        return chain
    }

    static func process(_ audio: inout DecodedAudio, with chain: ProcessingChain, from position: Int64, block: Int) {
        let frames = audio.frames
        guard frames > 0 else { return }
        if audio.channels.count == 1 {
            audio.channels[0].withUnsafeMutableBufferPointer { l in
                var offset = 0
                while offset < frames {
                    let n = min(block, frames - offset)
                    chain.process(l.baseAddress! + offset, nil, stride: 1, frames: n, position: position + Int64(offset))
                    offset += n
                }
            }
        } else {
            var left = audio.channels[0]
            var right = audio.channels[1]
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    var offset = 0
                    while offset < frames {
                        let n = min(block, frames - offset)
                        chain.process(l.baseAddress! + offset, r.baseAddress! + offset, stride: 1, frames: n, position: position + Int64(offset))
                        offset += n
                    }
                }
            }
            audio.channels[0] = left
            audio.channels[1] = right
        }
    }
}
