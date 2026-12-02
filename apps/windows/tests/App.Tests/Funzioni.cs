using System.Net;
using System.Text;
using App.Design;
using App.Stato;
using App.Viste;
using PlayerModels;
using Taste = PlayerCore.Taste;

namespace App.Tests;

/// <summary>Le funzioni pure dell'interfaccia: conti, regole, testi. L'app Mac non ha prove sue: queste sono nuove.</summary>
public class Funzioni
{
    [Fact]
    public void TestoSopraAccento()
    {
        // il rosso fragola è pieno: sopra ci va il bianco; un accento tenue vuole il testo scuro
        Assert.Equal(Avalonia.Media.Colors.White, Tema.Sopra(Tema.AccentoBase));
        Assert.Equal(Tema.SopraAccento, Tema.Sopra(0xC9E4CA));
        Assert.Equal(0, Tema.Luminanza(0x000000), 6);
        Assert.Equal(1, Tema.Luminanza(0xFFFFFF), 6);
        Assert.Equal(0x6E7FD8u, Tema.DaTesto("#6E7FD8"));
        Assert.Null(Tema.DaTesto("#6E7FD"));
    }

    [Fact]
    public void AccentoTestoSiScurisceSoloSulChiaro()
    {
        var aspetto = new Aspetto();
        Assert.Equal(aspetto.Accento, aspetto.AccentoTesto(scuro: false));
        aspetto.AccentoHex = 0xC9E4CA;
        Assert.Equal(aspetto.Accento, aspetto.AccentoTesto(scuro: true));
        Assert.True(Tema.Luminanza(Tema.Esadecimale(aspetto.AccentoTesto(scuro: false))) < 0.2);
    }

    [Theory]
    [InlineData(0, "0:00")]
    [InlineData(4.6, "0:04")]
    [InlineData(187.9, "3:07")]
    [InlineData(-1, "0:00")]
    [InlineData(double.NaN, "0:00")]
    public void Tempo(double secondi, string atteso) => Assert.Equal(atteso, secondi.ComeTempo());

    [Theory]
    [InlineData(1156, 180, 16, 5)]
    [InlineData(908, 160, 16, 5)]
    [InlineData(200, 180, 16, 2)]
    [InlineData(1156, 120, 28, 8)]
    public void Colonne(double largo, double minimo, double spazio, int attese) => Assert.Equal(attese, Griglia.Colonne(largo, minimo, spazio));

    [Fact]
    public void RigaDelTestoInCorso()
    {
        var righe = Dimostrazione.Versi();
        Assert.Equal(-1, RigheTesto.Indice(righe, 0));
        // parte un filo prima, come si legge cantando
        Assert.Equal(0, RigheTesto.Indice(righe, righe[0].Inizio - 0.1));
        Assert.Equal(1, RigheTesto.Indice(righe, righe[1].Inizio));
        Assert.Equal(righe.Count - 1, RigheTesto.Indice(righe, 10_000));
    }

    [Fact]
    public void DoppioniInCodaHannoNomiDiversi()
    {
        var a = Brano("a"); var b = Brano("b");
        var nomi = PannelloCoda.ConNome([a, b, a]).Select(r => r.Nome).ToList();
        Assert.Equal(["a#0", "b#0", "a#1"], nomi);
    }

    [Theory]
    [InlineData(null, null)]
    [InlineData(0, null)]
    [InlineData(1, "1")]
    [InlineData(1284, "1,284")]
    [InlineData(12_345, "12K")]
    [InlineData(1_250_000, "1.3M")]
    public void NumeroDeiSeguaci(int? seguaci, string? atteso) => Assert.Equal(atteso, VistaRaccolta.Numero(seguaci));

    [Fact]
    public void SeguaciAlSingolare()
    {
        Assert.Equal("1 follower", VistaRaccolta.Seguaci(1));
        Assert.Equal("845 followers", VistaRaccolta.Seguaci(845));
    }

    [Theory]
    [InlineData("carpa", null)]
    [InlineData("", "Write a name")]
    [InlineData("Carpa", "Only lowercase letters, numbers, periods and underscores")]
    [InlineData(".carpa", "A period can't be first or last")]
    [InlineData("car..pa", "No two periods in a row")]
    [InlineData("abcdefghijklmnopqrstuvwxy", "24 characters at most")]
    public void RegoleDelNome(string handle, string? difetto) => Assert.Equal(difetto, RegoleHandle.Difetto(handle));

    [Fact]
    public void CopertinaRidotta()
    {
        var url = new Uri("https://cdn-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg");
        Assert.Equal("https://cdn-images.dzcdn.net/images/cover/abc/250x250-000000-80-0-0.jpg", url.Ridotta(250).ToString());
        var altro = new Uri("https://example.com/foto.jpg");
        Assert.Equal(altro, altro.Ridotta(250));
    }

