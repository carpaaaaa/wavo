using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.VisualTree;
using App.Design;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// I gesti con le mani, senza finestre: trascinare i cursori e scrivere nei campi. Servono a vedere che la pagina, che
/// si ridisegna mentre lo stato cambia, non porta via il controllo da sotto il puntatore a metà gesto.
/// </summary>
public class Gesti
{
    static Point Punto(Control c, double x, double y, Visual finestra) => c.TranslatePoint(new Point(x, y), finestra)!.Value;

    /// <summary>Preme, trascina passando da tutti i punti e rilascia, lasciando ridisegnare fra un passo e l'altro.</summary>
    static void Trascina(Window finestra, params Point[] punti)
    {
        finestra.MouseDown(punti[0], MouseButton.Left);
        Scatti.Aspetta();
        foreach (var p in punti.Skip(1)) { finestra.MouseMove(p); Scatti.Aspetta(); }
        finestra.MouseUp(punti[^1], MouseButton.Left);
        Scatti.Aspetta();
    }

    [AvaloniaFact]
    public void VolumeSiTrascina()
    {
        var (finestra, app) = Scatti.Prepara("home", scuro: false);
        var regolo = finestra.GetVisualDescendants().OfType<Regolo>().Single();
        var w = regolo.Bounds.Width;
        Trascina(finestra, Punto(regolo, w * 0.1, 7, finestra), Punto(regolo, w * 0.5, 7, finestra), Punto(regolo, w * 0.9, 7, finestra));
        Assert.Equal(0.9, app.Lettore.Volume, 2);
        finestra.Close();
    }

    [AvaloniaFact]
    public void DissolvenzaSiTrascina()
    {
        var (finestra, app) = Scatti.Prepara("suono", scuro: false);
        var cursore = finestra.GetVisualDescendants().OfType<Cursore>().Single();
        var w = cursore.Bounds.Width;
        Trascina(finestra, Punto(cursore, 5, 8, finestra), Punto(cursore, w / 3, 8, finestra), Punto(cursore, w - 5, 8, finestra));
        Assert.Equal(12, app.Suono.Dissolvenza);
        finestra.Close();
    }

    [AvaloniaFact]
    public void BandaDellEqualizzatoreSiTrascina()
    {
        var (finestra, app) = Scatti.Prepara("suono", scuro: false);
        var cursori = finestra.GetVisualDescendants().OfType<Cursori>().Single();
        var x = cursori.Bounds.Width / 20;
        var alto = cursori.Bounds.Height - 26;
        // dalla curva pronta in su, poi fino in fondo: la prima mossa toglie la curva scelta e la pagina cambia
        Trascina(finestra, Punto(cursori, x, alto / 2, finestra), Punto(cursori, x, 2, finestra), Punto(cursori, x, alto - 2, finestra));
        Assert.Null(app.Suono.Curva);
        Assert.Equal(-12, app.Suono.Guadagni[0]);
        finestra.Close();
    }

    [AvaloniaFact]
    public void FiltroDellaPlaylistTieneIlCursore()
    {
        var (finestra, app) = Scatti.Prepara("home", scuro: false);
        Raccolta? lista = null;
        Scatti.Aspetta(async () =>
        {
            lista = await app.Servizi.Libreria.Crea("lunga");
            var brani = Enumerable.Range(0, 40).Select(i => new Track
            {
                Key = $"prova:{i}", Title = i % 2 == 0 ? $"Alba {i}" : $"Notte {i}", Artists = [new ArtistRef("Prova")], DurationMs = 200_000,
            }).ToList();
            await app.Servizi.Libreria.Aggiungi(brani, lista.Id);
        });
        app.Vai(Pagina.Playlist(lista!.Id));
        Scatti.Aspetta();
        var campo = finestra.GetVisualDescendants().OfType<TextBox>().Single(t => t.PlaceholderText == "Search in playlist");
        campo.Focus();
        finestra.KeyTextInput("a");
        Scatti.Aspetta();
        finestra.KeyTextInput("lba");
        Scatti.Aspetta();
        Assert.Equal("alba", campo.Text);
        Assert.Equal(20, finestra.GetVisualDescendants().OfType<RigaBrano>().Count());
        finestra.Close();
    }

    [AvaloniaFact]
    public void FoglioEDomandaSiChiudono()
    {
        var (finestra, app) = Scatti.Prepara("libreria", scuro: false);
        app.Foglio = Foglio.NuovaPlaylist;
        Scatti.Aspetta();
        Assert.Contains(finestra.GetVisualDescendants().OfType<TextBlock>(), t => t.Text == "New playlist" && t.FontSize == 21);
        Assert.Single(finestra.GetVisualDescendants().OfType<FoglioPlaylist>());
        finestra.KeyPress(Key.Escape, RawInputModifiers.None, PhysicalKey.Escape, null);
        Scatti.Aspetta();
        Assert.Null(app.Foglio);

        var fatto = false;
        app.Domanda = new Domanda("Delete “prova”?", "It can't be recovered.", "Delete", () => fatto = true);
        Scatti.Aspetta();
        var tasto = finestra.GetVisualDescendants().OfType<Pillola>().Last();
        tasto.RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        Assert.True(fatto);
        Assert.Null(app.Domanda);
        finestra.Close();
    }

    [AvaloniaFact]
    public void LaPaginaNonTornaSuQuandoCambiaIlBrano()
    {
        var (finestra, app) = Scatti.Prepara("home", scuro: false);
        Raccolta? lista = null;
        Scatti.Aspetta(async () =>
        {
            lista = await app.Servizi.Libreria.Crea("lunga");
            await app.Servizi.Libreria.Aggiungi(Enumerable.Range(0, 40).Select(i => new Track
            {
                Key = $"prova:{i}", Title = $"Brano {i}", Artists = [new ArtistRef("Prova")], DurationMs = 200_000,
            }).ToList(), lista.Id);
        });
        app.Vai(Pagina.Playlist(lista!.Id));
        Scatti.Aspetta();
        var scorre = finestra.GetVisualDescendants().OfType<VistaRaccolta>().Single().GetVisualDescendants().OfType<ScrollViewer>().First();
        scorre.Offset = new Vector(0, 900);
        Scatti.Aspetta();
        // il brano numero 30 parte: la pagina si ridisegna ma resta dov'era
        app.Lettore.Suona(new Track { Key = "prova:30", Title = "Brano 30", Artists = [new ArtistRef("Prova")], DurationMs = 200_000 });
        Scatti.Aspetta();
        app.Lettore.Alterna();
        Scatti.Aspetta();
        Assert.Equal(900, scorre.Offset.Y, 0);
        finestra.Close();
    }
}
