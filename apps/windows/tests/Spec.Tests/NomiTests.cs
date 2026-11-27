// normalize.json, matcher.json, track-keys.json, song-identity.json: i nomi e le chiavi dei brani.
using System.Text.Json;
using PlayerCore;
using PlayerModels;

namespace Spec.Tests;

public class NomiTests
{
    [Fact]
    public void Normalize()
    {
        var dati = Dati.Leggi("normalize.json");
        var d = new Differenze();
        d.Elenco("versionWords", dati.Testi("versionWords"), PlayerModels.Normalize.VersionWords);
        foreach (var caso in dati.Elenco("cases"))
        {
            var s = caso.S("input");
            d.Uguale($"key({s})", caso.S("key"), PlayerModels.Normalize.Key(s));
            d.Uguale($"fold({s})", caso.S("fold"), PlayerModels.Normalize.Fold(s));
            d.Elenco($"tokens({s})", caso.Testi("tokens"), PlayerModels.Normalize.Tokens(s));
            d.Uguale($"firstArtist({s})", caso.S("firstArtist"), PlayerModels.Normalize.FirstArtist(s));
            d.Elenco($"versionFlags({s})", caso.Testi("versionFlags"), PlayerModels.Normalize.VersionFlags(s).Order(StringComparer.Ordinal));
            d.Uguale($"cleanTitle({s})", caso.S("cleanTitle"), PlayerModels.Normalize.CleanTitle(s));
        }
        d.Verifica();
    }

    static TrackMatcher.Candidate Candidato(JsonElement o) =>
        new(o.S("title"), o.S("artist"), o.SN("album"), o.IN("durationMs"), o.SN("isrc"));

    [Fact]
    public void Matcher()
    {
        var dati = Dati.Leggi("matcher.json");
        var d = new Differenze();
        d.Uguale("accept", dati.D("accept"), TrackMatcher.Accept);
        d.Uguale("ask", dati.D("ask"), TrackMatcher.Ask);
        foreach (var coppia in dati.Elenco("pairs"))
        {
            var nome = coppia.S("name");
            var a = Candidato(coppia.Prendi("a"));
            var b = Candidato(coppia.Prendi("b"));
            d.Vicino($"score {nome}", coppia.D("score"), TrackMatcher.Score(a, b), 1e-12);
            d.Uguale($"verdict {nome}", coppia.S("verdict"), TrackMatcher.VerdictOf(a, b).ToString().ToLowerInvariant());
        }
        foreach (var elenco in dati.Elenco("best"))
        {
            var nome = elenco.S("name");
            var voluto = Candidato(elenco.Prendi("wanted"));
            var voci = elenco.Elenco("items").Select(Candidato).ToList();
            var trovato = TrackMatcher.Best(voluto, Enumerable.Range(0, voci.Count), i => voci[i]);
            d.Uguale($"bestIndex {nome}", elenco.IN("bestIndex"), trovato?.Item);
            d.Vicino($"bestScore {nome}", elenco.DN("bestScore"), trovato?.Score, 1e-12);
        }
        d.Verifica();
    }

    [Fact]
    public void TrackKeys()
    {
        var dati = Dati.Leggi("track-keys.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("hashed"))
            d.Uguale($"hashed({c.S("title")}|{c.S("artist")}|{c.IN("durationMs")})", c.S("key"), TrackKey.Hashed(c.S("title"), c.S("artist"), c.IN("durationMs")));
        foreach (var c in dati.Elenco("isrc"))
            d.Uguale($"isrc({c.S("input")})", c.S("key"), TrackKey.Isrc(c.S("input")));
        foreach (var c in dati.Elenco("best"))
        {
            (string, string)? catalogo = c.Ha("provider") ? (c.Prendi("provider").S("prefix"), c.Prendi("provider").S("id")) : null;
            d.Uguale($"best({c.SN("isrc")}, {catalogo})", c.S("key"), TrackKey.Best(c.SN("isrc"), catalogo, c.S("title"), c.S("artist"), c.IN("durationMs")));
        }
        foreach (var c in dati.Elenco("provider"))
            d.Uguale($"provider({c.S("prefix")}, {c.S("id")})", c.S("key"), TrackKey.Provider(c.S("prefix"), c.S("id")));
        d.Verifica();
    }

    [Fact]
    public void SongIdentityCases()
    {
        var dati = Dati.Leggi("song-identity.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("cases"))
        {
            var titolo = c.S("title");
            var artista = c.S("artist");
            var brano = new Track { Key = c.S("trackKey"), Title = titolo, Artists = artista.Length == 0 ? [] : [new ArtistRef(artista)] };
            d.Uguale($"baseTitle({titolo})", c.S("baseTitle"), SongIdentity.BaseTitle(titolo));
            d.Uguale($"key({titolo}, {artista})", c.S("keyFromStrings"), SongIdentity.Key(titolo, artista));
            d.Uguale($"key(track {titolo})", c.S("keyFromTrack"), SongIdentity.Key(brano));
            d.Uguale($"artistKey({artista})", c.S("artistKey"), SongIdentity.ArtistKey(brano));
        }
        d.Verifica();
    }
}
