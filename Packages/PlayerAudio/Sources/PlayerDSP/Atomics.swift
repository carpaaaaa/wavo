import Foundation
#if canImport(Synchronization)
import Synchronization
#endif

/// Un byte condiviso fra il thread audio e un thread di controllo.
///
/// Due versioni dietro la stessa faccia: quella vera (`Synchronization.Atomic`, dove il sistema ce l'ha)
/// e una di ripiego per i sistemi più vecchi, fatta con un cancello che si prova soltanto e non si aspetta mai.
/// Il lato audio usa solo i metodi `try…`: non resta mai fermo, al massimo rinuncia per un giro.
public class AtomicByte: @unchecked Sendable {
    fileprivate init() {}

    /// Scambia il valore e rende quello vecchio. Per il lato che può permettersi un istante di attesa.
    public func exchange(_ value: UInt8) -> UInt8 { fatalError("da ridefinire") }
    /// Come `exchange`, ma senza attese: `nil` se l'altro lato è nel mezzo di un'operazione.
    public func tryExchange(_ value: UInt8) -> UInt8? { fatalError("da ridefinire") }
    /// Legge senza attese: `nil` se l'altro lato è nel mezzo di un'operazione.
    public func tryLoad() -> UInt8? { fatalError("da ridefinire") }
    /// Vero se questa cella usa la versione di ripiego.
    public var usesFallback: Bool { false }

    /// `forceFallback` serve alle prove: fa girare la versione di ripiego anche dove c'è quella vera.
    public static func make(_ initial: UInt8 = 0, forceFallback: Bool = false) -> AtomicByte {
        #if canImport(Synchronization)
        if !forceFallback, #available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *) {
            return NativeAtomicByte(initial)
        }
        #endif
        return FallbackAtomicByte(initial)
    }
}

#if canImport(Synchronization)
@available(macOS 15.0, iOS 18.0, tvOS 18.0, watchOS 11.0, visionOS 2.0, *)
final class NativeAtomicByte: AtomicByte, @unchecked Sendable {
    private let cell: Atomic<UInt8>

    init(_ initial: UInt8) {
        cell = Atomic(initial)
        super.init()
    }

    override func exchange(_ value: UInt8) -> UInt8 { cell.exchange(value, ordering: .sequentiallyConsistent) }
    override func tryExchange(_ value: UInt8) -> UInt8? { cell.exchange(value, ordering: .sequentiallyConsistent) }
    override func tryLoad() -> UInt8? { cell.load(ordering: .sequentiallyConsistent) }
}
#endif

/// Ripiego: il valore sta dietro un cancello che nessuno aspetta dentro il kernel.
/// Chi controlla riprova finché entra (pochi nanosecondi), l'audio prova una volta sola.
final class FallbackAtomicByte: AtomicByte, @unchecked Sendable {
    #if canImport(Darwin)
    private let gate: UnsafeMutablePointer<os_unfair_lock>
    #else
    private let gate = NSLock()
    #endif
    private var value: UInt8

    init(_ initial: UInt8) {
        value = initial
        #if canImport(Darwin)
        gate = .allocate(capacity: 1)
        gate.initialize(to: os_unfair_lock())
        #endif
        super.init()
    }

    deinit {
        #if canImport(Darwin)
        gate.deinitialize(count: 1)
        gate.deallocate()
        #endif
    }

    override var usesFallback: Bool { true }

    private func tryEnter() -> Bool {
        #if canImport(Darwin)
        return os_unfair_lock_trylock(gate)
        #else
        return gate.try()
        #endif
    }

    private func leave() {
        #if canImport(Darwin)
        os_unfair_lock_unlock(gate)
        #else
        gate.unlock()
        #endif
    }

    override func exchange(_ value: UInt8) -> UInt8 {
        // Mai un'attesa dentro il kernel: così chi esce dal cancello non deve svegliare nessuno.
        while !tryEnter() { Thread.sleep(forTimeInterval: 0.000_02) }
        let old = self.value
        self.value = value
        leave()
        return old
    }

    override func tryExchange(_ value: UInt8) -> UInt8? {
        guard tryEnter() else { return nil }
        let old = self.value
        self.value = value
        leave()
        return old
    }

    override func tryLoad() -> UInt8? {
        guard tryEnter() else { return nil }
        let current = value
        leave()
        return current
    }
}

/// L'ultimo valore pubblicato da uno scrittore, per un lettore solo, senza che nessuno dei due resti fermo.
///
/// Tre caselle già allocate: una in mano a chi scrive, una in mano a chi legge, una di mezzo.
/// Pubblicare o prendere è uno scambio atomico dell'indice di mezzo; i valori si copiano, niente memoria nuova.
/// Regola d'uso: un solo thread scrive e un solo thread legge. Il lato audio usa `tryPublish` e `take`.
public final class LatestValue<Value: BitwiseCopyable>: @unchecked Sendable {
    @usableFromInline let slots: UnsafeMutablePointer<Value>
    @usableFromInline let state: AtomicByte
    @usableFromInline var writeIndex: UInt8 = 0
    @usableFromInline var readIndex: UInt8 = 2
    @usableFromInline static var freshBit: UInt8 { 4 }

    public init(_ initial: Value, forceFallback: Bool = false) {
        slots = .allocate(capacity: 3)
        slots.initialize(repeating: initial, count: 3)
        state = AtomicByte.make(1, forceFallback: forceFallback)
    }

    deinit {
        slots.deinitialize(count: 3)
        slots.deallocate()
    }

    /// Vero se sotto c'è la versione di ripiego (sistemi senza `Synchronization`).
    public var usesFallback: Bool { state.usesFallback }

    /// Scrive e pubblica. Per uno scrittore che non è in tempo reale.
    @inlinable public func publish(_ value: Value) {
        slots[Int(writeIndex)] = value
        let old = state.exchange(writeIndex | Self.freshBit)
        writeIndex = old & 3
    }

    /// Scrive e prova a pubblicare senza mai aspettare. Se non riesce il valore resta in mano
    /// allo scrittore e parte con la prossima chiamata.
    @inlinable @discardableResult public func tryPublish(_ value: Value) -> Bool {
        slots[Int(writeIndex)] = value
        guard let old = state.tryExchange(writeIndex | Self.freshBit) else { return false }
        writeIndex = old & 3
        return true
    }

    /// Se c'è un valore nuovo lo copia in `value` e rende vero. Non aspetta mai.
    @inlinable @discardableResult public func take(into value: inout Value) -> Bool {
        guard let seen = state.tryLoad(), seen & Self.freshBit != 0 else { return false }
        guard let old = state.tryExchange(readIndex) else { return false }
        readIndex = old & 3
        value = slots[Int(readIndex)]
        return true
    }
}
