import Foundation

/// Un guadagno in dB che scivola verso il suo valore d'arrivo invece di saltare.
/// Lo usa la normalizzazione: quando il volume di un brano si scopre a metà ascolto, ci si arriva piano.
public struct SmoothedGain: Sendable {
    public let sampleRate: Double
    private var currentDB: Double = 0
    private var targetDB: Double = 0
    private var stepDB: Double = 0          // per campione
    private var remaining = 0
    private var linear: Float = 1

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    public var target: Double { targetDB }
    public var current: Double { currentDB }
    /// Vero se è fermo a 0 dB: non c'è niente da moltiplicare.
    public var isUnity: Bool { remaining == 0 && currentDB == 0 }

    /// Nuovo valore d'arrivo, raggiunto in `seconds` (zero: subito).
    public mutating func set(dB: Double, glideSeconds seconds: Double) {
        let value = dB.isFinite ? dB : 0
        targetDB = value
        let frames = Int((seconds * sampleRate).rounded())
        if frames <= 0 || value == currentDB {
            snap()
        } else {
            remaining = frames
            stepDB = (value - currentDB) / Double(frames)
        }
    }

    /// Salta al valore d'arrivo.
    public mutating func snap() {
        currentDB = targetDB
        remaining = 0
        stepDB = 0
        linear = Float(Decibels.toLinear(currentDB))
    }

    public mutating func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1, frames: Int) {
        if isUnity { return }
        var offset = 0
        while offset < frames {
            if remaining == 0 {
                let g = linear
                var index = offset * stride
                for _ in offset..<frames {
                    left[index] *= g
                    if let right { right[index] *= g }
                    index += stride
                }
                return
            }
            // In rampa: il guadagno in dB cambia poco per volta, fra un punto e l'altro si va in linea retta.
            let n = min(64, frames - offset, remaining)
            let startLinear = linear
            currentDB += stepDB * Double(n)
            remaining -= n
            if remaining == 0 { currentDB = targetDB }
            let endLinear = Float(Decibels.toLinear(currentDB))
            let delta = (endLinear - startLinear) / Float(n)
            var g = startLinear
            var index = offset * stride
            for _ in 0..<n {
                g += delta
                left[index] *= g
                if let right { right[index] *= g }
                index += stride
            }
            linear = endLinear
            offset += n
        }
    }
}

/// La catena di un deck, nell'ordine in cui lavora:
/// guadagno di normalizzazione, inviluppo di dissolvenza (e rampa contro i clic), mono se chiesto,
/// equalizzatore, limitatore.
///
/// Durante una dissolvenza i deck sono due e la somma la fa chi sta a valle: il limitatore di ognuno non la
/// vede. Per questo, finché l'inviluppo è in dissolvenza, ogni limitatore si tiene sotto la sua parte del
/// tetto (`FadeEnvelope.overlapShare`): a metà di una dissolvenza a potenza costante sono 3 dB di margine in
/// più per deck, e la somma dei due non supera il tetto. Il prezzo: due brani tutti e due vicini al tetto
/// vengono limitati un po' di più proprio a metà dissolvenza.
///
/// `process` e tutti i metodi che non dicono altro vanno chiamati dal thread che elabora (o a catena ferma):
/// non allocano, non aspettano. L'unica porta aperta agli altri thread è `setEQ`, che passa per la casella
/// senza lucchetti dell'equalizzatore.
public final class ProcessingChain: @unchecked Sendable {
    public enum LimiterMode: Sendable {
        /// Guarda avanti ritardando l'audio (`latencyFrames` campioni). Per l'elaborazione fuori linea.
        case lookAhead
        /// Nessun ritardo: guarda avanti solo dentro il blocco. Per il tap del lettore.
        case blockBounded
    }

    public let sampleRate: Double
    public let channels: Int
    public let maxFrames: Int
    public let limiterMode: LimiterMode

    public let equalizer: GraphicEQ
    public let limiter: Limiter
    private var gain: SmoothedGain
    private var antiClick: AntiClickRamp
    /// L'inviluppo di dissolvenza, sulla posizione nel brano.
    public var fade = FadeEnvelope.unity

    private var monoAmount: Float = 0
    private var monoTarget: Float = 0
    private let monoStep: Float
    private let share: UnsafeMutablePointer<Float>      // la parte del tetto, campione per campione, durante una dissolvenza

    /// Frequenze fra 22,05 e 192 kHz, uno o due canali.
    public init(sampleRate: Double, channels: Int, maxFrames: Int = 4096, limiterMode: LimiterMode = .lookAhead,
                forceFallbackAtomics: Bool = false) {
        self.sampleRate = sampleRate
        self.channels = min(max(channels, 1), 2)
        self.maxFrames = max(maxFrames, 64)
        self.limiterMode = limiterMode
        equalizer = GraphicEQ(sampleRate: sampleRate, channels: self.channels, forceFallbackAtomics: forceFallbackAtomics)
        limiter = Limiter(sampleRate: sampleRate, channels: self.channels, maxBlockFrames: self.maxFrames)
        gain = SmoothedGain(sampleRate: sampleRate)
        antiClick = AntiClickRamp(sampleRate: sampleRate)
        monoStep = 1 / Float(max(sampleRate * 0.02, 1))
        share = .allocate(capacity: self.maxFrames)
        share.initialize(repeating: 1, count: self.maxFrames)
    }

