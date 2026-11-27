import CoreAudio
import Foundation
@testable import PlayerTap

/// Un Core Audio finto: registra ogni chiamata in ordine e fallisce a comando.
final class FakeBackend: TapBackend, @unchecked Sendable {
    var log: [String] = []
    var output: OutputDevice? = OutputDevice(id: 40, uid: "speakers", name: "Speakers", nominalRate: 48_000)
    var tapFormat = StreamFormat(sampleRate: 48_000, channels: 2, interleaved: true)
    var outputBuffers = [2]

    // fallimenti a comando
    var failCreateTap = false
    var failAggregate = false
    var failDescribe: BackendError?
    var failIOProc = false
    var failStart = false
    var liveMuteWorks = true
    var liveUnmuteWorks = true
    var destroyWorks = true

    // stato del mondo finto
    private var nextID: AudioObjectID = 100
    private(set) var liveTaps: [AudioObjectID: TapMute] = [:]
    private(set) var liveAggregates: Set<AudioObjectID> = []
    private(set) var runningIO: Set<AudioObjectID> = []
    private(set) var renderers: [TapRenderer] = []
    private(set) var createdMutes: [TapMute] = []
    private(set) var tappedProcesses: [[AudioObjectID]] = []
    var systemHandlers: [@Sendable (PathChange) -> Void] = []
    var pathHandlers: [@Sendable (PathChange) -> Void] = []

    var renderer: TapRenderer? { renderers.last }

    /// Le volte in cui, fra un passo e l'altro, l'originale era zittito e la nostra uscita spenta.
    private(set) var violations: [String] = []
    func noteViolation(_ where: String) { violations.append(`where`) }

    /// Si controlla all'inizio di ogni chiamata: è lo stato lasciato dal passo di prima del motore.
    private func audit(_ call: String) {
        if originalIsMuted, renderer?.sentControl.outputOn != true { violations.append(call) }
    }

    /// L'originale è zittito adesso? Solo se un tap "muto quando letto" è letto da un IOProc che gira.
    var originalIsMuted: Bool {
        liveTaps.values.contains(.mutedWhenTapped) && !runningIO.isEmpty
    }

    func defaultOutputDevice() -> OutputDevice? { output }

    func createTap(processes: [AudioObjectID], mute: TapMute) throws(BackendError) -> TapHandle {
        audit("createTap"); log.append("createTap(\(mute))")
        if failCreateTap { throw BackendError(step: "creating the tap", status: -1) }
        nextID += 1
        liveTaps[nextID] = mute
        createdMutes.append(mute)
        tappedProcesses.append(processes)
        return TapHandle(id: nextID, uid: "tap-\(nextID)")
    }

    func setMute(_ mute: TapMute, tap: TapHandle) -> Bool {
        audit("setMute"); log.append("setMute(\(mute))")
        let works = mute == .unmuted ? liveUnmuteWorks : liveMuteWorks
        guard works, liveTaps[tap.id] != nil else { return false }
        liveTaps[tap.id] = mute
        return true
    }

    func destroyTap(_ tap: TapHandle) -> Bool {
        audit("destroyTap"); log.append("destroyTap")
        // distruggere un tap lo toglie di mezzo anche quando "fallisce" per finta: conta che sia stato chiesto
        liveTaps[tap.id] = nil
        return destroyWorks
    }

    func createAggregate(tap: TapHandle, output: OutputDevice) throws(BackendError) -> AudioObjectID {
        audit("createAggregate"); log.append("createAggregate")
        if failAggregate { throw BackendError(step: "creating the aggregate device", status: -2) }
        nextID += 1
        liveAggregates.insert(nextID)
        return nextID
    }

    func destroyAggregate(_ aggregate: AudioObjectID) -> Bool {
        audit("destroyAggregate"); log.append("destroyAggregate")
        liveAggregates.remove(aggregate)
        return destroyWorks
    }

    func describePath(aggregate: AudioObjectID, tap: TapHandle, output: OutputDevice) throws(BackendError) -> PathInfo {
        audit("describePath"); log.append("describePath")
        if let failDescribe { throw failDescribe }
        let layout = try! IOLayout.plan(deviceInputBuffers: 0, tapFormat: tapFormat, outputBuffers: outputBuffers,
                                        outputFormat: StreamFormat(sampleRate: output.nominalRate, channels: 2, interleaved: true),
                                        preferredStereo: nil, maxFrames: 512)
        return PathInfo(layout: layout, captureLatency: 0.01, inputBufferCount: 1)
    }

