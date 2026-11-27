import Foundation
import Testing
@testable import PlayerCore
import PlayerModels

/// Una sorgente finta. È fatta fuori dal pacchetto, come quelle che l'app registrerà (i file sul disco, per dire):
/// le basta rispettare `PlaybackSource`.
private struct FakeSource: PlaybackSource {
    let id: String
    var displayName: String { id.uppercased() }
    var isPreviewOnly = false
    var has = true
    var fails = false
    var delay: TimeInterval = 0
    var remembers = false
    let asked = Counter()

    private var audio: Playable { Playable(url: URL(string: "https://\(id).example.org/audio.mp3")!, sourceID: id) }

    func resolve(_ track: Track) async throws -> Playable? {
        asked.hit("resolve")
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        if fails { throw HTTPError.status(500) }
        return has ? audio : nil
    }

    func search(_ query: String, limit: Int) async throws -> [Track] {
        asked.hit("search")
        if fails { throw HTTPError.status(500) }
        return has ? [Invented.track("Da \(id)")] : []
    }

    func reference(for playable: Playable) -> String? { remembers ? "rif-\(id)" : nil }

    func playable(reference: String, track: Track) async throws -> Playable? {
        asked.hit("reference \(reference)")
        return has ? audio : nil
    }
}

/// Una sorgente che prima non ha il brano e poi sì.
private final class LateSource: PlaybackSource, @unchecked Sendable {
    let id = "tardi"
    let displayName = "Tardi"
    let asked = Counter()
    private let from: Int

    init(from: Int) { self.from = from }

    func resolve(_ track: Track) async throws -> Playable? {
        asked.hit() >= from ? Playable(url: URL(string: "https://tardi.example.org/a.mp3")!, sourceID: id) : nil
    }
}

private let track = Invented.track(isrc: "ITABC2600001")

@Suite struct SourceResolverTests {
    @Test func sourcesAreAskedInOrderAndTheAnswerSaysWhoAnswered() async {
        let a = FakeSource(id: "a", has: false), b = FakeSource(id: "b"), c = FakeSource(id: "c")
        let resolution = await SourceResolver(sources: [a, b, c]).resolve(track)
        #expect(resolution.playable?.url.absoluteString == "https://b.example.org/audio.mp3")
        #expect(resolution.sourceID == "b" && resolution.sourceName == "B")
        #expect(!resolution.isPreview && !resolution.fromMemory)
        #expect(resolution.attempts == [.init(sourceID: "a", outcome: .notFound), .init(sourceID: "b", outcome: .found)])
        // la terza non è stata disturbata
        #expect(c.asked.value == 0)
    }

    @Test func nobodyHasIt() async {
        let a = FakeSource(id: "a", has: false), b = FakeSource(id: "b", has: false)
        let resolution = await SourceResolver(sources: [a, b]).resolve(track)
        #expect(resolution.playable == nil && resolution.sourceID == nil)
        #expect(resolution.attempts.map(\.outcome) == [.notFound, .notFound])
        #expect(await SourceResolver().resolve(track).playable == nil)
    }

    @Test func theUserChoosesOrderAndWhichAreOn() async {
        let a = FakeSource(id: "a"), b = FakeSource(id: "b"), c = FakeSource(id: "c")
        let resolver = SourceResolver(sources: [a, b, c])
        await resolver.setOrder(["c", "a"])
        #expect(await resolver.list().map(\.id) == ["c", "a", "b"])
        #expect(await resolver.resolve(track).sourceID == "c")

        await resolver.setEnabled(false, id: "c")
        await resolver.forget(track)
        #expect(await resolver.resolve(track).sourceID == "a")
        #expect(await resolver.list().first?.isEnabled == false)

        // le scelte si salvano e si rimettono
        let settings = await resolver.settings
        #expect(settings == SourceResolver.Settings(order: ["c", "a", "b"], disabled: ["c"]))
        let data = try? JSONEncoder().encode(settings)
        let again = SourceResolver(sources: [a, b, c])
        await again.apply((try? JSONDecoder().decode(SourceResolver.Settings.self, from: data ?? Data())) ?? .init())
        #expect(await again.settings == settings)
        #expect(await again.resolve(track).sourceID == "a")
    }

