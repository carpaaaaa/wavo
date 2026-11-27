import CoreAudio
import Foundation

/// La parte vera: le chiamate a Core Audio per tap, aggregato e IOProc.
///
/// MAI ESEGUITA durante lo sviluppo: creare un tap o un aggregato con un tap fa chiedere al sistema il permesso
/// "Registrazione audio di sistema", e i processi di sviluppo girano a nome di un'altra app. È compilata e
/// riletta; tutto quello che le sta intorno è provato con una versione finta. Le tre cose che la prima prova
/// a mano deve chiarire sono in NOTES (il cambio di muto dal vivo, le chiamate a lettore fermo, il buffer del tap).
///
/// Si usa da una coda sola (quella del motore); il lucchetto protegge solo le descrizioni dei tap.
public final class SystemTapBackend: TapBackend, @unchecked Sendable {
    private let lock = NSLock()
    // la descrizione con cui ogni tap è nato: serve per cambiargli il muto dal vivo
    private var descriptions: [AudioObjectID: CATapDescription] = [:]

    public init() {}

    // MARK: Uscita

    public func defaultOutputDevice() -> OutputDevice? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let (status, id) = HAL.value(system, kAudioHardwarePropertyDefaultOutputDevice, start: AudioObjectID(kAudioObjectUnknown))
        guard status == noErr, id != kAudioObjectUnknown, let uid = HAL.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        // un dispositivo senza canali d'uscita non serve
        guard HAL.outputStreamChannels(id).reduce(0, +) > 0 else { return nil }
        let rate = HAL.value(id, kAudioDevicePropertyNominalSampleRate, start: Float64(0)).1
        return OutputDevice(id: id, uid: uid, name: HAL.string(id, kAudioObjectPropertyName) ?? uid, nominalRate: rate)
    }

    // MARK: Tap

    public func createTap(processes: [AudioObjectID], mute: TapMute) throws(BackendError) -> TapHandle {
        // il miscuglio stereo dei soli processi indicati; privato: lo vede solo questo processo
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Web audio equalizer tap"
        description.isPrivate = true
        description.muteBehavior = Self.behavior(mute)
        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &id)
        guard status == noErr, id != kAudioObjectUnknown else { throw BackendError(step: "creating the process tap", status: status) }
        let uid = HAL.string(id, kAudioTapPropertyUID) ?? description.uuid.uuidString
        lock.lock()
        descriptions[id] = description
        lock.unlock()
        return TapHandle(id: id, uid: uid)
    }

    public func setMute(_ mute: TapMute, tap: TapHandle) -> Bool {
        lock.lock()
        let stored = descriptions[tap.id]
        lock.unlock()
        guard let description = stored else { return false }
        let wanted = Self.behavior(mute)
        let previous = description.muteBehavior
        description.muteBehavior = wanted
        // La descrizione di un tap vivo si può riscrivere (lo dice l'intestazione di Core Audio).
        var address = HAL.address(kAudioTapPropertyDescription)
        var reference = description
        let status = withUnsafePointer(to: &reference) {
            AudioObjectSetPropertyData(tap.id, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        }
        guard status == noErr else {
            description.muteBehavior = previous
            return false
        }
        // Si rilegge: conta solo quello che il sistema dice di avere. Senza questo controllo una scrittura che non
        // fa niente darebbe audio doppio (originale e nostro) senza che nessuno se ne accorga.
        // L'oggetto riletto si prende senza trattenerlo: se il sistema lo consegna già trattenuto si perde un
        // oggetto piccolo, che è meglio di uno rilasciato una volta di troppo.
        var back: Unmanaged<CATapDescription>?
        var size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size)
        let readStatus = withUnsafeMutablePointer(to: &back) { AudioObjectGetPropertyData(tap.id, &address, 0, nil, &size, $0) }
        guard readStatus == noErr, let back else { return false }
        return back.takeUnretainedValue().muteBehavior == wanted
    }

    public func destroyTap(_ tap: TapHandle) -> Bool {
        lock.lock()
        descriptions[tap.id] = nil
        lock.unlock()
        return AudioHardwareDestroyProcessTap(tap.id) == noErr
    }

    private static func behavior(_ mute: TapMute) -> CATapMuteBehavior {
        switch mute {
        case .unmuted: .unmuted
        case .mutedWhenTapped: .mutedWhenTapped
        }
    }

    // MARK: Aggregato

    public func createAggregate(tap: TapHandle, output: OutputDevice) throws(BackendError) -> AudioObjectID {
        // Il dispositivo d'uscita come unico dispositivo e orologio, il tap come entrata.
        // Niente "tapautostart": l'IOProc deve girare sempre, al passo dell'uscita, perché il guardiano abbia senso.
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Web audio equalizer",
            kAudioAggregateDeviceUIDKey: "web-audio-equalizer-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tap.uid, kAudioSubTapDriftCompensationKey: true]],
        ]
        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &id)
        guard status == noErr, id != kAudioObjectUnknown else { throw BackendError(step: "creating the aggregate device", status: status) }
        return id
    }

    public func destroyAggregate(_ aggregate: AudioObjectID) -> Bool {
        AudioHardwareDestroyAggregateDevice(aggregate) == noErr
    }

    public func describePath(aggregate: AudioObjectID, tap: TapHandle, output: OutputDevice) throws(BackendError) -> PathInfo {
        let (tapStatus, tapASBD) = HAL.value(tap.id, kAudioTapPropertyFormat, start: AudioStreamBasicDescription())
        guard tapStatus == noErr else { throw BackendError(step: "reading the tap format", status: tapStatus) }
        var tapFormat = StreamFormat(tapASBD)

        // Nell'aggregato le entrate del dispositivo vengono prima, poi il tap (vedi NOTES): il tap è il buffer
        // che segue quelli del dispositivo. Quanti canali ha, e se è intrecciato, lo dice la disposizione dei
        // buffer dell'aggregato, che è quella che l'IOProc riceve davvero.
        let deviceInputBuffers = HAL.streamChannels(output.id, scope: kAudioObjectPropertyScopeInput).count
        let aggregateInput = HAL.streamChannels(aggregate, scope: kAudioObjectPropertyScopeInput)
        if aggregateInput.count > deviceInputBuffers {
            let channels = aggregateInput[deviceInputBuffers]
            if channels >= 2 {
                tapFormat.channels = channels
                tapFormat.interleaved = true
            } else if tapFormat.channels >= 2, aggregateInput.count > deviceInputBuffers + 1 {
                tapFormat.channels = 2
                tapFormat.interleaved = false
            } else {
                tapFormat.channels = 1
                tapFormat.interleaved = true
            }
        }
        // La frequenza e il tipo dei numeri: quelli del flusso dell'aggregato, se si leggono.
        let inputStreams = HAL.list(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput, filler: AudioObjectID(0))
        var tapStream: AudioObjectID?
        if inputStreams.count > deviceInputBuffers {
            let stream = inputStreams[deviceInputBuffers]
            tapStream = stream
            let (status, virtual) = HAL.value(stream, kAudioStreamPropertyVirtualFormat, start: AudioStreamBasicDescription())
            if status == noErr, virtual.mSampleRate > 0 {
                let seen = StreamFormat(virtual)
                tapFormat.sampleRate = seen.sampleRate
                tapFormat.isFloat32 = seen.isFloat32
            }
        }

        let outputBuffers = HAL.streamChannels(aggregate, scope: kAudioObjectPropertyScopeOutput)
        var outputFormat = StreamFormat(sampleRate: HAL.value(aggregate, kAudioDevicePropertyNominalSampleRate, start: Float64(0)).1,
                                        channels: outputBuffers.reduce(0, +), interleaved: true)
        let outputStreams = HAL.list(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput, filler: AudioObjectID(0))
        if let first = outputStreams.first {
            let (status, virtual) = HAL.value(first, kAudioStreamPropertyVirtualFormat, start: AudioStreamBasicDescription())
            if status == noErr, virtual.mSampleRate > 0 {
                let seen = StreamFormat(virtual)
                outputFormat.sampleRate = seen.sampleRate
                outputFormat.isFloat32 = seen.isFloat32
            }
        }

        let (pairStatus, pair) = HAL.value(output.id, kAudioDevicePropertyPreferredChannelsForStereo,
                                           scope: kAudioObjectPropertyScopeOutput, start: (UInt32(0), UInt32(0)))
        let range = HAL.value(aggregate, kAudioDevicePropertyBufferFrameSizeRange, start: AudioValueRange()).1
        let bufferFrames = Int(HAL.value(aggregate, kAudioDevicePropertyBufferFrameSize, start: UInt32(512)).1)
        let maxFrames = range.mMaximum > 0 ? Int(range.mMaximum) : max(bufferFrames, 4096)

        let layout: IOLayout
        do {
            layout = try IOLayout.plan(deviceInputBuffers: deviceInputBuffers, tapFormat: tapFormat, outputBuffers: outputBuffers,
                                       outputFormat: outputFormat, preferredStereo: pairStatus == noErr ? pair : nil, maxFrames: maxFrames)
        } catch {
            // Solo un formato che non è a virgola mobile è un no definitivo; canali o frequenze letti vuoti
            // possono essere un attimo di passaggio dell'aggregato appena nato: si riprova.
            let permanent = error == .tapNotFloat || error == .outputNotFloat
            throw BackendError(step: "unsupported audio format (\(error))", permanent: permanent)
        }

        // Il ritardo del lato di cattura: latenza e margine d'entrata dell'aggregato, latenza del flusso del tap,
        // e un giro di buffer (il tap di questo giro è l'audio che il processo ha scritto nel giro prima).
        // È una stima: va confermata a orecchio nella prima prova.
        let inputLatency = HAL.value(aggregate, kAudioDevicePropertyLatency, scope: kAudioObjectPropertyScopeInput, start: UInt32(0)).1
        let safety = HAL.value(aggregate, kAudioDevicePropertySafetyOffset, scope: kAudioObjectPropertyScopeInput, start: UInt32(0)).1
        let streamLatency = tapStream.map { HAL.value($0, kAudioStreamPropertyLatency, start: UInt32(0)).1 } ?? 0
        let frames = Double(inputLatency) + Double(safety) + Double(streamLatency) + Double(bufferFrames)
        let rate = layout.inputRate > 0 ? layout.inputRate : output.nominalRate
        return PathInfo(layout: layout, captureLatency: rate > 0 ? frames / rate : 0, inputBufferCount: aggregateInput.count)
    }

    // MARK: IOProc

    public func createIOProc(aggregate: AudioObjectID, renderer: TapRenderer) throws(BackendError) -> IOProcHandle {
        // Il renderer resta trattenuto finché l'IOProc esiste: il sistema lo chiama con questo puntatore.
        let context = Unmanaged.passRetained(renderer).toOpaque()
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcID(aggregate, tapIOProc, context, &procID)
        guard status == noErr, procID != nil else {
            Unmanaged<TapRenderer>.fromOpaque(context).release()
            throw BackendError(step: "creating the IO callback", status: status)
        }
        return IOProcHandle(aggregate: aggregate, procID: procID, context: context)
    }

    public func destroyIOProc(_ handle: IOProcHandle) -> Bool {
        guard let procID = handle.procID else { return false }
        let status = AudioDeviceDestroyIOProcID(handle.aggregate, procID)
        // Solo a IOProc distrutto il sistema non lo chiama più: allora si lascia andare il renderer.
        // Se la distruzione fallisce lo si tiene (meglio un oggetto perso che uno usato dopo la fine).
        if status == noErr, let context = handle.context { Unmanaged<TapRenderer>.fromOpaque(context).release() }
        return status == noErr
    }

    public func startIO(_ handle: IOProcHandle) throws(BackendError) {
        guard let procID = handle.procID else { throw BackendError(step: "starting the aggregate device") }
        let status = AudioDeviceStart(handle.aggregate, procID)
        guard status == noErr else { throw BackendError(step: "starting the aggregate device", status: status) }
    }

    public func stopIO(_ handle: IOProcHandle) -> Bool {
        guard let procID = handle.procID else { return false }
        return AudioDeviceStop(handle.aggregate, procID) == noErr
    }

    // MARK: Avvisi

    public func observeSystem(_ onChange: @escaping @Sendable (PathChange) -> Void) -> any TapObservation {
        let system = AudioObjectID(kAudioObjectSystemObject)
        return SystemObservation(listeners: [
            HALListener(object: system, selector: kAudioHardwarePropertyDefaultOutputDevice, queue: SystemObservation.queue) {
                onChange(.defaultOutputChanged)
            },
            HALListener(object: system, selector: kAudioHardwarePropertyServiceRestarted, queue: SystemObservation.queue) {
                onChange(.serviceRestarted)
            },
        ])
    }

    public func observePath(aggregate: AudioObjectID, tap: TapHandle, output: OutputDevice,
                            _ onChange: @escaping @Sendable (PathChange) -> Void) -> any TapObservation {
        let queue = SystemObservation.queue
        return SystemObservation(listeners: [
            HALListener(object: output.id, selector: kAudioDevicePropertyNominalSampleRate, queue: queue) { onChange(.sampleRateChanged) },
            HALListener(object: output.id, selector: kAudioDevicePropertyDeviceIsAlive, queue: queue) { onChange(.deviceDied) },
            HALListener(object: output.id, selector: kAudioDevicePropertyStreamConfiguration,
                        scope: kAudioObjectPropertyScopeOutput, queue: queue) { onChange(.streamsChanged) },
            HALListener(object: aggregate, selector: kAudioDevicePropertyNominalSampleRate, queue: queue) { onChange(.sampleRateChanged) },
            HALListener(object: tap.id, selector: kAudioTapPropertyFormat, queue: queue) { onChange(.tapFormatChanged) },
        ])
    }
}

/// La funzione che il sistema chiama sul thread audio. Una funzione C, non un blocco: niente isolamento ereditato
/// da un attore (che in Swift 6 farebbe fermare il programma sul thread audio) e niente memoria nuova.
/// Il riferimento al renderer si usa senza trattenerlo e rilasciarlo: lo tiene vivo chi ha creato l'IOProc.
private func tapIOProc(_ device: AudioObjectID, _ now: UnsafePointer<AudioTimeStamp>, _ input: UnsafePointer<AudioBufferList>,
                       _ inputTime: UnsafePointer<AudioTimeStamp>, _ output: UnsafeMutablePointer<AudioBufferList>,
                       _ outputTime: UnsafePointer<AudioTimeStamp>, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let context else { return noErr }
    Unmanaged<TapRenderer>.fromOpaque(context)._withUnsafeGuaranteedRef { $0.render(input: input, output: output) }
    return noErr
}
