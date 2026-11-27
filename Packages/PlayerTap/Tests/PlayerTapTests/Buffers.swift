import CoreAudio
import Foundation

/// Una lista di buffer finta, come quelle che il sistema passa all'IOProc.
final class BufferList {
    let pointer: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutablePointer<Float>] = []
    let channels: [Int]

    /// `channels`: i canali (intrecciati) di ogni buffer. `frames`: campioni per canale.
    init(channels: [Int], frames: Int) {
        self.channels = channels
        pointer = AudioBufferList.allocate(maximumBuffers: channels.count)
        for (i, count) in channels.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: max(count * frames, 1))
            data.initialize(repeating: 0, count: max(count * frames, 1))
            storage.append(data)
            pointer[i] = AudioBuffer(mNumberChannels: UInt32(count), mDataByteSize: UInt32(count * frames * 4), mData: data)
        }
    }

    deinit {
        for data in storage { data.deallocate() }
        free(pointer.unsafeMutablePointer)
    }

    var list: UnsafeMutablePointer<AudioBufferList> { pointer.unsafeMutablePointer }

    func frames(_ buffer: Int) -> Int { Int(pointer[buffer].mDataByteSize) / 4 / channels[buffer] }

    func set(buffer: Int, channel: Int, _ samples: [Float]) {
        let n = channels[buffer]
        for (i, x) in samples.enumerated() { storage[buffer][i * n + channel] = x }
    }

    func get(buffer: Int, channel: Int) -> [Float] {
        let n = channels[buffer]
        return (0..<frames(buffer)).map { storage[buffer][$0 * n + channel] }
    }

    func fill(_ value: Float) {
        for (i, count) in channels.enumerated() { for j in 0..<(count * frames(i)) { storage[i][j] = value } }
    }
}

func sine(frequency: Double, rate: Double, start: Int, count: Int, amplitude: Float = 0.5) -> [Float] {
    (0..<count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double(start + $0) / rate)) }
}

/// Un rumore ripetibile, per confrontare uscite.
struct Noise {
    var state: UInt64
    mutating func next() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int32(truncatingIfNeeded: state >> 32)) / Float(Int32.max) * 0.4
    }
}
