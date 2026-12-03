import Foundation
import Testing
import PlayerModels
@testable import PlayerImport

@Suite struct MatcherTests {
    static let getLucky = Track.make("Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Daft Punk", ms: 369_000, isrc: "USQX91300108", album: "Random Access Memories", id: "66609426")
    static let getLuckyEdit = Track.make("Get Lucky (Radio Edit)", "Daft Punk", ms: 248_000, isrc: "USQX91300809", id: "67238735")
    static let heroes = Track.make("Heroes", "David Bowie", ms: 371_000, id: "1")
    static let heroesLive = Track.make("Heroes (Live at Wembley)", "David Bowie", ms: 372_000, id: "2")
    static let teardrop = Track.make("Teardrop", "Massive Attack", ms: 330_000, isrc: "GBBKS9700120", id: "3")
    static let hallelujah = Track.make("Hallelujah", "Leonard Cohen", ms: 278_000, id: "4")
    static let standByMe = Track.make("Stand by Me", "Ben E. King", ms: 180_000, id: "5")
    static let standByMeCover = Track.make("Stand by Me", "Oasis", ms: 356_000, id: "6")
    static let gloryBox = Track.make("Glory Box", "Portishead", ms: 305_000, id: "7")
    static let all = [getLucky, getLuckyEdit, heroes, heroesLive, teardrop, hallelujah, standByMe, standByMeCover, gloryBox]

    func collection(_ items: [ImportedTrack], name: String = "Mix") -> ImportedCollection {
        ImportedCollection(name: name, kind: .playlist, items: items, origin: ImportOrigin.text)
    }

    func outcome(_ track: ImportedTrack, catalog: [Track] = MatcherTests.all) async throws -> MatchOutcome {
        let matcher = ImportMatcher(catalog: InMemoryImportCatalog(tracks: catalog))
        return try await matcher.match(collection([track])).items[0].outcome
    }

    // MARK: Esiti

    @Test func colCodiceISRCÈLuiSenzaCercare() async throws {
        let catalog = InMemoryImportCatalog(tracks: Self.all)
        // titolo e artista scritti in tutt'altro modo: il codice basta
        let odd = ImportedTrack(title: "TEAR DROP (2019 version)", artist: "M. Attack", isrc: "gb-bks-97-00120")
        let result = try await ImportMatcher(catalog: catalog).match(collection([odd]))
        #expect(result.items[0].outcome == .matched(Self.teardrop, score: 1))
        #expect(result.items[0].track == Self.teardrop)
        #expect(await catalog.isrcLookups == 1)
        #expect(await catalog.searches == 0)
    }

    @Test func corrispondenzaPulita() async throws {
        let imported = ImportedTrack(title: "Get Lucky (feat. Pharrell Williams & Nile Rodgers)", artists: ["Daft Punk", "Pharrell Williams", "Nile Rodgers"], durationMs: 369_626)
        guard case .matched(let track, let score) = try await outcome(imported) else { Issue.record("expected a match"); return }
        // la versione intera, non quella accorciata per la radio
        #expect(track == Self.getLucky && score >= TrackMatcher.accept)

        // code innocue e maiuscole diverse non cambiano niente
        let remaster = ImportedTrack(title: "HEROES - 2017 Remaster", artist: "david bowie", durationMs: 371_400)
        guard case .matched(let studio, let sure) = try await outcome(remaster) else { Issue.record("expected a match"); return }
        #expect(studio == Self.heroes && sure > 0.99)
    }

