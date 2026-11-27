// taste.json e discovery.json: i pesi degli artisti e la radio dopo un brano, su un catalogo finto.
using System.Text.Json;
using PlayerCore;
using PlayerModels;

namespace Spec.Tests;

public class GustiTests
{
    [Fact]
    public void Taste()
    {
        var dati = Dati.Leggi("taste.json");
        var d = new Differenze();
        d.Uguale("halfLifeDays", dati.D("halfLifeDays"), PlayerCore.Taste.HalfLifeDays);
        foreach (var c in dati.Elenco("topArtists"))
        {
            var nome = c.S("name");
            var n = 0;
            var ascolti = c.Elenco("plays").Select(p => new PlayerCore.Taste.Play(
                new Track { Key = $"h:{n++}", Title = "x", Artists = [p.Prendi("artist").Artista()] }, p.Prendi("at").Istante())).ToList();
            var cuori = c.Elenco("hearts").Select(a => new Track { Key = $"h:{n++}", Title = "x", Artists = [a.Artista()] }).ToList();
            var seguiti = c.Elenco("followed").Select(a => new Artist { Id = a.S("id"), Name = a.S("name") }).ToList();
            var album = c.Elenco("albums").Select(a => new Album { Id = $"al{n++}", Title = "x", Artists = [a.Artista()] }).ToList();
            var top = PlayerCore.Taste.TopArtists(ascolti, cuori, seguiti, album, c.Prendi("now").Istante(), c.I("limit"));
            var attesi = c.Elenco("top").ToList();
            d.Elenco($"{nome} order", attesi.Select(a => $"{a.Prendi("artist").S("name")}|{a.Prendi("artist").SN("id")}"),
                top.Select(w => $"{w.Artist.Name}|{w.Artist.Id}"));
            for (var i = 0; i < Math.Min(attesi.Count, top.Count); i++)
                d.Relativo($"{nome} weight {i}", attesi[i].D("weight"), top[i].Weight, 1e-12);
        }
        var g = 0;
        foreach (var c in dati.Elenco("topGenres"))
        {
            var voci = c.Elenco("items").Select(v => (v.D("weight"),
                (IReadOnlyList<Genre>)v.Elenco("genres").Select(x => new Genre(x.I("id"), x.S("name"))).ToList())).ToList();
            d.Elenco($"topGenres {g++}", c.Elenco("top").Select(x => x.I("id")), PlayerCore.Taste.TopGenres(voci, 4).Select(x => x.Id));
        }
        d.Verifica();
    }

    static Track Brano(JsonElement o) => new()
    {
        Key = o.S("key"), Title = o.S("title"), Artists = o.Elenco("artists").Select(a => a.Artista()).ToList(),
        Album = o.Ha("album") ? new AlbumRef(o.Prendi("album").S("title"), o.Prendi("album").SN("id")) : null,
    };

    static List<Track> Brani(JsonElement o) => o.EnumerateArray().Select(Brano).ToList();

    /// <summary>Il catalogo finto del generatore: risponde da tabelle fisse e segna ogni domanda nello stesso formato.</summary>
    sealed class CatalogoFinto : CatalogProvider
    {
        public Dictionary<string, List<Track>> Radio { get; init; } = [];
        public Dictionary<string, List<Track>> Top { get; init; } = [];
        public Dictionary<string, List<Artist>> Vicini { get; init; } = [];
        public List<Track> Classifica { get; init; } = [];
        public List<Artist> Artisti { get; init; } = [];
        public bool Guasto { get; init; }
        readonly List<string> richieste = [];

        public IReadOnlyList<string> Richieste { get { lock (richieste) return richieste.ToList(); } }

        void Segna(string s) { lock (richieste) richieste.Add(s); }
        void Rompi() { if (Guasto) throw CatalogError.BadResponse; }

        public override string Id => "deezer";
        public override string IdPrefix => "dz";

        public override Task<SearchResults> SearchAsync(string query, int limit = 25, CancellationToken cancellationToken = default)
        {
            Segna($"search {query}");
            Rompi();
            var q = Normalize.Fold(query);
            return Task.FromResult(new SearchResults(artists: Artisti.Where(a => Normalize.Fold(a.Name).Contains(q) || q.Contains(Normalize.Fold(a.Name))).ToList()));
        }

        public override Task<Album> AlbumAsync(string id, CancellationToken cancellationToken = default) => throw CatalogError.NotFound;
        public override Task<Artist> ArtistAsync(string id, CancellationToken cancellationToken = default) => throw CatalogError.NotFound;
        public override Task<IReadOnlyList<Album>> ArtistAlbumsAsync(string id, CancellationToken cancellationToken = default) => Task.FromResult<IReadOnlyList<Album>>([]);

        public override Task<IReadOnlyList<Track>> ArtistTopTracksAsync(string id, int limit = 10, CancellationToken cancellationToken = default)
        {
            Segna($"artistTopTracks {id} {limit}");
            Rompi();
            return Task.FromResult<IReadOnlyList<Track>>(Top.GetValueOrDefault(id, []).Take(limit).ToList());
        }

