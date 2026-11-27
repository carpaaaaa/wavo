import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCore
import PlayerModels

/// Una fonte finta: risponde sempre la stessa cosa e conta quante volte le si chiede.
private struct FakeProvider: LyricsProvider {
    let id: String
    let answer: LyricsLookup
    let asked = Counter()
    var delay: TimeInterval = 0

    func lookup(_ query: LyricsQuery) async -> LyricsLookup {
        asked.hit(query.title)
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        return answer
    }
}

/// Una fonte che cambia risposta: prima non riesce, poi sì.
private final class ChangingProvider: LyricsProvider, @unchecked Sendable {
    let id = "cambia"
    let asked = Counter()
    private let answers: [LyricsLookup]

    init(_ answers: [LyricsLookup]) { self.answers = answers }

    func lookup(_ query: LyricsQuery) async -> LyricsLookup {
        let n = asked.hit()
        return answers[min(n - 1, answers.count - 1)]
    }
}

private let wordTimed = LRC.parse("[00:01.00] <00:01.00>Luce <00:01.50>bianca\n[00:04.00] <00:04.00>sopra <00:04.60>i <00:04.90>tetti", trackDuration: 125)
private let lineTimed = LRC.parse("[00:01.00] Luce bianca\n[00:04.00] sopra i tetti", trackDuration: 125)

private func provided(_ lyrics: Lyrics?, by provider: String, plain: String? = nil, instrumental: Bool = false) -> LyricsLookup {
    .found(ProvidedLyrics(lyrics: lyrics, plain: plain, instrumental: instrumental,
                          provenance: LyricsProvenance(provider: provider, wordTimingIsReal: lyrics?.wordTimingIsReal ?? false, version: "7", recordDuration: 125)))
}

private let track = Invented.track()

@Suite struct LyricsServiceOrderTests {
    @Test func realWordsFromTheFirstSourceStopTheSearch() async {
        let first = FakeProvider(id: "lrclib", answer: provided(wordTimed, by: "lrclib"))
        let second = FakeProvider(id: "ttml", answer: provided(wordTimed, by: "ttml"))
        let answer = await LyricsService(providers: [first, second]).lyrics(for: track)
        #expect(answer.provenance?.provider == "lrclib")
        #expect(answer.provenance?.wordTimingIsReal == true)
        #expect(answer.provenance?.version == "7")
        #expect(answer.lyrics == wordTimed)
        // la seconda fonte non è stata disturbata
        #expect(second.asked.value == 0)
    }

    @Test func realWordsFromTheSecondSourceBeatEstimatedOnes() async {
        let first = FakeProvider(id: "lrclib", answer: provided(lineTimed, by: "lrclib"))
        let second = FakeProvider(id: "ttml", answer: provided(wordTimed, by: "ttml"))
        let answer = await LyricsService(providers: [first, second]).lyrics(for: track)
        #expect(answer.provenance?.provider == "ttml")
        #expect(answer.lyrics?.wordTimingIsReal == true)
        #expect(first.asked.value == 1 && second.asked.value == 1)
    }

    @Test func withoutRealWordsTheFirstSourceWithLinesWins() async {
        let first = FakeProvider(id: "lrclib", answer: provided(lineTimed, by: "lrclib"))
        let second = FakeProvider(id: "ttml", answer: provided(lineTimed, by: "ttml"))
        let answer = await LyricsService(providers: [first, second]).lyrics(for: track)
        #expect(answer.provenance?.provider == "lrclib")
        #expect(answer.provenance?.wordTimingIsReal == false)
    }

    @Test func lineOnlyFromTheSecondSourceBeatsPlainText() async {
        let first = FakeProvider(id: "lrclib", answer: provided(nil, by: "lrclib", plain: "Luce bianca\nsopra i tetti"))
        let second = FakeProvider(id: "ttml", answer: provided(lineTimed, by: "ttml"))
        let answer = await LyricsService(providers: [first, second]).lyrics(for: track)
        #expect(answer.provenance?.provider == "ttml")
        #expect(answer.lyrics == lineTimed)
    }