    @Test func dalVivoControInStudio() async throws {
        let live = ImportedTrack(title: "Heroes (Live)", artist: "David Bowie", durationMs: 371_000)

        // in catalogo c'è solo la versione in studio: non la si spaccia per quella dal vivo
        let studioOnly = try await outcome(live, catalog: [Self.heroes, Self.teardrop])
        guard case .missing(reason: .lowScore(let best)) = studioOnly else { Issue.record("expected missing, got \(studioOnly)"); return }
        #expect(best < TrackMatcher.ask)

        // c'è un'altra registrazione dal vivo: forse è lei, decide la persona
        let withLive = try await outcome(live)
        guard case .uncertain(let candidates) = withLive else { Issue.record("expected uncertain, got \(withLive)"); return }
        #expect(candidates.map(\.track) == [Self.heroesLive, Self.heroes])
        #expect(candidates[0].score >= TrackMatcher.ask && candidates[0].score < TrackMatcher.accept)
        #expect(candidates[0].score > candidates[1].score)
    }

    @Test func artistaDiversoNonBasta() async throws {
        let cover = ImportedTrack(title: "Hallelujah", artist: "Jeff Buckley", durationMs: 414_000)
        guard case .missing(reason: .lowScore) = try await outcome(cover) else { Issue.record("expected missing"); return }
        #expect(try await outcome(ImportedTrack(title: "Completely Unknown", artist: "Nobody")) == .missing(reason: .noResults))
        #expect(try await outcome(ImportedTrack(title: "  ", artist: "Nobody")) == .missing(reason: .noTitle))
    }

    @Test func soloIlTitoloLasciaScegliere() async throws {
        // una riga senza artista: non si può essere sicuri, ma i titoli uguali si propongono
        let result = try await outcome(ImportedTrack(title: "Stand by Me", artist: ""))
        guard case .uncertain(let candidates) = result else { Issue.record("expected uncertain, got \(result)"); return }
        #expect(candidates.map(\.track) == [Self.standByMe, Self.standByMeCover])
    }

    @Test func alMassimoTreCandidati() async throws {
        let versions = (1...6).map { Track.make("Heroes (Live \($0))", "David Bowie", ms: 375_000, id: "live\($0)") }
        let result = try await outcome(ImportedTrack(title: "Heroes (Live)", artist: "David Bowie", durationMs: 371_000), catalog: versions)
        guard case .uncertain(let candidates) = result else { Issue.record("expected uncertain, got \(result)"); return }
        #expect(candidates.count == 3 && candidates.map(\.track.refs) == [["deezer": "live1"], ["deezer": "live2"], ["deezer": "live3"]])
    }

    @Test func ilServizioDiPartenzaDàIlCodiceCheManca() async throws {
        let extra = ImportedTrack(title: "Teardrop", artist: "Massive Attack", album: "Mezzanine", durationMs: 330_773, isrc: "GBBKS9700120")
        let catalog = InMemoryImportCatalog(tracks: Self.all, enrichments: ["deezer:3129407": extra])
        let imported = ImportedTrack(title: "Tear drop, album cut", artist: "M. Attack", sourceService: "deezer", sourceID: "3129407")
        let result = try await ImportMatcher(catalog: catalog).match(collection([imported]))
        #expect(result.items[0].outcome == .matched(Self.teardrop, score: 1))
        // quello che si è saputo in più resta scritto accanto al brano importato
        #expect(result.items[0].imported.isrc == "GBBKS9700120" && result.items[0].imported.album == "Mezzanine")
        #expect(result.items[0].imported.title == "Tear drop, album cut")
        #expect(await catalog.enrichCalls == 1)

        var options = ImportMatcher.Options()
        options.enrich = false
        let quiet = InMemoryImportCatalog(tracks: Self.all, enrichments: ["deezer:3129407": extra])
        _ = try await ImportMatcher(catalog: quiet, options: options).match(collection([imported]))
        #expect(await quiet.enrichCalls == 0)
    }

    // MARK: Niente sparisce

