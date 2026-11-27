import CoreAudio
import Foundation

/// Come si comporta il processo agganciato mentre il tap c'è.
public enum TapMute: Sendable, Equatable {
    /// Il processo suona come sempre, il tap ne riceve una copia.
    case unmuted
    /// Il processo non arriva all'hardware finché qualcuno legge il tap. Se smettiamo di leggere (IOProc fermo,
    /// processo chiuso) il sistema gli ridà voce da solo: per questo si usa questo e non il muto fisso.
    case mutedWhenTapped
}

/// Un tap creato: il suo oggetto e il suo identificativo (quello che va nella lista dell'aggregato).
public struct TapHandle: Sendable, Equatable {
    public var id: AudioObjectID
    public var uid: String

    public init(id: AudioObjectID, uid: String) {
        self.id = id
        self.uid = uid
    }
}

/// Il dispositivo d'uscita su cui si suona.
public struct OutputDevice: Sendable, Equatable {
    public var id: AudioObjectID
    public var uid: String
    public var name: String
    public var nominalRate: Double

    public init(id: AudioObjectID, uid: String, name: String, nominalRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.nominalRate = nominalRate
    }
}

/// Quello che si sa di un percorso appena costruito.
public struct PathInfo: Sendable, Equatable {
    public var layout: IOLayout
    /// Il ritardo del lato di cattura (tap, entrata dell'aggregato, un giro di buffer), in secondi.
    public var captureLatency: Double
    /// Quanti buffer d'entrata ha l'aggregato (per la prima prova a mano).
    public var inputBufferCount: Int

    public init(layout: IOLayout, captureLatency: Double, inputBufferCount: Int) {
        self.layout = layout
        self.captureLatency = captureLatency
        self.inputBufferCount = inputBufferCount
    }
}

/// L'IOProc registrato su un aggregato.
public struct IOProcHandle: @unchecked Sendable {
    public var aggregate: AudioObjectID
    public var procID: AudioDeviceIOProcID?
    /// Il renderer trattenuto per il sistema: si lascia andare dopo aver distrutto l'IOProc.
    public var context: UnsafeMutableRawPointer?

    public init(aggregate: AudioObjectID, procID: AudioDeviceIOProcID?, context: UnsafeMutableRawPointer?) {
        self.aggregate = aggregate
        self.procID = procID
        self.context = context
    }
}

/// Qualcosa è cambiato sotto i piedi del percorso: va rifatto.
public enum PathChange: Sendable, Equatable {
    case defaultOutputChanged
    case serviceRestarted
    case sampleRateChanged
    case deviceDied
    case tapFormatChanged
    /// I flussi del dispositivo sono cambiati (canali, disposizione).
    case streamsChanged
}

public struct BackendError: Error, Sendable, Equatable {
    /// Il passo che non è riuscito, in parole.
    public var step: String
    public var status: OSStatus
    /// Vero se riprovare non serve (per esempio un formato che non si sa trattare).
    public var permanent: Bool

    public init(step: String, status: OSStatus = 0, permanent: Bool = false) {
        self.step = step
        self.status = status
        self.permanent = permanent
    }

    public var reason: String { status == 0 ? step : "\(step) (\(status))" }
}

/// La parte che parla con Core Audio, dietro un protocollo: così tutto quello che le sta intorno si prova
/// con una versione finta. La versione vera è `SystemTapBackend`.
///
/// I metodi `destroy…` e `stop…` non lanciano: si tentano sempre tutti, e dicono solo se sono riusciti.
public protocol TapBackend: AnyObject, Sendable {
    func defaultOutputDevice() -> OutputDevice?
    func createTap(processes: [AudioObjectID], mute: TapMute) throws(BackendError) -> TapHandle
    /// Cambia il comportamento del tap vivo e lo rilegge: vero solo se la rilettura dice quello chiesto.
    func setMute(_ mute: TapMute, tap: TapHandle) -> Bool
    func destroyTap(_ tap: TapHandle) -> Bool
    func createAggregate(tap: TapHandle, output: OutputDevice) throws(BackendError) -> AudioObjectID
    func destroyAggregate(_ aggregate: AudioObjectID) -> Bool
    func describePath(aggregate: AudioObjectID, tap: TapHandle, output: OutputDevice) throws(BackendError) -> PathInfo
    func createIOProc(aggregate: AudioObjectID, renderer: TapRenderer) throws(BackendError) -> IOProcHandle
    func destroyIOProc(_ handle: IOProcHandle) -> Bool
    func startIO(_ handle: IOProcHandle) throws(BackendError)
    func stopIO(_ handle: IOProcHandle) -> Bool
    /// Cambi del sistema: uscita di serie, servizio audio ripartito.
    func observeSystem(_ onChange: @escaping @Sendable (PathChange) -> Void) -> any TapObservation
    /// Cambi di un percorso: frequenza del dispositivo, dispositivo sparito, formato del tap.
    func observePath(aggregate: AudioObjectID, tap: TapHandle, output: OutputDevice,
                     _ onChange: @escaping @Sendable (PathChange) -> Void) -> any TapObservation
}