    @Test func plainTextIsBetterThanNothing() async {
        let first = FakeProvider(id: "lrclib", answer: provided(nil, by: "lrclib", plain: "Luce bianca\nsopra i tetti"))
        let second = FakeProvider(id: "ttml", answer: .notFound)
        let answer = await LyricsService(providers: [first, second]).lyrics(for: track)
        #expect(answer.result == .plain("Luce bianca\nsopra i tetti"))
        #expect(answer.provenance?.provider == "lrclib")
    }

    @Test func instrumentalAndNothing() async {
        let instrumental = FakeProvider(id: "lrclib", answer: provided(nil, by: "lrclib", instrumental: true))
        let nothing = FakeProvider(id: "ttml", answer: .notFound)
        #expect(await LyricsService(providers: [instrumental, nothing]).lyrics(for: track).result == .instrumental)
        #expect(await LyricsService(providers: [nothing]).lyrics(for: track) == .none)
        #expect(await LyricsService(providers: []).lyrics(for: track).result == .none)
        // un brano «strumentale» per una fonte ma col testo per l'altra: vince il testo
        let lines = FakeProvider(id: "ttml", answer: provided(lineTimed, by: "ttml"))
        #expect(await LyricsService(providers: [instrumental, lines]).lyrics(for: track).lyrics == lineTimed)
    }

    @Test func twoRequestsForTheSameTrackShareOneSearch() async {
        let slow = FakeProvider(id: "lrclib", answer: provided(wordTimed, by: "lrclib"), delay: 0.15)
        let service = LyricsService(providers: [slow])
        async let a = service.lyrics(for: track)
        async let b = service.lyrics(for: track)
        let (x, y) = await (a, b)
        #expect(x == y)
        #expect(slow.asked.value == 1)
        // e la terza la trova già in memoria
        _ = await service.lyrics(for: track)
        #expect(slow.asked.value == 1)
    }
}

@Suite struct LyricsServiceCacheTests {
    @Test func answersAreRememberedOnDisk() async {
        let directory = temporaryDirectory()
        let provider = FakeProvider(id: "lrclib", answer: provided(wordTimed, by: "lrclib"))
        let first = await LyricsService(providers: [provider], cacheDirectory: directory).lyrics(for: track)
        #expect(provider.asked.value == 1)
        // un'altra sessione, stessa cartella: non si chiede di nuovo, e torna tutto, voce e provenienza comprese
        let again = FakeProvider(id: "lrclib", answer: .notFound)
        let second = await LyricsService(providers: [again], cacheDirectory: directory).lyrics(for: track)
        #expect(again.asked.value == 0)
        #expect(second == first)
        // il file porta la chiave del brano e la versione dello schema
        let key = LRCLIB.cacheKey(title: track.title, artist: track.artistLine, duration: track.duration)
        #expect(key == "leonde|lucebianca|125")
        let entry = DiskJSON.read(LyricsCache.Entry.self, at: LyricsCache(directory: directory).file(key))
        #expect(entry?.schema == LyricsCache.schema)
        #expect(entry?.key == key)
        // i tempi veri non scadono
        #expect(entry?.expires == nil)
    }

    @Test func aNothingExpiresAfterAWeek() async {
        let directory = temporaryDirectory()
        let clock = FakeClock(1_800_000_000)
        let provider = FakeProvider(id: "lrclib", answer: .notFound)
        func service() -> LyricsService { LyricsService(providers: [provider], cacheDirectory: directory, now: clock.date) }

        #expect(await service().lyrics(for: track).result == .none)
        #expect(provider.asked.value == 1)
        // sei giorni dopo: ci si ricorda che non c'era
        clock.advance(6 * 24 * 3600)
        #expect(await service().lyrics(for: track).result == .none)
        #expect(provider.asked.value == 1)
        // otto giorni dopo: si chiede di nuovo
        clock.advance(2 * 24 * 3600)
        #expect(await service().lyrics(for: track).result == .none)
        #expect(provider.asked.value == 2)
    }