    @Test func previewsAlwaysGoLastAndAreFlagged() async {
        // l'anteprima è registrata per prima, e la sorgente si dimentica pure di dirlo nell'audio
        let preview = FakeSource(id: "anteprima", isPreviewOnly: true), full = FakeSource(id: "intero")
        let resolver = SourceResolver(sources: [preview, full])
        #expect(await resolver.list().map(\.id) == ["intero", "anteprima"])
        let whole = await resolver.resolve(track)
        #expect(whole.sourceID == "intero" && !whole.isPreview)
        #expect(preview.asked.value == 0)

        // anche se l'utente la mette in cima
        await resolver.setOrder(["anteprima", "intero"])
        #expect(await resolver.list().map(\.id) == ["intero", "anteprima"])

        // quando l'intero non c'è arriva l'anteprima, e la risposta lo dice
        let only = await SourceResolver(sources: [preview, FakeSource(id: "intero", has: false)]).resolve(track)
        #expect(only.sourceID == "anteprima")
        #expect(only.isPreview && only.playable?.isPreview == true)
    }

    @Test func aSourceRegisteredFromOutsideIsUsed() async {
        let resolver = SourceResolver(sources: [FakeSource(id: "a", has: false)])
        #expect(await resolver.resolve(track).playable == nil)
        // l'app aggiunge la sua (i file sul disco), davanti a tutte
        await resolver.register(FakeSource(id: "locale"), at: 0)
        #expect(await resolver.list().map(\.id) == ["locale", "a"])
        #expect(await resolver.resolve(track).sourceID == "locale")
        // una con lo stesso nome prende il posto di quella di prima, senza doppioni
        await resolver.register(FakeSource(id: "locale", has: false))
        #expect(await resolver.list().map(\.id) == ["locale", "a"])
        await resolver.unregister(id: "locale")
        #expect(await resolver.list().map(\.id) == ["a"])
    }

    @Test func whoAnsweredIsRememberedOnDisk() async {
        let directory = temporaryDirectory()
        let a = FakeSource(id: "a", has: false), b = FakeSource(id: "b", remembers: true)
        _ = await SourceResolver(sources: [a, b], cacheDirectory: directory).resolve(track)
        #expect(a.asked.value == 1 && b.asked.log == ["resolve"])

        // un'altra sessione: si va dritti da chi aveva risposto, col suo riferimento, senza cercare
        let later = await SourceResolver(sources: [a, b], cacheDirectory: directory).resolve(track)
        #expect(later.sourceID == "b" && later.fromMemory)
        #expect(later.attempts == [.init(sourceID: "b", outcome: .found)])
        #expect(a.asked.value == 1)
        #expect(b.asked.log == ["resolve", "reference rif-b"])

        // il file dice chiave → sorgente e riferimento
        let saved = DiskJSON.read(SourceResolver.Memory.self, at: directory.appendingPathComponent("sources-memory.json"))
        #expect(saved?.successes["isrc:ITABC2600001"]?.source == "b")
        #expect(saved?.successes["isrc:ITABC2600001"]?.reference == "rif-b")
    }

    @Test func aRememberedSourceThatLostTheTrackIsForgotten() async {
        let directory = temporaryDirectory()
        _ = await SourceResolver(sources: [FakeSource(id: "a", has: false), FakeSource(id: "b", remembers: true)], cacheDirectory: directory).resolve(track)
        // la volta dopo «b» non ce l'ha più, e «c» sì
        let b = FakeSource(id: "b", has: false, remembers: true), c = FakeSource(id: "c")
        let resolution = await SourceResolver(sources: [FakeSource(id: "a", has: false), b, c], cacheDirectory: directory).resolve(track)
        #expect(resolution.sourceID == "c" && !resolution.fromMemory)
        // «b» è stata provata (riferimento, poi ricerca) e ha detto di no; «a» aveva già detto di no da poco
        #expect(b.asked.log == ["reference rif-b", "resolve"])
        #expect(resolution.attempts == [.init(sourceID: "b", outcome: .notFound), .init(sourceID: "a", outcome: .skipped), .init(sourceID: "c", outcome: .found)])
    }

    @Test func successesLastThirtyDays() async {
        let directory = temporaryDirectory()
        let clock = FakeClock(1_800_000_000)
        let a = FakeSource(id: "a", has: false), b = FakeSource(id: "b")
        func resolver() -> SourceResolver { SourceResolver(sources: [a, b], cacheDirectory: directory, now: clock.date) }
        _ = await resolver().resolve(track)
        clock.advance(29 * 24 * 3600)
        #expect(await resolver().resolve(track).fromMemory)
        #expect(a.asked.value == 1)
        // dopo trenta giorni si ricomincia da capo
        clock.advance(31 * 24 * 3600)
        let fresh = await resolver().resolve(track)
        #expect(!fresh.fromMemory && fresh.sourceID == "b")
        #expect(a.asked.value == 2)
    }

