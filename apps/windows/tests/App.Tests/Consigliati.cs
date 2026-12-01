using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace App.Tests;

/// <summary>In fondo a una mia playlist: cinque brani consigliati, da ricaricare e da aggiungere.</summary>
public class Consigliati
{
    static Track Brano(int n, string nome = "Consigliato") => new() { Key = $"prova:c{n}", Title = $"{nome} {n}", Artists = [new ArtistRef("Artista")], DurationMs = 180_000 };

    static List<Button> Piu(Window finestra) => finestra.GetVisualDescendants().OfType<Button>()
        .Where(b => Avalonia.Automation.AutomationProperties.GetName(b) == "Add to this playlist").ToList();

    static List<string> Titoli(Window finestra) => finestra.GetVisualDescendants().OfType<RigaBrano>()
        .Select(r => Avalonia.Automation.AutomationProperties.GetName(r) ?? "").Where(n => n.StartsWith("Consigliato")).ToList();

    static void Premi(Window finestra, string testo) =>
        finestra.GetVisualDescendants().OfType<Button>().First(b => b.GetVisualDescendants().OfType<TextBlock>().Any(t => t.Text == testo))
            .RaiseEvent(new RoutedEventArgs(Button.ClickEvent));

    (Window Finestra, AppModel App, Raccolta Lista, Func<int> Ricerche) ApriPagina(bool scuro = true)
    {
        var (finestra, app) = Scatti.Prepara("libreria", scuro);
        // senza le copertine registrate le playlist di prova sono vuote: due brani, perché ci sia da dove partire
        var scelta = app.Scaffale.PlaylistLette.First(p => p.Mia);
        app.Scaffale.Aggiungi([Brano(900, "Base"), Brano(901, "Base")], scelta.Id);
        Scatti.Aspetta();
        var lista = app.Scaffale.PlaylistLette.First(p => p.Id == scelta.Id);
        var ricerche = 0;
        // un servizio finto di consigli: a ogni ricerca una serie nuova di brani, mai gli stessi
        app.Lettore.TrovaAltri = (seme, evitare, recenti, quanti) =>
        {
            var inizio = ricerche++ * 100;
            return Task.FromResult<IReadOnlyList<Track>>(Enumerable.Range(0, quanti).Select(i => Brano(inizio + i)).ToList());
        };
        app.Vai(Stato.Pagina.Playlist(lista.Id));
        Scatti.Aspetta();
        return (finestra, app, lista, () => ricerche);
    }

    [AvaloniaFact]
    public void CinqueConsigliatiInFondoAUnaMiaPlaylist()
    {
        var (finestra, _, _, ricerche) = ApriPagina();
        Assert.Equal(5, Piu(finestra).Count);
        Assert.Equal(["Consigliato 0", "Consigliato 1", "Consigliato 2", "Consigliato 3", "Consigliato 4"], Titoli(finestra).Select(t => t.Split(',')[0]));
        Assert.Equal(1, ricerche());
    }

    [AvaloniaFact]
    public void ConRefreshSiCambiano()
    {
        var (finestra, _, _, ricerche) = ApriPagina();
        Premi(finestra, "Refresh");
        Scatti.Aspetta();
        Assert.Equal(2, ricerche());
        Assert.Equal(5, Piu(finestra).Count);
        Assert.Equal(["Consigliato 100", "Consigliato 101", "Consigliato 102", "Consigliato 103", "Consigliato 104"], Titoli(finestra).Select(t => t.Split(',')[0]));
    }

    [AvaloniaFact]
    public void ConIlPiuUnBranoEntraNellaPlaylistEUnAltroPrendeIlSuoPosto()
    {
        var (finestra, app, lista, _) = ApriPagina();
        var prima = lista.Voci.Count;
        Piu(finestra)[0].RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        var dopo = app.Scaffale.PlaylistLette.First(p => p.Id == lista.Id);
        Assert.Equal(prima + 1, dopo.Voci.Count);
        Assert.Contains(dopo.Voci, v => v.Brano.Title == "Consigliato 0");
        // ancora cinque, e quello aggiunto non c'è più fra i consigliati
        Assert.Equal(5, Piu(finestra).Count);
        Assert.Equal(1, Titoli(finestra).Count(t => t.StartsWith("Consigliato 0,")));
    }

    [AvaloniaTheory]
    [InlineData(true)]
    [InlineData(false)]
    public void LoScattoDellaPlaylistConIConsigliati(bool scuro)
    {
        var (finestra, _, _, _) = ApriPagina(scuro);
        // in fondo alla pagina, dove stanno i consigliati
        finestra.GetVisualDescendants().OfType<ScrollViewer>().First(s => s.Extent.Height > s.Viewport.Height).ScrollToEnd();
        Scatti.Aspetta();
        var file = Scatti.Salva(finestra, "playlist-consigliati-" + (scuro ? "scuro" : "chiaro"));
        Assert.True(File.Exists(file));
    }
}
