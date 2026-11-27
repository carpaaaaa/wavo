// La prova a mano del percorso.
//
//   tapcheck                       elenca i processi audio (pid, identificativo, uscita accesa, chi ne risponde, se è nostro)
//                                  e il dispositivo d'uscita di serie. Non chiede nessun permesso.
//   tapcheck --presets             elenca i preset dell'equalizzatore
//   tapcheck --tap <pid>           ATTENZIONE: crea un tap vero sul processo <pid>, con l'aggregato e l'IOProc, per qualche
//                                  secondo, e stampa ogni secondo stato, contatori e livelli. macOS chiede il permesso
//                                  "Registrazione audio di sistema" per l'app che ha lanciato lo strumento (il terminale).
//     --preset <id>                il preset da usare (di serie piatto, equalizzatore acceso)
//     --seconds <n>                quanto dura (di serie 10, al massimo 120)
//     --preamp <dB>                guadagno prima dell'equalizzatore
//     --no-limiter                 limitatore spento
//     --allow-muted-rebuild        permette il ripiego "tap rifatto già muto" se il cambio dal vivo non funziona
//     --idle-after <s>             dopo <s> secondi dice al motore "il lettore non suona più": a quel punto si mette in
//                                  pausa la musica e si guarda se le chiamate continuano
//
// Le tre cose che la prima prova deve chiarire (vedi NOTES): se il muto dal vivo funziona ("mute strategy" e stato
// "active"), se le chiamate continuano a lettore fermo ("callbacks/s" dopo --idle-after e la pausa), quale buffer
// d'entrata porta il tap ("input buffers", "tap bytes", "signal/s"). Ctrl-C smonta tutto prima di uscire.

import CoreAudio
import Darwin
import Foundation
import PlayerDSP
import PlayerTap

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}
func flag(_ name: String) -> Bool { arguments.contains(name) }

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

func format(_ value: Float) -> String { String(format: "%6.1f", value) }

/// L'elenco: niente tap, niente permessi.
func listProcesses() {
    let lineage = SystemProcessLineage()
    let list = SystemAudioProcesses().processes().sorted { $0.pid < $1.pid }
    let ours = Set(TargetSelector(lineage: lineage).select(from: list).targets.map(\.pid))
    print("own pid \(lineage.ownPID), responsible \(lineage.responsiblePID(of: lineage.ownPID).map(String.init) ?? "?"), "
        + "responsibility lookup \(lineage.canTellResponsible ? "available" : "missing")")
    print(pad("object", 8) + pad("pid", 8) + pad("output", 8) + pad("running", 9) + pad("resp.", 8) + pad("ours", 6) + "bundle id / name")
    for p in list {
        let responsible = lineage.responsiblePID(of: p.pid).map(String.init) ?? "?"
        let name = lineage.displayName(of: p.pid) ?? ""
        print(pad("\(p.objectID)", 8) + pad("\(p.pid)", 8) + pad(p.isRunningOutput ? "yes" : "-", 8) + pad(p.isRunning ? "yes" : "-", 9)
            + pad(responsible, 8) + pad(ours.contains(p.pid) ? "yes" : "-", 6) + (p.bundleID ?? "?") + (name.isEmpty ? "" : "  (\(name))"))
    }
    if let output = SystemTapBackend().defaultOutputDevice() {
        print("default output: \(output.name) [\(output.uid)] at \(Int(output.nominalRate)) Hz")
    } else {
        print("default output: none")
    }
}

/// Quello che il motore racconta, tenuto per il filo principale.
final class Shared: @unchecked Sendable {
    private let lock = NSLock()
    private var report: EngineReport?
    func set(_ value: EngineReport) { lock.lock(); report = value; lock.unlock() }
    func get() -> EngineReport? { lock.lock(); defer { lock.unlock() }; return report }
}

func describe(_ state: EngineState) -> String {
    switch state {
    case .off: "off"
    case .waitingForPlayer: "waiting for the process to open audio"
    case .listening: "listening (original untouched)"
    case .retrying(let why): "retrying (\(why))"
    case .active: "ACTIVE (original muted, processed audio playing)"
    case .needsPermission: "needs permission (tap delivers only silence)"
    case .unavailable(let why): "unavailable (\(why))"
    }
}

