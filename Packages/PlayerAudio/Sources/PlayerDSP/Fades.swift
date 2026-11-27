import Foundation

/// La forma di una dissolvenza.
public enum FadeCurve: UInt8, Sendable, Codable, BitwiseCopyable {
    /// Ampiezza in linea retta: giusta per i tagli brevi contro i clic.
    case linear
    /// Seno e coseno: mentre uno scende e l'altro sale la potenza totale resta costante.
    case equalPower

    /// Il guadagno di chi entra, con `t` da 0 a 1.
    @inlinable public func gainIn(_ t: Double) -> Float {
        let x = min(max(t, 0), 1)
        switch self {
        case .linear: return Float(x)
        case .equalPower: return Float(sin(x * Double.pi / 2))
        }
    }

    /// Il guadagno di chi esce, con `t` da 0 a 1.
    @inlinable public func gainOut(_ t: Double) -> Float {
        let x = min(max(t, 0), 1)
        switch self {
        case .linear: return Float(1 - x)
        case .equalPower: return Float(cos(x * Double.pi / 2))
        }
    }
}

/// Un tratto di dissolvenza sulla linea del tempo del brano, in campioni.
public struct FadeSegment: Sendable, Equatable, BitwiseCopyable {
    public var start: Int64
    /// Zero vuol dire "nessuna dissolvenza".
    public var length: Int64
    public var curve: FadeCurve

    public init(start: Int64, length: Int64, curve: FadeCurve = .equalPower) {
        self.start = start
        self.length = max(length, 0)
        self.curve = curve
    }

    public static let none = FadeSegment(start: 0, length: 0)
}

/// L'inviluppo di un brano: un'entrata e un'uscita, valutate campione per campione sulla sua posizione.
/// Essendo legato alla posizione e non all'orologio, non fa clic e non dipende da quando arriva l'audio.
public struct FadeEnvelope: Sendable, Equatable, BitwiseCopyable {
    /// Prima di `start` è muto, dopo `start + length` è pieno.
    public var fadeIn: FadeSegment
    /// Prima di `start` è pieno, dopo `start + length` è muto.
    public var fadeOut: FadeSegment

    public init(fadeIn: FadeSegment = .none, fadeOut: FadeSegment = .none) {
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
    }

    public static let unity = FadeEnvelope()

    /// Il guadagno alla posizione data.
    @inlinable public func gain(at position: Int64) -> Float {
        var g: Float = 1
        if fadeIn.length > 0 {
            if position < fadeIn.start { return 0 }
            if position < fadeIn.start + fadeIn.length {
                g = fadeIn.curve.gainIn(Double(position - fadeIn.start) / Double(fadeIn.length))
            }
        }
        if fadeOut.length > 0 {
            if position >= fadeOut.start + fadeOut.length { return 0 }
            if position >= fadeOut.start {
                g *= fadeOut.curve.gainOut(Double(position - fadeOut.start) / Double(fadeOut.length))
            }
        }
        return g
    }

    /// Vero se in tutto il tratto il guadagno è uno: non c'è niente da moltiplicare.
    @inlinable public func isUnity(from position: Int64, count: Int) -> Bool {
        let end = position + Int64(count)
        let inDone = fadeIn.length == 0 || position >= fadeIn.start + fadeIn.length
        let outFar = fadeOut.length == 0 || end <= fadeOut.start
        return inDone && outFar
    }

    /// La parte del tetto che spetta a questo brano mentre si sovrappone a un altro, da 0 a 1.
    ///
    /// Durante una dissolvenza i brani sono due e ognuno ha il suo limitatore, che non vede la somma.
    /// Se ognuno si tiene sotto `tetto × g / (g + g dell'altro)`, la somma non supera mai il tetto, nemmeno
    /// se i due segnali sono identici e in fase. Con le curve a potenza costante a metà dissolvenza vuol dire
    /// 3 dB di margine in più per ciascuno. Fuori dalle dissolvenze vale uno: il tetto è tutto suo.
    @inlinable public func overlapShare(at position: Int64) -> Float {
        var share: Float = 1
        if fadeIn.length > 0 {
            if position < fadeIn.start { return 0 }
            if position < fadeIn.start + fadeIn.length {
                let t = Double(position - fadeIn.start) / Double(fadeIn.length)
                let mine = fadeIn.curve.gainIn(t), other = fadeIn.curve.gainOut(t)
                share = mine / (mine + other)
            }
        }
        if fadeOut.length > 0 {
            if position >= fadeOut.start + fadeOut.length { return 0 }
            if position >= fadeOut.start {
                let t = Double(position - fadeOut.start) / Double(fadeOut.length)
                let mine = fadeOut.curve.gainOut(t), other = fadeOut.curve.gainIn(t)
                share *= mine / (mine + other)
            }
        }
        return share
    }

    /// Applica l'inviluppo sul posto a un tratto che comincia a `position`.
    public func apply(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1,
                      frames: Int, position: Int64) {
        if isUnity(from: position, count: frames) { return }
        var index = 0
        for i in 0..<frames {
            let g = gain(at: position + Int64(i))
            if g != 1 {
                left[index] *= g
                if let right { right[index] *= g }
            }
            index += stride
        }
    }
}

/// Una rampa breve (di serie 10 ms) per togliere i clic quando l'audio parte o si ferma di colpo:
/// pausa, ripresa, salto nel brano.
public struct AntiClickRamp: Sendable {
    public let rampFrames: Int
    private var level: Float = 1
    private var target: Float = 1
    private let step: Float

    public init(sampleRate: Double, seconds: Double = 0.010) {
        rampFrames = max(Int((sampleRate * seconds).rounded()), 1)
        step = 1 / Float(rampFrames)
    }

    /// Vero se la rampa è ferma a volume pieno: niente da fare.
    public var isIdle: Bool { level == 1 && target == 1 }
    public var currentLevel: Float { level }

    /// Riparte da zero e sale.
    public mutating func fadeIn() { level = 0; target = 1 }
    /// Scende fino a zero da dove si trova.
    public mutating func fadeOut() { target = 0 }
    /// Salta a un livello senza rampa.
    public mutating func snap(to value: Float) { level = value; target = value }

    public mutating func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1, frames: Int) {
        if isIdle { return }
        var index = 0
        var l = level
        for _ in 0..<frames {
            if l < target { l = min(l + step, target) } else if l > target { l = max(l - step, target) }
            if l != 1 {
                left[index] *= l
                if let right { right[index] *= l }
            }
            index += stride
        }
        level = l
    }

    /// Sfuma verso zero la coda di un tratto che finisce qui (gli ultimi `rampFrames` campioni, o meno se il tratto è più corto).
    public func fadeOutTail(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?, stride: Int = 1, frames: Int) {
        let n = min(frames, rampFrames)
        guard n > 0 else { return }
        var index = (frames - n) * stride
        for i in 0..<n {
            let g = Float(n - 1 - i) / Float(n)
            left[index] *= g
            if let right { right[index] *= g }
            index += stride
        }
    }
}
