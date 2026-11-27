import CoreAudio
import Foundation

/// Il formato di un flusso, ridotto a quello che serve per leggerlo e scriverlo.
public struct StreamFormat: Sendable, Equatable {
    public var sampleRate: Double
    public var channels: Int
    public var interleaved: Bool
    /// Vero per numeri a virgola mobile a 32 bit nell'ordine della macchina: l'unico formato che si tratta.
    public var isFloat32: Bool

    public init(sampleRate: Double, channels: Int, interleaved: Bool, isFloat32: Bool = true) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.interleaved = interleaved
        self.isFloat32 = isFloat32
    }

    public init(_ description: AudioStreamBasicDescription) {
        let flags = description.mFormatFlags
        sampleRate = description.mSampleRate
        channels = Int(description.mChannelsPerFrame)
        interleaved = flags & kAudioFormatFlagIsNonInterleaved == 0
        isFloat32 = description.mFormatID == kAudioFormatLinearPCM
            && flags & kAudioFormatFlagIsFloat != 0
            && flags & kAudioFormatFlagIsBigEndian == 0
            && description.mBitsPerChannel == 32
    }
}

/// Dove sta un canale nella lista dei buffer: quale buffer, quale canale dentro, ogni quanti numeri si ripete.
public struct ChannelSlot: Sendable, Equatable {
    public var buffer: Int
    public var channel: Int
    public var stride: Int

    public init(buffer: Int, channel: Int, stride: Int) {
        self.buffer = buffer
        self.channel = channel
        self.stride = stride
    }
}

/// Come leggere il tap e dove scrivere, deciso una volta prima di partire.
///
/// La decisione è separata dalle domande al sistema: chiedere vuole Core Audio e l'hardware vero, decidere no,
/// e decidere è dove si sbaglia. Tutto qui è puro.
public struct IOLayout: Sendable, Equatable {
    public enum PlanError: Error, Equatable, Sendable {
        case tapNotFloat
        case tapWithoutChannels
        case outputNotFloat
        case outputWithoutChannels
        case badSampleRate
    }

    public var inputLeft: ChannelSlot
    /// `nil`: il tap è mono, il canale sinistro va su tutti e due.
    public var inputRight: ChannelSlot?
    public var inputRate: Double
    public var outputLeft: ChannelSlot
    /// `nil`: l'uscita ha un canale solo, ci va la media dei due.
    public var outputRight: ChannelSlot?
    public var outputRate: Double
    /// Il blocco più lungo che il sistema può chiedere (per prendere la memoria tutta all'inizio).
    public var maxFrames: Int

    /// - Parameters:
    ///   - deviceInputBuffers: quanti buffer d'entrata ha il dispositivo d'uscita stesso. Nell'aggregato i suoi
    ///     vengono prima di quelli del tap (riportato da chi usa questa interfaccia, non documentato): il tap è
    ///     subito dopo. Cercarlo per numero di canali sbaglia sui dispositivi che hanno entrate larghe uguali.
    ///   - tapFormat: il formato del flusso del tap come arriva all'aggregato.
    ///   - outputBuffers: i canali di ogni buffer d'uscita dell'aggregato, in ordine.
    ///   - outputFormat: il formato dei buffer d'uscita (frequenza e tipo dei numeri).
    ///   - preferredStereo: la coppia stereo del dispositivo, contata da uno, se la dice.
    public static func plan(deviceInputBuffers: Int, tapFormat: StreamFormat, outputBuffers: [Int], outputFormat: StreamFormat,
                            preferredStereo: (UInt32, UInt32)?, maxFrames: Int) throws(PlanError) -> IOLayout {
        guard tapFormat.isFloat32 else { throw .tapNotFloat }
        guard tapFormat.channels > 0 else { throw .tapWithoutChannels }
        guard outputFormat.isFloat32 else { throw .outputNotFloat }
        guard tapFormat.sampleRate >= 8000, tapFormat.sampleRate <= 384_000,
              outputFormat.sampleRate >= 8000, outputFormat.sampleRate <= 384_000 else { throw .badSampleRate }
        let total = outputBuffers.reduce(0) { $0 + max($1, 0) }
        guard total > 0 else { throw .outputWithoutChannels }

        let first = max(deviceInputBuffers, 0)
        let left: ChannelSlot
        var right: ChannelSlot?
        if tapFormat.interleaved {
            left = ChannelSlot(buffer: first, channel: 0, stride: tapFormat.channels)
            if tapFormat.channels >= 2 { right = ChannelSlot(buffer: first, channel: 1, stride: tapFormat.channels) }
        } else {
            // non intrecciato: un buffer per canale
            left = ChannelSlot(buffer: first, channel: 0, stride: 1)
            if tapFormat.channels >= 2 { right = ChannelSlot(buffer: first + 1, channel: 0, stride: 1) }
        }

        // La coppia stereo del dispositivo non è per forza 1 e 2. Se non la dice, o dice qualcosa che non sta
        // nei canali che ha, si usano i primi due.
        var pair: (Int, Int)?
        if let preferredStereo {
            let a = Int(preferredStereo.0), b = Int(preferredStereo.1)
            if a >= 1, b >= 1, a <= total, b <= total, a != b { pair = (a - 1, b - 1) }
        }
        if pair == nil, total >= 2 { pair = (0, 1) }

        func slot(forGlobal channel: Int) -> ChannelSlot {
            var base = 0
            for (index, count) in outputBuffers.enumerated() where count > 0 {
                if channel < base + count { return ChannelSlot(buffer: index, channel: channel - base, stride: count) }
                base += count
            }
            return ChannelSlot(buffer: 0, channel: 0, stride: max(outputBuffers.first ?? 1, 1))
        }

        let outLeft: ChannelSlot
        var outRight: ChannelSlot?
        if let pair {
            outLeft = slot(forGlobal: pair.0)
            outRight = slot(forGlobal: pair.1)
        } else {
            outLeft = slot(forGlobal: 0)
        }
        return IOLayout(inputLeft: left, inputRight: right, inputRate: tapFormat.sampleRate,
                        outputLeft: outLeft, outputRight: outRight, outputRate: outputFormat.sampleRate,
                        maxFrames: min(max(maxFrames, 64), TapRenderer.capacity))
    }

    /// Vero se le due frequenze sono diverse e serve il convertitore.
    public var needsConversion: Bool { inputRate != outputRate }
}
