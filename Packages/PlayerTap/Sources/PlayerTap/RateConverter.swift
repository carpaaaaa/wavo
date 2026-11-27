import Foundation

/// Cambia la frequenza di campionamento di un flusso stereo, per quando il tap e l'uscita non vanno d'accordo.
///
/// Di norma non serve: il tap prende l'audio di un processo che suona sullo stesso dispositivo su cui si esce,
/// quindi le due frequenze coincidono. Questo è il ripiego per gli altri casi (uscita scelta a mano, sistema che
/// consegna blocchi di lunghezza diversa in entrata e in uscita).
///
/// Dentro: un serbatoio ad anello con gli ultimi campioni d'entrata e un filtro a seno cardinale finestrato
/// (32 punti, 256 fasi interpolate). Tutta la memoria è presa all'inizio; `push` e `pull` non allocano e non
/// aspettano. Un piccolo regolatore tiene pieno il serbatoio al livello voluto correggendo la velocità di lettura
/// di qualche decimillesimo, così due orologi che non vanno uguali non portano a buchi o a salti.
/// Se le due frequenze sono uguali diventa un serbatoio e basta: i campioni escono identici, solo ritardati.
final class RateConverter {
    static let taps = 32
    static let phases = 256
    private static let half = taps / 2

    let inputRate: Double
    let outputRate: Double
    let isUnity: Bool
    /// Quanti campioni si tengono di scorta nel serbatoio.
    let cushion: Int
    private let capacity: Int
    private let mask: Int
    private let ringL: UnsafeMutablePointer<Float>
    private let ringR: UnsafeMutablePointer<Float>
    private let table: UnsafeMutablePointer<Float>      // (phases + 1) righe da `taps` coefficienti
    private let baseStep: Double

    private var written: Int64 = 0
    private var position = 0.0          // dove si legge, in campioni d'entrata contati dall'inizio
    private var primed = false
    private var trim = 1.0
    private(set) var underruns: UInt32 = 0
    private(set) var overruns: UInt32 = 0

    init(inputRate: Double, outputRate: Double, maxFrames: Int, cushion: Int = 128) {
        self.inputRate = inputRate
        self.outputRate = outputRate
        isUnity = inputRate == outputRate
        self.cushion = max(cushion, 16)
        var size = 16_384
        while size < maxFrames * 4 + self.cushion * 4 { size <<= 1 }
        capacity = size
        mask = size - 1
        ringL = .allocate(capacity: size)
        ringL.initialize(repeating: 0, count: size)
        ringR = .allocate(capacity: size)
        ringR.initialize(repeating: 0, count: size)
        baseStep = inputRate / outputRate

        let rows = Self.phases + 1
        table = .allocate(capacity: rows * Self.taps)
        // Scendendo di frequenza il filtro taglia sotto la nuova metà banda, altrimenti gli acuti si ripiegano.
        let cutoff = min(1, outputRate / inputRate) * 0.92
        let beta = 7.0
        let i0Beta = Self.besselI0(beta)
        for phase in 0..<rows {
            let fraction = Double(phase) / Double(Self.phases)
            var sum = 0.0
            var row = [Double](repeating: 0, count: Self.taps)
            for t in 0..<Self.taps {
                let x = Double(t - (Self.half - 1)) - fraction
                let ratio = x / Double(Self.half)
                let window = abs(ratio) < 1 ? Self.besselI0(beta * (1 - ratio * ratio).squareRoot()) / i0Beta : 0
                let arg = Double.pi * cutoff * x
                let sinc = abs(arg) < 1e-12 ? 1 : sin(arg) / arg
                row[t] = cutoff * sinc * window
                sum += row[t]
            }
            // ogni riga somma a uno: un livello costante esce uguale a com'è entrato
            for t in 0..<Self.taps { table[phase * Self.taps + t] = Float(row[t] / sum) }
        }
    }

    deinit {
        ringL.deallocate()
        ringR.deallocate()
        table.deallocate()
    }

