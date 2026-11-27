import AppKit
import CoreAudio
import Darwin
import Foundation

/// Un processo come lo vede il sistema audio: ogni programma che ha aperto un'uscita o un'entrata ne ha uno.
public struct AudioProcess: Sendable, Equatable, Hashable, Identifiable {
    /// Il numero dell'oggetto nel sistema audio: è questo che si dà a un tap.
    public var objectID: UInt32
    public var pid: pid_t
    public var bundleID: String?
    /// Vero se in questo momento ha un'uscita accesa. Non dice se dentro c'è suono: l'aiutante di WebKit
    /// la tiene accesa anche a lettore fermo (osservato su macOS 27, vedi NOTES).
    public var isRunningOutput: Bool
    public var isRunning: Bool

    public var id: UInt32 { objectID }

    public init(objectID: UInt32, pid: pid_t, bundleID: String?, isRunningOutput: Bool = false, isRunning: Bool = false) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningOutput = isRunningOutput
        self.isRunning = isRunning
    }
}

/// Qualcosa da tenere in mano finché si vuole essere avvisati.
public protocol TapObservation: AnyObject, Sendable {
    func cancel()
}

/// Chi sa elencare i processi audio. Elencare non chiede nessun permesso.
public protocol AudioProcessListing: Sendable {
    func processes() -> [AudioProcess]
    /// Avvisa quando la lista cambia (un processo nasce o muore). Si smette con `cancel()`.
    func observeList(_ onChange: @escaping @Sendable () -> Void) -> any TapObservation
}

/// Chi sa dire di chi è un processo.
public protocol ProcessLineage: Sendable {
    var ownPID: pid_t { get }
    /// Vero se il sistema sa dire chi risponde di un processo (vedi `responsiblePID`).
    var canTellResponsible: Bool { get }
    /// Il processo che risponde di `pid` davanti al sistema (per un aiutante di WebKit è l'app che lo usa).
    /// `nil` se il sistema non lo sa dire.
    func responsiblePID(of pid: pid_t) -> pid_t?
    /// Quando è partito, in secondi dal 1970.
    func startTime(of pid: pid_t) -> TimeInterval?
    func executablePath(of pid: pid_t) -> String?
    /// Il nome che il sistema mostra per il processo. Per gli aiutanti di WebKit è "<nome dell'app> Graphics and Media".
    func displayName(of pid: pid_t) -> String?
    /// Il nostro nome come lo mostra il sistema.
    var ownDisplayName: String? { get }
}

// MARK: Le versioni vere

/// La lista vera, letta dal sistema audio.
public struct SystemAudioProcesses: AudioProcessListing {
    public init() {}

    public func processes() -> [AudioProcess] {
        let ids = HAL.list(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, filler: AudioObjectID(0))
        var out: [AudioProcess] = []
        out.reserveCapacity(ids.count)
        for id in ids {
            let (status, pid) = HAL.value(id, kAudioProcessPropertyPID, start: pid_t(-1))
            // un processo morto fra la lista e la lettura: si salta
            guard status == noErr, pid > 0 else { continue }
            let running = HAL.value(id, kAudioProcessPropertyIsRunning, start: UInt32(0)).1 != 0
            let output = HAL.value(id, kAudioProcessPropertyIsRunningOutput, start: UInt32(0)).1 != 0
            out.append(AudioProcess(objectID: id, pid: pid, bundleID: HAL.string(id, kAudioProcessPropertyBundleID),
                                    isRunningOutput: output, isRunning: running))
        }
        return out
    }

    public func observeList(_ onChange: @escaping @Sendable () -> Void) -> any TapObservation {
        SystemObservation(listeners: [
            HALListener(object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyProcessObjectList,
                        queue: SystemObservation.queue, onChange),
            // se il servizio audio riparte, tutti i numeri cambiano: si rilegge da capo
            HALListener(object: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyServiceRestarted,
                        queue: SystemObservation.queue, onChange),
        ])
    }

    /// L'oggetto audio di un processo dato il suo pid. `nil` se quel processo non ha mai aperto l'audio.
    public static func object(forPID pid: pid_t) -> UInt32? {
        let (status, id) = HAL.value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyTranslatePIDToProcessObject,
                                     qualifier: pid, start: AudioObjectID(kAudioObjectUnknown))
        // per un pid sconosciuto non c'è errore: torna l'oggetto "sconosciuto"
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }
}

final class SystemObservation: TapObservation, @unchecked Sendable {
    static let queue = DispatchQueue(label: "player-tap.listeners")
    // si tocca solo da chi crea e da `cancel`, mai insieme: lo garantisce chi la usa (la coda del motore)
    private var listeners: [HALListener]

    init(listeners: [HALListener]) { self.listeners = listeners }

    func cancel() {
        for listener in listeners { listener.cancel() }
        listeners.removeAll()
    }

    deinit { cancel() }
}

/// La parentela vera dei processi.
public struct SystemProcessLineage: ProcessLineage {
    public init() {}

    public var ownPID: pid_t { getpid() }

    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t

    /// La funzione che dice chi risponde di un processo non sta nelle intestazioni pubbliche:
    /// la si cerca per nome e la si usa solo se c'è. Se un giorno sparisce si passa alla regola di ripiego.
    private static let responsible: ResponsibleFunction? = {
        // RTLD_DEFAULT: cerca in tutto quello che è già caricato
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFunction.self)
    }()

    /// Vero se su questo sistema la funzione c'è.
    public static var canTellResponsible: Bool { responsible != nil }
    public var canTellResponsible: Bool { Self.canTellResponsible }

    public func responsiblePID(of pid: pid_t) -> pid_t? {
        guard let function = Self.responsible else { return nil }
        let answer = function(pid)
        return answer > 0 ? answer : nil
    }

    public func startTime(of pid: pid_t) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
    }

    public func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public func displayName(of pid: pid_t) -> String? {
        NSRunningApplication(processIdentifier: pid)?.localizedName
    }

    public var ownDisplayName: String? {
        NSRunningApplication.current.localizedName ?? ProcessInfo.processInfo.processName
    }
}
