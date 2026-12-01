using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.VisualTree;
using App.Stato;
using App.Viste;

namespace App.Tests;

/// <summary>Le playlist fissate in cima alla libreria: al massimo tre, e stanno in cima anche nella colonna a sinistra.</summary>
public class Fissate
{
    static IReadOnlyList<Raccolta> Mie(AppModel app) => app.Scaffale.PlaylistLette.Where(p => p.Mia).ToList();

    [AvaloniaFact]
    public void SiFissanoAlMassimoTreEQuelleFissateStannoInCima()
    {
        var (_, app) = Scatti.Prepara("libreria", scuro: true);
        Assert.True(Mie(app).Count >= 4, $"servono almeno quattro playlist mie nel mondo di prova: ce ne sono {Mie(app).Count} su {app.Scaffale.PlaylistLette.Count}");
        Assert.Equal(0, app.Scaffale.QuanteFissate);
        // le fisso dal fondo: la quarta, la terza e la seconda
        var scelte = new[] { Mie(app)[3].Id, Mie(app)[2].Id, Mie(app)[1].Id };
        foreach (var id in scelte)
        {
            app.Scaffale.Fissa(Mie(app).First(p => p.Id == id), true);
            Scatti.Aspetta();
        }
        Assert.Equal(3, app.Scaffale.QuanteFissate);
        // in cima, e nella colonna a sinistra nello stesso ordine
        Assert.All(Mie(app).Take(3), p => Assert.True(p.Fissata));
        Assert.Equal(Mie(app).Take(3).Select(p => p.Id), app.Playlist.Take(3).Select(p => p.Id));

        // la quarta non si può: non si offre e anche chiesta non fa niente
        var quarta = Mie(app).First(p => !p.Fissata);
        Assert.False(app.Scaffale.PuoFissare(quarta));
        app.Scaffale.Fissa(quarta, true);
        Scatti.Aspetta();
        Assert.Equal(3, app.Scaffale.QuanteFissate);

        // una fissata si può sempre togliere, e allora c'è di nuovo posto
        app.Scaffale.Fissa(Mie(app)[0], false);
        Scatti.Aspetta();
        Assert.Equal(2, app.Scaffale.QuanteFissate);
        Assert.True(app.Scaffale.PuoFissare(Mie(app).First(p => !p.Fissata)));
    }

    [AvaloniaFact]
    public void LeSchedeDelleMiePlaylistHannoLaPuntina()
    {
        var (finestra, app) = Scatti.Prepara("libreria", scuro: true);
        var lista = Mie(app)[0];
        // la puntina è un pulsante sulla scheda, con il nome della playlist nell'etichetta
        Assert.Contains(finestra.GetVisualDescendants().OfType<Button>(), b => Avalonia.Automation.AutomationProperties.GetName(b) == $"Pin {lista.Titolo} to the top");
        app.Scaffale.Fissa(lista, true);
        Scatti.Aspetta();
        Assert.Contains(finestra.GetVisualDescendants().OfType<Button>(), b => Avalonia.Automation.AutomationProperties.GetName(b) == $"Unpin {lista.Titolo}");
    }

    [AvaloniaTheory]
    [InlineData(true)]
    [InlineData(false)]
    public void LaLibreriaCoiDuePrimiFissati(bool scuro)
    {
        // lo scatto della libreria con due playlist fissate: in cima, con la puntina sempre in vista
        var (finestra, app) = Scatti.Prepara("libreria", scuro);
        foreach (var id in new[] { Mie(app)[2].Id, Mie(app)[3].Id })
        {
            app.Scaffale.Fissa(Mie(app).First(p => p.Id == id), true);
            Scatti.Aspetta();
        }
        var file = Scatti.Salva(finestra, "libreria-fissate-" + (scuro ? "scuro" : "chiaro"));
        Assert.True(File.Exists(file));
    }
}