    @Test func aNoIsRememberedForSixHours() async {
        let directory = temporaryDirectory()
        let clock = FakeClock(1_800_000_000)
        let a = LateSource(from: 2), preview = FakeSource(id: "anteprima", isPreviewOnly: true)
        func resolver() -> SourceResolver { SourceResolver(sources: [a, preview], cacheDirectory: directory, now: clock.date) }

        // «tardi» non ce l'ha: si ripiega sull'anteprima
        #expect(await resolver().resolve(track).sourceID == "anteprima")
        #expect(a.asked.value == 1)
        // cinque ore dopo, anche da un'altra sessione, non la si disturba di nuovo
        clock.advance(5 * 3600)
        let second = await resolver().resolve(track)
        #expect(second.attempts == [.init(sourceID: "tardi", outcome: .skipped), .init(sourceID: "anteprima", outcome: .found)])
        #expect(a.asked.value == 1)
        // sette ore dopo sì: e ora il brano intero c'è, e passa davanti all'anteprima ricordata
        clock.advance(2 * 3600)
        let third = await resolver().resolve(track)
        #expect(third.sourceID == "tardi" && !third.isPreview)
        #expect(a.asked.value == 2)
    }

    @Test func aSlowSourceDoesNotHoldTheOthers() async {
        let slow = FakeSource(id: "lenta", delay: 5), quick = FakeSource(id: "svelta")
        let resolver = SourceResolver(sources: [slow, quick], timeout: 0.05)
        let began = Date()
        let resolution = await resolver.resolve(track)
        #expect(Date().timeIntervalSince(began) < 2)
        #expect(resolution.sourceID == "svelta")
        #expect(resolution.attempts == [.init(sourceID: "lenta", outcome: .timedOut), .init(sourceID: "svelta", outcome: .found)])
    }

    @Test func errorsAreRememberedOnlyBriefly() async {
        let clock = FakeClock(1_800_000_000)
        let broken = FakeSource(id: "rotta", fails: true), empty = FakeSource(id: "vuota", has: false)
        let resolver = SourceResolver(sources: [broken, empty], now: clock.date)
        #expect(await resolver.resolve(track).attempts.map(\.outcome) == [.failed, .notFound])
        // subito dopo non la si richiede (di solito è la rete), ma dopo due minuti sì: un errore non vale un «no»
        #expect(await resolver.resolve(track).attempts.map(\.outcome) == [.skipped, .skipped])
        #expect(broken.asked.value == 1)
        clock.advance(121)
        #expect(await resolver.resolve(track).attempts.map(\.outcome) == [.failed, .skipped])
        #expect(broken.asked.value == 2)
    }

    @Test func errorsAreNotWrittenToDisk() async {
        let directory = temporaryDirectory()
        let broken = FakeSource(id: "rotta", fails: true)
        _ = await SourceResolver(sources: [broken], cacheDirectory: directory).resolve(track)
        // un'altra sessione la prova di nuovo
        #expect(await SourceResolver(sources: [broken], cacheDirectory: directory).resolve(track).attempts.map(\.outcome) == [.failed])
        #expect(broken.asked.value == 2)
    }

    @Test func twoRequestsForTheSameTrackShareOneSearch() async {
        let slow = FakeSource(id: "a", delay: 0.15)
        let resolver = SourceResolver(sources: [slow])
        async let first = resolver.resolve(track)
        async let second = resolver.resolve(track)
        let (x, y) = await (first, second)
        #expect(x == y && x.sourceID == "a")
        #expect(slow.asked.value == 1)
    }

    @Test func forgetAsksEveryoneAgain() async {
        let a = FakeSource(id: "a", has: false), b = FakeSource(id: "b")
        let resolver = SourceResolver(sources: [a, b])
        _ = await resolver.resolve(track)
        _ = await resolver.resolve(track)
        #expect(a.asked.value == 1)
        await resolver.forget(track)
        _ = await resolver.resolve(track)
        #expect(a.asked.value == 2)
    }

    @Test func searchGoesThroughTheSourcesWithACatalogue() async {
        let a = FakeSource(id: "a"), empty = FakeSource(id: "vuota", has: false), broken = FakeSource(id: "rotta", fails: true)
        let preview = FakeSource(id: "anteprima", isPreviewOnly: true), off = FakeSource(id: "spenta")
        let resolver = SourceResolver(sources: [preview, broken, a, empty, off])
        await resolver.setEnabled(false, id: "spenta")
        let results = await resolver.search("luce", limit: 5)
        // solo chi ha risposto qualcosa: non le rotte, non le vuote, non le spente, non le anteprime
        #expect(results.map { $0.source.id } == ["a"])
        #expect(results.first?.tracks.map { $0.title } == ["Da a"])
        #expect(preview.asked.value == 0 && off.asked.value == 0)
    }
}
