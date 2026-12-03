// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/MatcherTests.swift.
using System.Text.Json;
using PlayerModels;
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class MatcherTests
{
    static readonly Track GetLucky = MakeTrack("Get Lucky (feat. Pharrell Williams & Nile Rodgers)", "Daft Punk", 369_000, "USQX91300108", "Random Access Memories", "66609426");
    static readonly Track GetLuckyEdit = MakeTrack("Get Lucky (Radio Edit)", "Daft Punk", 248_000, "USQX91300809", id: "67238735");
    static readonly Track Heroes = MakeTrack("Heroes", "David Bowie", 371_000, id: "1");
    static readonly Track HeroesLive = MakeTrack("Heroes (Live at Wembley)", "David Bowie", 372_000, id: "2");
    static readonly Track Teardrop = MakeTrack("Teardrop", "Massive Attack", 330_000, "GBBKS9700120", id: "3");
    static readonly Track Hallelujah = MakeTrack("Hallelujah", "Leonard Cohen", 278_000, id: "4");
    static readonly Track StandByMe = MakeTrack("Stand by Me", "Ben E. King", 180_000, id: "5");
    static readonly Track StandByMeCover = MakeTrack("Stand by Me", "Oasis", 356_000, id: "6");
    static readonly Track GloryBox = MakeTrack("Glory Box", "Portishead", 305_000, id: "7");
    static readonly Track[] All = [GetLucky, GetLuckyEdit, Heroes, HeroesLive, Teardrop, Hallelujah, StandByMe, StandByMeCover, GloryBox];

    static ImportedCollection Collection(IEnumerable<ImportedTrack> items, string name = "Mix") =>
        new(name, CollectionKind.Playlist, ImportOrigin.Text, items: items.ToList());

    static async Task<MatchOutcome> Outcome(ImportedTrack track, Track[]? catalog = null)
    {
        var matcher = new ImportMatcher(new InMemoryImportCatalog(catalog ?? All));
        return (await matcher.MatchAsync(Collection([track]))).Items[0].Outcome;
    }

    // MARK: Esiti

    [Fact]
    public async Task ColCodiceIsrcÈLuiSenzaCercare()
    {
        var catalog = new InMemoryImportCatalog(All);
        // titolo e artista scritti in tutt'altro modo: il codice basta
        var odd = new ImportedTrack("TEAR DROP (2019 version)", "M. Attack", isrc: "gb-bks-97-00120");
        var result = await new ImportMatcher(catalog).MatchAsync(Collection([odd]));
        Assert.Equal(new MatchOutcome.Matched(Teardrop, 1), result.Items[0].Outcome);
        Assert.Equal(Teardrop, result.Items[0].Track);
        Assert.Equal(1, catalog.IsrcLookups);
        Assert.Equal(0, catalog.Searches);
    }

    [Fact]
    public async Task CorrispondenzaPulita()
    {
        var imported = new ImportedTrack("Get Lucky (feat. Pharrell Williams & Nile Rodgers)", artists: ["Daft Punk", "Pharrell Williams", "Nile Rodgers"], durationMs: 369_626);
        var matched = Assert.IsType<MatchOutcome.Matched>(await Outcome(imported));
        // la versione intera, non quella accorciata per la radio
        Assert.True(matched.Track == GetLucky && matched.Score >= TrackMatcher.Accept);

        // code innocue e maiuscole diverse non cambiano niente
        var remaster = new ImportedTrack("HEROES - 2017 Remaster", "david bowie", durationMs: 371_400);
        var studio = Assert.IsType<MatchOutcome.Matched>(await Outcome(remaster));
        Assert.True(studio.Track == Heroes && studio.Score > 0.99);
    }

    [Fact]
    public async Task DalVivoControInStudio()
    {
        var live = new ImportedTrack("Heroes (Live)", "David Bowie", durationMs: 371_000);

        // in catalogo c'è solo la versione in studio: non la si spaccia per quella dal vivo
        var studioOnly = Assert.IsType<MatchOutcome.Missing>(await Outcome(live, [Heroes, Teardrop]));
        var low = Assert.IsType<MissingReason.LowScore>(studioOnly.Reason);
        Assert.True(low.Best < TrackMatcher.Ask);

        // c'è un'altra registrazione dal vivo: forse è lei, decide la persona
        var withLive = Assert.IsType<MatchOutcome.Uncertain>(await Outcome(live));
        Assert.Equal([HeroesLive, Heroes], withLive.Candidates.Select(c => c.Track));
        Assert.True(withLive.Candidates[0].Score >= TrackMatcher.Ask && withLive.Candidates[0].Score < TrackMatcher.Accept);
        Assert.True(withLive.Candidates[0].Score > withLive.Candidates[1].Score);
    }

    [Fact]
    public async Task ArtistaDiversoNonBasta()
    {
        var cover = new ImportedTrack("Hallelujah", "Jeff Buckley", durationMs: 414_000);
        var missing = Assert.IsType<MatchOutcome.Missing>(await Outcome(cover));
        Assert.IsType<MissingReason.LowScore>(missing.Reason);
        Assert.Equal(new MatchOutcome.Missing(MissingReason.NoResults), await Outcome(new ImportedTrack("Completely Unknown", "Nobody")));
        Assert.Equal(new MatchOutcome.Missing(MissingReason.NoTitle), await Outcome(new ImportedTrack("  ", "Nobody")));
    }

    [Fact]
    public async Task SoloIlTitoloLasciaScegliere()
    {
        // una riga senza artista: non si può essere sicuri, ma i titoli uguali si propongono
        var result = Assert.IsType<MatchOutcome.Uncertain>(await Outcome(new ImportedTrack("Stand by Me", "")));
        Assert.Equal([StandByMe, StandByMeCover], result.Candidates.Select(c => c.Track));
    }

    [Fact]
    public async Task AlMassimoTreCandidati()
    {
        var versions = Enumerable.Range(1, 6).Select(i => MakeTrack($"Heroes (Live {i})", "David Bowie", 375_000, id: $"live{i}")).ToArray();
        var result = Assert.IsType<MatchOutcome.Uncertain>(await Outcome(new ImportedTrack("Heroes (Live)", "David Bowie", durationMs: 371_000), versions));
        Assert.Equal(3, result.Candidates.Count);
        Assert.Equal(["live1", "live2", "live3"], result.Candidates.Select(c => c.Track.Refs["deezer"]));
    }

    [Fact]
    public async Task IlServizioDiPartenzaDàIlCodiceCheManca()
    {
        var extra = new ImportedTrack("Teardrop", "Massive Attack", album: "Mezzanine", durationMs: 330_773, isrc: "GBBKS9700120");
        var catalog = new InMemoryImportCatalog(All, new Dictionary<string, ImportedTrack> { ["deezer:3129407"] = extra });
        var imported = new ImportedTrack("Tear drop, album cut", "M. Attack", sourceService: "deezer", sourceId: "3129407");
        var result = await new ImportMatcher(catalog).MatchAsync(Collection([imported]));
        Assert.Equal(new MatchOutcome.Matched(Teardrop, 1), result.Items[0].Outcome);
        // quello che si è saputo in più resta scritto accanto al brano importato
        Assert.True(result.Items[0].Imported.Isrc == "GBBKS9700120" && result.Items[0].Imported.Album == "Mezzanine");
        Assert.Equal("Tear drop, album cut", result.Items[0].Imported.Title);
        Assert.Equal(1, catalog.EnrichCalls);

        var quiet = new InMemoryImportCatalog(All, new Dictionary<string, ImportedTrack> { ["deezer:3129407"] = extra });
        await new ImportMatcher(quiet, new ImportMatcher.Options { Enrich = false }).MatchAsync(Collection([imported]));
        Assert.Equal(0, quiet.EnrichCalls);
    }

    // MARK: Niente sparisce

    [Fact]
    public async Task OrdineInteroEFotografieConChiaveAImpronta()
    {
        var items = new[]
        {
            new ImportedTrack("Teardrop", "Massive Attack", durationMs: 330_000),
            new ImportedTrack("A Song Nobody Has", "Garage Band", album: "Tapes", durationMs: 187_400, sourceService: "spotify", sourceId: "3n3Ppam7vgaVa1iaRUc9Lp"),
            new ImportedTrack("Heroes (Live)", "David Bowie", durationMs: 371_000),
            new ImportedTrack("Glory Box", "Portishead", durationMs: 305_500),
            new ImportedTrack("Another One Missing", artists: ["First Artist", "Second Artist"], isrc: "ZZZZZ0000001"),
        };
        var result = await new ImportMatcher(new InMemoryImportCatalog(All)).MatchAsync(Collection(items));
        Assert.Equal(new ImportReport(2, 1, 2, 0), result.Report);
        Assert.Equal(5, result.Report.Total);
        Assert.Equal([0, 1, 2, 3, 4], result.Items.Select(i => i.Id));
        // la playlist tiene tutti i brani, nell'ordine di partenza
        Assert.Equal(["Teardrop", "A Song Nobody Has", "Heroes (Live)", "Glory Box", "Another One Missing"], result.Tracks.Select(t => t.Title));
        Assert.True(result.Tracks[0] == Teardrop && result.Tracks[3] == GloryBox);

        // i non trovati sono fotografie dei dati importati, con chiave a impronta
        var snapshot = result.Tracks[1];
        Assert.Equal(TrackKey.Hashed("A Song Nobody Has", "Garage Band", 187_400), snapshot.Key);
        Assert.StartsWith("h:", snapshot.Key);
        Assert.True(snapshot.ArtistLine == "Garage Band" && snapshot.Album?.Title == "Tapes" && snapshot.DurationMs == 187_400);
        Assert.Equal(new Dictionary<string, string> { ["spotify"] = "3n3Ppam7vgaVa1iaRUc9Lp" }, snapshot.Refs);
        Assert.True(result.Tracks[2].Key.StartsWith("h:", StringComparison.Ordinal) && result.Tracks[2].Title == "Heroes (Live)");
        var other = result.Tracks[4];
        Assert.Equal(TrackKey.Hashed("Another One Missing", "First Artist", null), other.Key);
        Assert.Equal(["First Artist", "Second Artist"], other.Artists.Select(a => a.Name));
        Assert.Equal("ZZZZZ0000001", other.Isrc);
        Assert.Equal([1, 2, 4], result.UnresolvedItems.Select(i => i.Id));
        Assert.Equal([2], result.UncertainItems.Select(i => i.Id));
    }

    [Fact]
    public async Task SceltaDellaPersonaPiùTardi()
    {
        var items = new[]
        {
            new ImportedTrack("Heroes (Live)", "David Bowie", durationMs: 371_000),
            new ImportedTrack("Stand by Me", ""),
            new ImportedTrack("A Song Nobody Has", "Garage Band"),
        };
        var result = await new ImportMatcher(new InMemoryImportCatalog(All)).MatchAsync(Collection(items));
        Assert.Equal(new ImportReport(0, 2, 1), result.Report);

        // il risultato si può conservare e riprendere: la scelta arriva quando vuole la persona
        var stored = JsonSerializer.Serialize(result, PlayerModels.Json.Options);
        result = JsonSerializer.Deserialize<MatchedCollection>(stored, PlayerModels.Json.Options)!;
        Assert.Equal([HeroesLive, Heroes], result.Items[0].Candidates.Select(c => c.Track));

        // sceglie uno dei candidati
        var picked = result.Resolve(0, HeroesLive);
        Assert.True(picked && result.Items[0].Track == HeroesLive && result.Items[0].ChosenByPerson);
        var matched = Assert.IsType<MatchOutcome.Matched>(result.Items[0].Outcome);
        Assert.True(matched.Score < TrackMatcher.Accept);
        // dice «nessuno di questi»: il brano resta al suo posto come fotografia
        Assert.True(result.Resolve(1, null));
        Assert.Equal(new MatchOutcome.Missing(MissingReason.Declined), result.Items[1].Outcome);
        Assert.StartsWith("h:", result.Items[1].Track.Key);
        // trova da sé un brano che non era fra i candidati
        Assert.True(result.Resolve(2, GloryBox));
        Assert.Equal(new MatchOutcome.Matched(GloryBox, 1), result.Items[2].Outcome);
        Assert.False(result.Resolve(99, GloryBox));

        Assert.Equal(new ImportReport(2, 0, 1), result.Report);
        Assert.Equal(["Heroes (Live at Wembley)", "Stand by Me", "Glory Box"], result.Tracks.Select(t => t.Title));
    }

    /// <summary>Il JSON di un risultato ha la forma che Swift dà agli enum con valori, così si rilegge anche sul Mac.</summary>
    [Fact]
    public void FormaDelJsonComeInSwift()
    {
        Assert.Equal("""{"missing":{"reason":{"noTitle":{}}}}""", JsonSerializer.Serialize<MatchOutcome>(new MatchOutcome.Missing(MissingReason.NoTitle), PlayerModels.Json.Options));
        Assert.Equal("""{"missing":{"reason":{"lowScore":{"best":0.3}}}}""",
            JsonSerializer.Serialize<MatchOutcome>(new MatchOutcome.Missing(new MissingReason.LowScore(0.3)), PlayerModels.Json.Options));
        Assert.Equal("""{"lookupFailed":{"_0":"x"}}""", JsonSerializer.Serialize<MissingReason>(new MissingReason.LookupFailed("x"), PlayerModels.Json.Options));
        var matched = JsonSerializer.Serialize<MatchOutcome>(new MatchOutcome.Matched(GloryBox, 0.9), PlayerModels.Json.Options);
        Assert.StartsWith("""{"matched":{"_0":{"key":"dz:7",""", matched);
        Assert.EndsWith("""},"score":0.9}}""", matched);
    }

    [Fact]
    public void NomiDeiCampiDiUnaRaccoltaConfrontata()
    {
        var collection = new MatchedCollection
        {
            Name = "P", Kind = CollectionKind.Liked, Origin = ImportOrigin.SpotifyPage, Completeness = ImportCompleteness.BestEffort,
            SourceUrl = new Uri("https://open.spotify.com/playlist/x"),
        };
        var json = JsonSerializer.Serialize(collection, PlayerModels.Json.Options);
        foreach (var field in new[] { "\"kind\":\"liked\"", "\"completeness\":\"best_effort\"", "\"sourceURL\":\"https://open.spotify.com/playlist/x\"", "\"origin\":\"spotify.page\"" })
            Assert.Contains(field, json);
        Assert.Equal(collection, JsonSerializer.Deserialize<MatchedCollection>(json, PlayerModels.Json.Options));
    }

    static readonly ImportMatcher.Options SenzaAttese = new() { Pause = (_, _) => Task.CompletedTask };

    /// <summary>Il caso dell'import di carpa: Deezer dice «troppe richieste» per un po', e i brani finivano fra i mancanti.</summary>
    [Fact]
    public async Task TroppeRichiestePerUnPoNonFannoMancanti()
    {
        var attese = new List<double>();
        var opzioni = SenzaAttese with { Pause = (secondi, _) => { lock (attese) attese.Add(secondi); return Task.CompletedTask; } };
        var items = new[] { new ImportedTrack("Teardrop", "Massive Attack", durationMs: 330_000) };
        var result = await new ImportMatcher(new InMemoryImportCatalog(All, failingFirst: 2), opzioni).MatchAsync(Collection(items));
        Assert.True(result.Items[0].IsMatched && result.Items[0].Track == Teardrop);
        Assert.Equal([2.0, 6.0], attese);
    }

    /// <summary>Se la ricerca con l'artista non risponde, un candidato scarso del solo titolo non vuol dire «non c'è».</summary>
    [Fact]
    public async Task UnaRicercaFallitaNonDiventaPunteggioBasso()
    {
        var items = new[] { new ImportedTrack("Teardrop Remix Something", "Nobody Known", durationMs: 100_000) };
        var opzioni = SenzaAttese with { RetryDelays = [] };
        var result = await new ImportMatcher(new InMemoryImportCatalog(All, failingFirst: 1), opzioni).MatchAsync(Collection(items));
        var missing = Assert.IsType<MatchOutcome.Missing>(result.Items[0].Outcome);
        Assert.IsType<MissingReason.LookupFailed>(missing.Reason);
    }

    [Fact]
    public async Task CatalogoIrraggiungibileNonPerdeNiente()
    {
        var items = new[] { new ImportedTrack("Teardrop", "Massive Attack", durationMs: 330_000), new ImportedTrack("Glory Box", "Portishead") };
        var catalogo = new InMemoryImportCatalog(All, failing: true);
        var down = new ImportMatcher(catalogo, SenzaAttese);
        var result = await down.MatchAsync(Collection(items));
        // prima di arrendersi ha riprovato: tre volte oltre la prima, per ognuna delle due ricerche di ogni brano
        Assert.Equal(2 * 2 * 4, catalogo.Searches);
        Assert.Equal(new ImportReport(0, 0, 2), result.Report);
        var missing = Assert.IsType<MatchOutcome.Missing>(result.Items[0].Outcome);
        Assert.IsType<MissingReason.LookupFailed>(missing.Reason);
        Assert.Equal(["Teardrop", "Glory Box"], result.Tracks.Select(t => t.Title));

        // più tardi il catalogo risponde: si riprova, senza toccare quello che la persona ha già deciso
        result.Resolve(1, null);
        var later = await new ImportMatcher(new InMemoryImportCatalog(All)).RematchAsync(result);
        Assert.True(later.Items[0].Track == Teardrop && later.Items[0].IsMatched);
        Assert.Equal(new MatchOutcome.Missing(MissingReason.Declined), later.Items[1].Outcome);
        Assert.Equal(new ImportReport(1, 0, 1), later.Report);
    }

    [Fact]
    public async Task AlbumEArtistiPassanoCosìComeSono()
    {
        var albums = new ImportedCollection("Saved Albums", CollectionKind.Albums, ImportOrigin.SpotifyExport, albums: [new ImportedAlbum("Dummy", "Portishead")]);
        var artists = new ImportedCollection("Followed Artists", CollectionKind.Artists, ImportOrigin.SpotifyExport, artists: [new ImportedArtist("Björk")]);
        var result = await new ImportMatcher(new InMemoryImportCatalog(All)).MatchAsync([albums, artists]);
        Assert.True(result[0].Albums.SequenceEqual(albums.Albums) && result[0].Kind == CollectionKind.Albums && result[0].Items.Count == 0);
        Assert.True(result[1].Artists.SequenceEqual(artists.Artists) && result[1].Report == new ImportReport());
    }

    // MARK: Doppioni

    [Fact]
    public void DoppioniDentroUnaRaccolta()
    {
        var a = new ImportedTrack("Teardrop", "Massive Attack", durationMs: 330_000, sourceService: "deezer", sourceId: "1");
        var tracks = new[]
        {
            a,
            new ImportedTrack("Glory Box", "Portishead", durationMs: 305_000),
            // stesso identificativo nel servizio di partenza
            new ImportedTrack("Teardrop (Album Version)", "Massive Attack", durationMs: 330_000, sourceService: "deezer", sourceId: "1"),
            // stesso titolo e artista, un secondo e mezzo di differenza
            new ImportedTrack("TEARDROP", "massive attack", durationMs: 331_500),
            // dieci secondi di differenza: è un'altra registrazione
            new ImportedTrack("Teardrop", "Massive Attack", durationMs: 340_000),
            // la coda «rimasterizzato» non fa un brano diverso; «dal vivo» sì
            new ImportedTrack("Heroes - 2017 Remaster", "David Bowie", durationMs: 371_000),
            new ImportedTrack("Heroes", "David Bowie", durationMs: 371_900),
            new ImportedTrack("Heroes (Live)", "David Bowie", durationMs: 371_000),
            // stesso codice ISRC, scritto in due modi
            new ImportedTrack("One", "X", isrc: "GBUM71029604"),
            new ImportedTrack("One (single)", "X feat. Y", isrc: "gb-um7-10-29604"),
            // stesso titolo, altro artista
            new ImportedTrack("Teardrop", "José González", durationMs: 200_000),
            // senza durata non si distinguono
            new ImportedTrack("Glory Box", "Portishead"),
        };
        var (kept, removed) = ImportDeduplicator.Deduplicate(tracks);
        Assert.Equal(5, removed);
        Assert.Equal(["Teardrop", "Glory Box", "Teardrop", "Heroes - 2017 Remaster", "Heroes (Live)", "One", "Teardrop"], kept.Select(t => t.Title));
        Assert.True(kept[0] == a && kept[2].DurationMs == 340_000 && kept[6].Artist == "José González");
        Assert.Equal(0, ImportDeduplicator.Deduplicate([]).Removed);
    }

    [Fact]
    public async Task DoppioniContatiNelRapporto()
    {
        var items = new[]
        {
            new ImportedTrack("Teardrop", "Massive Attack", durationMs: 330_000),
            new ImportedTrack("Glory Box", "Portishead", durationMs: 305_000),
            new ImportedTrack("Teardrop", "Massive Attack", durationMs: 330_800),
            // quattro secondi di differenza: nella sorgente sono due voci, ma in catalogo è lo stesso brano
            new ImportedTrack("Teardrop", "Massive Attack", durationMs: 334_000),
            new ImportedTrack("A Song Nobody Has", "Garage Band"),
        };
        var result = await new ImportMatcher(new InMemoryImportCatalog(All)).MatchAsync(Collection(items));
        Assert.Equal(new ImportReport(2, 0, 1, 2), result.Report);
        Assert.Equal(["Teardrop", "Glory Box", "A Song Nobody Has"], result.Tracks.Select(t => t.Title));
        Assert.Equal([0, 1, 2], result.Items.Select(i => i.Id));

        var kept = await new ImportMatcher(new InMemoryImportCatalog(All), new ImportMatcher.Options { RemoveDuplicates = false }).MatchAsync(Collection(items));
        Assert.True(kept.Items.Count == 5 && kept.Report.DuplicatesRemoved == 0);
    }

    // MARK: Lavoro in parallelo

    [Fact]
    public async Task ProgressoFinoInFondo()
    {
        var first = Collection(Enumerable.Range(1, 7).Select(i => new ImportedTrack($"Song {i}", $"Artist {i}")), "One");
        var second = Collection([new ImportedTrack("Teardrop", "Massive Attack"), new ImportedTrack("Glory Box", "Portishead")], "Two");
        var matcher = new ImportMatcher(new InMemoryImportCatalog(All, delay: 0.002));
        var run = matcher.Start(new ImportBundle([first, second]));

        var events = new List<ImportProgress>();
        await foreach (var progress in run.Progress) events.Add(progress);
        var result = await run.ResultAsync();

        Assert.Equal(["One", "Two"], result.Select(c => c.Name));
        Assert.Equal(2, result[1].Report.Matched);
        Assert.Equal(new ImportProgress(0, 9, "Song 1"), events.First());
        Assert.Equal(9, events.Last().Done);
        Assert.All(events, e => Assert.Equal(9, e.Total));
        Assert.Equal(1, events.Last().Fraction);
        // non torna mai indietro, e passa da ogni brano
        Assert.True(events.Zip(events.Skip(1)).All(p => p.First.Done <= p.Second.Done));
        Assert.Equal(Enumerable.Range(0, 10).ToHashSet(), events.Select(e => e.Done).ToHashSet());
        Assert.Superset(new HashSet<string> { "Song 1", "Song 7", "Teardrop", "Glory Box" }, events.Select(e => e.CurrentTitle).ToHashSet());
    }

    [Fact]
    public async Task MaiPiùDiQuattroInsieme()
    {
        var catalog = new InMemoryImportCatalog(All, delay: 0.01);
        var items = Enumerable.Range(1, 24).Select(i => new ImportedTrack($"Teardrop {i}", "Massive Attack", durationMs: 100_000 + i * 20_000)).ToList();
        await new ImportMatcher(catalog).MatchAsync(Collection(items));
        var peak = catalog.MaxInFlight;
        Assert.True(peak is <= 4 and >= 2, $"peak {peak}");

        var single = new InMemoryImportCatalog(All, delay: 0.001);
        await new ImportMatcher(single, new ImportMatcher.Options { Concurrency = 1 }).MatchAsync(Collection(items));
        Assert.Equal(1, single.MaxInFlight);
    }

    [Fact]
    public async Task Interruzione()
    {
        var catalog = new InMemoryImportCatalog(All, delay: 0.03);
        var items = Enumerable.Range(1, 200).Select(i => new ImportedTrack($"Unknown {i}", $"Nobody {i}"));
        var run = new ImportMatcher(catalog).Start(new ImportBundle([Collection(items)]));
        await foreach (var progress in run.Progress)
        {
            if (progress.Done < 2) continue;
            run.Cancel();
            break;
        }
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => run.ResultAsync());
        // si è fermato presto: la gran parte dei brani non è stata nemmeno cercata
        Assert.True(catalog.Searches < 100);
    }

    [Fact]
    public async Task RicercheUgualiUnaVoltaSola()
    {
        var shared = new[]
        {
            new ImportedTrack("Teardrop", "Massive Attack", durationMs: 330_000),
            new ImportedTrack("Glory Box", "Portishead", durationMs: 305_000),
            new ImportedTrack("Whatever", "Someone", isrc: "USQX91300108"),
        };
        var catalog = new InMemoryImportCatalog(All, delay: 0.002);
        var matcher = new ImportMatcher(catalog);
        // gli stessi brani in tre playlist: il catalogo si interroga una volta per brano
        var result = await matcher.MatchAsync([Collection(shared, "A"), Collection(shared, "B"), Collection(shared.Reverse(), "C")]);
        Assert.All(result, c => Assert.Equal(3, c.Report.Matched));
        Assert.Equal(2, catalog.Searches);
        Assert.Equal(1, catalog.IsrcLookups);
        // e anche in una seconda passata dello stesso matcher
        await matcher.MatchAsync(Collection(shared, "D"));
        Assert.Equal(2, catalog.Searches);

        // otto volte lo stesso brano, cercati insieme: chi arriva dopo aspetta la ricerca già partita
        var busy = new InMemoryImportCatalog(All, delay: 0.005);
        var many = await new ImportMatcher(busy, new ImportMatcher.Options { RemoveDuplicates = false }).MatchAsync(Collection(Enumerable.Repeat(shared[0], 8)));
        Assert.True(many.Items.Count == 8 && many.Report.Matched == 8);
        Assert.Equal(1, busy.Searches);
    }
}
