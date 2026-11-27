import AVFoundation
import Foundation
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

/// Prove col lettore vero: `AVPlayer`, il suo tap, la catena. A volume zero, senza finestre.
/// Girano una alla volta perché misurano tempi.
extension OneAtATime {
    @MainActor
    @Suite(.serialized)
    struct TapTests {
        @Test func ilTapVieneChiamatoEdElaboraInVirgolaMobile() async throws {
            let rig = Rig()
            rig.scratch.writeTone("tone.wav", frequency: 1000, dBFS: -20, seconds: 2.5)
            rig.engine.load(rig.item("tone.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.state == .playing && rig.engine.position > 1.0 })
            rig.engine.pause()
            await pause(0.3)
            let capture = try #require(rig.capture(deck: 0))
            #expect(capture.callbacks > 5)
            #expect(capture.sampleRate == 44_100)
            #expect(capture.channels == 2)
            #expect(capture.maxFrames >= capture.largestBlock && capture.largestBlock > 0)
            let format = try #require(rig.engine.decks[0].context?.currentFormat)
            #expect(format.usable)
            // Curva piatta, niente guadagno, sotto il tetto: dal tap esce il file com'è, al bit.
            let out = capture.leftSamples
            #expect(out.count > 44_100)
            let expected = sine(frequency: 1000, amplitude: pow(10, -20.0 / 20), sampleRate: 44_100, frames: out.count + 8)
            let segment = try #require(capture.segments.first)
            // Il primo campione del file è zero esatto e il tap lo prende per rincorsa: la registrazione parte dal secondo.
            #expect(abs(segment.position - 1) <= 2)
            #expect(segment.clean)
            #expect(Array(out[..<40_000]) == Array(expected[1..<40_001]))
            rig.engine.shutdown()
        }

        @Test func lEqualizzatoreNelTapAlzaDiSeiDecibel() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.eq = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 0, autoPreamp: false)
            let rig = Rig(settings: settings)
            rig.scratch.writeTone("tone.wav", frequency: 1000, dBFS: -20, seconds: 2.5)
            rig.engine.load(rig.item("tone.wav"), autoplay: true)
            #expect(await waitUntil(timeout: 5) { rig.engine.position > 1.5 })
            rig.engine.pause()
            await pause(0.3)
            let out = try #require(rig.capture(deck: 0)).leftSamples
            #expect(out.count > 60_000)
            // Mezzo secondo dopo la partenza i filtri sono a regime: si misura su 441 cicli interi.
            let level = amplitude(of: out[22_050..<66_150], frequency: 1000, sampleRate: 44_100)
            #expect(abs(decibels(level / pow(10, -20.0 / 20)) - 6) < 0.3, "misurati \(decibels(level / pow(10, -20.0 / 20))) dB")
            rig.engine.shutdown()
        }

        /// Suona un file con la banda a 1 kHz alzata di 6 dB e misura quanto esce dal tap.
        private func playedLevel(_ rig: Rig, file: String, seconds: Double) async throws -> (level: Double, capture: TapCapture) {
            rig.engine.load(rig.item(file), autoplay: true)
            #expect(await waitUntil(timeout: 8) { rig.engine.state == .playing && rig.engine.position > seconds })
            rig.engine.pause()
            await pause(0.3)
            let capture = try #require(rig.captures.flatMap { $0 }.last)
            let out = capture.leftSamples
            let rate = capture.sampleRate
            let from = Int(rate * 0.5), to = from + Int(rate * 0.5)
            try #require(out.count > to)
            return (decibels(amplitude(of: out[from..<to], frequency: 1000, sampleRate: rate) / pow(10, -20.0 / 20)), capture)
        }

        @Test func unFileAACPassaDalTap() async throws {
            // Il file compresso lo si costruisce qui, dal WAV generato.
            guard #available(macOS 15, iOS 18, *) else { return }
            var settings = AudioSettings(normalization: .off)
            settings.eq = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 0, autoPreamp: false)
            let rig = Rig(settings: settings)
            let wav = rig.scratch.writeTone("source.wav", frequency: 1000, dBFS: -20, seconds: 3)
            let session = try #require(AVAssetExportSession(asset: AVURLAsset(url: wav), presetName: AVAssetExportPresetAppleM4A))
            try await session.export(to: rig.scratch.url("tone.m4a"), as: .m4a)
            let played = try await playedLevel(rig, file: "tone.m4a", seconds: 1.5)
            #expect(abs(played.level - 6) < 0.5, "misurati \(played.level) dB")
            #expect(played.capture.callbacks > 5)
            #expect(abs(rig.engine.duration - 3) < 0.1)
            rig.engine.shutdown()
        }

        @Test func unFileFLACPassaDalTap() async throws {
            var settings = AudioSettings(normalization: .off)
            settings.eq = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], preampDB: 0, autoPreamp: false)
            let rig = Rig(settings: settings)
            let url = rig.scratch.url("tone.flac")
            do {
                // Scritto con gli strumenti del sistema: 16 bit, 48 kHz, due canali.
                let format: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16]
                let file = try AVAudioFile(forWriting: url, settings: format, commonFormat: .pcmFormatFloat32, interleaved: false)
                let frames = 48_000 * 3
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)))
                buffer.frameLength = AVAudioFrameCount(frames)
                let tone = sine(frequency: 1000, amplitude: pow(10, -20.0 / 20), sampleRate: 48_000, frames: frames)
                for channel in 0..<2 {
                    let target = try #require(buffer.floatChannelData?[channel])
                    for i in 0..<frames { target[i] = tone[i] }
                }
                try file.write(from: buffer)
            }
            let played = try await playedLevel(rig, file: "tone.flac", seconds: 1.5)
            #expect(played.capture.sampleRate == 48_000)
            #expect(abs(played.level - 6) < 0.3, "misurati \(played.level) dB")
            // E si misura: un tono a 1 kHz a -20 dBFS legge -20 LUFS.
            let analysis = try await LoudnessAnalyzer.measure(fileURL: url)
            let lufs = try #require(analysis.integratedLUFS)
            #expect(abs(lufs + 20) < 0.2, "misurati \(lufs) LUFS")
            rig.engine.shutdown()
        }
    }
}
