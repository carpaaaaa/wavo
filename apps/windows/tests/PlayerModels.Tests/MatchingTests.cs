// Traduzione di Packages/PlayerModels/Tests/PlayerModelsTests/MatchingTests.swift.
using System.Text.Json;
using PlayerModels;
using C = PlayerModels.TrackMatcher.Candidate;

namespace PlayerModels.Tests;

public class MatchingTests
{
    [Fact]
    public void StessoBranoConCodeDiverse()
    {
        var a = new C("Get Lucky (feat. Pharrell Williams and Nile Rodgers)", "Daft Punk, Pharrell Williams, Nile Rodgers", DurationMs: 369_000);
        var b = new C("Get Lucky", "Daft Punk", DurationMs: 369_500);
        Assert.Equal(TrackMatcher.Verdict.Same, TrackMatcher.VerdictOf(a, b));
    }

    [Fact]
    public void RimasterizzatoÈLoStesso()
    {
        var a = new C("Heroes - 2017 Remaster", "David Bowie", DurationMs: 371_000);
        var b = new C("Heroes", "David Bowie", DurationMs: 370_000);
        Assert.Equal(TrackMatcher.Verdict.Same, TrackMatcher.VerdictOf(a, b));
    }

    [Fact]
    public void DalVivoNonÈLoStesso()
    {
        var a = new C("Heroes (Live)", "David Bowie", DurationMs: 371_000);
        var b = new C("Heroes", "David Bowie", DurationMs: 371_000);
        Assert.NotEqual(TrackMatcher.Verdict.Same, TrackMatcher.VerdictOf(a, b));
    }

    [Fact]
    public void RemixNonÈLoStesso()
    {
        var a = new C("Blinding Lights", "The Weeknd", DurationMs: 200_000);
        var b = new C("Blinding Lights (Remix)", "The Weeknd", DurationMs: 200_000);
        Assert.NotEqual(TrackMatcher.Verdict.Same, TrackMatcher.VerdictOf(a, b));
    }

    [Fact]
    public void ArtistaDiversoStessoTitolo()
    {
        var a = new C("Hallelujah", "Jeff Buckley", DurationMs: 414_000);
        var b = new C("Hallelujah", "Leonard Cohen", DurationMs: 278_000);
        Assert.Equal(TrackMatcher.Verdict.Different, TrackMatcher.VerdictOf(a, b));
    }

    [Fact]
    public void IsrcVince()
    {
        var a = new C("Titolo A", "X", Isrc: "GBUM71029604");
        var b = new C("Tutt'altro", "Y", Isrc: "gbum71029604");
        Assert.Equal(1, TrackMatcher.Score(a, b));
    }

    [Fact]
    public void DurataMoltoDiversaAbbassa()
    {
        var a = new C("Get Lucky", "Daft Punk", DurationMs: 369_000);
        var b = new C("Get Lucky", "Daft Punk", DurationMs: 249_000);
        Assert.NotEqual(TrackMatcher.Verdict.Same, TrackMatcher.VerdictOf(a, b));
    }

    [Fact]
    public void MigliorCandidato()
    {
        var wanted = new C("Get Lucky", "Daft Punk", DurationMs: 369_000);
        C[] list =
        [
            new("Get Lucky (Radio Edit)", "Daft Punk", DurationMs: 249_000),
            new("Get Lucky", "Daft Punk feat. Pharrell Williams", DurationMs: 368_000),
            new("Lucky", "Britney Spears", DurationMs: 206_000),
        ];
        var best = TrackMatcher.Best(wanted, list, x => x);
        Assert.Equal(368_000, best?.Item.DurationMs);
    }

    [Fact]
    public void Chiavi()
    {
        Assert.Equal("isrc:GBUM71029604", TrackKey.Isrc("gb-um7-10-29604"));
        Assert.Equal(TrackKey.Hashed("heroes", "DAVID BOWIE", 370_900), TrackKey.Hashed("Heroes - 2017 Remaster", "David Bowie", 371_200));
        Assert.Equal("Duckwrth", Normalize.FirstArtist("Duckwrth & Shaboozey"));
        Assert.Equal("beyonce", Normalize.Key("Beyoncé"));
    }

    [Fact]
    public void FotografiaJson()
    {
        const string json = """{"key":"isrc:GBUM71029604","title":"T","artists":[{"name":"A"}],"duration_ms":215000}""";
        var track = JsonSerializer.Deserialize<Track>(json, Json.Options)!;
        Assert.Equal(215_000, track.DurationMs);
        Assert.Empty(track.Refs);
        Assert.Equal("A", track.ArtistLine);
        var back = JsonSerializer.Serialize(track, Json.Options);
        Assert.Contains("\"duration_ms\":215000", back);
        // come Swift: i campi vuoti non si scrivono
        Assert.DoesNotContain("\"isrc\"", back);
    }
}

public class NomiDArteTests
{
    [Fact]
    public void SegniComeLettere()
    {
        Assert.Equal(Normalize.Key("Kesha"), Normalize.Key("Ke$ha"));
        Assert.Equal(Normalize.Key("Pink"), Normalize.Key("P!nk"));
        Assert.Equal(Normalize.Key("ASAP Rocky"), Normalize.Key("A$AP Rocky"));
        // fuori dalle parole il segno resta un segno
        Assert.Equal(["100", "bill"], Normalize.Tokens("$100 Bill"));
        Assert.Equal(["help"], Normalize.Tokens("Help!"));
    }

    [Fact]
    public void KeshaTrovaKeDollaroHa()
    {
        var a = new C("TiK ToK", "Kesha", DurationMs: 199_000);
        var b = new C("TiK ToK", "Ke$ha", DurationMs: 200_000);
        Assert.Equal(TrackMatcher.Verdict.Same, TrackMatcher.VerdictOf(a, b));
    }

    [Fact]
    public void LarghezzaPiena()
    {
        // «Ａｄｅｌｅ» scritto a larghezza piena vale «Adele», come con widthInsensitive di Swift
        Assert.Equal("adele", Normalize.Key("Ａｄｅｌｅ"));
    }
}