    @Test func aFailedSearchIsNotRememberedAsNothing() async {
        let directory = temporaryDirectory()
        // la prima volta la fonte non risponde (rete), la seconda ha il testo
        let provider = ChangingProvider([.unavailable, provided(wordTimed, by: "cambia")])
        #expect(await LyricsService(providers: [provider], cacheDirectory: directory).lyrics(for: track).result == .none)
        let answer = await LyricsService(providers: [provider], cacheDirectory: directory).lyrics(for: track)
        #expect(provider.asked.value == 2)
        #expect(answer.lyrics == wordTimed)
    }

    @Test func estimatedWordsAreAskedAgainLaterAndAnOutageKeepsTheOldAnswer() async {
        let directory = temporaryDirectory()
        let clock = FakeClock(1_800_000_000)
        // prima il testo riga per riga; un mese dopo la fonte non risponde; poi ha i tempi veri delle parole
        let provider = ChangingProvider([provided(lineTimed, by: "cambia"), .unavailable, provided(wordTimed, by: "cambia")])
        func service() -> LyricsService { LyricsService(providers: [provider], cacheDirectory: directory, now: clock.date) }

        #expect(await service().lyrics(for: track).lyrics == lineTimed)
        clock.advance(10 * 24 * 3600)
        #expect(await service().lyrics(for: track).lyrics == lineTimed)
        #expect(provider.asked.value == 1)
        // scaduto, ma la fonte è giù: resta la risposta di prima
        clock.advance(25 * 24 * 3600)
        #expect(await service().lyrics(for: track).lyrics == lineTimed)
        #expect(provider.asked.value == 2)
        // la volta dopo arrivano i tempi veri
        #expect(await service().lyrics(for: track).lyrics == wordTimed)
        #expect(provider.asked.value == 3)
    }

    @Test func anotherSchemaIsIgnored() async {
        let directory = temporaryDirectory()
        let key = LyricsQuery(track).cacheKey
        let cache = LyricsCache(directory: directory)
        let old = LyricsCache.Entry(schema: LyricsCache.schema + 1, key: key, savedAt: Date(), expires: nil, answer: LyricsAnswer(result: .instrumental))
        DiskJSON.write(old, to: cache.file(key))
        let provider = FakeProvider(id: "lrclib", answer: provided(wordTimed, by: "lrclib"))
        let answer = await LyricsService(providers: [provider], cacheDirectory: directory).lyrics(for: track)
        #expect(provider.asked.value == 1)
        #expect(answer.lyrics == wordTimed)
    }

    @Test func refreshAndForgetAskAgain() async {
        let directory = temporaryDirectory()
        let provider = FakeProvider(id: "lrclib", answer: provided(lineTimed, by: "lrclib"))
        let service = LyricsService(providers: [provider], cacheDirectory: directory)
        _ = await service.lyrics(for: track)
        _ = await service.lyrics(for: track)
        #expect(provider.asked.value == 1)
        _ = await service.lyrics(for: track, refresh: true)
        #expect(provider.asked.value == 2)
        await service.forget(track)
        _ = await service.lyrics(for: track)
        #expect(provider.asked.value == 3)
    }

    @Test func aRichAnswerSurvivesTheRoundTrip() async throws {
        // voci, cori e sillabe tornano dal disco come erano
        let directory = temporaryDirectory()
        let duet = try #require(TTML.parse(duetTTML))
        let provider = FakeProvider(id: "ttml", answer: provided(duet, by: "ttml"))
        _ = await LyricsService(providers: [provider], cacheDirectory: directory).lyrics(for: track)
        let again = await LyricsService(providers: [], cacheDirectory: directory).lyrics(for: track)
        #expect(again.lyrics == duet)
        #expect(again.lyrics?.lines[1].background?.words.first?.syllables.count == 2)
        #expect(again.lyrics?.lines[2].voice == .group)
    }
}

// MARK: - Le fonti vere, su risposte finte

private let wordFile = Invented.wordFile(Invented.song())

@Suite struct LRCLIBProviderTests {
    private let query = LyricsQuery(title: "Luce bianca", artist: "Le Onde", album: "Tetti", duration: 125)

