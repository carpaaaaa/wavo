import CoreAudio
import Foundation

/// Le letture e scritture di proprietà del sistema audio, una volta sola e tutte uguali.
/// Niente di tutto questo gira sul thread audio.
enum HAL {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var a = address(selector, scope: scope)
        return AudioObjectHasProperty(object, &a)
    }

    /// Un valore semplice (numero, struttura di soli numeri).
    static func value<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                          start: T) -> (OSStatus, T) {
        var a = address(selector, scope: scope)
        var out = start
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &out) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        return (status, out)
    }

    /// Come `value`, ma con un qualificatore (per esempio il pid da tradurre in oggetto).
    static func value<T: BitwiseCopyable, Q: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                                              qualifier: Q, start: T) -> (OSStatus, T) {
        var a = address(selector)
        var out = start
        var q = qualifier
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &out) { pointer in
            withUnsafePointer(to: &q) { AudioObjectGetPropertyData(object, &a, UInt32(MemoryLayout<Q>.size), $0, &size, pointer) }
        }
        return (status, out)
    }

    static func set<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: T) -> OSStatus {
        var a = address(selector, scope: scope)
        var v = value
        return withUnsafePointer(to: &v) { AudioObjectSetPropertyData(object, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0) }
    }

    /// Una lista di valori semplici: prima si chiede quanto è lunga, poi la si legge.
    static func list<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, filler: T) -> [T] {
        var a = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        var out = [T](repeating: filler, count: count)
        let status = out.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0.baseAddress!) }
        guard status == noErr else { return [] }
        // la lista può essersi accorciata fra le due chiamate
        return Array(out.prefix(Int(size) / MemoryLayout<T>.stride))
    }

    /// Una stringa. Il sistema la consegna già trattenuta: qui la si prende in carico.
    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var a = address(selector, scope: scope)
        var out: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &out) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        guard status == noErr, let out else { return nil }
        return out.takeRetainedValue() as String
    }

    /// Quanti canali ha ogni buffer che l'IOProc riceve, in entrata o in uscita: un buffer per flusso.
    static func streamChannels(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> [Int] {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<UInt32>.size) else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, raw) == noErr else { return [] }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.map { Int($0.mNumberChannels) }
    }

    /// Quanti canali ha un dispositivo in uscita, flusso per flusso.
    static func outputStreamChannels(_ device: AudioObjectID) -> [Int] {
        streamChannels(device, scope: kAudioObjectPropertyScopeOutput)
    }
}

/// Un ascolto su una proprietà: finché questo oggetto vive il sistema avvisa, quando muore smette.
final class HALListener: @unchecked Sendable {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private var installed = false

    init(object: AudioObjectID, selector: AudioObjectPropertySelector,
         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         queue: DispatchQueue, _ handler: @escaping @Sendable () -> Void) {
        self.object = object
        self.queue = queue
        address = HAL.address(selector, scope: scope)
        block = { _, _ in handler() }
        installed = AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr
    }

    func cancel() {
        guard installed else { return }
        installed = false
        // per togliere l'ascolto serve lo stesso blocco con cui è stato messo
        AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
    }

    deinit { cancel() }
}
