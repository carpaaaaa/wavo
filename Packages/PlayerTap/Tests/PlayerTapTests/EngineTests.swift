import CoreAudio
import Foundation
import PlayerDSP
import Testing
@testable import PlayerTap

private let build = ["createTap(unmuted)", "createAggregate", "describePath", "createIOProc", "startIO"]

@Suite struct EngineStartAndSafety {
    @Test func waitsForTheHelperThenBuildsUnmuted() {
        let rig = Rig(helper: false)
        rig.engine.start()
        #expect(rig.engine.state == .waitingForPlayer)
        #expect(rig.backend.take().isEmpty)
        // il lettore parte: l'aiutante compare nella lista dei processi audio
        rig.listing.list = [gpu(10, 501)]
        rig.listing.fire()
        #expect(rig.backend.take() == build)
        #expect(rig.engine.state == .listening)
        #expect(rig.backend.tappedProcesses == [[10]])
        #expect(!rig.backend.originalIsMuted)
    }

    @Test func engagesOnlyWithSignalAndPlaying() {
        let rig = Rig()
        rig.engine.start()
        _ = rig.backend.take()
        rig.engine.setPlaying(false)
        rig.run(1, sound: true)                 // suono ma "non suona": niente
        rig.engine.setPlaying(true)
        rig.run(1, sound: false)                // "suona" ma zeri: niente (per ora)
        #expect(!rig.backend.take().contains("setMute(mutedWhenTapped)"))
        rig.run(0.05, sound: true)
        #expect(rig.backend.take() == ["setMute(mutedWhenTapped)"])
        #expect(rig.engine.state == .active)
        #expect(rig.backend.originalIsMuted)
        // la nostra uscita sale: la rampa dura 25 ms (1200 campioni), il terzo blocco da 480 esce pieno
        rig.renderBlock(rig.backend.renderer!, sound: true)
        rig.renderBlock(rig.backend.renderer!, sound: true)
        let out = rig.renderBlock(rig.backend.renderer!, sound: true)
        #expect(out.map(abs).max()! > 0.25)
        #expect(rig.backend.violations.isEmpty)
    }

    @Test func silentTapNeverMutesAndReportsPermission() {
        let rig = Rig()
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(2.2, sound: false)
        #expect(rig.engine.state == .needsPermission)
        let log = rig.backend.log
        #expect(!log.contains("setMute(mutedWhenTapped)"))
        #expect(Array(log.suffix(5)) == ["wait"] + teardownTail)
        #expect(rig.backend.liveTaps.isEmpty && rig.backend.liveAggregates.isEmpty)
        #expect(rig.backend.createdMutes == [.unmuted])
        #expect(rig.backend.violations.isEmpty)
    }

