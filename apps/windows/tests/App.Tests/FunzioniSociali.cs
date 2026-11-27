using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.VisualTree;
using App.Design;
using App.Stato;
using App.Viste;

namespace App.Tests;

/// <summary>I conti delle pagine sociali (tinte, badge, password) e qualche gesto: l'app Mac non ha prove sue, queste sono nuove.</summary>
public class FunzioniSociali
{
    [Theory]
    [InlineData(0x6E7FD8u)]
    [InlineData(0xD07AA8u)]
    [InlineData(0x2F7C74u)]
    [InlineData(0x808080u)]
    public void OklchAndataERitorno(uint hex)
    {
        var c = Oklch.DaHex(hex);
        var di = c.Dentro(c.L, c.C).Hex;
        foreach (var spostamento in new[] { 16, 8, 0 })
            Assert.InRange(Math.Abs((int)((di >> spostamento) & 0xFF) - (int)((hex >> spostamento) & 0xFF)), 0, 1);
    }

    [Fact]
    public void BiancoENeroDecidonoIlTemaDellaScheda()
    {
        Assert.True(TintaProfilo.Neutro(0x000000));
        Assert.True(TintaProfilo.Neutro(0xFFFFFF));
        Assert.False(TintaProfilo.Neutro(0x6E7FD8));
        // il nero fa la scheda scura anche nell'app chiara, il bianco la fa chiara anche nell'app scura
        Assert.True(new TintaProfilo([0x000000, 0x6E7FD8], 135, scuroApp: false).Scuro);
        Assert.False(new TintaProfilo([0xFFFFFF, 0xD07AA8], 135, scuroApp: true).Scuro);
        // nelle anteprime del foglio vale il tema dell'app
        Assert.False(new TintaProfilo([0x000000, 0x6E7FD8], 135, scuroApp: false, seguiNeutri: false).Scuro);
        // due tinte: il tema dell'app
        Assert.True(new TintaProfilo([0x6E7FD8, 0xD07AA8], 135, scuroApp: true).Scuro);
    }

    [Fact]
    public void LaSfumaturaNonPassaDalGrigio()
    {
        var tinta = new TintaProfilo([0x6E7FD8, 0xD07AA8], 135, scuroApp: false);
        Assert.Equal(8, tinta.Fondo.Count);
        // ogni passo ha un colore: nessuno scende verso il grigio a metà strada
        foreach (var (colore, _) in tinta.Fondo) Assert.True(Oklch.DaHex(Tema.Esadecimale(colore)).C > 0.03);
        // il verso come nel CSS: 135 gradi va dall'alto a sinistra al basso a destra
        Assert.True(tinta.Inizio.Point.X < 0.5 && tinta.Inizio.Point.Y < 0.5);
        Assert.True(tinta.Fine.Point.X > 0.5 && tinta.Fine.Point.Y > 0.5);
    }

    [Fact]
    public void TinteDellaScheda()
    {
        var vuoto = new Profilo { Nome = "a", Handle = "a" };
        Assert.Equal(ProfiloEstensioni.TinteDiBase, vuoto.TinteScheda());
        var uno = vuoto with { Accento = 0x6E7FD8 };
        var due = uno.TinteScheda();
        Assert.Equal(2, due.Count);
        Assert.Equal(0x6E7FD8u, due[0]);
        // la vicina gira di 28 gradi
        var giro = (Oklch.DaHex(due[1]).H - Oklch.DaHex(due[0]).H + 360) % 360;
        Assert.InRange(giro, 24, 32);
        Assert.Equal([0x111111u, 0x222222u], (vuoto with { Sfumatura = [0x111111, 0x222222, 0x333333] }).TinteScheda());
    }

    [AvaloniaFact]
    public void LeFormeDeiBadgeSiLeggono()
    {
        _ = new DisegnoBadge("founder");
        var percorsi = CatalogoBadge.Percorsi.Distinct().ToList();
        Assert.True(percorsi.Count > 30);
        foreach (var d in percorsi)
        {
            var b = Geometry.Parse(d).Bounds;
            Assert.True(b.Width > 0 || b.Height > 0, d);
            Assert.InRange(b.X, -1, 24);
            Assert.InRange(b.Bottom, 0, 25);
        }
    }