    deinit {
        share.deallocate()
    }

    /// Di quanti campioni l'uscita è in ritardo sull'entrata.
    public var latencyFrames: Int { limiterMode == .lookAhead ? limiter.latencyFrames : 0 }

    // MARK: Parametri

    /// Nuove impostazioni dell'equalizzatore. Si può chiamare da un thread di controllo mentre l'audio gira.
    public func setEQ(_ settings: EQSettings) {
        equalizer.set(settings)
    }

    /// Guadagno di normalizzazione in dB, raggiunto in `glideSeconds`.
    public func setGain(dB: Double, glideSeconds: Double = 0) {
        gain.set(dB: dB, glideSeconds: glideSeconds)
    }

    public var gainTargetDB: Double { gain.target }
    public var gainCurrentDB: Double { gain.current }

    public var isLimiterEnabled: Bool {
        get { limiter.isEnabled }
        set { limiter.isEnabled = newValue }
    }

    /// Somma i due canali in uno solo (su tutte e due le uscite). Il cambio è steso su 20 ms.
    public var isMono: Bool {
        get { monoTarget == 1 }
        set { monoTarget = newValue ? 1 : 0 }
    }

    /// Fa ripartire l'audio da zero con una rampa di 10 ms (dopo un salto o una ripresa).
    public func beginAntiClickFadeIn() {
        antiClick.fadeIn()
    }

    /// Quanti campioni dura la rampa contro i clic.
    public var antiClickFrames: Int { antiClick.rampFrames }

    /// Sfuma la coda di un tratto appena elaborato (l'audio si ferma qui).
    public func fadeOutTail(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1, frames: Int) {
        antiClick.fadeOutTail(left, right, stride: stride, frames: frames)
    }

    /// Dimentica tutto il passato: filtri, limitatore, rampe. I valori in corsa saltano all'arrivo.
    public func reset() {
        equalizer.reset()
        limiter.reset()
        gain.snap()
        antiClick.snap(to: 1)
        monoAmount = monoTarget
    }

    // MARK: Audio

    /// Elabora sul posto. `right` è `nil` per il mono, `stride` è il passo fra i campioni (2 se intrecciati),
    /// `position` è la posizione nel brano del primo campione (serve all'inviluppo).
    public func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1,
                        frames: Int, position: Int64) {
        var offset = 0
        // Pezzi non più lunghi della memoria di lavoro presa all'inizio.
        while offset < frames {
            let n = min(maxFrames, frames - offset)
            var r: UnsafeMutablePointer<Float>?
            if channels == 2, let right { r = right + offset * stride }
            processPiece(left + offset * stride, r, stride: stride, frames: n, position: position + Int64(offset))
            offset += n
        }
    }

    private func processPiece(_ left: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>?, stride: Int,
                              frames: Int, position: Int64) {
        gain.process(left, r, stride: stride, frames: frames)
        // Durante una dissolvenza il limitatore di questo deck ha diritto solo alla sua parte del tetto.
        var scale: UnsafePointer<Float>?
        if !fade.isUnity(from: position, count: frames) {
            for i in 0..<frames { share[i] = fade.overlapShare(at: position + Int64(i)) }
            scale = UnsafePointer(share)
            fade.apply(left, r, stride: stride, frames: frames, position: position)
        }
        antiClick.process(left, r, stride: stride, frames: frames)
        if let r, monoAmount != 0 || monoTarget != 0 { mixMono(left, r, stride: stride, frames: frames) }
        equalizer.process(left, r, stride: stride, frames: frames)
        switch limiterMode {
        case .lookAhead: limiter.process(left, r, stride: stride, frames: frames, ceilingScale: scale)
        case .blockBounded: limiter.processWithoutLatency(left, r, stride: stride, frames: frames, ceilingScale: scale)
        }
    }

    /// Due canali separati.
    public func process(left: UnsafeMutableBufferPointer<Float>, right: UnsafeMutableBufferPointer<Float>?, position: Int64) {
        guard let l = left.baseAddress else { return }
        let frames = right.map { min($0.count, left.count) } ?? left.count
        process(l, right?.baseAddress, stride: 1, frames: frames, position: position)
    }

    /// Un buffer intrecciato (sinistra, destra, sinistra, destra…) o mono.
    public func process(interleaved: UnsafeMutableBufferPointer<Float>, position: Int64) {
        guard let base = interleaved.baseAddress else { return }
        if channels == 1 {
            process(base, nil, stride: 1, frames: interleaved.count, position: position)
        } else {
            process(base, base + 1, stride: 2, frames: interleaved.count / 2, position: position)
        }
    }

    private func mixMono(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, stride: Int, frames: Int) {
        var amount = monoAmount
        var index = 0
        for _ in 0..<frames {
            if amount < monoTarget { amount = min(amount + monoStep, monoTarget) } else if amount > monoTarget { amount = max(amount - monoStep, monoTarget) }
            let l = left[index]
            let rr = right[index]
            let mid = (l + rr) * 0.5
            left[index] = l + (mid - l) * amount
            right[index] = rr + (mid - rr) * amount
            index += stride
        }
        monoAmount = amount
    }
}
