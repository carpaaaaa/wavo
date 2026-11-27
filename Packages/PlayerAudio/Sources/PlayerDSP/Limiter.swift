import Foundation

/// Limitatore di picco: nessun campione esce sopra il tetto (di serie -1 dBFS).
///
/// Due modi d'uso, da non mescolare sulla stessa istanza senza un `reset()`:
/// - `process`: guarda avanti di circa 5 ms ritardando l'audio di altrettanto. Il guadagno scende in linea
///   retta lungo la finestra e arriva giusto sul picco, poi risale in circa 100 ms. Sotto il tetto l'audio
///   esce identico, solo ritardato.
/// - `processWithoutLatency`: nessun ritardo. Guarda avanti solo dentro il blocco che ha in mano; un picco
///   nei primi millisecondi di un blocco trova una discesa più corta. Serve dove un ritardo farebbe perdere
///   la coda dei brani (il tap del lettore).
/// I due canali condividono lo stesso guadagno, così l'immagine stereo non si sposta.
public final class Limiter: @unchecked Sendable {
    public let sampleRate: Double
    public let channels: Int
    /// Il tetto in ampiezza lineare.
    public let ceiling: Float
    /// La finestra in campioni: è anche il ritardo di `process`.
    public let lookaheadFrames: Int
    /// Spento: non riduce più niente (ma `process` continua a ritardare, così il tempo non salta).
    public var isEnabled = true
    /// L'ultima riduzione applicata, in dB (0 = nessuna). Per l'interfaccia.
    public private(set) var gainReductionDB: Float = 0

    private let releaseCoefficient: Double
    private let attackSlope: Float

    // Modo con ritardo
    private let delay: UnsafeMutablePointer<Float>       // due canali di fila
    private var delayIndex = 0
    private var envelope = 1.0      // in doppia precisione: in singola la risalita si ferma un pelo sotto uno
    private let dequeValue: UnsafeMutablePointer<Float>
    private let dequeIndex: UnsafeMutablePointer<Int>
    private let dequeCapacity: Int
    private var dequeHead = 0
    private var dequeCount = 0
    private var sampleCounter = 0
    private let box: UnsafeMutablePointer<Float>
    private var boxIndex = 0
    private var boxSum = 0.0
    private var cleanRun = 0

    // Modo senza ritardo
    private let scratch: UnsafeMutablePointer<Float>
    private let scratchCapacity: Int
    private var blockGain = 1.0

    public init(sampleRate: Double, channels: Int = 2, ceilingDB: Float = -1, lookaheadSeconds: Double = 0.005,
                releaseSeconds: Double = 0.1, maxBlockFrames: Int = 4096) {
        self.sampleRate = sampleRate
        self.channels = min(max(channels, 1), 2)
        ceiling = Decibels.toLinear(ceilingDB)
        lookaheadFrames = max(Int((sampleRate * lookaheadSeconds).rounded()), 1)
        releaseCoefficient = 1 - exp(-1 / (releaseSeconds * sampleRate))
        attackSlope = 1 / Float(lookaheadFrames)
        delay = .allocate(capacity: lookaheadFrames * 2)
        delay.initialize(repeating: 0, count: lookaheadFrames * 2)
        dequeCapacity = lookaheadFrames + 2
        dequeValue = .allocate(capacity: dequeCapacity)
        dequeValue.initialize(repeating: 1, count: dequeCapacity)
        dequeIndex = .allocate(capacity: dequeCapacity)
        dequeIndex.initialize(repeating: 0, count: dequeCapacity)
        box = .allocate(capacity: lookaheadFrames)
        box.initialize(repeating: 1, count: lookaheadFrames)
        boxSum = Double(lookaheadFrames)
        cleanRun = lookaheadFrames
        scratchCapacity = max(maxBlockFrames, 64)
        scratch = .allocate(capacity: scratchCapacity)
        scratch.initialize(repeating: 1, count: scratchCapacity)
    }

    deinit {
        delay.deallocate()
        dequeValue.deallocate()
        dequeIndex.deallocate()
        box.deallocate()
        scratch.deallocate()
    }

    /// Il ritardo di `process` in campioni.
    public var latencyFrames: Int { lookaheadFrames }

    /// Il guadagno a cui è arrivato il modo senza ritardo (1 = nessuna riduzione).
    /// Si può leggere a fine brano e rimettere nel limitatore del brano che segue, così la riduzione continua
    /// da dov'era invece di ripartire da zero. Solo dal thread che elabora.
    public var heldGain: Double {
        get { blockGain }
        set { blockGain = newValue.isFinite ? min(max(newValue, 0), 1) : 1 }
    }

    public func reset() {
        for i in 0..<lookaheadFrames * 2 { delay[i] = 0 }
        for i in 0..<lookaheadFrames { box[i] = 1 }
        delayIndex = 0
        envelope = 1
        dequeHead = 0
        dequeCount = 0
        sampleCounter = 0
        boxIndex = 0
        boxSum = Double(lookaheadFrames)
        cleanRun = lookaheadFrames
        blockGain = 1
        gainReductionDB = 0
    }

    // MARK: Con ritardo