    @Test func theWordFileIsUsedWhenItPassesTheCheck() async throws {
        let http = MockHTTP()
        var exact = Invented.record(1, Invented.song())
        exact.lyricsfile = wordFile
        exact.plainLyrics = "Luce bianca sopra i tetti"
        http.on("/api/get", body: Invented.json(exact))
        http.on("/api/search", body: Invented.json([exact, Invented.record(20, Invented.other(1)), Invented.record(21, Invented.other(2))]))
        guard case .found(let found) = await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) else { Issue.record("niente"); return }
        #expect(found.provenance == LyricsProvenance(provider: "lrclib", wordTimingIsReal: true, version: "1", recordDuration: 125))
        let lyrics = try #require(found.lyrics)
        #expect(lyrics.wordTimingIsReal)
        #expect(lyrics.lines.count == 36)
        // la seconda parola parte un quarto di secondo dopo la prima, come dice il file
        #expect(abs(lyrics.lines[0].words[1].start - 5.25) < 0.006)
        #expect(found.plain == "Luce bianca sopra i tetti")

        // la domanda precisa porta titolo, artista, album e durata; tutte si presentano con l'identità data
        let get = try #require(http.requests.first { $0.url?.path == "/api/get" })
        let address = get.url?.absoluteString ?? ""
        #expect(address.hasPrefix("https://lrclib.net/api/get?"))
        #expect(address.contains("track_name=Luce%20bianca") && address.contains("artist_name=Le%20Onde"))
        #expect(address.contains("album_name=Tetti") && address.contains("duration=125"))
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "ProvaLettore/1.0 (https://example.org/lettore)" })
        // un artista solo: una ricerca sola
        #expect(http.count("/api/search") == 1)
    }

    @Test func aBrokenWordFileFallsBackToTheLineVersion() async throws {
        let http = MockHTTP()
        let exact = Invented.record(1, Invented.song())
        var brokenWords = Invented.record(31, Invented.broken())
        brokenWords.lyricsfile = Invented.wordFile(Invented.broken())
        http.on("/api/get", body: Invented.json(exact))
        http.on("/api/search", body: Invented.json([brokenWords, Invented.record(20, Invented.other(1)), Invented.record(21, Invented.other(2))]))
        guard case .found(let found) = await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) else { Issue.record("niente"); return }
        #expect(found.provenance.version == "1")
        #expect(found.provenance.wordTimingIsReal == false)
        #expect(found.lyrics?.wordTimingIsReal == false)
    }

    @Test func aBrokenExactAnswerIsReplacedByAHealthyVersion() async {
        let http = MockHTTP()
        http.on("/api/get", body: Invented.json(Invented.record(1, Invented.broken())))
        let copies = (10..<15).map { Invented.record($0, Invented.broken()) }
        http.on("/api/search", body: Invented.json(copies + [Invented.record(20, Invented.other(1)), Invented.record(21, Invented.other(2))]))
        guard case .found(let found) = await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) else { Issue.record("niente"); return }
        #expect(found.provenance.version == "20" || found.provenance.version == "21")
    }

    @Test func withoutAnExactAnswerTheBestOfTheSearchIsUsed() async {
        let http = MockHTTP()
        http.on("/api/get", status: 404, body: #"{"message":"Failed to find specified track","name":"TrackNotFound","statusCode":404}"#)
        let far = Invented.record(40, Invented.song(), duration: 128.5), near = Invented.record(41, Invented.song(), duration: 125.4)
        let other = LRCLIBRecord(id: 42, trackName: "Luce nera", artistName: "Le Onde", duration: 125, syncedLyrics: Invented.lrc(Invented.song()))
        http.on("/api/search", body: Invented.json([far, other, near]))
        guard case .found(let found) = await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) else { Issue.record("niente"); return }
        #expect(found.provenance.version == "41")
        #expect(found.provenance.recordDuration == 125.4)
        #expect(found.lyrics?.lines.count == 36)
    }

    @Test func anExactAnswerWithoutTimesDoesNotHideATimedVersion() async {
        let http = MockHTTP()
        let plainOnly = LRCLIBRecord(id: 5, trackName: "Luce bianca", artistName: "Le Onde", duration: 125, plainLyrics: "Luce bianca\nsopra i tetti")
        http.on("/api/get", body: Invented.json(plainOnly))
        http.on("/api/search", body: Invented.json([plainOnly, Invented.record(41, Invented.song())]))
        guard case .found(let found) = await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) else { Issue.record("niente"); return }
        #expect(found.provenance.version == "41")
        #expect(found.lyrics != nil)
    }

    @Test func plainTextAndInstrumentalAreToldApart() async {
        let plainOnly = LRCLIBRecord(id: 5, trackName: "Luce bianca", artistName: "Le Onde", duration: 125, plainLyrics: "Luce bianca\nsopra i tetti")
        var http = MockHTTP()
        http.on("/api/get", body: Invented.json(plainOnly))
        http.on("/api/search", body: "[]")
        #expect(await LRCLIBProvider(http: http, identity: testIdentity).lookup(query)
                == .found(ProvidedLyrics(lyrics: nil, plain: "Luce bianca\nsopra i tetti",
                                         provenance: LyricsProvenance(provider: "lrclib", wordTimingIsReal: false, version: "5", recordDuration: 125))))

        http = MockHTTP()
        http.on("/api/get", body: Invented.json(LRCLIBRecord(id: 6, trackName: "Luce bianca", artistName: "Le Onde", duration: 125, instrumental: true)))
        http.on("/api/search", body: "[]")
        guard case .found(let found) = await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) else { Issue.record("niente"); return }
        #expect(found.instrumental && found.lyrics == nil && found.plain == nil)
    }

    @Test func nothingAndNoAnswerAreDifferentThings() async {
        var http = MockHTTP()
        http.on("/api/get", status: 404)
        http.on("/api/search", body: "[]")
        #expect(await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) == .notFound)

        // senza rete non si può dire che il testo non c'è
        http = MockHTTP()
        http.fail("lrclib.net")
        #expect(await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) == .unavailable)

        // il servizio in errore: lo stesso
        http = MockHTTP()
        http.on("/api/get", status: 503)
        http.on("/api/search", status: 503)
        #expect(await LRCLIBProvider(http: http, identity: testIdentity).lookup(query) == .unavailable)
    }

    @Test func severalArtistsAreSearchedTogetherAndAlone() async {
        let http = MockHTTP()
        http.on("/api/get", status: 404)
        // la versione giusta sta sotto il primo artista da solo
        http.on("/api/search?track_name=Luce%20bianca&artist_name=Le%20Onde%20%26%20Mare", body: "[]")
        http.on("/api/search?track_name=Luce%20bianca&artist_name=Le%20Onde", body: Invented.json([Invented.record(41, Invented.song())]))
        let both = LyricsQuery(title: "Luce bianca", artist: "Le Onde & Mare", duration: 125)
        guard case .found(let found) = await LRCLIBProvider(http: http, identity: testIdentity).lookup(both) else { Issue.record("niente"); return }
        #expect(found.provenance.version == "41")
        #expect(http.count("/api/search") == 2)
    }
}

