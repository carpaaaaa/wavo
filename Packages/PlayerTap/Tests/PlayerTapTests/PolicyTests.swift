import Foundation
import Testing
@testable import PlayerTap

/// Una simulazione del renderer: contatori che crescono a ogni giro, con o senza suono.
private struct Feed {
    var policy = TapPolicy()
    var now = 0.0
    var callbacks: UInt64 = 0
    var signal: UInt64 = 0

    init(engaged: Bool = false) {
        policy.beginSession()
        policy.pathStarted(at: 0, engaged: engaged)
    }

    /// `seconds` di giri da 50 ms. `sound`: il tap porta suono; `alive`: l'IOProc gira.
    mutating func run(_ seconds: Double, playing: Bool, sound: Bool, alive: Bool = true) -> [TapPolicy.Verdict] {
        var verdicts: [TapPolicy.Verdict] = []
        let steps = Int((seconds / 0.05).rounded())
        for _ in 0..<steps {
            now += 0.05
            if alive { callbacks += 5; if sound { signal += 5 } }
            let v = policy.observe(now: now, playing: playing, callbacks: callbacks, signalCallbacks: signal)
            if v != .none { verdicts.append(v) }
            if v == .engage { policy.didEngage(at: now) }
            if v == .release { policy.didRelease(at: now) }
        }
        return verdicts
    }
}

@Suite struct SilenceSafety {
    @Test func silentTapNeverEngagesAndReportsPermission() {
        var f = Feed()
        let v = f.run(1.9, playing: true, sound: false)
        #expect(v.isEmpty)
        #expect(f.policy.mode == .listening)
        #expect(f.run(0.2, playing: true, sound: false) == [.needsPermission])
    }

    @Test func signalWhilePlayingEngages() {
        var f = Feed()
        #expect(f.run(0.05, playing: true, sound: true) == [.engage])
        #expect(f.policy.mode == .engaged)
        #expect(f.policy.sessionHadSignal)
    }

    @Test func signalWithoutPlayingDoesNotEngage() {
        var f = Feed()
        #expect(f.run(3, playing: false, sound: true).isEmpty)
        #expect(f.policy.mode == .listening)
    }

    @Test func playingThenStoppingBeforeTwoSecondsGivesNoVerdict() {
        // un lettore a volume zero o muto dice "suona" ma dà zeri: se smette prima dei 2 s non si conclude niente
        var f = Feed()
        #expect(f.run(1.5, playing: true, sound: false).isEmpty)
        #expect(f.run(1.0, playing: false, sound: false).isEmpty)
        // e il conto riparte da capo
        #expect(f.run(1.5, playing: true, sound: false).isEmpty)
    }

    @Test func noCallbacksIsNotBlamedOnPermission() {
        var f = Feed()
        // l'IOProc non parte proprio: niente verdetto di permesso, nemmeno dopo molti secondi
        let v = f.run(4.9, playing: true, sound: false, alive: false)
        #expect(!v.contains(.needsPermission))
        #expect(f.run(4, playing: true, sound: false, alive: false) == [.rebuild(.stalled)])
    }

    @Test func firstCallbackGetsALongerGrace() {
        var f = Feed()
        // 2 s senza la prima chiamata, a lettore fermo: niente; poi le chiamate arrivano e tutto procede
        #expect(f.run(2, playing: false, sound: false, alive: false).isEmpty)
        #expect(f.run(0.05, playing: true, sound: true) == [.engage])
    }

    @Test func watchdogTearsDownWhenMuted() {
        var f = Feed()
        _ = f.run(0.05, playing: true, sound: true)
        #expect(f.policy.mode == .engaged)
        // l'IOProc si ferma: dopo mezzo secondo si smonta
        #expect(f.run(0.45, playing: true, sound: false, alive: false).isEmpty)
        #expect(f.run(0.1, playing: true, sound: false, alive: false).first == .stalledWhileMuted)
    }

    @Test func watchdogWhileListeningAndIdleDoesNothing() {
        var f = Feed()
        _ = f.run(0.2, playing: false, sound: false)
        #expect(f.run(20, playing: false, sound: false, alive: false).isEmpty)
    }

    @Test func mutedTapGoingSilentWhilePlayingReleases() {
        var f = Feed()
        _ = f.run(1, playing: true, sound: true)
        #expect(f.run(1.9, playing: true, sound: false).isEmpty)
        #expect(f.run(0.2, playing: true, sound: false) == [.release])
        #expect(f.policy.mode == .listening)
        // il permesso c'era: altri zeri mentre si suona vogliono dire tap bloccato, si rifà (non "permesso")
        #expect(f.run(2.1, playing: true, sound: false) == [.rebuild(.silentTap)])
    }

    @Test func mutedAndPausedStaysUpToThirtySeconds() {
        var f = Feed()
        _ = f.run(1, playing: true, sound: true)
        #expect(f.run(29, playing: false, sound: false).isEmpty)
        #expect(f.run(1.1, playing: false, sound: false) == [.release])
    }

    @Test func pauseAndResumeKeepsEngaged() {
        var f = Feed()
        _ = f.run(1, playing: true, sound: true)
        _ = f.run(5, playing: false, sound: false)
        #expect(f.policy.mode == .engaged)
        #expect(f.run(2, playing: true, sound: true).isEmpty)
    }

    @Test func silentRebuildsAreLimitedThenItKeepsListening() {
        var f = Feed()
        _ = f.run(0.5, playing: true, sound: true)
        _ = f.run(2.1, playing: true, sound: false)     // release
        var verdicts: [TapPolicy.Verdict] = []
        for _ in 0..<3 {
            f.policy.pathStarted(at: f.now)
            f.callbacks = 0; f.signal = 0
            verdicts += f.run(2.1, playing: true, sound: false)
        }
        // due rifacimenti, poi si resta in ascolto: un lungo silenzio digitale non spegne niente
        #expect(verdicts == [.rebuild(.silentTap), .rebuild(.silentTap)])
        #expect(f.run(20, playing: true, sound: false).isEmpty)
        #expect(f.policy.mode == .listening)
        // e il suono che torna riaggancia
        #expect(f.run(0.05, playing: true, sound: true) == [.engage])
    }

    @Test func newSessionForgetsThePermission() {
        var f = Feed()
        _ = f.run(0.5, playing: true, sound: true)
        f.policy.beginSession()
        f.policy.pathStarted(at: f.now)
        f.callbacks = 0; f.signal = 0
        #expect(f.run(2.1, playing: true, sound: false) == [.needsPermission])
    }

    @Test func mutedFromStartMustProveItself() {
        // solo per il ripiego opzionale: tap creato già muto
        var f = Feed(engaged: true)
        #expect(f.run(3, playing: false, sound: false).isEmpty)     // fermo: niente da provare
        #expect(f.run(0.45, playing: true, sound: false).isEmpty)
        #expect(f.run(0.1, playing: true, sound: false) == [.rebuild(.unprovenMutedTap)])

        var g = Feed(engaged: true)
        #expect(g.run(1, playing: true, sound: true).isEmpty)
        #expect(g.policy.mode == .engaged)
    }
}