    /// Di quanto ritarda, in secondi, quando è a regime.
    var latencySeconds: Double {
        isUnity ? Double(cushion) / inputRate : Double(cushion + Self.half - 1) / inputRate
    }

    func reset() {
        written = 0
        position = 0
        primed = false
        trim = 1
        for i in 0..<capacity { ringL[i] = 0; ringR[i] = 0 }
    }

    /// Mette nel serbatoio i campioni appena arrivati.
    func push(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        var w = Int(truncatingIfNeeded: written) & mask
        for i in 0..<frames {
            ringL[w] = left[i]
            ringR[w] = right[i]
            w = (w + 1) & mask
        }
        written += Int64(frames)
    }

    /// Scrive `frames` campioni alla frequenza d'uscita. Se il serbatoio non basta, il resto è silenzio.
    func pull(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        let half = Int64(Self.half)
        // Quanti campioni d'entrata servono oltre il punto di lettura per questo blocco (filtro compreso).
        let ahead = (Double(frames) * baseStep * trim).rounded(.up) + (isUnity ? 0 : Double(half))
        if !primed {
            // Si parte (o si riparte) solo quando, dopo questo blocco, resta intera la scorta.
            // Alla prima partenza si salta in avanti vicino alla testa; dopo un buco si resta dove si era,
            // così non si risente niente due volte.
            let start = Double(written) - Double(cushion) - ahead
            if start > position { position = start.rounded(.down) }
            if Double(written) - position < Double(cushion) + ahead || position < 0 {
                for i in 0..<frames { left[i] = 0; right[i] = 0 }
                return
            }
            primed = true
            trim = 1
        }
        // Serbatoio troppo pieno (chi legge è rimasto indietro): si salta avanti invece di leggere roba sovrascritta.
        if Double(written) - position > Double(capacity / 2) {
            position = (Double(written) - Double(cushion) - ahead).rounded(.down)
            overruns &+= 1
        }

        var produced = 0
        if isUnity {
            var read = Int64(position)
            while produced < frames && read < written {
                let index = Int(truncatingIfNeeded: read) & mask
                left[produced] = ringL[index]
                right[produced] = ringR[index]
                read += 1
                produced += 1
            }
            position = Double(read)
        } else {
            let step = baseStep * trim
            let phases = Double(Self.phases)
            while produced < frames {
                let whole = position.rounded(.down)
                let i = Int64(whole)
                // l'ultimo campione che serve al filtro deve essere già arrivato
                if i + half >= written { break }
                let phase = (position - whole) * phases
                let p0 = Int(phase)
                let w1 = Float(phase - Double(p0))
                let w0 = 1 - w1
                let row0 = table + p0 * Self.taps
                let row1 = row0 + Self.taps
                var accL: Float = 0
                var accR: Float = 0
                var index = Int(truncatingIfNeeded: i - (half - 1)) & mask
                for t in 0..<Self.taps {
                    let c = row0[t] * w0 + row1[t] * w1
                    accL += ringL[index] * c
                    accR += ringR[index] * c
                    index = (index + 1) & mask
                }
                left[produced] = accL
                right[produced] = accR
                produced += 1
                position += step
            }
        }

        if produced < frames {
            // Buco: quello che manca è silenzio, e si riparte quando la scorta è tornata.
            for i in produced..<frames { left[i] = 0; right[i] = 0 }
            underruns &+= 1
            primed = false
            return
        }
        if !isUnity {
            // Il regolatore: scorta sopra il livello voluto, si legge un filo più in fretta; sotto, più piano.
            let fill = Double(written) - position - Double(half)
            let error = (fill - Double(cushion)) / Double(cushion)
            let wanted = 1 + min(max(error * 0.002, -0.005), 0.005)
            trim += (wanted - trim) * 0.1
        }
    }

    private static func besselI0(_ x: Double) -> Double {
        var sum = 1.0
        var term = 1.0
        let q = x * x / 4
        for k in 1...40 {
            term *= q / Double(k * k)
            sum += term
            if term < 1e-14 * sum { break }
        }
        return sum
    }
}
