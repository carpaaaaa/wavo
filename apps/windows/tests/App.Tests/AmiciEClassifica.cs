using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using App.Stato;
using App.Viste;

namespace App.Tests;

/// <summary>Gli amici nella lastra a destra della Home, e il banner dei membri nella classifica.</summary>
public class AmiciEClassifica
{
    [AvaloniaFact]
    public void UnAmicoNellaLastraApreIlSuoProfilo()
    {
        var (finestra, app) = Scatti.Prepara("home", scuro: true);
        Assert.True(app.Amici.Count > 0);
        var amico = app.Amici[0];
        var lastra = finestra.GetVisualDescendants().OfType<LastraAmici>().First();
        // la riga è un pulsante con il nome e l'@nome dell'amico
        var riga = lastra.GetVisualDescendants().OfType<Button>()
            .First(b => Avalonia.Automation.AutomationProperties.GetName(b) == $"{amico.Nome}, @{amico.Handle}");
        riga.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        Assert.Equal(TipoPagina.Persona, app.PaginaAperta.Tipo);
        Assert.Equal(amico.Handle, app.PaginaAperta.Id);
    }

    static VoceClassifica Voce(Profilo? aspetto) =>
        new(1, new Persona { Id = "u1", Handle = "ada", Nome = "Ada" }, 3600, aspetto);

    [Fact]
    public void IlBannerInClassificaESoloDeiMembri()
    {
        var banner = new Uri("https://example.org/banner.jpg");
        var profilo = new Profilo { Nome = "Ada", Handle = "ada", Banner = banner };
        // con i bonus dei membri il banner sta dietro la voce
        Assert.Equal(banner, VistaClassifica.BannerDi(Voce(profilo with { Membro = true })));
        // senza i bonus (o con un server che non manda niente) la voce resta quella di sempre
        Assert.Null(VistaClassifica.BannerDi(Voce(profilo)));
        Assert.Null(VistaClassifica.BannerDi(Voce(null)));
        Assert.Null(VistaClassifica.BannerDi(Voce(new Profilo { Nome = "Ada", Handle = "ada", Membro = true })));
    }
}
