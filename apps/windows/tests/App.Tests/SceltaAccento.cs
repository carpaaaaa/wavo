using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless.XUnit;
using Avalonia.Interactivity;
using Avalonia.LogicalTree;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.VisualTree;
using App.Design;

namespace App.Tests;

/// <summary>
/// L'accento a piacere scelto coi cursori: mentre si trascina si vede in tutta l'app ma non si ricorda, e quando la
/// finestrella si chiude diventa l'accento scelto. Salva anche lo scatto della finestrella, chiara e scura.
/// </summary>
public class SceltaAccento
{
    [AvaloniaFact]
    public void ICursoriScelgonoLAccento()
    {
        foreach (var scuro in new[] { false, true })
        {
            var (finestra, app) = Scatti.Prepara("impostazioni", scuro);
            app.Aspetto.AccentoHex = 0xF71735;
            Scatti.Aspetta();
            var pulsante = finestra.GetVisualDescendants().OfType<Button>().First(b => AutomationProperties.GetName(b) == "Accent: custom color");
            pulsante.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Scatti.Aspetta();

            var finestrella = pulsante.FindAncestorOfType<PozzettoColore>()!.Finestrella;
            Assert.True(finestrella.IsOpen);
            var contenuto = (Control)finestrella.Content!;
            var strisce = contenuto.GetVisualDescendants().OfType<StrisciaColore>().ToList();
            Assert.Equal(2, strisce.Count);

            // la tinta a 0,6 del giro (216 gradi, un blu): l'app lo mostra subito, ma l'accento scelto non cambia ancora
            strisce[0].Cambiato!(0.6);
            Scatti.Aspetta();
            var atteso = Tema.Esadecimale(HsvColor.ToRgb(216, Tema.Colore(0xF71735).ToHsv().S, Tema.Colore(0xF71735).ToHsv().V));
            Assert.Equal(0xF71735u, app.Aspetto.AccentoHex);
            Assert.Equal(Tema.Colore(atteso), ((ISolidColorBrush)Application.Current!.Resources["Accento"]!).Color);

            if (TopLevel.GetTopLevel(contenuto) is { } radice && radice.Bounds.Width > 0)
            {
                Directory.CreateDirectory(Scatti.Cartella);
                using var immagine = new RenderTargetBitmap(new PixelSize((int)(radice.Bounds.Width * 2), (int)(radice.Bounds.Height * 2)), new Vector(192, 192));
                immagine.Render(radice);
                immagine.Save(Path.Combine(Scatti.Cartella, $"accento-cursori-{(scuro ? "scuro" : "chiaro")}.png"));
            }
            Scatti.Salva(finestra, $"accento-anteprima-{(scuro ? "scuro" : "chiaro")}");

            // chiusa la finestrella, il blu è l'accento scelto
            finestrella.Hide();
            Scatti.Aspetta();
            Assert.Equal(atteso, app.Aspetto.AccentoHex);
            finestra.Close();
        }
    }
}
