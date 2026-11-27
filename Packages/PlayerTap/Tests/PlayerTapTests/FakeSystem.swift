import CoreAudio
import Darwin
import Foundation
@testable import PlayerTap

/// Una parentela finta: pid, chi ne risponde, quando è nato, come si chiama.
final class FakeLineage: ProcessLineage, @unchecked Sendable {
    struct Entry { var responsible: pid_t?; var start: TimeInterval?; var name: String? }
    var ownPID: pid_t
    var canTellResponsible: Bool
    var ownDisplayName: String?
    var entries: [pid_t: Entry] = [:]

    init(ownPID: pid_t = 500, canTellResponsible: Bool = true, ownDisplayName: String? = "Player", ownStart: TimeInterval = 1000, ownResponsible: pid_t? = nil) {
        self.ownPID = ownPID
        self.canTellResponsible = canTellResponsible
        self.ownDisplayName = ownDisplayName
        entries[ownPID] = Entry(responsible: ownResponsible ?? ownPID, start: ownStart, name: ownDisplayName)
    }

    func add(_ pid: pid_t, responsible: pid_t?, start: TimeInterval?, name: String? = nil) {
        entries[pid] = Entry(responsible: responsible, start: start, name: name)
    }

    func responsiblePID(of pid: pid_t) -> pid_t? { canTellResponsible ? entries[pid]?.responsible : nil }
    func startTime(of pid: pid_t) -> TimeInterval? { entries[pid]?.start }
    func executablePath(of pid: pid_t) -> String? { nil }
    func displayName(of pid: pid_t) -> String? { entries[pid]?.name }
}

/// Una lista dei processi finta, con l'avviso a comando.
final class FakeListing: AudioProcessListing, @unchecked Sendable {
    var list: [AudioProcess] = []
    var handlers: [() -> Void] = []

    func processes() -> [AudioProcess] { list }

    func observeList(_ onChange: @escaping @Sendable () -> Void) -> any TapObservation {
        handlers.append(onChange)
        return FakeObservation()
    }

    func fire() { for handler in handlers { handler() } }
}

final class FakeObservation: TapObservation, @unchecked Sendable {
    var cancelled = false
    func cancel() { cancelled = true }
}

func gpu(_ object: AudioObjectID, _ pid: pid_t) -> AudioProcess {
    AudioProcess(objectID: object, pid: pid, bundleID: "com.apple.WebKit.GPU", isRunningOutput: true, isRunning: true)
}
