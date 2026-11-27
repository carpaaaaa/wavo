// L'osservazione: una piastra del lettore web, muta e fuori schermo, e mentre suona l'elenco dei processi audio.
// Serve a sapere quale processo rende l'audio delle viste web e come riconoscere che è nostro.
//
// Niente si vede (finestra senza bordo lontana dallo schermo), niente si sente (la piastra sta a -100 dB),
// un solo caricamento di pagina, pochi secondi di ascolto, e il processo esce da solo. Elencare i processi audio
// non chiede permessi; qui non si crea nessun tap.
//
//   observe [--video <id>] [--seconds <n>]

import AppKit
import CoreAudio
import Darwin
import Foundation
import PlayerTap
import PlayerWeb
import WebKit

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

let lineage = SystemProcessLineage()
let ownPID = getpid()
let ownResponsible = lineage.responsiblePID(of: ownPID)

func parentPID(_ pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return pid_t(info.pbi_ppid)
}

func shortName(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 256)
    guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

@MainActor func describe(pid: pid_t) -> [String: Any] {
    var out: [String: Any] = ["pid": pid]
    out["path"] = lineage.executablePath(of: pid) ?? NSNull()
    out["name"] = shortName(pid) ?? NSNull()
    out["ppid"] = parentPID(pid).map { Int($0) } ?? NSNull()
    let responsible = lineage.responsiblePID(of: pid)
    out["responsible"] = responsible.map { Int($0) } ?? NSNull()
    out["responsibleIsUs"] = responsible == ownPID
    out["responsibleMatchesOurs"] = responsible != nil && responsible == ownResponsible
    if let start = lineage.startTime(of: pid) { out["start"] = (start * 1000).rounded() / 1000 }
    if let app = NSRunningApplication(processIdentifier: pid) {
        out["lsName"] = app.localizedName ?? NSNull()
        out["lsBundle"] = app.bundleIdentifier ?? NSNull()
    }
    return out
}

/// L'elenco dei processi audio, con i dati di parentela di ognuno.
@MainActor func audioSnapshot(_ label: String) -> [String: Any] {
    let list = SystemAudioProcesses().processes().sorted { $0.pid < $1.pid }
    let rows: [[String: Any]] = list.map { p in
        var row = describe(pid: p.pid)
        row["object"] = Int(p.objectID)
        row["bundleID"] = p.bundleID ?? NSNull()
        row["running"] = p.isRunning
        row["runningOutput"] = p.isRunningOutput
        return row
    }
    return ["label": label, "t": (Date().timeIntervalSince(started) * 10).rounded() / 10, "processes": rows]
}

/// Tutti i processi di WebKit della macchina, anche quelli che non hanno mai aperto l'audio (altri browser compresi).
@MainActor func webKitHelpers() -> [[String: Any]] {
    let count = proc_listallpids(nil, 0)
    guard count > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(count) * 2)
    let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    var out: [[String: Any]] = []
    for pid in pids.prefix(Int(max(got, 0))) where pid > 0 {
        guard let path = lineage.executablePath(of: pid), path.contains("WebKit.framework") || path.contains("com.apple.WebKit") else { continue }
        var row = describe(pid: pid)
        row["audioObject"] = SystemAudioProcesses.object(forPID: pid).map { Int($0) } ?? NSNull()
        out.append(row)
    }
    return out.sorted { ($0["pid"] as? Int32 ?? 0) < ($1["pid"] as? Int32 ?? 0) }
}

func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

let app = NSApplication.shared
// niente icona nel Dock, niente attivazione
app.setActivationPolicy(.accessory)
let started = Date()
var facts: [String: Any] = [:]

@MainActor func finish(_ code: Int32) -> Never {
    facts["elapsedSeconds"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
    facts["appActiveAtEnd"] = NSApp.isActive
    if let data = try? JSONSerialization.data(withJSONObject: facts, options: [.prettyPrinted, .sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    exit(code)
}

// il tempo massimo: qualunque cosa succeda il processo esce
DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
    MainActor.assumeIsolated {
        facts["timedOut"] = true
        finish(2)
    }
}

Task { @MainActor in
    var own: [String: Any] = ["pid": ownPID, "responsibleFunctionPresent": SystemProcessLineage.canTellResponsible]
    own["responsible"] = ownResponsible.map { Int($0) } ?? NSNull()
    own["bundleID"] = Bundle.main.bundleIdentifier ?? NSNull()
    facts["own"] = own
    var snapshots: [[String: Any]] = [audioSnapshot("before deck")]
    let helpersBefore = Set(webKitHelpers().compactMap { $0["pid"] as? Int32 })

    let rules = FileManager.default.temporaryDirectory.appendingPathComponent("observe-rules-\(ownPID)")
    try? FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
    let deck = WebDeck(name: "observe", dataStore: .nonPersistent(),
                       configuration: WebDeck.Configuration(blockAds: true, silent: true, ruleListDirectory: rules))

    // un solo caricamento: la pagina arriva insieme al brano
    let t0 = Date()
    let state = await deck.load(videoID: option("--video") ?? "BSTsnWoslP4", autoplay: true)
    facts["load"] = ["state": "\(state)", "seconds": (Date().timeIntervalSince(t0) * 10).rounded() / 10]
    snapshots.append(audioSnapshot("just after load returned (\(deck.state))"))

    let seconds = min(Double(option("--seconds") ?? "6") ?? 6, 10)
    var waited = 0.0
    while waited < seconds {
        await pause(1.5)
        waited += 1.5
        snapshots.append(audioSnapshot("playing +\(waited)s (\(deck.state))"))
    }
    let helpersDuring = webKitHelpers()

    deck.pause()
    var sincePause = 0.0
    for step in [0.5, 0.5, 1.0, 1.0] {
        await pause(step)
        sincePause += step
        snapshots.append(audioSnapshot("paused +\(sincePause)s (\(deck.state))"))
    }
    deck.invalidate()
    await pause(1)
    snapshots.append(audioSnapshot("after invalidate"))

    facts["snapshots"] = snapshots
    facts["webKitHelpersWhilePlaying"] = helpersDuring
    facts["newWebKitHelperPIDs"] = helpersDuring.compactMap { $0["pid"] as? Int32 }.filter { !helpersBefore.contains($0) }
    // `finish` non torna: la cartella delle regole si toglie prima
    try? FileManager.default.removeItem(at: rules)
    finish(0)
}

app.run()
