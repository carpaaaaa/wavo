import CoreAudio
import Foundation
import PlayerDSP

/// I comandi che arrivano al thread audio. Solo numeri: attraversano i thread senza lucchetti.
public struct RenderControl: BitwiseCopyable, Sendable, Equatable {
    /// Acceso: la nostra uscita sale fino al pieno; spento: scende fino al silenzio. Sempre con una rampa.
    public var outputOn = false
    public var limiterEnabled = true
    /// Guadagno prima dell'equalizzatore, in dB (per esempio per pareggiare il volume col lettore nativo).
    public var preampDB: Float = 0

    public init(outputOn: Bool = false, limiterEnabled: Bool = true, preampDB: Float = 0) {
        self.outputOn = outputOn
        self.limiterEnabled = limiterEnabled
        self.preampDB = preampDB
    }
}

/// Quello che il thread audio racconta. I contatori solo crescono: chi legge guarda di quanto sono saliti.
public struct RenderStats: BitwiseCopyable, Sendable, Equatable {
    public var callbacks: UInt64 = 0
    /// Chiamate in cui il tap portava suono (un campione sopra la soglia). Senza permesso il tap dà zeri esatti.
    public var signalCallbacks: UInt64 = 0
    /// Il picco dell'ultimo blocco del tap, prima di ogni elaborazione.
    public var lastPeak: Float = 0
    /// Il guadagno della nostra uscita alla fine dell'ultimo blocco (0 spenta, 1 piena).
    public var outputGain: Float = 0
    /// Come sono arrivati i buffer nell'ultima chiamata: servono alla prima prova a mano.
    public var inputBuffers: UInt32 = 0
    public var tapBufferBytes: UInt32 = 0
    public var inputFrames: UInt32 = 0
    public var outputFrames: UInt32 = 0
    /// Chiamate senza il buffer del tap dove lo si aspettava.
    public var missingInput: UInt32 = 0
    /// Chiamate in cui entrata e uscita avevano lunghezze diverse senza convertitore.
    public var frameMismatches: UInt32 = 0
    /// Chiamate più lunghe della memoria presa all'inizio (il resto è silenzio).
    public var overflows: UInt32 = 0

    public init() {}
}

/// La rampa della nostra uscita: sale e scende in linea retta, così accendere e spegnere non fa clic.
/// Conta i campioni invece di sommare passi: arriva a 0 e a 1 esatti, senza resti di arrotondamento.
public struct OutputRamp: Sendable {
    public let frames: Int
    private var step = 0              // da 0 (spenta) a `frames` (piena)
    private var goal = 0

    public init(frames: Int) {
        self.frames = max(frames, 1)
    }

    public var gain: Float { Float(step) / Float(frames) }
    public var target: Float {
        get { goal == 0 ? 0 : 1 }
        set { goal = newValue > 0 ? frames : 0 }
    }

    /// Spenta e ferma: non c'è niente da scrivere.
    public var isSilent: Bool { step == 0 && goal == 0 }
    public var isSettled: Bool { step == goal }

    /// Moltiplica sul posto, campione per campione.
    public mutating func apply(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames n: Int) {
        if step == frames && goal == frames { return }
        let scale = 1 / Float(frames)
        var k = step
        for i in 0..<n {
            if k < goal { k += 1 } else if k > goal { k -= 1 }
            let g = k == frames ? 1 : Float(k) * scale
            left[i] *= g
            right[i] *= g
        }
        step = k
    }

    public mutating func snap(on: Bool) {
        step = on ? frames : 0
        goal = step
    }
}

/// Il lavoro del thread audio: legge il tap, converte se serve, passa per la catena di PlayerDSP, scrive l'uscita.
///
/// Regole del tempo reale: tutta la memoria è presa nell'inizializzatore; `render` non alloca, non aspetta,
/// non chiama Objective-C. I parametri arrivano con `LatestValue` (un solo scrittore, la coda del motore),
/// le statistiche escono allo stesso modo. Lo stato che cambia a ogni blocco sta in una struttura raggiunta
/// per puntatore: così non ci sono controlli d'esclusività del linguaggio nel percorso audio.
public final class TapRenderer: @unchecked Sendable {
    /// Il blocco più lungo che si tratta. Oltre, il resto del blocco è silenzio (e si conta).
    public static let capacity = 16_384
    /// Sopra questo picco il tap porta suono: circa -120 dBFS, ben sotto il rumore di qualsiasi brano vero.
    public static let signalThreshold: Float = 1e-6

    struct State {
        var control = RenderControl()
        var stats = RenderStats()
        var ramp: OutputRamp
        var appliedLimiter = true
        var appliedPreamp: Float = 0
        var position: Int64 = 0
    }

    public let layout: IOLayout
    public let chain: ProcessingChain
    /// Il nastro con l'uscita della catena, per livelli e spettro. Un solo lettore: il misuratore dell'interfaccia.
    public let meter: TapeRing
    let converter: RateConverter?

