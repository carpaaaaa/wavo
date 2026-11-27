import AVFoundation
import CoreMedia
import PlayerDSP

/// Un file audio decodificato in memoria: un array per canale.
public struct DecodedAudio: Sendable, Equatable {
    public var sampleRate: Double
    public var channels: [[Float]]

    public init(sampleRate: Double, channels: [[Float]]) {
        self.sampleRate = sampleRate
        self.channels = channels
    }

    public var frames: Int { channels.first?.count ?? 0 }
    public var duration: TimeInterval { sampleRate > 0 ? Double(frames) / sampleRate : 0 }
}

/// Legge un file audio più in fretta del tempo reale, senza suonarlo.
public enum AudioFileDecoder {
    public enum DecodeError: Error, Sendable { case noAudioTrack, cannotRead(String) }

    /// Il formato della traccia audio di un file.
    public struct Format: Sendable, Equatable {
        public var sampleRate: Double
        public var channels: Int
    }

    /// Fa scorrere tutto il file e consegna a `body` pezzi intrecciati in virgola mobile, alla frequenza del file.
    /// Più di due canali vengono ridotti a due. Rende il formato consegnato.
    @discardableResult
    public static func read(_ url: URL, mimeType: String? = nil,
                            _ body: (_ interleaved: UnsafePointer<Float>, _ frames: Int, _ format: Format) -> Void) async throws -> Format {
        var options: [String: Any] = [:]
        if let mimeType { options[AVURLAssetOverrideMIMETypeKey] = mimeType }
        let asset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw DecodeError.noAudioTrack }
        var rate = 44_100.0
        var channelCount = 2
        if let description = try await track.load(.formatDescriptions).first,
           let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            if basic.mSampleRate > 0 { rate = basic.mSampleRate }
            channelCount = max(1, min(Int(basic.mChannelsPerFrame), 2))
        }
        let format = Format(sampleRate: rate, channels: channelCount)

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw DecodeError.cannotRead(error.localizedDescription) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channelCount,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw DecodeError.cannotRead("cannot attach the reader output") }
        reader.add(output)
        guard reader.startReading() else { throw DecodeError.cannotRead(reader.error?.localizedDescription ?? "cannot start reading") }

        var scratch = [Float]()
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let frames = bytes / (MemoryLayout<Float>.size * channelCount)
            guard frames > 0 else { continue }
            if scratch.count < frames * channelCount { scratch = [Float](repeating: 0, count: frames * channelCount) }
            let status = scratch.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: frames * channelCount * MemoryLayout<Float>.size, destination: raw.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            scratch.withUnsafeBufferPointer { body($0.baseAddress!, frames, format) }
        }
        if reader.status == .failed {
            throw DecodeError.cannotRead(reader.error?.localizedDescription ?? "reading failed")
        }
        return format
    }

    /// Decodifica tutto il file in memoria. Per file brevi (prove, resa fuori linea).
    public static func decode(_ url: URL) async throws -> DecodedAudio {
        var left: [Float] = []
        var right: [Float] = []
        let format = try await read(url) { samples, frames, format in
            if format.channels == 1 {
                left.append(contentsOf: UnsafeBufferPointer(start: samples, count: frames))
            } else {
                left.reserveCapacity(left.count + frames)
                right.reserveCapacity(right.count + frames)
                for i in 0..<frames {
                    left.append(samples[2 * i])
                    right.append(samples[2 * i + 1])
                }
            }
        }
        return DecodedAudio(sampleRate: format.sampleRate, channels: format.channels == 1 ? [left] : [left, right])
    }
}