    [Fact]
    public void GustiPesanoSeguitiCuoriEAlbum()
    {
        var seguito = new Artist { Id = "1", Name = "Uno" };
        var cuori = new[] { Brano("x", "Due", "2"), Brano("y", "Due", "2") };
        var gusti = Taste.TopArtists([], cuori, [seguito], [], limit: 5).Select(w => w.Artist);
        // due cuori (2 + 2) battono un artista seguito (3)
        Assert.Equal(["Due", "Uno"], gusti.Select(a => a.Name).ToList());
    }

    [Fact]
    public void CodaDelLettore()
    {
        var lettore = new Lettore();
        var brani = new[] { Brano("a"), Brano("b"), Brano("c") };
        lettore.Suona(brani[0], brani);
        Assert.Equal(["b", "c"], lettore.Prossimi.Select(b => b.Key).ToList());
        lettore.Avanti();
        Assert.Equal("b", lettore.Corrente!.Key);
        lettore.RiproduciDopo(Brano("d"));
        Assert.Equal(["d", "c"], lettore.Prossimi.Select(b => b.Key).ToList());
        lettore.TogliDaiProssimi(0);
        Assert.Equal(["c"], lettore.Prossimi.Select(b => b.Key).ToList());
        lettore.SvuotaProssimi();
        Assert.Empty(lettore.Prossimi);
        // senza riproduzione automatica, in fondo «avanti» ricomincia da capo
        lettore.Avanti();
        Assert.Equal("a", lettore.Corrente!.Key);
    }

    [Fact]
    public void AggiungiAllaCodaVaSubitoDopoQuelloInCorso()
    {
        var lettore = new Lettore();
        var brani = new[] { Brano("a"), Brano("b"), Brano("c") };
        lettore.Suona(brani[0], brani);
        // tre di fila: subito dopo quello in corso, nell'ordine in cui li si è aggiunti, davanti al resto della lista
        lettore.Accoda(Brano("x"));
        lettore.Accoda(Brano("y"));
        lettore.Accoda(Brano("z"));
        Assert.Equal(["x", "y", "z", "b", "c"], lettore.Prossimi.Select(b => b.Key).ToList());
        // «Play next» passa davanti anche a loro
        lettore.RiproduciDopo(Brano("p"));
        Assert.Equal(["p", "x", "y", "z", "b", "c"], lettore.Prossimi.Select(b => b.Key).ToList());
        // partito il primo dei messi in coda, il prossimo aggiunto va dietro agli altri due rimasti
        lettore.Avanti();
        lettore.Avanti();
        Assert.Equal("x", lettore.Corrente!.Key);
        lettore.Accoda(Brano("w"));
        Assert.Equal(["y", "z", "w", "b", "c"], lettore.Prossimi.Select(b => b.Key).ToList());
        // una lista nuova ricomincia da capo: il prossimo aggiunto va subito dopo quello in corso
        lettore.Suona(brani[1], brani);
        lettore.Accoda(Brano("q"));
        Assert.Equal(["q", "c"], lettore.Prossimi.Select(b => b.Key).ToList());
    }

    [Fact]
    public void TempoPerFinta()
    {
        var adesso = new DateTimeOffset(2026, 11, 27, 21, 0, 0, TimeSpan.Zero);
        var lettore = new Lettore { Adesso = () => adesso };
        lettore.Suona(Brano("a"));
        lettore.Cerca(4.6);
        Assert.Equal(4.6, lettore.Posizione, 6);
        adesso = adesso.AddSeconds(2);
        Assert.Equal(6.6, lettore.Posizione, 6);
        lettore.Alterna();
        adesso = adesso.AddSeconds(10);
        Assert.Equal(6.6, lettore.Posizione, 6);
        Assert.False(lettore.Suonando);
    }

    [Fact]
    public void CurveDellEqualizzatore()
    {
        var suono = new Suono();
        Assert.Equal(22, suono.Curve.Count);
        suono.Applica(suono.Curve.First(c => c.Id == "electronic"));
        Assert.Equal("electronic", suono.Curva);
        suono.ImpostaBanda(0, 30);
        Assert.Equal(12, suono.Guadagni[0]);
        Assert.Null(suono.Curva);
        suono.ImpostaBanda(1, 1.26);
        Assert.Equal(1.5, suono.Guadagni[1]);
    }