@Suite struct TTMLProviderTests {
    private let query = LyricsQuery(title: "Luce bianca", artist: "Le Onde", album: "Tetti & cieli", duration: 124.6)

    private func body(_ ttml: String) -> String {
        String(decoding: (try? JSONEncoder().encode(["ttml": ttml])) ?? Data(), as: UTF8.self)
    }

    @Test func theQuestionCarriesSongArtistAlbumAndWholeSeconds() async throws {
        let http = MockHTTP()
        http.on("/getLyrics", body: body(duetTTML))
        let provider = TTMLLyricsProvider(http: http, identity: testIdentity, apiKey: "chiave-di-prova")
        guard case .found(let found) = await provider.lookup(query) else { Issue.record("niente"); return }
        #expect(found.provenance.provider == "ttml")
        #expect(found.provenance.wordTimingIsReal)
        #expect(found.provenance.recordDuration == 125)
        #expect(found.provenance.version?.count == 16)
        #expect(found.lyrics?.lines.count == 4)

        let request = try #require(http.requests.first)
        let address = request.url?.absoluteString ?? ""
        #expect(address.hasPrefix("https://api.betterlyrics.org/getLyrics?"))
        #expect(address.contains("s=Luce%20bianca") && address.contains("a=Le%20Onde"))
        #expect(address.contains("al=Tetti%20%26%20cieli") && address.contains("d=125"))
        #expect(request.value(forHTTPHeaderField: "X-API-Key") == "chiave-di-prova")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == testIdentity.userAgent)
    }