func runTap(pid: pid_t) {
    let seconds = min(max(Double(option("--seconds") ?? "10") ?? 10, 1), 120)
    var settings = EQSettings(enabled: true)
    if let id = option("--preset") {
        guard let preset = EQPresetLibrary.preset(id: id) else {
            print("unknown preset \(id); see --presets")
            exit(1)
        }
        settings = settings.applying(preset)
    }
    let preamp = Float(option("--preamp") ?? "0") ?? 0
    let limiter = !flag("--no-limiter")
    var config = TapEngineConfig()
    config.allowMutedRebuild = flag("--allow-muted-rebuild")

    print("Tapping pid \(pid) for \(Int(seconds)) s, preset \(option("--preset") ?? "flat"), limiter \(limiter ? "on" : "off"), preamp \(preamp) dB.")
    print("Have audio playing in that process. macOS may ask for System Audio Recording permission for the terminal.")

    let queue = DispatchQueue(label: "tapcheck.engine")
    let shared = Shared()
    let select: @Sendable ([AudioProcess]) -> TargetSet = { list in
        TargetSet(targets: list.filter { $0.pid == pid }.map { TapTarget(objectID: $0.objectID, pid: $0.pid) }, method: .chosenByHand)
    }
    let engine = TapEngine(backend: SystemTapBackend(), listing: SystemAudioProcesses(), lineage: SystemProcessLineage(),
                           config: config, select: select,
                           clock: { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 },
                           wait: { usleep(useconds_t($0 * 1_000_000)) },
                           post: { queue.async(execute: $0) },
                           report: { report in
                               shared.set(report)
                               var line = "state: \(describe(report.state)), mute strategy: \(report.muteStrategy)"
                               if let info = report.pathInfo {
                                   let l = info.layout
                                   line += ", input buffers \(info.inputBufferCount), tap in buffer \(l.inputLeft.buffer)"
                                       + " (\(l.inputRight == nil ? "mono" : "stereo")), \(Int(l.inputRate)) Hz -> \(Int(l.outputRate)) Hz"
                                       + ", latency \(String(format: "%.1f", report.latency * 1000)) ms"
                               }
                               if let output = report.output { line += ", output \(output.name)" }
                               print(line)
                               if report.state == .needsPermission {
                                   print("The tap delivered only silence while audio was playing. Answer the permission prompt "
                                       + "(or allow the terminal in System Settings, Privacy & Security, System Audio Recording), then run again.")
                               }
                           })
    queue.sync {
        engine.setParameters(settings: settings, limiterEnabled: limiter, preampDB: preamp)
        engine.start()
        // per la prova a mano il processo sta già suonando
        engine.setPlaying(true)
    }

    let ticker = DispatchSource.makeTimerSource(queue: queue)
    ticker.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(10))
    ticker.setEventHandler { engine.tick() }
    ticker.resume()

    var meter: TapMeter?
    var meterRing: TapeRing?
    var previous = RenderStats()
    var lastPrint = Date()

    func finish(_ code: Int32) -> Never {
        ticker.cancel()
        queue.sync { engine.stop() }
        print("stopped; original audio restored.")
        exit(code)
    }

    // Ctrl-C: si smonta prima di uscire (in ogni caso tap e aggregato privati muoiono col processo)
    signal(SIGINT, SIG_IGN)
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    interrupt.setEventHandler { finish(130) }
    interrupt.resume()

    let started = Date()
    let end = started.addingTimeInterval(seconds)
    let idleAfter = option("--idle-after").flatMap(Double.init)
    var idleSent = false
    while Date() < end {
        if let idleAfter, !idleSent, Date().timeIntervalSince(started) >= idleAfter {
            idleSent = true
            queue.sync { engine.setPlaying(false) }
            print("now reporting 'not playing': pause the music and watch callbacks/s (it should stay above 0)")
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let report = shared.get()
        if let source = report?.meter, source.ring !== meterRing {
            meterRing = source.ring
            meter = TapMeter(sampleRate: source.sampleRate)
        }
        let elapsed = Date().timeIntervalSince(lastPrint)
        if let meter, let meterRing { meter.update(from: meterRing, elapsed: 0.1) }
        guard elapsed >= 1 else { continue }
        lastPrint = Date()
        guard let stats = queue.sync(execute: { engine.currentStats() }) else {
            print("no path yet: \(describe(report?.state ?? .off))")
            continue
        }
        if stats.callbacks < previous.callbacks { previous = RenderStats() }     // percorso rifatto: contatori da capo
        let perSecond = Double(stats.callbacks - previous.callbacks) / elapsed
        let signalPerSecond = Double(stats.signalCallbacks - previous.signalCallbacks) / elapsed
        previous = stats
        var line = String(format: "callbacks/s %5.0f  signal/s %5.0f  tap peak %@ dBFS  out gain %.2f",
                          perSecond, signalPerSecond, format(Decibels.fromLinear(stats.lastPeak)), stats.outputGain)
        line += "  in \(stats.inputFrames) / out \(stats.outputFrames) frames, input buffers \(stats.inputBuffers), tap bytes \(stats.tapBufferBytes)"
        if stats.missingInput > 0 || stats.frameMismatches > 0 || stats.overflows > 0 {
            line += "  missing \(stats.missingInput) mismatch \(stats.frameMismatches) overflow \(stats.overflows)"
        }
        if let meter {
            line += "  level L \(format(meter.levels.left.peakDB)) R \(format(meter.levels.right.peakDB)) dB"
        }
        print(line)
    }
    finish(0)
}

if flag("--help") || flag("-h") {
    print("usage: tapcheck [--presets] [--tap <pid> [--preset <id>] [--seconds <n>] [--preamp <dB>] [--no-limiter] "
        + "[--allow-muted-rebuild] [--idle-after <s>]]")
} else if flag("--presets") {
    for preset in EQPresetLibrary.all {
        print(pad(preset.id, 16) + pad(preset.name(for: "en"), 20) + preset.gains.map { String(format: "%+.0f", $0) }.joined(separator: " "))
    }
} else if let text = option("--tap") {
    guard let pid = pid_t(text), pid > 0 else {
        print("--tap wants a pid")
        exit(1)
    }
    runTap(pid: pid)
} else {
    listProcesses()
}
