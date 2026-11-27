// I fogli dell'app (sul Mac `.sheet` in Finestra.swift): quale controllo per quale foglio.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using App.Design;
using App.Stato;
using static App.Design.Ui;

namespace App.Viste;

public static class Fogli
{
    /// <summary>Il contenuto di un foglio, con la sua misura; chi lo mostra gli mette intorno la scheda.</summary>
    public static Control Per(AppModel app, Foglio foglio) => foglio.Tipo switch
    {
        "modificaProfilo" => new FoglioModificaProfilo(app),
        "nuovaPlaylist" => new FoglioPlaylist(app, null),
        "modificaPlaylist" => new FoglioPlaylist(app, foglio.Id),
        "badge" => FoglioBadge.DaFoglio(app, foglio),
        _ => InArrivo(app, "Import"),
    };

    /// <summary>Un foglio che non c'è ancora (l'importazione arriva dopo): dice cosa ci sarà.</summary>
    static Control InArrivo(AppModel app, string titolo)
    {
        var pila = Pila(6, Testo(titolo, 17, Peso.Grassetto), Testo("In the works", 13, Peso.Medio, "Inchiostro2"),
                        new Pillola("Close", () => app.Foglio = null, quieta: true) { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 18, 0, 0) });
        pila.Margin = new Thickness(24);
        return new Border { Width = 520, Child = pila }.Fondo("Fondo");
    }
}
