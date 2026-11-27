// lyrics-choice.json e lyrics-service.json: quale testo si sceglie, e chi lo dà.
using System.Text;
using System.Text.Json;
using PlayerCore;
using PlayerModels;

namespace Spec.Tests;

public class SceltaTestiTests
{
    const double Tempo = 1e-9;

    static LrclibRecord? Voce(JsonElement e) => e.Nullo() ? null : JsonSerializer.Deserialize<LrclibRecord>(e.GetRawText());
    static List<LrclibRecord> Voci(JsonElement e) => e.EnumerateArray().Select(x => Voce(x)!).ToList();

    [Fact]
    public void Nomi()
    {
        var dati = Dati.Leggi("lyrics-choice.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("names"))
        {
            var s = c.S("input");
            d.Uguale($"clean({s})", c.S("clean"), Lrclib.Clean(s));
            d.Uguale($"key({s})", c.S("key"), Lrclib.Key(s));
            d.Uguale($"firstArtist({s})", c.S("firstArtist"), Lrclib.FirstArtist(s));
        }
        foreach (var c in dati.Elenco("cacheKey"))
            d.Uguale($"cacheKey({c.S("title")}, {c.S("artist")}, {c.DN("duration")})", c.S("key"), Lrclib.CacheKey(c.S("title"), c.S("artist"), c.DN("duration")));

        var q = dati.Prendi("trackQuery");
        var brano = new Track
        {
            Key = "dz:1", Title = "Luce bianca", Artists = [new ArtistRef("Le Onde"), new ArtistRef("I Sassi")], Album = new AlbumRef("Tetti"), DurationMs = 212_500,
        };
        var domanda = new LyricsQuery(brano);
        d.Uguale("trackQuery title", q.S("title"), domanda.Title);
        d.Uguale("trackQuery artist", q.S("artist"), domanda.Artist);
        d.Uguale("trackQuery album", q.SN("album"), domanda.Album);
        d.Vicino("trackQuery duration", q.DN("duration"), domanda.Duration, Tempo);
        d.Uguale("trackQuery cacheKey", q.S("cacheKey"), domanda.CacheKey);

        foreach (var c in dati.Elenco("urls"))
        {
            var caso = $"url({c.S("title")}, {c.S("artist")}, {c.SN("album")}, {c.DN("duration")})";
            d.Uguale($"{caso} get", c.SN("get"), Lrclib.GetUrl(c.S("title"), c.S("artist"), c.SN("album"), c.DN("duration"))?.AbsoluteUri);
            d.Elenco($"{caso} search", c.Testi("search"), Lrclib.SearchUrls(c.S("title"), c.S("artist")).Select(u => u.AbsoluteUri));
        }
        foreach (var c in dati.Elenco("stanzaStarts"))
            d.Elenco($"stanzaStarts({c.SN("plain")?.Replace("\n", "\\n")}, {c.I("lineCount")})", c.Elenco("stanzaStarts").Select(x => x.GetInt32()),
                Lrclib.StanzaStarts(c.SN("plain"), c.I("lineCount")));
        d.Verifica();
    }

    [Fact]
    public void CandidatiEMigliore()
    {
        var dati = Dati.Leggi("lyrics-choice.json");
        var d = new Differenze();
        var voci = Voci(dati.Prendi("searchRecords"));
        foreach (var c in dati.Elenco("filter"))
        {
            var caso = $"{c.S("title")}|{c.S("artist")}|{c.DN("duration")}";
            d.Elenco($"candidates {caso}", c.Elenco("candidates").Select(x => x.GetInt32()),
                Lrclib.Candidates(voci, c.S("title"), c.S("artist"), c.DN("duration")).Select(r => r.Id ?? -1));
            d.Uguale($"best {caso}", c.IN("best"), Lrclib.Best(voci, c.S("title"), c.S("artist"), c.DN("duration"))?.Id);
        }
        d.Verifica();
    }

    [Fact]
    public void Versioni()
    {
        var dati = Dati.Leggi("lyrics-choice.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("choose"))
        {
            var nome = c.S("name");
            var primaria = Voce(c.Prendi("primary"));
            var altre = Voci(c.Prendi("others"));
            var scelta = LrcVersions.Choose(primaria, altre, c.DN("duration"));
            d.Uguale($"choose {nome} id", c.IN("chosenId"), scelta?.Id);
            d.Uguale($"choose {nome} synced", c.SN("chosenSyncedLyrics"), scelta?.SyncedLyrics);
            d.Uguale($"pick {nome}", c.IN("pickOnly"), LrcVersions.Pick(primaria, altre)?.Id);
        }
        foreach (var c in dati.Elenco("shifted"))
            d.Uguale($"shifted({c.S("lrc")}, {c.D("delta")})", c.S("shifted"), LrcVersions.Shifted(c.S("lrc"), c.D("delta")));
        foreach (var c in dati.Elenco("result"))
            Risultato(d, $"result {c.S("name")}", c.Prendi("result"), Lrclib.Result(Voce(c.Prendi("record")), c.DN("trackDuration")));
        d.Verifica();
    }

    static void Risultato(Differenze d, string caso, JsonElement atteso, LyricsResult trovato)
    {
        var tipo = trovato switch
        {
            LyricsResult.Synced => "synced", LyricsResult.Plain => "plain", LyricsResult.InstrumentalCase => "instrumental", _ => "none",
        };
        d.Uguale($"{caso} kind", atteso.S("kind"), tipo);
        if (trovato is LyricsResult.Synced s && atteso.S("kind") == "synced") TestiTests.Testo(d, caso, atteso.Prendi("lyrics"), s.Lyrics);
        if (trovato is LyricsResult.Plain p && atteso.S("kind") == "plain") d.Uguale($"{caso} text", atteso.S("text"), p.Text);
    }

    /// <summary>La rete finta del generatore: <c>/api/get</c> sempre uguale, <c>/api/search</c> secondo l'artista; stato negativo = niente rete.</summary>
    sealed class ReteFinta(JsonElement risposte) : IHttpClient
    {
        public List<string> Chieste { get; } = [];

        public Task<HttpResponse> SendAsync(HttpRequest request, CancellationToken cancellationToken = default)
        {
            lock (Chieste) Chieste.Add(request.Url.AbsoluteUri);
            var url = request.Url;
            var parametri = System.Web.HttpUtility.ParseQueryString(url.Query);
            var artista = parametri["artist_name"] ?? "";
            JsonElement? r = url.AbsolutePath == "/api/get" ? risposte.Prendi("get")
                : risposte.Prendi("searchByArtist").TryGetProperty(artista, out var x) ? x : null;
            if (r is not { } scelta) return Task.FromResult(new HttpResponse(url, 200, Encoding.UTF8.GetBytes("[]")));
            var stato = scelta.I("status");
            if (stato < 0) throw new HttpRequestException("network down");
            var corpo = scelta.Prendi("body");
            var dati = corpo.Nullo() ? [] : Encoding.UTF8.GetBytes(corpo.GetRawText());
            return Task.FromResult(new HttpResponse(url, stato, dati));
        }
    }

    [Fact]
    public async Task FonteDaCapoAFondo()
    {
        var dati = Dati.Leggi("lyrics-choice.json");
        var d = new Differenze();
        foreach (var c in dati.Elenco("provider"))
        {
            var nome = c.S("name");
            var q = c.Prendi("query");
            var domanda = new LyricsQuery(q.S("title"), q.S("artist"), q.SN("album"), q.DN("duration"));
            var richieste = c.Prendi("requests");
            d.Uguale($"{nome} get url", richieste.SN("get"), Lrclib.GetUrl(domanda.Title, domanda.Artist, domanda.Album, domanda.Duration)?.AbsoluteUri);
            d.Elenco($"{nome} search urls", richieste.Testi("search"), Lrclib.SearchUrls(domanda.Title, domanda.Artist).Select(u => u.AbsoluteUri));

            var rete = new ReteFinta(c.Prendi("responses"));
            var fonte = new LrclibProvider(rete, new ClientIdentity("genera", "1"));
            var esito = await fonte.LookupAsync(domanda);
            var atteso = c.Prendi("result");
            switch (esito)
            {
                case LyricsLookup.Found f:
                    d.Uguale($"{nome} kind", atteso.S("kind"), "found");
                    if (atteso.S("kind") != "found") break;
                    var p = f.Value;
                    d.Uguale($"{nome} version", atteso.SN("version"), p.Provenance.Version);
                    d.Uguale($"{nome} provider", atteso.S("provider"), p.Provenance.Provider);
                    d.Uguale($"{nome} wordTimingIsReal", atteso.B("wordTimingIsReal"), p.Provenance.WordTimingIsReal);
                    d.Vicino($"{nome} recordDuration", atteso.DN("recordDuration"), p.Provenance.RecordDuration, Tempo);
                    d.Uguale($"{nome} plain", atteso.SN("plain"), p.Plain);
                    d.Uguale($"{nome} instrumental", atteso.B("instrumental"), p.Instrumental);
                    TestiTests.Testo(d, nome, atteso.Prendi("lyrics"), p.Lyrics);
                    break;
                case LyricsLookup.NotFoundCase:
                    d.Uguale($"{nome} kind", atteso.S("kind"), "notFound");
                    break;
                default:
                    d.Uguale($"{nome} kind", atteso.S("kind"), "unavailable");
                    break;
            }
        }
        d.Verifica();
    }

    /// <summary>Una fonte finta che risponde sempre uguale e segna di essere stata chiesta.</summary>
    sealed class FonteFinta(string id, LyricsLookup risposta, List<string> registro) : ILyricsProvider
    {
        public string Id => id;

        public Task<LyricsLookup> LookupAsync(LyricsQuery query, CancellationToken cancellationToken = default)
        {
            lock (registro) registro.Add(id);
            return Task.FromResult(risposta);
        }
    }

    [Fact]
    public async Task Servizio()
    {
        var dati = Dati.Leggi("lyrics-service.json");
        var d = new Differenze();
        var durate = dati.Prendi("lifetimesSeconds");
        d.Uguale("estimated lifetime", durate.D("estimated"), LyricsCache.EstimatedLifetime.TotalSeconds);
        d.Uguale("negative lifetime", durate.D("negative"), LyricsCache.NegativeLifetime.TotalSeconds);
        d.Uguale("incomplete lifetime", durate.D("incomplete"), LyricsCache.IncompleteLifetime.TotalSeconds);

        IReadOnlyList<TimedLine> righe = [new TimedLine(1, 2, [new TimedWord("uno", 1, 1)])];
        LyricsLookup Fonte(JsonElement p, string id) => p.S("kind") switch
        {
            "notFound" => LyricsLookup.NotFound,
            "unavailable" => LyricsLookup.Unavailable,
            _ => new LyricsLookup.Found(new ProvidedLyrics(
                p.B("lines") ? new Lyrics(righe, p.Ha("wordTimingIsReal") && p.B("wordTimingIsReal")) : null,
                new LyricsProvenance(id, p.Ha("wordTimingIsReal") && p.B("wordTimingIsReal")),
                p.SN("plain"), p.B("instrumental"))),
        };
        foreach (var c in dati.Elenco("cases"))
        {
            var nome = c.S("name");
            var fonti = c.Elenco("providers").ToList();
            var registro = new List<string>();
            var servizio = new LyricsService([new FonteFinta("lrclib", Fonte(fonti[0], "lrclib"), registro), new FonteFinta("ttml", Fonte(fonti[1], "ttml"), registro)]);
            var risposta = await servizio.LyricsAsync(new LyricsQuery("Luce bianca", "Le Onde", Duration: 125));
            d.Elenco($"{nome} asked", c.Testi("asked"), registro);
            var a = c.Prendi("answer");
            var tipo = risposta.Result switch
            {
                LyricsResult.Synced => "synced", LyricsResult.Plain => "plain", LyricsResult.InstrumentalCase => "instrumental", _ => "none",
            };
            d.Uguale($"{nome} kind", a.S("kind"), tipo);
            d.Uguale($"{nome} provider", a.SN("provider"), risposta.Provenance?.Provider);
            d.Uguale($"{nome} wordTimingIsReal", a.Ha("wordTimingIsReal") ? a.B("wordTimingIsReal") : (bool?)null, risposta.Lyrics?.WordTimingIsReal);
        }
        d.Verifica();
    }
}
