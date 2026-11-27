import Foundation
#if os(macOS)
import CoreAudio
#else
import AVFoundation
#endif

/// L'elenco delle uscite audio e il loro ritardo, chiesti al sistema.
public enum OutputDeviceCatalog {
    #if os(macOS)
    /// Tutte le uscite che hanno almeno un canale.
    public static func devices() -> [OutputDevice] {
        let current = defaultDeviceID()
        return deviceIDs().compactMap { id in
            guard outputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? uid
            return OutputDevice(uid: uid, name: name, isDefault: id == current)
        }
    }

    /// L'identificativo dell'uscita di sistema in questo momento.
    public static func defaultDeviceUID() -> String? {
        guard let id = defaultDeviceID() else { return nil }
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    /// Il ritardo dell'uscita in secondi: quello del dispositivo, più il margine di sicurezza, più quello del suo flusso.
    /// `uid` vuoto vuol dire l'uscita di sistema. Zero se il sistema non lo dice.
    public static func latency(forUID uid: String?) -> TimeInterval {
        let id: AudioObjectID?
        if let uid, !uid.isEmpty {
            id = deviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
        } else {
            id = defaultDeviceID()
        }
        guard let id else { return 0 }
        let rate: Float64 = value(id, kAudioDevicePropertyNominalSampleRate, scope: kAudioObjectPropertyScopeGlobal) ?? 0
        guard rate > 0 else { return 0 }
        let device: UInt32 = value(id, kAudioDevicePropertyLatency, scope: kAudioObjectPropertyScopeOutput) ?? 0
        let safety: UInt32 = value(id, kAudioDevicePropertySafetyOffset, scope: kAudioObjectPropertyScopeOutput) ?? 0
        var stream: UInt32 = 0
        if let first = list(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput, as: AudioStreamID.self).first {
            stream = value(first, kAudioStreamPropertyLatency, scope: kAudioObjectPropertyScopeGlobal) ?? 0
        }
        return Double(device + safety + stream) / rate
    }

    static func deviceIDs() -> [AudioObjectID] {
        list(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, scope: kAudioObjectPropertyScopeGlobal, as: AudioObjectID.self)
    }

    static func defaultDeviceID() -> AudioObjectID? {
        let id: AudioObjectID? = value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        return id == kAudioObjectUnknown ? nil : id
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> T? {
        var addr = address(selector, scope)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let storage = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, storage) == noErr, Int(size) == MemoryLayout<T>.size else { return nil }
        return storage.pointee
    }

    private static func list<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, as: T.Type) -> [T] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(id, &addr), AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let storage = UnsafeMutablePointer<T>.allocate(capacity: max(count, 1))
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, storage) == noErr else { return [] }
        return Array(UnsafeBufferPointer(start: storage, count: Int(size) / MemoryLayout<T>.stride))
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector, kAudioObjectPropertyScopeGlobal)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var ref: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &ref) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0) }
        guard status == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    private static func outputChannels(_ id: AudioObjectID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(id, &addr), AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
    #else
    /// Su iOS l'uscita la sceglie il sistema: qui c'è solo quella in uso.
    public static func devices() -> [OutputDevice] {
        AVAudioSession.sharedInstance().currentRoute.outputs.map {
            OutputDevice(uid: $0.uid, name: $0.portName, isDefault: true)
        }
    }

    public static func defaultDeviceUID() -> String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.uid
    }

    public static func latency(forUID uid: String?) -> TimeInterval {
        AVAudioSession.sharedInstance().outputLatency
    }
    #endif
}

/// Avvisa quando cambia l'elenco delle uscite o quella di sistema.
final class OutputDeviceObserver: @unchecked Sendable {
    private let onChange: @Sendable () -> Void
    #if os(macOS)
    private let queue = DispatchQueue(label: "player.audio.devices")
    private var block: AudioObjectPropertyListenerBlock?
    private static let selectors: [AudioObjectPropertySelector] = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]
    #else
    private var token: NSObjectProtocol?
    #endif

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        #if os(macOS)
        let handler: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
        block = handler
        for selector in Self.selectors {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, handler)
        }
        #else
        token = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { _ in onChange() }
        #endif
    }

    deinit {
        #if os(macOS)
        if let block {
            for selector in Self.selectors {
                var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
            }
        }
        #else
        if let token { NotificationCenter.default.removeObserver(token) }
        #endif
    }
}