    @Test func stopUnmutesFirstThenTearsDownInOrder() {
        let rig = Rig()
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.1, sound: true)
        #expect(rig.engine.state == .active)
        _ = rig.backend.take()
        rig.engine.stop()
        #expect(rig.backend.take() == ["setMute(unmuted)", "wait"] + teardownTail)
        #expect(rig.engine.state == .off)
        #expect(!rig.backend.originalIsMuted)
        #expect(rig.backend.violations.isEmpty)
    }

    @Test func failedUnmuteSkipsTheRampAndStillDestroysEverything() {
        let rig = Rig()
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.1, sound: true)
        rig.backend.liveUnmuteWorks = false
        rig.backend.destroyWorks = false
        _ = rig.backend.take()
        rig.engine.stop()
        // nessuna attesa: fermare l'IOProc è ciò che ridà voce all'originale
        #expect(rig.backend.take() == ["setMute(unmuted)"] + teardownTail)
        #expect(rig.backend.liveTaps.isEmpty)
        #expect(rig.backend.violations.isEmpty)
    }

    @Test func droppedWithoutStopStillTearsDown() {
        let backend: FakeBackend
        do {
            let rig = Rig()
            backend = rig.backend
            rig.engine.start()
            rig.engine.setPlaying(true)
            rig.run(0.1, sound: true)
            #expect(backend.originalIsMuted)
            _ = backend.take()
        }
        // il motore e il percorso se ne sono andati senza `stop()`
        #expect(backend.take() == ["setMute(unmuted)"] + teardownTail)
        #expect(!backend.originalIsMuted)
        #expect(backend.liveTaps.isEmpty)
    }

    @Test func watchdogTearsDownAtOnceWhenMuted() {
        let rig = Rig()
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.1, sound: true)
        _ = rig.backend.take()
        // l'IOProc smette di essere chiamato
        rig.run(0.6, sound: true, rendering: false)
        let log = rig.backend.take()
        #expect(log.starts(with: ["setMute(unmuted)"]))
        #expect(!log.contains("wait"))
        #expect(Array(log.suffix(4)) == teardownTail)
        #expect(rig.engine.state == .retrying("the audio output stopped"))
        // e dopo un secondo riprova, di nuovo in ascolto
        rig.run(1.0, sound: false, rendering: false)
        #expect(rig.backend.take() == build)
        #expect(rig.engine.state == .listening)
    }

    @Test func mutedTapGoingSilentReleasesLive() {
        let rig = Rig()
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.5, sound: true)
        _ = rig.backend.take()
        rig.run(2.1, sound: false)
        #expect(rig.backend.take() == ["setMute(unmuted)"])
        #expect(rig.engine.state == .listening)
        #expect(rig.backend.renderer!.sentControl.outputOn == false)
        #expect(rig.backend.violations.isEmpty)
    }
}

@Suite struct EngineFailures {
    @Test func failedAggregateDestroysTheTapAndRetriesThenGivesUp() {
        let rig = Rig()
        rig.backend.failAggregate = true
        rig.engine.start()
        #expect(rig.backend.take() == ["createTap(unmuted)", "createAggregate", "destroyTap"])
        #expect(rig.engine.state == .retrying("creating the aggregate device (-2)"))
        rig.run(1.1, sound: false)
        rig.run(2.1, sound: false)
        rig.run(4.1, sound: false)
        #expect(rig.engine.state == .unavailable("creating the aggregate device (-2)"))
        #expect(rig.backend.liveTaps.isEmpty)
        // smesso di provare
        _ = rig.backend.take()
        rig.run(10, sound: false)
        #expect(rig.backend.take().isEmpty)
    }

    @Test func unsupportedFormatIsPermanentAndRollsBack() {
        let rig = Rig()
        rig.backend.failDescribe = BackendError(step: "unsupported tap format", permanent: true)
        rig.engine.start()
        #expect(rig.backend.take() == ["createTap(unmuted)", "createAggregate", "describePath", "destroyAggregate", "destroyTap"])
        #expect(rig.engine.state == .unavailable("unsupported tap format"))
    }

    @Test func failedStartRollsBackEverything() {
        let rig = Rig()
        rig.backend.failStart = true
        rig.engine.start()
        #expect(rig.backend.take() == build + ["destroyIOProc", "destroyAggregate", "destroyTap"])
        #expect(rig.backend.liveTaps.isEmpty && rig.backend.liveAggregates.isEmpty)
    }

    @Test func failedLiveMuteStaysUnmutedAndReports() {
        let rig = Rig()
        rig.backend.liveMuteWorks = false
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.1, sound: true)
        #expect(rig.engine.state == .unavailable("could not mute the original audio"))
        #expect(rig.backend.createdMutes == [.unmuted])      // mai un tap creato muto
        #expect(rig.backend.liveTaps.isEmpty)
        #expect(rig.backend.violations.isEmpty)
    }

    @Test func optInMutedRebuildFallback() {
        var config = TapEngineConfig()
        config.allowMutedRebuild = true
        let rig = Rig(config: config)
        rig.backend.liveMuteWorks = false
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.05, sound: true)
        #expect(rig.backend.createdMutes == [.unmuted, .mutedWhenTapped])
        #expect(rig.engine.state == .active)
        #expect(rig.engine.muteStrategy == .rebuild)
        #expect(rig.backend.renderer!.sentControl.outputOn)
        // il tap muto deve dimostrare di portare suono: se tace mentre si suona, si rifà in ascolto e non ci si riprova
        _ = rig.backend.take()
        rig.run(0.6, sound: false)
        #expect(rig.backend.take().contains("createTap(unmuted)"))
        #expect(rig.engine.state == .listening)
        rig.run(0.1, sound: true)
        #expect(rig.engine.state == .unavailable("could not mute the original audio"))
    }
}