    @Test func ordineInteroEFotografieConChiaveAImpronta() async throws {
        let items = [
            ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_000),
            ImportedTrack(title: "A Song Nobody Has", artist: "Garage Band", album: "Tapes", durationMs: 187_400, sourceService: "spotify", sourceID: "3n3Ppam7vgaVa1iaRUc9Lp"),
            ImportedTrack(title: "Heroes (Live)", artist: "David Bowie", durationMs: 371_000),
            ImportedTrack(title: "Glory Box", artist: "Portishead", durationMs: 305_500),
            ImportedTrack(title: "Another One Missing", artists: ["First Artist", "Second Artist"], isrc: "ZZZZZ0000001"),
        ]
        let result = try await ImportMatcher(catalog: InMemoryImportCatalog(tracks: Self.all)).match(collection(items))
        #expect(result.report == ImportReport(matched: 2, uncertain: 1, missing: 2, duplicatesRemoved: 0))
        #expect(result.report.total == 5 && result.items.map(\.id) == [0, 1, 2, 3, 4])
        // la playlist tiene tutti i brani, nell'ordine di partenza
        #expect(result.tracks.map(\.title) == ["Teardrop", "A Song Nobody Has", "Heroes (Live)", "Glory Box", "Another One Missing"])
        #expect(result.tracks[0] == Self.teardrop && result.tracks[3] == Self.gloryBox)

