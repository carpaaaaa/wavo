// I fogli dell'app (sul Mac `.sheet` in Finestra.swift): quale controllo per quale foglio.
using Avalonia.Controls;
using App.Stato;

namespace App.Viste;

public static class Fogli
{
    /// <summary>Il contenuto di un foglio, con la sua misura; chi lo mostra gli mette intorno la scheda.</summary>
    public static Control Per(AppModel app, Foglio foglio) => foglio.Tipo switch
    {
        "modificaProfilo" => new FoglioModificaProfilo(app),
        "nuovaPlaylist" => new FoglioPlaylist(app, null, conBrano: foglio.Brano),
        "modificaPlaylist" => new FoglioPlaylist(app, foglio.Id),
        "badge" => FoglioBadge.DaFoglio(app, foglio),
        _ => new FoglioImporta(app),
    };
}
