import CoreAudio
import Darwin
import Foundation

/// Un processo da agganciare: il suo oggetto audio e il suo pid.
public struct TapTarget: Sendable, Equatable, Hashable {
    public var objectID: AudioObjectID
    public var pid: pid_t

    public init(objectID: AudioObjectID, pid: pid_t) {
        self.objectID = objectID
        self.pid = pid
    }
}

/// Come si è capito che un aiutante è nostro.
public enum OwnershipMethod: Sendable, Equatable {
    /// Il sistema dice chi risponde del processo: il modo sicuro.
    case responsibleProcess
    /// Ripiego: il nome mostrato dal sistema comincia col nostro, e il processo è nato dopo di noi.
    case displayName
    /// Non c'è modo di saperlo: non si aggancia niente.
    case unavailable
    /// Scelto a mano (solo la prova a mano `tapcheck`).
    case chosenByHand
}

/// Gli aiutanti da agganciare, in ordine fisso: due insiemi uguali vogliono dire "niente da rifare".
public struct TargetSet: Sendable, Equatable {
    public var targets: [TapTarget]
    public var method: OwnershipMethod

    public init(targets: [TapTarget], method: OwnershipMethod) {
        self.targets = targets.sorted { ($0.objectID, $0.pid) < ($1.objectID, $1.pid) }
        self.method = method
    }

    public static let empty = TargetSet(targets: [], method: .unavailable)

    public var isEmpty: Bool { targets.isEmpty }
    public var objectIDs: [AudioObjectID] { targets.map(\.objectID) }
}

/// Sceglie, fra i processi audio, gli aiutanti di WebKit che lavorano per noi.
///
/// L'audio delle viste web lo rende l'aiutante "Graphics and Media" di WebKit, uno per app e con lo stesso
/// identificativo per tutte (`com.apple.WebKit.GPU`): l'identificativo da solo non basta, quello di un browser
/// aperto accanto sarebbe identico. Si guarda chi risponde del processo (vedi NOTES, osservazione).
public struct TargetSelector: Sendable {
    /// Gli aiutanti di WebKit hanno tutti questo prefisso.
    public static let helperPrefix = "com.apple.WebKit."

    public let lineage: any ProcessLineage

    public init(lineage: any ProcessLineage) {
        self.lineage = lineage
    }

    public func select(from processes: [AudioProcess]) -> TargetSet {
        let own = lineage.ownPID
        // mai noi stessi: agganciare il nostro processo vorrebbe dire ascoltare (e zittire) la nostra uscita
        let candidates = processes.filter { $0.pid != own && $0.pid > 0 && ($0.bundleID?.hasPrefix(Self.helperPrefix) ?? false) }
        let ownStart = lineage.startTime(of: own)

        func startedAfterUs(_ pid: pid_t) -> Bool {
            guard let ownStart, let start = lineage.startTime(of: pid) else { return false }
            return start >= ownStart
        }

        if lineage.canTellResponsible {
            // Un'app aperta normalmente risponde di sé. Uno strumento lanciato da un'altra app (terminale,
            // ambiente di sviluppo) no: i suoi aiutanti rispondono a quell'app. Solo in quel caso si accetta
            // anche lei, e solo per aiutanti nati dopo di noi, così i suoi aiutanti di prima restano fuori.
            let ownResponsible = lineage.responsiblePID(of: own)
            let borrowed = ownResponsible.flatMap { $0 != own ? $0 : nil }
            let chosen = candidates.filter { process in
                guard let responsible = lineage.responsiblePID(of: process.pid) else { return false }
                if responsible == own { return true }
                if let borrowed, responsible == borrowed { return startedAfterUs(process.pid) }
                return false
            }
            return TargetSet(targets: chosen.map { TapTarget(objectID: $0.objectID, pid: $0.pid) }, method: .responsibleProcess)
        }

        // Ripiego, più debole: due app con nomi che cominciano uguale si confondono, e la parte dopo il nome
        // cambia con la lingua del sistema. Per questo si guarda solo l'inizio e si chiede la nascita dopo di noi.
        if let name = lineage.ownDisplayName, !name.isEmpty {
            let prefix = name + " "
            let chosen = candidates.filter { process in
                guard let shown = lineage.displayName(of: process.pid), shown.hasPrefix(prefix) else { return false }
                return startedAfterUs(process.pid)
            }
            return TargetSet(targets: chosen.map { TapTarget(objectID: $0.objectID, pid: $0.pid) }, method: .displayName)
        }
        return .empty
    }
}

/// Segue gli aiutanti: rilegge la lista dei processi e dice se l'insieme scelto è cambiato.
/// Un aiutante che muore e rinasce ha un pid e un oggetto nuovi: per il tap è un bersaglio diverso.
///
/// Va usato da una coda sola (quella del motore): l'avviso del sistema dice solo "qualcosa è cambiato",
/// la rilettura la fa chi lo riceve.
public final class TapTargets: @unchecked Sendable {
    public let listing: any AudioProcessListing
    private let select: @Sendable ([AudioProcess]) -> TargetSet
    public private(set) var current = TargetSet.empty

    public init(listing: any AudioProcessListing, lineage: any ProcessLineage) {
        self.listing = listing
        let selector = TargetSelector(lineage: lineage)
        select = { selector.select(from: $0) }
    }

    /// Con una scelta propria al posto di quella di serie (per la prova a mano su un pid qualsiasi).
    public init(listing: any AudioProcessListing, select: @escaping @Sendable ([AudioProcess]) -> TargetSet) {
        self.listing = listing
        self.select = select
    }

    /// Rilegge. Torna il nuovo insieme solo se è diverso da quello di prima.
    @discardableResult
    public func refresh() -> TargetSet? {
        let next = select(listing.processes())
        // conta solo chi si aggancia: il modo con cui lo si è capito non è un motivo per rifare il tap
        let changed = next.targets != current.targets
        current = next
        return changed ? next : nil
    }

    /// Avvisa quando la lista dei processi audio cambia. Le notifiche arrivano su una coda del sistema.
    public func observe(_ onChange: @escaping @Sendable () -> Void) -> any TapObservation {
        listing.observeList(onChange)
    }
}
