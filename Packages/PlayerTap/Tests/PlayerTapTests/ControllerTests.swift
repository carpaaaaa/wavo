import CoreAudio
import Foundation
import PlayerDSP
import Testing
@testable import PlayerTap

@MainActor
private final class ControllerRig {
    let backend = FakeBackend()
    let listing = FakeListing()
    let lineage = FakeLineage(ownPID: 500)
    let clock = ManualClock()
    var opened: [URL] = []
    var controller: TapController!

    init() {
        lineage.add(501, responsible: 500, start: 1001)
        listing.list = [gpu(10, 501)]
        let clock = clock
        controller = TapController(backend: backend, listing: listing, lineage: lineage, config: TapEngineConfig(),
                                   synchronous: true, clock: { clock.now },
                                   openURL: { [unowned self] url in self.opened.append(url); return true })
    }

    func run(_ seconds: Double, sound: Bool) {
        for _ in 0..<Int((seconds / 0.05).rounded()) {
            clock.now += 0.05
            if let renderer = backend.renderer, !backend.liveAggregates.isEmpty {
                let input = BufferList(channels: [2], frames: 480)
                if sound { input.set(buffer: 0, channel: 0, sine(frequency: 440, rate: 48_000, start: 0, count: 480, amplitude: 0.3)) }
                let output = BufferList(channels: [2], frames: 480)
                renderer.render(input: UnsafePointer(input.list), output: output.list)
            }
            controller.tickForTesting()
        }
    }
}

@Suite @MainActor struct Controller {
    @Test func defaultIsOffAndTouchesNothing() {
        let rig = ControllerRig()
        #expect(rig.controller.state == .off)
        #expect(!rig.controller.isEnabled)
        #expect(rig.backend.log.isEmpty)
    }

    @Test func switchOnListensThenGoesActiveWithSound() {
        let rig = ControllerRig()
        rig.controller.isEnabled = true
        #expect(rig.controller.state == .starting)
        #expect(rig.controller.engineState == .listening)
        #expect(abs(rig.controller.latency - 0.01) < 1e-9)
        rig.controller.audioIsPlaying(true)
        rig.run(0.1, sound: true)
        #expect(rig.controller.state == .active)
        // le lancette si muovono solo quando si sente l'audio elaborato
        rig.run(0.2, sound: true)
        rig.controller.refreshMeters(now: ProcessInfo.processInfo.systemUptime + 0.05)
        #expect(rig.controller.levels.left.peakDB > -30)
        #expect(rig.controller.spectrum.max()! > -60)
    }

    @Test func switchOffTearsDownAndUnmutes() {
        let rig = ControllerRig()
        rig.controller.isEnabled = true
        rig.controller.audioIsPlaying(true)
        rig.run(0.1, sound: true)
        #expect(rig.backend.originalIsMuted)
        rig.controller.isEnabled = false
        #expect(rig.controller.state == .off)
        #expect(!rig.backend.originalIsMuted)
        #expect(rig.backend.liveTaps.isEmpty && rig.backend.liveAggregates.isEmpty)
        #expect(rig.controller.levels == .silent)
    }

    @Test func stopKeepsTheSwitchAndStartResumes() {
        let rig = ControllerRig()
        rig.controller.start()
        #expect(rig.controller.isEnabled)
        rig.controller.stop()
        #expect(rig.controller.isEnabled)
        #expect(rig.controller.state == .off)
        rig.controller.start()
        #expect(rig.controller.state == .starting)
        #expect(rig.backend.liveTaps.count == 1)
    }

    @Test func silenceWhilePlayingAsksForPermissionAndStartRetries() {
        let rig = ControllerRig()
        rig.controller.isEnabled = true
        rig.controller.audioIsPlaying(true)
        rig.run(2.2, sound: false)
        #expect(rig.controller.state == .needsPermission)
        #expect(rig.backend.liveTaps.isEmpty)
        #expect(rig.controller.openPrivacySettings())
        #expect(rig.opened == [TapController.privacySettingsURL])
        #expect(rig.opened.first?.absoluteString.hasSuffix("Privacy_AudioCapture") == true)
        // tornati dalle impostazioni: si riprova da capo
        rig.controller.start()
        #expect(rig.controller.state == .starting)
        rig.run(0.1, sound: true)
        #expect(rig.controller.state == .active)
    }

    @Test func settingsReachTheRenderer() {
        let rig = ControllerRig()
        rig.controller.isEnabled = true
        rig.controller.settings = EQSettings(enabled: true, gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 6])
        rig.controller.limiterEnabled = false
        rig.controller.preampDB = -3
        let renderer = rig.backend.renderer!
        #expect(renderer.sentControl.limiterEnabled == false)
        #expect(renderer.sentControl.preampDB == -3)
        rig.run(0.05, sound: true)
        #expect(!renderer.chain.equalizer.isBypassed)
    }

    @Test func startWhileWorkingDoesNotRebuild() {
        let rig = ControllerRig()
        rig.controller.start()
        rig.controller.audioIsPlaying(true)
        rig.run(0.1, sound: true)
        #expect(rig.controller.state == .active)
        let taps = rig.backend.createdMutes.count
        rig.controller.start()
        #expect(rig.backend.createdMutes.count == taps)
        #expect(rig.controller.state == .active)
    }

    @Test func comingBackToTheAppRetriesOnlyAfterAPermissionVerdict() {
        let rig = ControllerRig()
        rig.controller.isEnabled = true
        rig.controller.appDidBecomeActive()
        #expect(rig.backend.createdMutes.count == 1)        // in ascolto: niente da rifare
        rig.controller.audioIsPlaying(true)
        rig.run(2.2, sound: false)                          // la richiesta del sistema è aperta: zeri
        #expect(rig.controller.state == .needsPermission)
        rig.controller.appDidBecomeActive()                 // la richiesta è stata chiusa
        #expect(rig.backend.createdMutes.count == 2)
        #expect(rig.controller.state == .starting)
        rig.run(0.1, sound: true)
        #expect(rig.controller.state == .active)
    }

    @Test func unavailableIsReported() {
        let rig = ControllerRig()
        rig.backend.failDescribe = BackendError(step: "unsupported audio format", permanent: true)
        rig.controller.isEnabled = true
        #expect(rig.controller.state == .unavailable("unsupported audio format"))
    }
}