    /// Limita sul posto. L'uscita è l'entrata di `lookaheadFrames` campioni fa.
    ///
    /// `ceilingScale`, se c'è, dà per ogni campione la parte del tetto disponibile (da 0 a 1): serve quando
    /// due brani si sovrappongono e il tetto va diviso fra i due.
    public func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1, frames: Int,
                        ceilingScale: UnsafePointer<Float>? = nil) {
        let d = lookaheadFrames
        let window = d + 1
        var index = 0
        var lastGain: Float = 1
        for i in 0..<frames {
            let l = left[index]
            let r = right?[index] ?? 0
            let peak = max(abs(l), abs(r))
            let limit = ceilingScale.map { ceiling * $0[i] } ?? ceiling
            let need: Float = (isEnabled && peak > limit) ? limit / peak : 1

            // Rilascio: il guadagno risale piano verso uno, ma scende subito se serve.
            var risen = envelope + (1 - envelope) * releaseCoefficient
            // Arrivato a un decimillesimo da uno chiude il conto: il salto che resta sta 80 dB sotto il segnale.
            if risen > 0.9999 { risen = 1 }
            if Double(need) < risen { risen = Double(need) }
            envelope = risen
            let env = Float(risen)

            // Minimo sugli ultimi d+1 valori, con una coda che resta ordinata: costo medio costante.
            while dequeCount > 0 {
                let last = (dequeHead + dequeCount - 1) % dequeCapacity
                if dequeValue[last] >= env { dequeCount -= 1 } else { break }
            }
            let slot = (dequeHead + dequeCount) % dequeCapacity
            dequeValue[slot] = env
            dequeIndex[slot] = sampleCounter
            dequeCount += 1
            if dequeIndex[dequeHead] <= sampleCounter - window {
                dequeHead = (dequeHead + 1) % dequeCapacity
                dequeCount -= 1
            }
            let held = dequeValue[dequeHead]
            sampleCounter &+= 1

            // Media sugli ultimi d valori del minimo: è la discesa in linea retta che arriva giusta sul picco.
            boxSum += Double(held) - Double(box[boxIndex])
            box[boxIndex] = held
            boxIndex = boxIndex + 1 == d ? 0 : boxIndex + 1
            var gain: Float
            if held >= 1 {
                cleanRun += 1
                if cleanRun >= d {
                    // Tutta la finestra è a uno: guadagno esattamente uno, e via l'errore accumulato nella somma.
                    cleanRun = d
                    boxSum = Double(d)
                    gain = 1
                } else {
                    gain = Float(boxSum / Double(d))
                }
            } else {
                cleanRun = 0
                gain = Float(boxSum / Double(d))
            }
            if gain > 1 { gain = 1 }
            lastGain = gain

            let delayedLeft = delay[delayIndex]
            delay[delayIndex] = l
            if gain == 1 {
                left[index] = delayedLeft
            } else {
                left[index] = min(max(delayedLeft * gain, -ceiling), ceiling)
            }
            if let right {
                let delayedRight = delay[d + delayIndex]
                delay[d + delayIndex] = r
                if gain == 1 {
                    right[index] = delayedRight
                } else {
                    right[index] = min(max(delayedRight * gain, -ceiling), ceiling)
                }
            }
            delayIndex = delayIndex + 1 == d ? 0 : delayIndex + 1
            index += stride
        }
        gainReductionDB = lastGain < 1 ? -Decibels.fromLinear(lastGain) : 0
    }

    // MARK: Senza ritardo

    /// Limita sul posto senza ritardare. Blocchi più lunghi della capienza vengono spezzati.
    /// Per `ceilingScale` vedi `process`.
    public func processWithoutLatency(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1, frames: Int,
                                      ceilingScale: UnsafePointer<Float>? = nil) {
        var offset = 0
        while offset < frames {
            let n = min(scratchCapacity, frames - offset)
            var r: UnsafeMutablePointer<Float>?
            if let right { r = right + offset * stride }
            var scale: UnsafePointer<Float>?
            if let ceilingScale { scale = ceilingScale + offset }
            limitBlock(left + offset * stride, r, stride: stride, frames: n, ceilingScale: scale)
            offset += n
        }
    }

    private func limitBlock(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int, frames n: Int,
                            ceilingScale: UnsafePointer<Float>?) {
        // Primo giro: di quanto bisognerebbe abbassare ogni campione.
        var over = false
        var index = 0
        if isEnabled {
            for i in 0..<n {
                let peak = max(abs(left[index]), abs(right?[index] ?? 0))
                let limit = ceilingScale.map { ceiling * $0[i] } ?? ceiling
                if peak > limit {
                    scratch[i] = limit / peak
                    over = true
                } else {
                    scratch[i] = 1
                }
                index += stride
            }
        }
        if !over && blockGain >= 1 {
            gainReductionDB = 0
            return
        }
        if !over { for i in 0..<n { scratch[i] = 1 } }

        // All'indietro: prima di ogni picco il guadagno scende in linea retta invece di cadere di colpo.
        if over && n > 1 {
            var next = scratch[n - 1]
            var i = n - 2
            while i >= 0 {
                let limit = next + attackSlope
                if scratch[i] > limit { scratch[i] = limit }
                next = scratch[i]
                i -= 1
            }
        }

        // In avanti: dopo il picco il guadagno risale piano.
        var gain = blockGain
        index = 0
        for i in 0..<n {
            gain += (1 - gain) * releaseCoefficient
            if gain > 0.9999 { gain = 1 }
            if Double(scratch[i]) < gain { gain = Double(scratch[i]) }
            if gain < 1 {
                let g = Float(gain)
                left[index] = min(max(left[index] * g, -ceiling), ceiling)
                if let right { right[index] = min(max(right[index] * g, -ceiling), ceiling) }
            }
            index += stride
        }
        blockGain = gain
        gainReductionDB = gain < 1 ? -Decibels.fromLinear(Float(gain)) : 0
    }
}