    func createIOProc(aggregate: AudioObjectID, renderer: TapRenderer) throws(BackendError) -> IOProcHandle {
        audit("createIOProc"); log.append("createIOProc")
        if failIOProc { throw BackendError(step: "creating the IOProc", status: -3) }
        renderers.append(renderer)
        return IOProcHandle(aggregate: aggregate, procID: nil, context: nil)
    }

    func destroyIOProc(_ handle: IOProcHandle) -> Bool {
        audit("destroyIOProc"); log.append("destroyIOProc")
        return destroyWorks
    }

    func startIO(_ handle: IOProcHandle) throws(BackendError) {
        audit("startIO"); log.append("startIO")
        if failStart { throw BackendError(step: "starting the aggregate device", status: -4) }
        runningIO.insert(handle.aggregate)
    }

    func stopIO(_ handle: IOProcHandle) -> Bool {
        audit("stopIO"); log.append("stopIO")
        runningIO.remove(handle.aggregate)
        return destroyWorks
    }

    func observeSystem(_ onChange: @escaping @Sendable (PathChange) -> Void) -> any TapObservation {
        systemHandlers.append(onChange)
        return FakeObservation()
    }

    func observePath(aggregate: AudioObjectID, tap: TapHandle, output: OutputDevice,
                     _ onChange: @escaping @Sendable (PathChange) -> Void) -> any TapObservation {
        pathHandlers.append(onChange)
        return FakeObservation()
    }

    /// Il tratto di registro dall'ultima volta che lo si è svuotato.
    func take() -> [String] {
        defer { log.removeAll() }
        return log
    }
}

final class ManualClock: @unchecked Sendable {
    var now = 0.0
}

/// Un motore con il mondo finto intorno, guidato a mano.
final class Rig {
    let backend = FakeBackend()
    let listing = FakeListing()
    let lineage = FakeLineage(ownPID: 500)
    let clock = ManualClock()
    var engine: TapEngine!
    private let box = ReportBox()

    init(config: TapEngineConfig = TapEngineConfig(), helper: Bool = true) {
        lineage.add(501, responsible: 500, start: 1001)
        if helper { listing.list = [gpu(10, 501)] }
        let clock = clock
        let backend = backend
        let box = box
        engine = TapEngine(backend: backend, listing: listing, lineage: lineage, config: config,
                           clock: { clock.now },
                           wait: { _ in backend.log.append("wait") },
                           post: { work in work() },
                           report: { box.reports.append($0) })
    }

    var states: [EngineState] { box.reports.map(\.state) }
    var lastReport: EngineReport? { box.reports.last }

    /// Fa passare `seconds` a giri di 50 ms; a ogni giro il renderer in uso riceve un blocco (suono o zeri).
    func run(_ seconds: Double, sound: Bool, rendering: Bool = true) {
        let steps = Int((seconds / 0.05).rounded())
        for _ in 0..<steps {
            clock.now += 0.05
            if rendering, let renderer = backend.renderer, backend.liveAggregates.count > 0 { renderBlock(renderer, sound: sound) }
            engine.tick()
            checkInvariant()
        }
    }

    /// L'invariante da non rompere mai, controllato anche dopo ogni giro.
    func checkInvariant() {
        if backend.originalIsMuted, backend.renderer?.sentControl.outputOn != true { backend.noteViolation("after tick") }
    }

    @discardableResult
    func renderBlock(_ renderer: TapRenderer, sound: Bool) -> [Float] {
        let input = BufferList(channels: [2], frames: 480)
        if sound {
            let s = sine(frequency: 440, rate: 48_000, start: 0, count: 480, amplitude: 0.3)
            input.set(buffer: 0, channel: 0, s)
            input.set(buffer: 0, channel: 1, s)
        }
        let output = BufferList(channels: [2], frames: 480)
        renderer.render(input: UnsafePointer(input.list), output: output.list)
        return output.get(buffer: 0, channel: 0)
    }
}

final class ReportBox: @unchecked Sendable {
    var reports: [EngineReport] = []
}

let teardownTail = ["stopIO", "destroyIOProc", "destroyAggregate", "destroyTap"]
