import Foundation
import PlayerAudio
import PlayerDSP

// Un controllo a mano: suona un file o un indirizzo per qualche secondo con un preset e stampa i livelli.
// Fa rumore davvero (a meno di --volume 0): è fatto per l'orecchio, non per le prove automatiche.
//
//   swift run playcheck <file o indirizzo> [--seconds 10] [--preset bass_boost] [--volume 0.5]
//                       [--normalize off|quiet|normal|loud] [--next <file o indirizzo>] [--crossfade 4]
//                       [--header "Nome: valore"] [--seek 30] [--presets]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func location(_ text: String) -> URL {
    if let url = URL(string: text), let scheme = url.scheme, scheme.hasPrefix("http") { return url }
    return URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
}

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--presets") {
    for preset in EQPresetLibrary.all {
        print(preset.id.padding(toLength: 16, withPad: " ", startingAt: 0), preset.name(for: "en"), preset.gains.map { String(format: "%+.1f", $0) }.joined(separator: " "))
    }
    exit(0)
}
guard let first = arguments.first, !first.hasPrefix("--") else {
    fail("usage: playcheck <file or url> [--seconds N] [--preset id] [--volume 0...1] [--normalize off|quiet|normal|loud] [--next <file or url>] [--crossfade s] [--header \"Name: value\"] [--seek s] [--presets]")
}
arguments.removeFirst()

var seconds = 10.0
var volume: Float = 0.5
var settings = AudioSettings()
var headers: [String: String] = [:]
var nextLocation: String?
var seekTo: Double?
var index = 0
while index < arguments.count {
    let flag = arguments[index]
    guard index + 1 < arguments.count else { fail("missing value for \(flag)") }
    let value = arguments[index + 1]
    switch flag {
    case "--seconds": seconds = Double(value) ?? seconds
    case "--volume": volume = Float(value) ?? volume
    case "--preset":
        guard let preset = EQPresetLibrary.preset(id: value) else { fail("unknown preset \(value); try --presets") }
        settings.eq = settings.eq.applying(preset)
    case "--normalize":
        guard let target = NormalizationTarget(rawValue: value) else { fail("unknown normalization \(value)") }
        settings.normalization = target
    case "--crossfade": settings.crossfadeSeconds = Double(value) ?? 0
    case "--next": nextLocation = value
    case "--seek": seekTo = Double(value)
    case "--header":
        let parts = value.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2 { headers[parts[0]] = parts[1] }
    default: fail("unknown option \(flag)")
    }
    index += 2
}

let engine = AudioEngine(settings: settings)
engine.volume = volume
engine.isMeteringEnabled = true
engine.loudnessAnalysis = .localFiles
engine.onTransition = { from, to in print("-> transition from \(from?.id ?? "nothing") to \(to.id)") }
engine.onItemEnded = { print("-> ended \($0.id)") }
engine.onNeedsNext = { print("-> needs the next item after \($0.id)") }

let item = EngineItem(id: first, url: location(first), headers: headers)
engine.load(item, autoplay: true)
if let nextLocation {
    engine.prepareNext(EngineItem(id: nextLocation, url: location(nextLocation), headers: headers))
}

let frequencies = SpectrumAnalyzer(sampleRate: 48_000).bandFrequencies
let started = Date()
var sought = false
while Date().timeIntervalSince(started) < seconds {
    try? await Task.sleep(nanoseconds: 500_000_000)
    if case .failed(let why) = engine.state { fail("failed: \(why)") }
    if let seekTo, !sought, engine.state == .playing {
        sought = true
        engine.seek(to: seekTo)
    }
    let levels = engine.levels
    let spectrum = engine.spectrum
    var strongest = "-"
    if let top = spectrum.indices.max(by: { spectrum[$0] < spectrum[$1] }), spectrum[top] > -100 {
        strongest = String(format: "%.0f Hz %.1f dB", frequencies[min(top, frequencies.count - 1)], spectrum[top])
    }
    print(String(format: "%@  %6.2f / %6.2f s  L peak %6.1f rms %6.1f  R peak %6.1f rms %6.1f  gain %+5.1f dB  top %@",
                 "\(engine.state)".padding(toLength: 10, withPad: " ", startingAt: 0), engine.livePosition, engine.duration,
                 levels.left.peakDB, levels.left.rmsDB, levels.right.peakDB, levels.right.rmsDB,
                 engine.currentNormalizationGainDB, strongest))
    if engine.state == .ended { break }
}
engine.shutdown()
// Il tempo di sfumare prima di uscire.
try? await Task.sleep(nanoseconds: 100_000_000)
