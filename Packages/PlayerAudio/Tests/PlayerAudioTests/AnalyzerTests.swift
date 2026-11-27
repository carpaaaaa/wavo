import AVFoundation
import Foundation
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

extension OneAtATime {
    @Suite struct AnalyzerTests {
        @Test func unSenoAMeno20LeggeMeno20() async throws {
            let scratch = Scratch()
            for rate in [44_100.0, 48_000] {
                let url = scratch.writeTone("tone-\(Int(rate)).wav", frequency: 1000, dBFS: -20, seconds: 5, sampleRate: rate)
                let analysis = try await LoudnessAnalyzer.measure(fileURL: url)
                let lufs = try #require(analysis.integratedLUFS)
                #expect(abs(lufs + 20) < 0.2, "a \(rate): \(lufs)")
                #expect(abs(analysis.samplePeakDB + 20) < 0.1)
                #expect(abs(analysis.truePeakDB + 20) < 0.2)
                #expect(abs(analysis.duration - 5) < 0.001)
            }
        }

        @Test func unFileMonoContaComeDueCasse() async throws {
            let scratch = Scratch()
            let url = scratch.writeTone("mono.wav", frequency: 997, dBFS: -23, seconds: 4, channels: 1)
            let analysis = try await LoudnessAnalyzer.measure(fileURL: url)
            #expect(abs(try #require(analysis.integratedLUFS) + 23) < 0.2)
        }

        @Test func ilSilenzioInTestaEInCodaVieneMisurato() async throws {
            let scratch = Scratch()
            let rate = 44_100.0
            let tone = sine(frequency: 440, amplitude: 0.3, sampleRate: rate, frames: Int(rate * 2), phase: 1)
            let samples = [Float](repeating: 0, count: Int(rate * 0.5)) + tone + [Float](repeating: 0, count: Int(rate * 0.25))
            let url = scratch.writeWav("gaps.wav", channels: [samples, samples], sampleRate: rate)
            let analysis = try await LoudnessAnalyzer.measure(fileURL: url)
            #expect(abs(analysis.leadingSilence - 0.5) < 0.001)
            #expect(abs(analysis.trailingSilence - 0.25) < 0.001)
            #expect(abs(analysis.duration - 2.75) < 0.001)
            #expect(analysis.timing == TrackTiming(duration: analysis.duration, leadingSilence: analysis.leadingSilence, trailingSilence: analysis.trailingSilence))
            // Un file tutto muto: nessun volume da dichiarare.
            let silent = scratch.writeWav("silent.wav", channels: [[Float](repeating: 0, count: 44_100)], sampleRate: rate)
            let nothing = try await LoudnessAnalyzer.measure(fileURL: silent)
            #expect(nothing.integratedLUFS == nil)
            #expect(nothing.leadingSilence == 1.0)
        }

        @Test func leMisureRestanoSuDisco() async throws {
            let scratch = Scratch()
            let cache = scratch.url("cache")
            let url = scratch.writeTone("tone.wav", frequency: 1000, dBFS: -14, seconds: 3)
            let analyzer = LoudnessAnalyzer(cacheDirectory: cache)
            #expect(await analyzer.cached("brano-1") == nil)
            let item = EngineItem(id: "brano-1", url: url, albumID: "album-1")
            let first = try await analyzer.analyze(item)
            #expect(abs(try #require(first.integratedLUFS) + 14) < 0.2)
            #expect(first.albumID == "album-1")
            #expect(await analyzer.cached("brano-1") == first)
            #expect(FileManager.default.fileExists(atPath: cache.appendingPathComponent("loudness.json").path))

            // Un altro analizzatore sulla stessa cartella la ritrova senza rimisurare (il file audio non c'è più).
            try FileManager.default.removeItem(at: url)
            let second = LoudnessAnalyzer(cacheDirectory: cache)
            #expect(await second.cached("brano-1") == first)
            #expect(try await second.analyze(item) == first)

            // Una misura data da fuori (i tag del file, per esempio).
            let given = TrackAnalysis(integratedLUFS: -9, truePeakDB: -0.3, samplePeakDB: -0.5, leadingSilence: 0,
                                      trailingSilence: 0, duration: 200, albumID: "album-1")
            await second.store(given, for: "brano-2")
            let third = LoudnessAnalyzer(cacheDirectory: cache)
            #expect(await third.cached("brano-2") == given)

            // Il volume dell'album: media delle energie pesata sulle durate, picco più alto.
            let album = try #require(await third.albumLoudness(albumID: "album-1"))
            let expected = 10 * log10((pow(10, first.integratedLUFS! / 10) * first.duration + pow(10, -0.9) * 200) / (first.duration + 200))
            #expect(abs(album.lufs - expected) < 1e-9)
            #expect(album.truePeakDB == -0.3)
            #expect(await third.albumLoudness(albumID: "sconosciuto") == nil)

            await third.removeAll()
            #expect(await LoudnessAnalyzer(cacheDirectory: cache).cached("brano-1") == nil)
        }

        @Test func dueRichiesteInsiemeFannoUnaMisuraSola() async throws {
            let scratch = Scratch()
            let url = scratch.writeTone("tone.wav", frequency: 1000, dBFS: -18, seconds: 3)
            let analyzer = LoudnessAnalyzer(cacheDirectory: scratch.url("cache"))
            async let a = analyzer.analyze(url: url, key: "k")
            async let b = analyzer.analyze(url: url, key: "k")
            let (x, y) = try await (a, b)
            #expect(x == y)
        }

        @Test func unFileCheNonÈAudioDàErrore() async throws {
            let scratch = Scratch()
            let url = scratch.url("text.wav")
            try Data("niente audio qui".utf8).write(to: url)
            await #expect(throws: (any Error).self) { try await LoudnessAnalyzer.measure(fileURL: url) }
            await #expect(throws: (any Error).self) { try await LoudnessAnalyzer.measure(fileURL: scratch.url("missing.wav")) }
        }

        @Test func ilDecodificatoreRileggeQuelloCheÈStatoScritto() async throws {
            let scratch = Scratch()
            var noise = Noise(seed: 5)
            let left = noise.samples(10_000, amplitude: 0.5), right = noise.samples(10_000, amplitude: 0.5)
            let url = scratch.writeWav("noise.wav", channels: [left, right], sampleRate: 48_000)
            let decoded = try await AudioFileDecoder.decode(url)
            #expect(decoded.sampleRate == 48_000)
            #expect(decoded.channels == [left, right])
            #expect(decoded.frames == 10_000)
            #expect(abs(decoded.duration - 10_000 / 48_000) < 1e-9)
        }
    }
}