    [Fact]
    public void CurveComeNelCss()
    {
        foreach (var c in new[] { Curva.Molla, Curva.Giro, Curva.EaseInOut, Curva.EaseOut })
        {
            Assert.Equal(0, c.Valore(0), 6);
            Assert.Equal(1, c.Valore(1), 6);
            var prima = 0.0;
            for (var x = 0.05; x < 1; x += 0.05) { var v = c.Valore(x); Assert.True(v >= prima - 1e-9); prima = v; }
        }
        Assert.Equal(0.5, Curva.EaseInOut.Valore(0.5), 3);
    }

    [Fact]
    public void BadgeALivelli()
    {
        var p = new Profilo { Nome = "a", Handle = "a", BadgeOttenuti = [new Badge("minutes_10k"), new Badge("founder")] };
        // chi ha i 10k ha passato anche i 1k, pure se l'elenco non lo dice
        Assert.True(FoglioBadge.Possiede(p, "minutes_1k"));
        Assert.False(FoglioBadge.Possiede(p, "minutes_100k"));
        var da = FoglioBadge.DaSbloccare(p).Select(b => b.Id).ToList();
        Assert.Contains("minutes_100k", da);
        Assert.DoesNotContain("minutes_1k", da);
        Assert.DoesNotContain("founder", da);
        Assert.Equal("85,180 more minutes", FamigliaBadge.Minuti.Manca(85_180));
        Assert.Equal("1 day in a row", FamigliaBadge.Serie.Fatto(1));
        Assert.Equal("64 followers on your top playlist", FamigliaBadge.Curatore.Fatto(64));
        Assert.Equal("Listening time", FoglioBadge.Categoria("minutes_1k"));
        Assert.Null(FamigliaBadge.Di("founder"));
    }

    [Theory]
    [InlineData("", 0)]
    [InlineData("corta", 0)]
    [InlineData("abcdefgh", 1)]
    [InlineData("abcdefg1A", 2)]
    [InlineData("unaPasswordLunga7", 3)]
    public void ForzaDellaPassword(string password, int attesa) => Assert.Equal(attesa, VistaAccesso.ForzaDi(password));

    [Theory]
    [InlineData(64 * 3600 + 12 * 60, "64 h 12 min")]
    [InlineData(3 * 3600, "3 h")]
    [InlineData(12 * 60, "12 min")]
    public void OreDiAscolto(int secondi, string atteso) => Assert.Equal(atteso, secondi.ComeOre());

    [AvaloniaFact]
    public void UnBadgeApreLaSuaFinestra()
    {
        var (finestra, app) = Scatti.Prepara("profilo", scuro: false);
        var striscia = finestra.GetVisualDescendants().OfType<StrisciaBadge>().First();
        var cella = striscia.GetVisualDescendants().OfType<Border>().First(b => b.Width == 28);
        var punto = cella.TranslatePoint(new Point(14, 14), finestra)!.Value;
        finestra.MouseMove(punto);
        finestra.MouseDown(punto, MouseButton.Left);
        finestra.MouseUp(punto, MouseButton.Left);
        Scatti.Aspetta();
        Assert.Equal("badge", app.Foglio?.Tipo);
        Assert.Equal(":founder", app.Foglio?.Id);
        Assert.NotEmpty(finestra.GetVisualDescendants().OfType<FoglioBadge>());
        finestra.Close();
    }