    @Test func withoutAKeyNoKeyIsSent() async {
        let http = MockHTTP()
        http.on("/getLyrics", body: body(duetTTML))
        _ = await TTMLLyricsProvider(http: http, identity: testIdentity).lookup(LyricsQuery(title: "Luce bianca", artist: "Le Onde"))
        #expect(http.requests.first?.value(forHTTPHeaderField: "X-API-Key") == nil)
        // senza album né durata quei due pezzi non ci sono
        let address = http.requests.first?.url?.absoluteString ?? ""
        #expect(!address.contains("al=") && !address.contains("d="))
    }

    @Test func refusalsAreNothingAndNeverAnError() async {
        for (status, expected) in [(401, LyricsLookup.notFound), (404, .notFound), (403, .notFound), (429, .unavailable), (500, .unavailable)] {
            let http = MockHTTP()
            http.on("/getLyrics", status: status, body: #"{"error":"API key required","message":"Uncached queries require a valid API key via X-API-Key header"}"#)
            #expect(await TTMLLyricsProvider(http: http, identity: testIdentity).lookup(query) == expected)
        }
        let down = MockHTTP()
        down.fail("/getLyrics")
        #expect(await TTMLLyricsProvider(http: down, identity: testIdentity).lookup(query) == .unavailable)
        // una risposta buona ma senza testo, o con un testo che non si legge
        let empty = MockHTTP()
        empty.on("/getLyrics", body: "{}")
        #expect(await TTMLLyricsProvider(http: empty, identity: testIdentity).lookup(query) == .notFound)
        let broken = MockHTTP()
        broken.on("/getLyrics", body: body("<tt><body><p begin=\"1\">tagliato"))
        #expect(await TTMLLyricsProvider(http: broken, identity: testIdentity).lookup(query) == .notFound)
    }
}

@Suite struct LyricsServiceOnTheNetworkTests {
    @Test func theSecondSourceIsAskedOnlyWhenTheFirstHasNoRealWords() async {
        // lrclib ha solo le righe: si chiede anche il TTML, che ha le parole
        var http = MockHTTP()
        http.on("/api/get", body: Invented.json(Invented.record(1, Invented.song())))
        http.on("/api/search", body: "[]")
        http.on("/getLyrics", body: String(decoding: try! JSONEncoder().encode(["ttml": duetTTML]), as: UTF8.self))
        var answer = await LyricsService(http: http, identity: testIdentity).lyrics(for: track)
        #expect(answer.provenance?.provider == "ttml")
        #expect(http.count("/getLyrics") == 1)

        // lrclib ha il file delle parole: il TTML non si chiede
        http = MockHTTP()
        var worded = Invented.record(1, Invented.song())
        worded.lyricsfile = wordFile
        http.on("/api/get", body: Invented.json(worded))
        http.on("/api/search", body: "[]")
        http.on("/getLyrics", body: String(decoding: try! JSONEncoder().encode(["ttml": duetTTML]), as: UTF8.self))
        answer = await LyricsService(http: http, identity: testIdentity).lyrics(for: track)
        #expect(answer.provenance?.provider == "lrclib")
        #expect(answer.provenance?.wordTimingIsReal == true)
        #expect(http.count("/getLyrics") == 0)

        // il TTML risponde 401: restano le righe di lrclib
        http = MockHTTP()
        http.on("/api/get", body: Invented.json(Invented.record(1, Invented.song())))
        http.on("/api/search", body: "[]")
        http.on("/getLyrics", status: 401)
        answer = await LyricsService(http: http, identity: testIdentity).lyrics(for: track)
        #expect(answer.provenance?.provider == "lrclib")
        #expect(answer.lyrics?.wordTimingIsReal == false)
    }
}