    [Fact]
    public void NavigazioneComeUnBrowser()
    {
        var app = new AppModel(new Rete(new HttpClient(new Spento())));
        app.Vai(Pagina.Cerca);
        app.Vai(Pagina.Album("1"));
        Assert.True(app.PuoIndietro);
        app.Indietro();
        Assert.Equal(Pagina.Cerca, app.PaginaAperta);
        Assert.True(app.PuoAvanti);
        app.Vai(Pagina.Libreria);
        Assert.False(app.PuoAvanti);
        app.TestoAperto = true;
        app.Indietro();
        Assert.False(app.TestoAperto);
        Assert.Equal(Pagina.Libreria, app.PaginaAperta);
    }

    [Fact]
    public async Task SenzaReteIlMondoDiProvaInventa()
    {
        var mondo = new MondoProva(new CatalogoPubblico(new Rete(new HttpClient(new Spento()))));
        var materiale = await mondo.MaterialeDiProva();
        Assert.Equal("Viale d'inverno", materiale.Brani[0].Title);
        var amici = await new ProvaSociale(mondo).AmiciInAscolto();
        Assert.Equal(["Giulia", "Tommi", "Sara", "Leo", "Marta", "Nico"], amici.Select(a => a.Nome).ToList());
        Assert.Equal(4, amici.Count(a => a.Suona));
    }

    [Fact]
    public async Task CatalogoPubblicoLeggeBraniEContributori()
    {
        const string json = """
            {"data":[{"id":3818963601,"title":"Dracula (with JENNIE)","duration":209,"preview":"https://p/1.mp3",
              "artist":{"id":134790,"name":"Tame Impala"},"album":{"id":910510411,"title":"Dracula (with JENNIE)","cover_xl":"https://c/1000x1000-x.jpg"},
              "contributors":[{"id":134790,"name":"Tame Impala"},{"id":9,"name":"JENNIE"}]}]}
            """;
        var pubblico = new CatalogoPubblico(new Rete(new HttpClient(new Fisso(json))));
        var brani = await pubblico.Brani("/chart/0/tracks");
        var brano = Assert.Single(brani);
        Assert.Equal("dz:3818963601", brano.Key);
        Assert.Equal("Tame Impala, JENNIE", brano.ArtistLine);
        Assert.Equal(209_000, brano.DurationMs);
        Assert.Equal("910510411", brano.Album?.Id);
    }

    [Fact]
    public async Task ImportazioneDiProva()
    {
        var mondo = new MondoProva(new CatalogoPubblico(new Rete(new HttpClient(new Spento()))));
        var impostazioni = new ProvaImpostazioni(mondo);
        await Assert.ThrowsAsync<Avviso>(() => impostazioni.AnteprimaImportazione([], null));
        await impostazioni.Collega(ServizioMusica.Apple);
        Assert.True(impostazioni.Collegato(ServizioMusica.Apple));
        var anteprima = await impostazioni.AnteprimaImportazione([], null);
        Assert.Contains(anteprima.Voci, v => v.Id == "am-auto");
        var passi = 0;
        var esito = await impostazioni.Importa(new HashSet<string> { "studio", "album" }, (_, _) => passi++);
        Assert.Equal(22, passi);
        Assert.Equal(2, esito.Liste.Count);
        Assert.False(esito.Liste.Single(l => l.Id == "album").DiBrani);
        Assert.Equal(2, esito.Incerti.Count);
    }

    [Fact]
    public async Task ModificaDelProfiloControllaLeRegole()
    {
        var mondo = new MondoProva(new CatalogoPubblico(new Rete(new HttpClient(new Spento()))));
        var conto = new ProvaAccount(mondo);
        var sociale = new ProvaSociale(mondo);
        var mio = await sociale.Profilo(null);
        var modifica = new ModificaProfilo { Nome = "Carpa", Handle = mio.Handle, Accento = 0x6E7FD8, Bio = "Ciao" };
        var salvato = await sociale.Salva(modifica);
        Assert.Equal("Carpa", salvato.Nome);
        Assert.Equal("Carpa", conto.Account!.Nome);
        await Assert.ThrowsAsync<Avviso>(() => sociale.Salva(modifica with { Nome = " " }));
        await Assert.ThrowsAsync<Avviso>(() => sociale.Salva(modifica with { Handle = "giuli" }));
        await Assert.ThrowsAsync<Avviso>(() => sociale.Salva(modifica with { Legami = [new("sito", new Uri("http://example.com"))] }));
    }

    static Track Brano(string chiave, string artista = "Artista", string? id = null) =>
        new() { Key = chiave, Title = chiave.ToUpperInvariant(), Artists = [new ArtistRef(artista, id)], DurationMs = 180_000 };

    /// <summary>Una rete che non risponde mai: come un PC senza connessione.</summary>
    sealed class Spento : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable));
    }

    /// <summary>Una rete che risponde sempre la stessa cosa.</summary>
    sealed class Fisso(string testo) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(testo, Encoding.UTF8, "application/json") });
    }
}
