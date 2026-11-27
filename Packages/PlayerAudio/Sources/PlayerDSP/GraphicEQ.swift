import Foundation

/// L'equalizzatore a dieci bande che gira sul thread audio.
///
/// Le impostazioni arrivano da un thread di controllo con `set(_:)` e passano al thread audio senza lucchetti
/// (`LatestValue`). Ogni cambio viene steso su circa 20 ms: i guadagni scivolano verso il nuovo valore e i
/// coefficienti dei filtri vengono ricalcolati ogni 32 campioni e interpolati in mezzo, così un cursore
/// trascinato non fa mai clic. Con la curva piatta l'audio passa intatto, bit per bit.
public final class GraphicEQ: @unchecked Sendable {
    /// Il blocco di parametri che attraversa i thread: solo numeri, si copia e basta.
    public struct Parameters: BitwiseCopyable, Sendable {
        public var gains: (Float, Float, Float, Float, Float, Float, Float, Float, Float, Float)
        public var preampDB: Float
        public var enabled: Bool

        public static let flat = Parameters(gains: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0), preampDB: 0, enabled: false)

        func gain(_ band: Int) -> Float {
            withUnsafeBytes(of: gains) { $0.load(fromByteOffset: band * MemoryLayout<Float>.stride, as: Float.self) }
        }
    }

    struct Band {
        var active = false
        var gain = 0.0          // dB, valore corrente
        var target = 0.0        // dB, dove deve arrivare
        var step = 0.0          // dB per campione
        var remaining = 0       // campioni di rampa rimasti
        var coefficients = BiquadCoefficients.identity
        var z1 = (0.0, 0.0)
        var z2 = (0.0, 0.0)
        var resting = true      // a 0 dB e con lo stato spento: si salta
    }

    public let sampleRate: Double
    public let channels: Int
    /// Quanti campioni dura una rampa (circa 20 ms).
    public let rampFrames: Int

    /// Quanti numeri occupa lo stato dei filtri (per passarlo a un altro equalizzatore).
    public static let stateCount = EQBands.count * 4

    private let mailbox: LatestValue<Parameters>
    private let bands: UnsafeMutablePointer<Band>
    private let scratch: UnsafeMutablePointer<Double>
    private var pending = Parameters.flat
    private var preamp = 1.0
    private var preampTarget = 1.0
    private var preampStep = 0.0
    private var preampRemaining = 0
    private var bypassed = true

    private static let subBlock = 32
    private static let restThreshold = 1e-12

    public init(sampleRate: Double, channels: Int = 2, forceFallbackAtomics: Bool = false) {
        self.sampleRate = sampleRate
        self.channels = min(max(channels, 1), 2)
        rampFrames = max(Int((sampleRate * 0.02).rounded()), 1)
        mailbox = LatestValue(Parameters.flat, forceFallback: forceFallbackAtomics)
        bands = .allocate(capacity: EQBands.count)
        bands.initialize(repeating: Band(), count: EQBands.count)
        scratch = .allocate(capacity: Self.subBlock * 2)
        scratch.initialize(repeating: 0, count: Self.subBlock * 2)
        for i in 0..<EQBands.count {
            bands[i].active = EQBands.isActive(band: i, sampleRate: sampleRate)
            bands[i].coefficients = EQBands.coefficients(band: i, gainDB: 0, sampleRate: sampleRate)
        }
    }

    deinit {
        bands.deinitialize(count: EQBands.count)
        bands.deallocate()
        scratch.deinitialize(count: Self.subBlock * 2)
        scratch.deallocate()
    }

    // MARK: Lato di controllo

    /// Consegna nuove impostazioni. Da un thread di controllo alla volta, mai dal thread audio:
    /// il guadagno automatico qui dentro costa qualche centinaio di conti.
    public func set(_ settings: EQSettings) {
        mailbox.publish(Self.parameters(for: settings, sampleRate: sampleRate))
    }

    /// Le impostazioni tradotte nel blocco che va al thread audio, col guadagno generale già risolto.
    public static func parameters(for settings: EQSettings, sampleRate: Double) -> Parameters {
        let g = settings.gains
        return Parameters(gains: (g[0], g[1], g[2], g[3], g[4], g[5], g[6], g[7], g[8], g[9]),
                          preampDB: Float(EQDesign.effectivePreampDB(settings, sampleRate: sampleRate)),
                          enabled: settings.enabled)
    }

    // MARK: Lato audio

    /// Vero se in questo momento l'audio passa senza essere toccato.
    public var isBypassed: Bool { bypassed }

    /// Filtra sul posto. `right` è `nil` per il mono; `stride` è il passo fra i campioni (2 per un buffer intrecciato).
    public func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1, frames: Int) {
        if mailbox.take(into: &pending) { applyTargets(pending) }
        if bypassed || frames <= 0 { return }

        let channelCount = right == nil ? 1 : channels
        var offset = 0
        while offset < frames {
            let n = min(Self.subBlock, frames - offset)
            // Entrata: in doppia precisione, col guadagno generale (che può essere in rampa).
            let startPreamp = preamp
            for ch in 0..<channelCount {
                let source = ch == 0 ? left : right!
                let buffer = scratch + ch * Self.subBlock
                var p = startPreamp
                var index = offset * stride
                if preampRemaining > 0 {
                    var rampLeft = preampRemaining
                    for i in 0..<n {
                        if rampLeft > 0 { p += preampStep; rampLeft -= 1 }
                        buffer[i] = Double(source[index]) * p
                        index += stride
                    }
                } else if p == 1 {
                    for i in 0..<n { buffer[i] = Double(source[index]); index += stride }
                } else {
                    for i in 0..<n { buffer[i] = Double(source[index]) * p; index += stride }
                }
            }
            if preampRemaining > 0 {
                let used = min(n, preampRemaining)
                preampRemaining -= used
                preamp = preampRemaining == 0 ? preampTarget : preamp + preampStep * Double(used)
            }

            for b in 0..<EQBands.count {
                if !bands[b].active || bands[b].resting { continue }
                if bands[b].remaining > 0 {
                    runRamping(band: b, frames: n, channelCount: channelCount)
                } else {
                    runSteady(band: b, frames: n, channelCount: channelCount)
                }
            }

            for ch in 0..<channelCount {
                let target = ch == 0 ? left : right!
                let buffer = scratch + ch * Self.subBlock
                var index = offset * stride
                for i in 0..<n { target[index] = Float(buffer[i]); index += stride }
            }
            offset += n
        }
        settle()
    }

    /// Azzera la memoria dei filtri e salta subito ai valori d'arrivo: dopo un salto nel brano non c'è niente da stendere.
    public func reset() {
        if mailbox.take(into: &pending) { applyTargets(pending) }
        for b in 0..<EQBands.count {
            bands[b].z1 = (0, 0)
            bands[b].z2 = (0, 0)
            bands[b].gain = bands[b].target
            bands[b].remaining = 0
            bands[b].step = 0
            bands[b].coefficients = EQBands.coefficients(band: b, gainDB: bands[b].target, sampleRate: sampleRate)
            bands[b].resting = bands[b].target == 0
        }
        preamp = preampTarget
        preampRemaining = 0
        preampStep = 0
        updateBypass()
    }

    /// Copia la memoria dei filtri (`stateCount` numeri). Solo dal thread audio.
    public func copyState(to buffer: UnsafeMutablePointer<Double>) {
        for b in 0..<EQBands.count {
            buffer[b * 4] = bands[b].z1.0
            buffer[b * 4 + 1] = bands[b].z2.0
            buffer[b * 4 + 2] = bands[b].z1.1
            buffer[b * 4 + 3] = bands[b].z2.1
        }
    }

    /// Riprende la memoria dei filtri da un altro equalizzatore con le stesse impostazioni:
    /// serve a continuare un brano nel successivo senza che i bassi ripartano da zero. Solo dal thread audio.
    public func loadState(from buffer: UnsafePointer<Double>) {
        var any = false
        for b in 0..<EQBands.count {
            bands[b].z1 = (buffer[b * 4], buffer[b * 4 + 2])
            bands[b].z2 = (buffer[b * 4 + 1], buffer[b * 4 + 3])
            let live = buffer[b * 4] != 0 || buffer[b * 4 + 1] != 0 || buffer[b * 4 + 2] != 0 || buffer[b * 4 + 3] != 0
            if live && bands[b].active { bands[b].resting = false; any = true }
        }
        if any { bypassed = false }
    }

    // MARK: Dentro

    private func applyTargets(_ p: Parameters) {
        for b in 0..<EQBands.count {
            let target = p.enabled ? Double(EQBands.clamp(p.gain(b))) : 0
            if target != bands[b].target {
                bands[b].target = target
                bands[b].remaining = rampFrames
                bands[b].step = (target - bands[b].gain) / Double(rampFrames)
                bands[b].resting = false
            }
        }
        let target = p.enabled ? Decibels.toLinear(Double(p.preampDB)) : 1
        if target != preampTarget {
            preampTarget = target
            preampRemaining = rampFrames
            preampStep = (target - preamp) / Double(rampFrames)
        }
        updateBypass()
    }

    private func updateBypass() {
        var idle = preamp == 1 && preampRemaining == 0
        if idle {
            for b in 0..<EQBands.count where bands[b].active && !bands[b].resting { idle = false; break }
        }
        bypassed = idle
    }

    private func runSteady(band b: Int, frames n: Int, channelCount: Int) {
        let c = bands[b].coefficients
        for ch in 0..<channelCount {
            let buffer = scratch + ch * Self.subBlock
            var s1 = ch == 0 ? bands[b].z1.0 : bands[b].z1.1
            var s2 = ch == 0 ? bands[b].z2.0 : bands[b].z2.1
            for i in 0..<n {
                let x = buffer[i]
                let y = c.b0 * x + s1
                s1 = c.b1 * x - c.a1 * y + s2
                s2 = c.b2 * x - c.a2 * y
                buffer[i] = y
            }
            if ch == 0 { bands[b].z1.0 = s1; bands[b].z2.0 = s2 } else { bands[b].z1.1 = s1; bands[b].z2.1 = s2 }
        }
    }

    private func runRamping(band b: Int, frames n: Int, channelCount: Int) {
        let used = min(n, bands[b].remaining)
        let finishes = used == bands[b].remaining
        let endGain = finishes ? bands[b].target : bands[b].gain + bands[b].step * Double(used)
        let start = bands[b].coefficients
        let end = EQBands.coefficients(band: b, gainDB: endGain, sampleRate: sampleRate)
        // I coefficienti camminano in linea retta fra i due filtri: la zona stabile è convessa, quindi restano stabili.
        let k = 1 / Double(used)
        let d0 = (end.b0 - start.b0) * k, d1 = (end.b1 - start.b1) * k, d2 = (end.b2 - start.b2) * k
        let e1 = (end.a1 - start.a1) * k, e2 = (end.a2 - start.a2) * k
        for ch in 0..<channelCount {
            let buffer = scratch + ch * Self.subBlock
            var s1 = ch == 0 ? bands[b].z1.0 : bands[b].z1.1
            var s2 = ch == 0 ? bands[b].z2.0 : bands[b].z2.1
            var b0 = start.b0, b1 = start.b1, b2 = start.b2, a1 = start.a1, a2 = start.a2
            for i in 0..<n {
                if i < used { b0 += d0; b1 += d1; b2 += d2; a1 += e1; a2 += e2 }
                let x = buffer[i]
                let y = b0 * x + s1
                s1 = b1 * x - a1 * y + s2
                s2 = b2 * x - a2 * y
                buffer[i] = y
            }
            if ch == 0 { bands[b].z1.0 = s1; bands[b].z2.0 = s2 } else { bands[b].z1.1 = s1; bands[b].z2.1 = s2 }
        }
        bands[b].coefficients = end
        bands[b].gain = endGain
        bands[b].remaining -= used
        if bands[b].remaining == 0 { bands[b].step = 0 }
    }

    /// A fine blocco: una banda tornata a 0 dB va a riposo appena la sua memoria si è spenta.
    /// Solo allora l'audio torna a passare intatto, e non restano numeri denormali a rallentare i conti.
    private func settle() {
        var idle = preamp == 1 && preampRemaining == 0
        for b in 0..<EQBands.count where bands[b].active && !bands[b].resting {
            let quiet = abs(bands[b].z1.0) < Self.restThreshold && abs(bands[b].z2.0) < Self.restThreshold
                && abs(bands[b].z1.1) < Self.restThreshold && abs(bands[b].z2.1) < Self.restThreshold
            if bands[b].remaining == 0 && bands[b].gain == 0 && quiet {
                bands[b].z1 = (0, 0)
                bands[b].z2 = (0, 0)
                bands[b].resting = true
            } else {
                idle = false
            }
        }
        bypassed = idle
    }
}