        public override Task<IReadOnlyList<Track>> ArtistRadioAsync(string id, int limit, CancellationToken cancellationToken = default)
        {
            Segna($"artistRadio {id} {limit}");
            Rompi();
            return Task.FromResult<IReadOnlyList<Track>>(Radio.GetValueOrDefault(id, []).Take(limit).ToList());
        }

        public override Task<IReadOnlyList<Artist>> RelatedArtistsAsync(string id, CancellationToken cancellationToken = default)
        {
            Segna($"relatedArtists {id}");
            Rompi();
            return Task.FromResult<IReadOnlyList<Artist>>(Vicini.GetValueOrDefault(id, []));
        }

        public override Task<Charts> ChartsAsync(CancellationToken cancellationToken = default)
        {
            Segna("charts");
            Rompi();
            return Task.FromResult(new Charts(tracks: Classifica));
        }
    }

    static Artist Artista(string id, string nome) => new() { Id = id, Name = nome };

    [Fact]
    public async Task Discovery()
    {
        var dati = Dati.Leggi("discovery.json");
        var d = new Differenze();
        var radioOnde = Brani(dati.Prendi("radioOfSeedArtist"));
        var topSassi = Brani(dati.Prendi("topOfRelated"));
        var topBrace = Brani(dati.Prendi("topOfSecondRelated"));
        var radioGusto = Brani(dati.Prendi("radioOfTasteArtist"));
        var classifica = new Track { Key = "dz:999", Title = "Classifica", Artists = [new ArtistRef("Hit")] };

        foreach (var c in dati.Elenco("more"))
        {
            var nome = c.S("name");
            var catalogo = new CatalogoFinto
            {
                Radio = new() { ["dz:1"] = radioOnde, ["dz:8"] = radioGusto },
                Top = new() { ["dz:2"] = topSassi, ["dz:4"] = topBrace },
                Vicini = new() { ["dz:1"] = [Artista("dz:2", "I Sassi")], ["dz:2"] = [Artista("dz:4", "Brace")] },
                Classifica = [classifica],
                Artisti = [Artista("dz:8", "Tuono"), Artista("dz:10", "Le Ondine"), Artista("dz:1", "Le Onde")],
                Guasto = c.B("catalogueFails"),
            };
            var scoperta = new PlayerCore.Discovery(catalogo);
            var fuori = await scoperta.MoreAsync(Brano(c.Prendi("seed")), c.Testi("avoiding").ToHashSet(), c.I("count"),
                c.Elenco("taste").Select(a => a.Artista()).ToList(), c.Testi("recentArtists").ToHashSet());
            d.Elenco($"{nome} result", c.Elenco("result").Select(x => x.S("key")), fuori.Select(t => t.Key));
            d.Elenco($"{nome} requests", c.Testi("requests"), catalogo.Richieste);
        }

        var home = dati.Prendi("home");
        var cat = home.Prendi("catalogue");
        Dictionary<string, List<Artist>> vicini = [];
        foreach (var p in cat.Prendi("related").EnumerateObject())
            vicini[p.Name] = p.Value.EnumerateArray().Select(x => x.GetString()!.Split(' ', 2)).Select(x => Artista(x[0], x[1])).ToList();
        var catalogoHome = new CatalogoFinto
        {
            Radio = cat.Prendi("radio").EnumerateObject().ToDictionary(p => p.Name, p => Brani(p.Value)),
            Top = cat.Prendi("topTracks").EnumerateObject().ToDictionary(p => p.Name, p => Brani(p.Value)),
            Vicini = vicini,
            Artisti = cat.Elenco("searchArtists").Select(x => x.GetString()!.Split(' ', 2)).Select(x => Artista(x[0], x[1])).ToList(),
        };
        var discovery = new PlayerCore.Discovery(catalogoHome);
        var perche = home.Prendi("becauseYouListen");
        var trovati = await discovery.BecauseYouListenAsync(perche.Prendi("artist").Artista(), perche.Testi("avoiding").ToHashSet(), perche.I("count"));
        d.Elenco("becauseYouListen result", perche.Elenco("result").Select(x => x.S("key")), trovati.Select(t => t.Key));
        d.Elenco("becauseYouListen requests", perche.Testi("requests"), catalogoHome.Richieste);
        ArtistRef[] gusti = [new("Le Onde", "dz:1"), new("Tuono")];
        var mix = home.Prendi("mix");
        var scelta = await discovery.MixAsync(gusti, new HashSet<string>(), mix.I("count"));
        d.Elenco("mix result", mix.Elenco("result").Select(x => x.S("key")), scelta.Select(t => t.Key));
        var simili = home.Prendi("similarArtists");
        var artisti = await discovery.SimilarArtistsAsync(gusti, simili.Testi("excluding").ToHashSet(), simili.I("count"));
        d.Elenco("similarArtists result", simili.Elenco("result").Select(x => $"{x.S("id")} {x.S("name")}"), artisti.Select(a => $"{a.Id} {a.Name}"));
        d.Verifica();
    }
}
