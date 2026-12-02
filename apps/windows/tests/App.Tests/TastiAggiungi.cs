using System.Reflection;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using App.Design;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// I tasti «Add to queue» e «Add to playlist» come sul Mac: sulle righe compaiono passando sopra, il selettore si apre
/// con «New playlist» in cima e le playlist modificabili; sulle schede della Home stanno sopra la copertina, nascosti
/// finché il puntatore non è sopra. «Add to queue» mette il brano subito dopo quello in corso. Salva anche lo scatto.
/// </summary>
public class TastiAggiungi
{
    static Track Brano(string key, string titolo) => new() { Key = key, Title = titolo, Artists = [new ArtistRef("Orchestra di prova")], DurationMs = 200_000 };

    [AvaloniaFact]
    public void RigaESchedaConTasti()
    {
        var (finestra, app) = Scatti.Prepara("libreria", scuro: false);
        Scatti.Aspetta(() => app.Scaffale.Rileggi());
        var inCorso = Brano("t:1", "Mare fermo");
        var dopo = Brano("t:2", "Quasi casa");
        app.Lettore.Suona(inCorso, [inCorso, dopo]);
        var nuovo = Brano("t:3", "Nove e un quarto");
        var riga = new RigaBrano(app, nuovo, [nuovo], numero: 1, copertina: true);
        var scheda = new SchedaBrano(app, nuovo, () => { }) { Width = 180 };
        var prova = new Window { Width = 900, Height = 560, Content = new StackPanel { Margin = new Thickness(24), Spacing = 24, Children = { riga, scheda } } };
        prova.Show();
        Scatti.Aspetta();
        prova.UpdateLayout();

        // il puntatore sopra la riga: i due tasti compaiono prima del cuore
        typeof(RigaBrano).GetMethod("Sopra", BindingFlags.NonPublic | BindingFlags.Instance)!.Invoke(riga, [true]);
        var coda = riga.GetVisualDescendants().OfType<PulsanteCoda>().Single();
        var playlist = riga.GetVisualDescendants().OfType<PulsantePlaylist>().Single();
        Assert.Equal(1, coda.Opacity);
        Assert.Equal(1, playlist.Opacity);
        // sulla scheda, senza puntatore, non si vedono
        Assert.Equal(0, scheda.GetVisualDescendants().OfType<PulsanteCoda>().Single().Opacity);
        scheda.GetVisualDescendants().OfType<PulsanteCoda>().Single().Visibile = true;
        scheda.GetVisualDescendants().OfType<PulsantePlaylist>().Single().Visibile = true;

        playlist.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        Assert.True(playlist.Aperto);
        Scatti.Salva(prova, "aggiungi-tasti-chiaro");
        playlist.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        Assert.False(playlist.Aperto);

        // «Add to queue» dalla riga: subito dopo quello in corso, e per un attimo la spunta
        coda.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        Assert.True(coda.ConEsito);
        Assert.Equal(["t:3", "t:2"], app.Lettore.Prossimi.Select(b => b.Key).ToList());
        prova.Close();
        finestra.Close();
    }
}
