import AVFoundation
import Foundation
import Testing
@testable import PlayerAudio
@testable import PlayerDSP

/// Una cartella di passaggio per i file generati dalle prove, cancellata alla fine.
final class Scratch: @unchecked Sendable {
    let directory: URL

    init() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("player-audio-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    /// Scrive un WAV in virgola mobile a 32 bit: quello che si scrive è quello che il lettore rilegge, al bit.
    @discardableResult
    func writeWav(_ name: String, channels: [[Float]], sampleRate: Double) -> URL {
        let url = url(name)
        let frames = channels[0].count
        let count = channels.count
        let bytes = frames * count * 4
        var data = Data(capacity: 44 + bytes)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + bytes)); data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(3); u16(UInt16(count)); u32(UInt32(sampleRate))
        u32(UInt32(sampleRate) * UInt32(count) * 4); u16(UInt16(count * 4)); u16(32)
        data.append(contentsOf: Array("data".utf8)); u32(UInt32(bytes))
        var interleaved = [Float](repeating: 0, count: frames * count)
        for c in 0..<count { for i in 0..<frames { interleaved[i * count + c] = channels[c][i] } }
        interleaved.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: bytes)) }
        try! data.write(to: url)
        return url
    }

    /// Un tono uguale sui due canali.
    @discardableResult
    func writeTone(_ name: String, frequency: Double, dBFS: Double, seconds: Double, sampleRate: Double = 44_100, channels: Int = 2) -> URL {
        let tone = sine(frequency: frequency, amplitude: pow(10, dBFS / 20), sampleRate: sampleRate, frames: Int(seconds * sampleRate))
        return writeWav(name, channels: [[Float]](repeating: tone, count: channels), sampleRate: sampleRate)
    }
}

func sine(frequency: Double, amplitude: Double, sampleRate: Double, frames: Int, phase: Double = 0) -> [Float] {
    (0..<frames).map { Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / sampleRate + phase)) }
}

func decibels(_ linear: Double) -> Double { 20 * log10(max(linear, 1e-30)) }

func rms(_ x: ArraySlice<Float>) -> Double {
    guard !x.isEmpty else { return 0 }
    return (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
}

/// L'ampiezza della componente a `frequency` in un tratto.
func amplitude(of x: ArraySlice<Float>, frequency: Double, sampleRate: Double) -> Double {
    var re = 0.0, im = 0.0
    for (i, v) in x.enumerated() {
        let a = 2 * Double.pi * frequency * Double(i) / sampleRate
        re += Double(v) * cos(a)
        im += Double(v) * sin(a)
    }
    return 2 * (re * re + im * im).squareRoot() / Double(max(x.count, 1))
}

/// Aspetta che una condizione diventi vera, guardando ogni 5 ms. Falso se scade il tempo.
@MainActor
func waitUntil(timeout: TimeInterval, _ condition: @MainActor () -> Bool) async -> Bool {
    let start = Date()
    while !condition() {
        if Date().timeIntervalSince(start) > timeout { return false }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return true
}

@MainActor
func pause(_ seconds: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// Le prove col lettore vero, e quelle che tengono occupato il processore, stanno qui dentro e girano una alla
/// volta: quelle col lettore misurano tempi, e più lettori insieme o il processore occupato li sposterebbero.
@MainActor
@Suite(.serialized)
struct OneAtATime {}

/// Un motore muto con il registratore acceso su tutti e due i deck.
@MainActor
final class Rig {
    let engine: AudioEngine
    let scratch = Scratch()
    private(set) var captures: [[TapCapture]] = [[], []]
    private(set) var events: [AudioEngineEvent] = []

    init(settings: AudioSettings = AudioSettings(normalization: .off)) {
        let analyzer = LoudnessAnalyzer(cacheDirectory: scratch.url("cache"))
        engine = AudioEngine(settings: settings, analyzer: analyzer)
        // Le prove non devono far rumore: il tap lavora prima del volume, quindi a volume zero elabora lo stesso.
        engine.volume = 0
        engine.loudnessAnalysis = .never
        for (index, deck) in engine.decks.enumerated() {
            deck.captureFactory = { [weak self] in
                let capture = TapCapture(capacityFrames: 44_100 * 30)
                self?.captures[index].append(capture)
                return capture
            }
        }
        engine.onItemEnded = { [weak self] in self?.events.append(.itemEnded($0)) }
        engine.onTransition = { [weak self] in self?.events.append(.transition(from: $0, to: $1)) }
        engine.onNeedsNext = { [weak self] in self?.events.append(.needsNext(after: $0)) }
    }

    func item(_ name: String, id: String? = nil, album: String? = nil, lufs: Double? = nil) -> EngineItem {
        EngineItem(id: id ?? name, url: scratch.url(name), loudnessLUFS: lufs, albumID: album)
    }

    /// Il registratore del brano con questo identificativo: i deck si alternano, quindi si cerca per ordine di carico.
    func capture(deck: Int, load: Int = 0) -> TapCapture? {
        captures[deck].indices.contains(load) ? captures[deck][load] : nil
    }

    var transitions: [AudioEngineEvent] { events.filter { if case .transition = $0 { return true } else { return false } } }
    var endings: [AudioEngineEvent] { events.filter { if case .itemEnded = $0 { return true } else { return false } } }
}