        // i non trovati sono fotografie dei dati importati, con chiave a impronta
        let snapshot = result.tracks[1]
        #expect(snapshot.key == TrackKey.hashed(title: "A Song Nobody Has", artist: "Garage Band", durationMs: 187_400) && snapshot.key.hasPrefix("h:"))
        #expect(snapshot.artistLine == "Garage Band" && snapshot.album?.title == "Tapes" && snapshot.durationMs == 187_400)
        #expect(snapshot.refs == ["spotify": "3n3Ppam7vgaVa1iaRUc9Lp"])
        #expect(result.tracks[2].key.hasPrefix("h:") && result.tracks[2].title == "Heroes (Live)")
        let other = result.tracks[4]
        #expect(other.key == TrackKey.hashed(title: "Another One Missing", artist: "First Artist", durationMs: nil))
        #expect(other.artists.map(\.name) == ["First Artist", "Second Artist"] && other.isrc == "ZZZZZ0000001")
        #expect(result.unresolvedItems.map(\.id) == [1, 2, 4] && result.uncertainItems.map(\.id) == [2])
    }

    @Test func sceltaDellaPersonaPiùTardi() async throws {
        let items = [
            ImportedTrack(title: "Heroes (Live)", artist: "David Bowie", durationMs: 371_000),
            ImportedTrack(title: "Stand by Me", artist: ""),
            ImportedTrack(title: "A Song Nobody Has", artist: "Garage Band"),
        ]
        var result = try await ImportMatcher(catalog: InMemoryImportCatalog(tracks: Self.all)).match(collection(items))
        #expect(result.report == ImportReport(matched: 0, uncertain: 2, missing: 1))

        // il risultato si può conservare e riprendere: la scelta arriva quando vuole la persona
        let stored = try JSONEncoder().encode(result)
        result = try JSONDecoder().decode(MatchedCollection.self, from: stored)
        #expect(result.items[0].candidates.map(\.track) == [Self.heroesLive, Self.heroes])

        // sceglie uno dei candidati
        let picked = result.resolve(item: 0, with: Self.heroesLive)
        #expect(picked && result.items[0].track == Self.heroesLive && result.items[0].chosenByPerson)
        guard case .matched(_, let score) = result.items[0].outcome else { Issue.record("expected a match"); return }
        #expect(score < TrackMatcher.accept)
        // dice «nessuno di questi»: il brano resta al suo posto come fotografia
        let declined = result.resolve(item: 1, with: nil)
        #expect(declined)
        #expect(result.items[1].outcome == .missing(reason: .declined) && result.items[1].track.key.hasPrefix("h:"))
        // trova da sé un brano che non era fra i candidati
        let found = result.resolve(item: 2, with: Self.gloryBox)
        #expect(found)
        #expect(result.items[2].outcome == .matched(Self.gloryBox, score: 1))
        let nowhere = result.resolve(item: 99, with: Self.gloryBox)
        #expect(!nowhere)

        #expect(result.report == ImportReport(matched: 2, uncertain: 0, missing: 1))
        #expect(result.tracks.map(\.title) == ["Heroes (Live at Wembley)", "Stand by Me", "Glory Box"])
    }

    @Test func catalogoIrraggiungibileNonPerdeNiente() async throws {
        let items = [ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_000), ImportedTrack(title: "Glory Box", artist: "Portishead")]
        let catalogo = InMemoryImportCatalog(tracks: Self.all, failing: true)
        let down = ImportMatcher(catalog: catalogo, options: Self.senzaAttese)
        var result = try await down.match(collection(items))
        // prima di arrendersi ha riprovato: tre volte oltre la prima, per ognuna delle due ricerche di ogni brano
        #expect(await catalogo.searches == 2 * 2 * 4)
        #expect(result.report == ImportReport(matched: 0, uncertain: 0, missing: 2))
        guard case .missing(reason: .lookupFailed) = result.items[0].outcome else { Issue.record("expected a failed lookup"); return }
        #expect(result.tracks.map(\.title) == ["Teardrop", "Glory Box"])

        // più tardi il catalogo risponde: si riprova, senza toccare quello che la persona ha già deciso
        result.resolve(item: 1, with: nil)
        let later = try await ImportMatcher(catalog: InMemoryImportCatalog(tracks: Self.all)).rematch(result)
        #expect(later.items[0].track == Self.teardrop && later.items[0].isMatched)
        #expect(later.items[1].outcome == .missing(reason: .declined))
        #expect(later.report == ImportReport(matched: 1, uncertain: 0, missing: 1))
    }

    /// Il caso dell'import di carpa: Deezer dice «troppe richieste» per un po', e i brani finivano fra i mancanti.
    @Test func troppeRichiestePerUnPoNonFannoMancanti() async throws {
        let items = [ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_000)]
        var attese: [TimeInterval] = []
        let registro = Registro()
        var opzioni = Self.senzaAttese
        opzioni.pause = { await registro.segna($0) }
        let catalogo = InMemoryImportCatalog(tracks: Self.all, failingFirst: 2)
        let result = try await ImportMatcher(catalog: catalogo, options: opzioni).match(collection(items))
        #expect(result.items[0].isMatched && result.items[0].track == Self.teardrop)
        attese = await registro.attese
        #expect(attese == [2, 6])
    }

    /// Se la ricerca con l'artista non risponde, un candidato scarso del solo titolo non vuol dire «non c'è».
    @Test func unaRicercaFallitaNonDiventaPunteggioBasso() async throws {
        let items = [ImportedTrack(title: "Teardrop Remix Something", artist: "Nobody Known", durationMs: 100_000)]
        var opzioni = Self.senzaAttese
        opzioni.retryDelays = []
        let catalogo = InMemoryImportCatalog(tracks: Self.all, failingFirst: 1)
        let result = try await ImportMatcher(catalog: catalogo, options: opzioni).match(collection(items))
        guard case .missing(reason: .lookupFailed) = result.items[0].outcome else {
            Issue.record("expected a failed lookup, got \(result.items[0].outcome)"); return
        }
    }

    static var senzaAttese: ImportMatcher.Options {
        var opzioni = ImportMatcher.Options()
        opzioni.pause = { _ in }
        return opzioni
    }

    actor Registro {
        var attese: [TimeInterval] = []
        func segna(_ attesa: TimeInterval) { attese.append(attesa) }
    }

    @Test func albumEArtistiPassanoCosìComeSono() async throws {
        let albums = ImportedCollection(name: "Saved Albums", kind: .albums, albums: [ImportedAlbum(title: "Dummy", artist: "Portishead")], origin: ImportOrigin.spotifyExport)
        let artists = ImportedCollection(name: "Followed Artists", kind: .artists, artists: [ImportedArtist(name: "Björk")], origin: ImportOrigin.spotifyExport)
        let result = try await ImportMatcher(catalog: InMemoryImportCatalog(tracks: Self.all)).match([albums, artists])
        #expect(result[0].albums == albums.albums && result[0].kind == .albums && result[0].items.isEmpty)
        #expect(result[1].artists == artists.artists && result[1].report == ImportReport())
    }

    // MARK: Doppioni

    @Test func doppioniDentroUnaRaccolta() {
        let a = ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_000, sourceService: "deezer", sourceID: "1")
        let tracks = [
            a,
            ImportedTrack(title: "Glory Box", artist: "Portishead", durationMs: 305_000),
            // stesso identificativo nel servizio di partenza
            ImportedTrack(title: "Teardrop (Album Version)", artist: "Massive Attack", durationMs: 330_000, sourceService: "deezer", sourceID: "1"),
            // stesso titolo e artista, un secondo e mezzo di differenza
            ImportedTrack(title: "TEARDROP", artist: "massive attack", durationMs: 331_500),
            // dieci secondi di differenza: è un'altra registrazione
            ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 340_000),
            // la coda «rimasterizzato» non fa un brano diverso; «dal vivo» sì
            ImportedTrack(title: "Heroes - 2017 Remaster", artist: "David Bowie", durationMs: 371_000),
            ImportedTrack(title: "Heroes", artist: "David Bowie", durationMs: 371_900),
            ImportedTrack(title: "Heroes (Live)", artist: "David Bowie", durationMs: 371_000),
            // stesso codice ISRC, scritto in due modi
            ImportedTrack(title: "One", artist: "X", isrc: "GBUM71029604"),
            ImportedTrack(title: "One (single)", artist: "X feat. Y", isrc: "gb-um7-10-29604"),
            // stesso titolo, altro artista
            ImportedTrack(title: "Teardrop", artist: "José González", durationMs: 200_000),
            // senza durata non si distinguono
            ImportedTrack(title: "Glory Box", artist: "Portishead"),
        ]
        let (kept, removed) = ImportDeduplicator.deduplicate(tracks)
        #expect(removed == 5)
        #expect(kept.map(\.title) == ["Teardrop", "Glory Box", "Teardrop", "Heroes - 2017 Remaster", "Heroes (Live)", "One", "Teardrop"])
        #expect(kept[0] == a && kept[2].durationMs == 340_000 && kept[6].artist == "José González")
        #expect(ImportDeduplicator.deduplicate([]).removed == 0)
    }

    @Test func doppioniContatiNelRapporto() async throws {
        let items = [
            ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_000),
            ImportedTrack(title: "Glory Box", artist: "Portishead", durationMs: 305_000),
            ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_800),
            // quattro secondi di differenza: nella sorgente sono due voci, ma in catalogo è lo stesso brano
            ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 334_000),
            ImportedTrack(title: "A Song Nobody Has", artist: "Garage Band"),
        ]
        let result = try await ImportMatcher(catalog: InMemoryImportCatalog(tracks: Self.all)).match(collection(items))
        #expect(result.report == ImportReport(matched: 2, uncertain: 0, missing: 1, duplicatesRemoved: 2))
        #expect(result.tracks.map(\.title) == ["Teardrop", "Glory Box", "A Song Nobody Has"])
        #expect(result.items.map(\.id) == [0, 1, 2])

        var options = ImportMatcher.Options()
        options.removeDuplicates = false
        let kept = try await ImportMatcher(catalog: InMemoryImportCatalog(tracks: Self.all), options: options).match(collection(items))
        #expect(kept.items.count == 5 && kept.report.duplicatesRemoved == 0)
    }

    // MARK: Lavoro in parallelo

    @Test func progressoFinoInFondo() async throws {
        let first = collection((1...7).map { ImportedTrack(title: "Song \($0)", artist: "Artist \($0)") }, name: "One")
        let second = collection([ImportedTrack(title: "Teardrop", artist: "Massive Attack"), ImportedTrack(title: "Glory Box", artist: "Portishead")], name: "Two")
        let matcher = ImportMatcher(catalog: InMemoryImportCatalog(tracks: Self.all, delay: 0.002))
        let run = matcher.start(ImportBundle(collections: [first, second]))

        var events: [ImportProgress] = []
        for await event in run.progress { events.append(event) }
        let result = try await run.result()

        #expect(result.map(\.name) == ["One", "Two"] && result[1].report.matched == 2)
        #expect(events.first == ImportProgress(done: 0, total: 9, currentTitle: "Song 1"))
        #expect(events.last?.done == 9 && events.allSatisfy { $0.total == 9 })
        #expect(events.last?.fraction == 1)
        // non torna mai indietro, e passa da ogni brano
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.done <= $1.done })
        #expect(Set(events.map(\.done)) == Set(0...9))
        #expect(Set(events.map(\.currentTitle)).isSuperset(of: ["Song 1", "Song 7", "Teardrop", "Glory Box"]))
    }

    @Test func maiPiùDiQuattroInsieme() async throws {
        let catalog = InMemoryImportCatalog(tracks: Self.all, delay: 0.01)
        let items = (1...24).map { ImportedTrack(title: "Teardrop \($0)", artist: "Massive Attack", durationMs: 100_000 + $0 * 20_000) }
        _ = try await ImportMatcher(catalog: catalog).match(collection(items))
        let peak = await catalog.maxInFlight
        #expect(peak <= 4 && peak >= 2)

        var options = ImportMatcher.Options()
        options.concurrency = 1
        let single = InMemoryImportCatalog(tracks: Self.all, delay: 0.001)
        _ = try await ImportMatcher(catalog: single, options: options).match(collection(items))
        #expect(await single.maxInFlight == 1)
    }

    @Test func interruzione() async throws {
        let catalog = InMemoryImportCatalog(tracks: Self.all, delay: 0.03)
        let items = (1...200).map { ImportedTrack(title: "Unknown \($0)", artist: "Nobody \($0)") }
        let run = ImportMatcher(catalog: catalog).start(ImportBundle(collections: [collection(items)]))
        for await event in run.progress where event.done >= 2 {
            run.cancel()
            break
        }
        await #expect(throws: CancellationError.self) { _ = try await run.result() }
        // si è fermato presto: la gran parte dei brani non è stata nemmeno cercata
        #expect(await catalog.searches < 100)
    }

    @Test func ricercheUgualiUnaVoltaSola() async throws {
        let shared = [
            ImportedTrack(title: "Teardrop", artist: "Massive Attack", durationMs: 330_000),
            ImportedTrack(title: "Glory Box", artist: "Portishead", durationMs: 305_000),
            ImportedTrack(title: "Whatever", artist: "Someone", isrc: "USQX91300108"),
        ]
        let catalog = InMemoryImportCatalog(tracks: Self.all, delay: 0.002)
        let matcher = ImportMatcher(catalog: catalog)
        // gli stessi brani in tre playlist: il catalogo si interroga una volta per brano
        let result = try await matcher.match([collection(shared, name: "A"), collection(shared, name: "B"), collection(shared.reversed(), name: "C")])
        #expect(result.allSatisfy { $0.report.matched == 3 })
        #expect(await catalog.searches == 2)
        #expect(await catalog.isrcLookups == 1)
        // e anche in una seconda passata dello stesso matcher
        _ = try await matcher.match(collection(shared, name: "D"))
        #expect(await catalog.searches == 2)

        // otto volte lo stesso brano, cercati insieme: chi arriva dopo aspetta la ricerca già partita
        var options = ImportMatcher.Options()
        options.removeDuplicates = false
        let busy = InMemoryImportCatalog(tracks: Self.all, delay: 0.005)
        let many = try await ImportMatcher(catalog: busy, options: options).match(collection(Array(repeating: shared[0], count: 8)))
        #expect(many.items.count == 8 && many.report.matched == 8)
        #expect(await busy.searches == 1)
    }
}
