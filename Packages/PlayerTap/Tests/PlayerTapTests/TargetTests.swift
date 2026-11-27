import CoreAudio
import Foundation
import Testing
@testable import PlayerTap

@Suite struct TargetSelection {
    @Test func picksOnlyOurHelper() {
        let lineage = FakeLineage(ownPID: 500)
        lineage.add(501, responsible: 500, start: 1001)          // il nostro aiutante
        lineage.add(900, responsible: 899, start: 10)            // l'aiutante di un browser
        lineage.add(700, responsible: 500, start: 1002)          // nostro, ma non di WebKit
        let processes = [
            gpu(10, 501), gpu(20, 900),
            AudioProcess(objectID: 30, pid: 700, bundleID: "com.example.other"),
            AudioProcess(objectID: 40, pid: 500, bundleID: "com.apple.WebKit.GPU"),   // noi stessi: mai
        ]
        let set = TargetSelector(lineage: lineage).select(from: processes)
        #expect(set.method == .responsibleProcess)
        #expect(set.targets == [TapTarget(objectID: 10, pid: 501)])
    }

    @Test func toolLaunchedByAnotherAppAcceptsOnlyNewerHelpersOfThatApp() {
        // come lo strumento di osservazione: chi risponde di noi è l'app che ci ha lanciati (pid 100)
        let lineage = FakeLineage(ownPID: 500, ownStart: 1000, ownResponsible: 100)
        lineage.add(501, responsible: 100, start: 1001)   // nato dopo di noi: è il nostro
        lineage.add(102, responsible: 100, start: 50)     // dell'app che ci ha lanciati, di prima: fuori
        lineage.add(900, responsible: 899, start: 1005)   // di un altro: fuori
        let set = TargetSelector(lineage: lineage).select(from: [gpu(10, 501), gpu(11, 102), gpu(12, 900)])
        #expect(set.objectIDs == [10])
    }

    @Test func appResponsibleForItselfIgnoresStartTimeOfOthers() {
        // un'app vera risponde di sé: l'aiutante di un'altra app nato dopo di noi resta fuori
        let lineage = FakeLineage(ownPID: 500)
        lineage.add(900, responsible: 899, start: 2000)
        #expect(TargetSelector(lineage: lineage).select(from: [gpu(12, 900)]).isEmpty)
    }

    @Test func unknownResponsibleIsNotOurs() {
        let lineage = FakeLineage(ownPID: 500)
        lineage.add(501, responsible: nil, start: 1001)
        #expect(TargetSelector(lineage: lineage).select(from: [gpu(10, 501)]).isEmpty)
    }

    @Test func fallsBackToDisplayNameWhenResponsibilityIsMissing() {
        let lineage = FakeLineage(ownPID: 500, canTellResponsible: false, ownDisplayName: "Player")
        lineage.add(501, responsible: nil, start: 1001, name: "Player Graphics and Media")
        lineage.add(502, responsible: nil, start: 1001, name: "PlayerPro Graphics and Media")   // altro nome che comincia uguale
        lineage.add(503, responsible: nil, start: 999, name: "Player Graphics and Media")       // nato prima di noi
        lineage.add(900, responsible: nil, start: 1003, name: "Browser Graphics and Media")
        let set = TargetSelector(lineage: lineage).select(from: [gpu(10, 501), gpu(11, 502), gpu(12, 503), gpu(13, 900)])
        #expect(set.method == .displayName)
        #expect(set.objectIDs == [10])
    }

    @Test func noMethodMeansNoTargets() {
        let lineage = FakeLineage(ownPID: 500, canTellResponsible: false, ownDisplayName: nil)
        lineage.add(501, responsible: nil, start: 1001, name: "Player Graphics and Media")
        let set = TargetSelector(lineage: lineage).select(from: [gpu(10, 501)])
        #expect(set.isEmpty)
        #expect(set.method == .unavailable)
    }
}

@Suite struct TargetFollowing {
    @Test func publishesOnlyRealChangesAndFollowsARestartedHelper() {
        let lineage = FakeLineage(ownPID: 500)
        lineage.add(501, responsible: 500, start: 1001)
        let listing = FakeListing()
        let targets = TapTargets(listing: listing, lineage: lineage)
        #expect(targets.refresh() == nil)            // vuoto come prima: niente da dire

        listing.list = [gpu(10, 501)]
        #expect(targets.refresh()?.objectIDs == [10])
        // lo stato d'uscita cambia, i bersagli no
        listing.list = [AudioProcess(objectID: 10, pid: 501, bundleID: "com.apple.WebKit.GPU", isRunningOutput: false)]
        #expect(targets.refresh() == nil)

        // l'aiutante muore: insieme vuoto
        listing.list = []
        #expect(targets.refresh()?.isEmpty == true)
        // rinasce con pid e oggetto nuovi
        lineage.add(777, responsible: 500, start: 1500)
        listing.list = [gpu(55, 777)]
        #expect(targets.refresh()?.targets == [TapTarget(objectID: 55, pid: 777)])
    }
}
