using System.Diagnostics;
using Avalonia.Headless.XUnit;
using App.Stato;
using PlayerCore;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// I brani caricati sul server dell'app (<c>GET /v1/featured</c>) in cima a «Popular right now»: prima loro, poi la
/// classifica senza doppioni. Senza server, o se il server è lento o giù, la Home resta com'era.
/// </summary>
public class BraniInEvidenza
{
    static Track Brano(string chiave, string titolo = "Brano") => new() { Key = chiave, Title = titolo, Artists = [new ArtistRef("Artista")], DurationMs = 180_000 };
    static readonly Track caricato = Brano("wv:abcdefghij234567", "Caricato");

    static IReadOnlyList<Track> Popolari(AppModel app) =>
        Assert.IsType<SezioneHome.Brani>(app.Scoperta.Sezioni.Single(s => s.Id == "popolari").Dentro).Elenco;

    /// <summary>Le classifiche date (o nessuna, come un catalogo che non risponde), e niente consigli: non servono registrazioni.</summary>
    sealed class ScopertaFinta(Charts? classifiche) : IServizioScoperta
    {
        public Task<Charts?> Charts() => Task.FromResult(classifiche);
        public Task<IReadOnlyList<Genre>?> Genres() => Task.FromResult<IReadOnlyList<Genre>?>(null);
        public Task<Charts?> GenreCharts(int id, int limit) => Task.FromResult<Charts?>(null);
        public Task<IReadOnlyList<Track>> Mix(IReadOnlyList<ArtistRef> taste, IReadOnlySet<string> avoiding, int count) => Task.FromResult<IReadOnlyList<Track>>([]);
        public Task<IReadOnlyList<Track>> BecauseYouListen(ArtistRef artist, IReadOnlySet<string> avoiding, int count) => Task.FromResult<IReadOnlyList<Track>>([]);
        public Task<IReadOnlyList<Artist>> SimilarArtists(IReadOnlyList<ArtistRef> to, IReadOnlySet<string> excluding, int count) => Task.FromResult<IReadOnlyList<Artist>>([]);
    }

    /// <summary>Venti brani in classifica; il primo è anche fra quelli in evidenza (stessa chiave).</summary>
    static readonly IReadOnlyList<Track> classifica = Enumerable.Range(0, 20).Select(i => Brano($"dz:{i}")).Prepend(Brano(caricato.Key, "Copia")).ToList();

    static AppModel Home(Charts? classifiche, IReadOnlyList<Track>? inEvidenza)
    {
        var app = new AppModel(new Rete(new HttpClient(new Registrazioni())));
        app.Servizi.Scoperta = new ScopertaFinta(classifiche);
        if (inEvidenza is not null) app.Scoperta.LeggiInEvidenza = _ => Task.FromResult(inEvidenza);
        Scatti.Aspetta(() => app.Scoperta.Carica(app));
        return app;
    }

    [Fact]
    public void PrimaQuelliInEvidenzaPoiLaClassificaSenzaDoppioni()
    {
        // la classifica ha anche lei il brano caricato: resta una volta sola, quella in evidenza
        var fila = Scoperta.Popolari([caricato], classifica);
        Assert.Equal(caricato, fila[0]);
        Assert.Equal(17, fila.Count);
        Assert.Equal(classifica.Skip(1).Take(16).Select(b => b.Key), fila.Skip(1).Select(b => b.Key));
    }

    [Fact]
    public void SenzaInEvidenzaLaFilaEQuellaDiSempre()
    {
        Assert.Equal(classifica.Take(16), Scoperta.Popolari([], classifica));
        Assert.Empty(Scoperta.Popolari([], null));
        // le classifiche non arrivano: restano quelli in evidenza
        Assert.Equal(new[] { caricato }, Scoperta.Popolari([caricato], null));
    }

    [Fact]
    public async Task UnServerLentoOGiuNonFermaLaHome()
    {
        var limite = TimeSpan.FromMilliseconds(200);
        var orologio = Stopwatch.StartNew();
        // una risposta che non arriva mai (e non sente nemmeno l'annullamento): dopo il limite, niente
        Assert.Empty(await Scoperta.EntroIlLimite(_ => new TaskCompletionSource<IReadOnlyList<Track>>().Task, limite));
        Assert.True(orologio.Elapsed < TimeSpan.FromSeconds(5), $"{orologio.Elapsed}");
        Assert.Empty(await Scoperta.EntroIlLimite(_ => Task.FromException<IReadOnlyList<Track>>(new HttpRequestException("giù")), limite));
        Assert.Empty(await Scoperta.EntroIlLimite(_ => throw new InvalidOperationException("subito"), limite));
        Assert.Equal(new[] { caricato }, await Scoperta.EntroIlLimite(_ => Task.FromResult<IReadOnlyList<Track>>([caricato]), limite));
    }

    [AvaloniaFact]
    public void LaHomeLiMetteInCimaAPopularRightNow()
    {
        var fila = Popolari(Home(new Charts(classifica), [caricato]));
        Assert.Equal(caricato, fila[0]);
        Assert.Equal(classifica.Skip(1).Take(16).Select(b => b.Key), fila.Skip(1).Select(b => b.Key));
    }

    [AvaloniaFact]
    public void SenzaServerLaHomeRestaComePrima()
    {
        // nelle prove l'app non è accesa: nessun server in uso, niente richieste, la fila è quella delle classifiche
        var app = Home(new Charts(classifica), null);
        Assert.Null(app.ServerInUso);
        Assert.Equal(classifica.Take(16), Popolari(app));
    }

    [AvaloniaFact]
    public void SenzaClassificheRestanoQuelliInEvidenza()
    {
        Assert.Equal(new[] { caricato }, Popolari(Home(null, [caricato])));
        // e senza né l'una né gli altri la sezione non c'è, come prima
        Assert.DoesNotContain(Home(null, []).Scoperta.Sezioni, s => s.Id == "popolari");
    }

    [Fact]
    public void IlLettoreHaLaSorgenteDelServer()
    {
        // registrata dal lettore col nome dell'app: i brani `wv:` li chiede solo a lei
        var sorgente = new Lettore().ElencoSorgenti().Single(s => s.Id == HostedSource.SourceId);
        Assert.Equal(Marchio.Nome, sorgente.DisplayName);
    }
}
