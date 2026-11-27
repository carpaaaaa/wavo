import Foundation
import PlayerTap

// provvisorio: solo l'elenco, il resto arriva dopo
let lineage = SystemProcessLineage()
for process in SystemAudioProcesses().processes().sorted(by: { $0.pid < $1.pid }) {
    let responsible = lineage.responsiblePID(of: process.pid).map(String.init) ?? "?"
    print("\(process.objectID)\t\(process.pid)\t\(process.isRunningOutput ? "out" : "-")\t\(responsible)\t\(process.bundleID ?? "?")")
}