    [AvaloniaFact]
    public async Task IlFoglioDelProfiloSalva()
    {
        var (finestra, app) = Scatti.Prepara("profilo", scuro: false);
        FoglioModificaProfilo.ProssimaScheda = FoglioModificaProfilo.Scheda.Aspetto;
        app.Foglio = Foglio.ModificaProfilo;
        Scatti.Aspetta();
        var foglio = finestra.GetVisualDescendants().OfType<FoglioModificaProfilo>().Single();
        // il carattere «Serif», poi «Save»
        var serif = foglio.GetVisualDescendants().OfType<TextBlock>().First(t => t.Text == "Serif");
        var punto = serif.TranslatePoint(new Point(5, 5), finestra)!.Value;
        finestra.MouseDown(punto, MouseButton.Left);
        finestra.MouseUp(punto, MouseButton.Left);
        Scatti.Aspetta();
        var salva = finestra.GetVisualDescendants().OfType<TextBlock>().First(t => t.Text == "Save");
        punto = salva.TranslatePoint(new Point(5, 5), finestra)!.Value;
        finestra.MouseDown(punto, MouseButton.Left);
        finestra.MouseUp(punto, MouseButton.Left);
        Scatti.Aspetta();
        Assert.Null(app.Foglio);
        Assert.Equal(Profilo.CarattereNome.Serif, app.Profilo?.Carattere);
        Assert.Equal(Profilo.CarattereNome.Serif, (await app.Servizi.Sociale.Profilo(null)).Carattere);
        finestra.Close();
    }

    [AvaloniaFact]
    public void SenzaAccountSiVedeLaPorta()
    {
        var (finestra, app) = Scatti.Prepara("home", scuro: false);
        Assert.Empty(finestra.GetVisualDescendants().OfType<VistaAccesso>());
        ((ProvaAccount)app.Servizi.Account).Account = null;
        Scatti.Aspetta();
        Assert.NotEmpty(finestra.GetVisualDescendants().OfType<VistaAccesso>());
        finestra.Close();
    }

    [AvaloniaFact]
    public void LeGifSiAnimano()
    {
        // due fotogrammi di 4 pixel, rosso e blu
        var dati = Convert.FromBase64String("R0lGODdhBAAEAKIAAAAAAP8mAAQz/////wAAAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQFCgAEACwAAAAABAAEAAADBBi63JEAIfkEBQoABAAsAAAAAAQABAAAAwQoutySADs=");
        Assert.Equal(2, GifViva.Leggi(dati, 100)?.Quanti);
    }

    [AvaloniaFact]
    public void IMovimentiPartonoPassandoci()
    {
        var (finestra, app) = Scatti.Prepara("home", scuro: false);
        var adesso = 100.0;
        var orologio = Movimenti.Orologio;
        try
        {
            Movimenti.Accesi = true;
            Movimenti.Orologio = () => adesso;
            app.Vai(Pagina.Profilo);
            Scatti.Aspetta();
            // passando sopra un badge: il cartellino col nome e il movimento
            var striscia = finestra.GetVisualDescendants().OfType<StrisciaBadge>().First();
            var cella = striscia.GetVisualDescendants().OfType<Border>().First(b => b.Width == 28);
            finestra.MouseMove(cella.TranslatePoint(new Point(14, 14), finestra)!.Value);
            Scatti.Aspetta();
            Assert.Single(striscia.Children.OfType<CartellinoBadge>());
            Assert.True(striscia.GetVisualDescendants().OfType<DisegnoBadge>().First().Attivo);

            // la macchina da scrivere: lettera per lettera, poi il nome intero
            var tinta = new TintaProfilo([0x6E7FD8, 0xD07AA8], 135, scuroApp: false);
            var nome = new NomeProfilo("carpa", Profilo.EffettoNome.Macchina, Profilo.CarattereNome.Jakarta, tinta);
            var prova = new Window { Content = nome, Width = 300, Height = 100 };
            prova.Show();
            Scatti.Aspetta();
            Assert.Equal(0, nome.Battute);
            adesso += 0.25;
            Assert.Equal(3, nome.Battute);
            adesso += 5;
            Assert.Equal(5, nome.Battute);
            prova.Close();
        }
        finally
        {
            Movimenti.Accesi = false;
            Movimenti.Orologio = orologio;
            finestra.Close();
        }
    }
}