    private let control: LatestValue<RenderControl>
    private let statsBox: LatestValue<RenderStats>
    private var seenStats = RenderStats()      // solo la coda del motore
    private let state: UnsafeMutablePointer<State>
    private let inL: UnsafeMutablePointer<Float>
    private let inR: UnsafeMutablePointer<Float>
    private let outL: UnsafeMutablePointer<Float>
    private let outR: UnsafeMutablePointer<Float>

    public init(layout: IOLayout, rampSeconds: Double = 0.025, initial: RenderControl = RenderControl(), forceFallbackAtomics: Bool = false) {
        self.layout = layout
        let capacity = Self.capacity
        chain = ProcessingChain(sampleRate: layout.outputRate, channels: 2, maxFrames: max(layout.maxFrames, 512),
                                limiterMode: .blockBounded, forceFallbackAtomics: forceFallbackAtomics)
        chain.isLimiterEnabled = initial.limiterEnabled
        chain.setGain(dB: Double(initial.preampDB))
        meter = TapeRing(minimumFrames: Int(layout.outputRate * 1.5), channels: 2, forceFallbackAtomics: forceFallbackAtomics)
        converter = layout.needsConversion
            ? RateConverter(inputRate: layout.inputRate, outputRate: layout.outputRate, maxFrames: capacity)
            : nil
        control = LatestValue(initial, forceFallback: forceFallbackAtomics)
        sentControl = initial
        statsBox = LatestValue(RenderStats(), forceFallback: forceFallbackAtomics)
        var ramp = OutputRamp(frames: Int((rampSeconds * layout.outputRate).rounded()))
        ramp.target = initial.outputOn ? 1 : 0
        state = .allocate(capacity: 1)
        state.initialize(to: State(control: initial, ramp: ramp, appliedLimiter: initial.limiterEnabled, appliedPreamp: initial.preampDB))
        inL = .allocate(capacity: capacity)
        inR = .allocate(capacity: capacity)
        outL = .allocate(capacity: capacity)
        outR = .allocate(capacity: capacity)
        for buffer in [inL, inR, outL, outR] { buffer.initialize(repeating: 0, count: capacity) }
    }

    deinit {
        state.deinitialize(count: 1)
        state.deallocate()
        inL.deallocate()
        inR.deallocate()
        outL.deallocate()
        outR.deallocate()
    }

    // MARK: Lato di controllo (una coda sola: quella del motore)

    public func setEQ(_ settings: EQSettings) {
        chain.setEQ(settings)
    }

    public func send(_ value: RenderControl) {
        sentControl = value
        control.publish(value)
    }

    /// L'ultimo comando mandato (lato di controllo): dice se la nostra uscita sta andando verso acceso o spento.
    public private(set) var sentControl: RenderControl

    /// Le ultime statistiche pubblicate (o le precedenti, se nel frattempo non ne sono arrivate).
    public func latestStats() -> RenderStats {
        statsBox.take(into: &seenStats)
        return seenStats
    }

    /// Di quanto ritarda il percorso dentro questo oggetto: solo il convertitore, la catena non ritarda.
    public var latencySeconds: Double { converter?.latencySeconds ?? 0 }

    /// Quanto dura la rampa d'uscita.
    public var rampSeconds: Double { Double(state.pointee.ramp.frames) / layout.outputRate }

    // MARK: Thread audio

    public func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let s = state
        s.pointee.stats.callbacks &+= 1
        if control.take(into: &s.pointee.control) { applyControl(s) }

        let outList = UnsafeMutableAudioBufferListPointer(output)
        let outFramesAvailable = Self.frames(in: outList, slot: layout.outputLeft)
        var frames = outFramesAvailable
        if frames > Self.capacity {
            frames = Self.capacity
            s.pointee.stats.overflows &+= 1
        }

        // Entrata: il buffer del tap, separato nei due canali.
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        s.pointee.stats.inputBuffers = UInt32(truncatingIfNeeded: inList.count)
        var inFrames = Self.read(inList, slot: layout.inputLeft, into: inL)
        if inFrames < 0 {
            // il buffer del tap non c'è: si va avanti in silenzio, e lo si conta
            s.pointee.stats.missingInput &+= 1
            inFrames = min(frames, Self.capacity)
            for i in 0..<inFrames { inL[i] = 0; inR[i] = 0 }
            s.pointee.stats.tapBufferBytes = 0
        } else {
            s.pointee.stats.tapBufferBytes = inList[layout.inputLeft.buffer].mDataByteSize
            if let right = layout.inputRight, Self.read(inList, slot: right, into: inR) >= inFrames {
                // letto
            } else {
                for i in 0..<inFrames { inR[i] = inL[i] }
            }
        }
        var peak: Float = 0
        // due a due: la versione a tre argomenti di `max` passa da una lista, cioè da memoria nuova
        for i in 0..<inFrames { peak = max(peak, max(abs(inL[i]), abs(inR[i]))) }
        s.pointee.stats.lastPeak = peak
        if peak > Self.signalThreshold { s.pointee.stats.signalCallbacks &+= 1 }
        s.pointee.stats.inputFrames = UInt32(truncatingIfNeeded: inFrames)
        s.pointee.stats.outputFrames = UInt32(truncatingIfNeeded: outFramesAvailable)