@Suite struct EngineChanges {
    @Test func outputDeviceChangeRebuildsAfterACalmMoment() {
        let rig = Rig()
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.1, sound: true)
        _ = rig.backend.take()
        rig.backend.output = OutputDevice(id: 41, uid: "headphones", name: "Headphones", nominalRate: 44_100)
        for handler in rig.backend.systemHandlers { handler(.defaultOutputChanged) }
        for handler in rig.backend.systemHandlers { handler(.defaultOutputChanged) }
        rig.run(0.1, sound: true)
        #expect(rig.backend.take().isEmpty)          // ancora dentro la calma
        rig.run(0.15, sound: true)
        rig.run(0.1, sound: true)
        let log = rig.backend.take()
        #expect(log.starts(with: ["setMute(unmuted)", "wait"] + teardownTail + build))
        // riparte in ascolto, e si riaggancia appena c'è suono
        #expect(rig.backend.renderers.last!.layout.outputRate == 44_100)
        #expect(rig.engine.state == .active)
        #expect(rig.backend.violations.isEmpty)
    }

    @Test func sampleRateChangeOnThePathRebuilds() {
        let rig = Rig()
        rig.engine.start()
        _ = rig.backend.take()
        for handler in rig.backend.pathHandlers { handler(.sampleRateChanged) }
        rig.run(0.25, sound: false)
        #expect(rig.backend.take() == ["wait"] + teardownTail + build)
    }

    @Test func helperRestartFollowsTheNewProcess() {
        let rig = Rig()
        rig.engine.start()
        rig.engine.setPlaying(true)
        rig.run(0.1, sound: true)
        // l'aiutante muore
        rig.listing.list = []
        rig.listing.fire()
        #expect(rig.engine.state == .waitingForPlayer)
        #expect(rig.backend.liveTaps.isEmpty)
        // e rinasce con pid e oggetto nuovi
        rig.lineage.add(777, responsible: 500, start: 2000)
        rig.listing.list = [gpu(55, 777)]
        rig.listing.fire()
        #expect(rig.backend.tappedProcesses.last == [55])
        #expect(rig.engine.state == .listening)
        #expect(rig.backend.violations.isEmpty)
    }

    @Test func otherAppsHelperDoesNotTriggerAnything() {
        let rig = Rig()
        rig.engine.start()
        _ = rig.backend.take()
        rig.lineage.add(900, responsible: 899, start: 5000)
        rig.listing.list = [gpu(10, 501), gpu(20, 900)]
        rig.listing.fire()
        rig.run(0.5, sound: false)
        #expect(rig.backend.take().isEmpty)
        #expect(rig.backend.tappedProcesses == [[10]])
    }

    @Test func parametersReachEveryNewRenderer() {
        let rig = Rig()
        var settings = EQSettings(enabled: true, gains: [3, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        settings.autoPreamp = false
        rig.engine.setParameters(settings: settings, limiterEnabled: false, preampDB: 4)
        rig.engine.start()
        let first = rig.backend.renderer!
        #expect(first.sentControl == RenderControl(outputOn: false, limiterEnabled: false, preampDB: 4))
        #expect(first.chain.isLimiterEnabled == false)
        rig.renderBlock(first, sound: true)
        #expect(!first.chain.equalizer.isBypassed)
        // un percorso rifatto riceve gli stessi parametri prima di partire
        for handler in rig.backend.pathHandlers { handler(.tapFormatChanged) }
        rig.run(0.25, sound: false)
        let second = rig.backend.renderer!
        #expect(second !== first)
        #expect(second.sentControl.preampDB == 4 && !second.chain.isLimiterEnabled)
        rig.renderBlock(second, sound: true)
        #expect(!second.chain.equalizer.isBypassed)
    }
}