        // Frequenze diverse: il convertitore. Uguali: si lavora sul posto.
        let l: UnsafeMutablePointer<Float>
        let r: UnsafeMutablePointer<Float>
        if let converter {
            converter.push(inL, inR, frames: inFrames)
            converter.pull(outL, outR, frames: frames)
            l = outL
            r = outR
        } else {
            if inFrames != frames {
                s.pointee.stats.frameMismatches &+= 1
                if inFrames < frames { for i in inFrames..<frames { inL[i] = 0; inR[i] = 0 } }
            }
            l = inL
            r = inR
        }

        // La catena gira sempre, anche a uscita spenta: così quando si accende i filtri sono già a regime.
        if frames > 0 {
            chain.process(l, r, stride: 1, frames: frames, position: s.pointee.position)
            s.pointee.position &+= Int64(frames)
            meter.write(UnsafePointer(l), UnsafePointer(r), stride: 1, frames: frames, endPosition: s.pointee.position)
        }

        // Uscita: tutto a zero, poi la coppia stereo con la rampa.
        Self.zero(outList)
        if !s.pointee.ramp.isSilent && frames > 0 {
            s.pointee.ramp.apply(l, r, frames: frames)
            Self.write(l, r, frames: frames, to: outList, left: layout.outputLeft, right: layout.outputRight)
        }
        s.pointee.stats.outputGain = s.pointee.ramp.gain
        statsBox.tryPublish(s.pointee.stats)
    }

    private func applyControl(_ s: UnsafeMutablePointer<State>) {
        let c = s.pointee.control
        s.pointee.ramp.target = c.outputOn ? 1 : 0
        if c.limiterEnabled != s.pointee.appliedLimiter {
            chain.isLimiterEnabled = c.limiterEnabled
            s.pointee.appliedLimiter = c.limiterEnabled
        }
        if c.preampDB != s.pointee.appliedPreamp {
            // scivola in 50 ms: un cursore trascinato non fa scalini
            chain.setGain(dB: Double(c.preampDB), glideSeconds: 0.05)
            s.pointee.appliedPreamp = c.preampDB
        }
    }

    // MARK: Buffer

    /// Quanti campioni ci sono nel buffer di un canale. Negativo se il buffer non c'è.
    static func frames(in list: UnsafeMutableAudioBufferListPointer, slot: ChannelSlot) -> Int {
        guard slot.buffer >= 0, slot.buffer < list.count, slot.stride > 0 else { return 0 }
        let buffer = list[slot.buffer]
        guard buffer.mData != nil else { return 0 }
        return Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * slot.stride)
    }

    /// Copia un canale in un buffer separato. Torna quanti campioni, o -1 se il buffer non c'è.
    static func read(_ list: UnsafeMutableAudioBufferListPointer, slot: ChannelSlot, into target: UnsafeMutablePointer<Float>) -> Int {
        guard slot.buffer >= 0, slot.buffer < list.count, slot.stride > 0, slot.channel < slot.stride else { return -1 }
        let buffer = list[slot.buffer]
        guard let data = buffer.mData else { return -1 }
        let n = min(Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * slot.stride), capacity)
        let source = data.assumingMemoryBound(to: Float.self)
        var index = slot.channel
        for i in 0..<n {
            target[i] = source[index]
            index += slot.stride
        }
        return n
    }

    static func zero(_ list: UnsafeMutableAudioBufferListPointer) {
        for i in 0..<list.count {
            let buffer = list[i]
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
    }

    static func write(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, frames: Int,
                      to list: UnsafeMutableAudioBufferListPointer, left: ChannelSlot, right: ChannelSlot?) {
        if let right {
            put(l, frames: frames, to: list, slot: left)
            put(r, frames: frames, to: list, slot: right)
        } else {
            // un canale solo: la media dei due, scritta sopra il sinistro
            for i in 0..<frames { l[i] = (l[i] + r[i]) * 0.5 }
            put(l, frames: frames, to: list, slot: left)
        }
    }

    private static func put(_ source: UnsafeMutablePointer<Float>, frames: Int, to list: UnsafeMutableAudioBufferListPointer, slot: ChannelSlot) {
        guard slot.buffer >= 0, slot.buffer < list.count, slot.stride > 0, slot.channel < slot.stride else { return }
        let buffer = list[slot.buffer]
        guard let data = buffer.mData else { return }
        let n = min(frames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * slot.stride))
        let target = data.assumingMemoryBound(to: Float.self)
        var index = slot.channel
        for i in 0..<n {
            target[index] = source[i]
            index += slot.stride
        }
    }
}
