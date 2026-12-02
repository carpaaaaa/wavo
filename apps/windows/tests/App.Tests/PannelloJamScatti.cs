using Avalonia.Headless.XUnit;
using App.Stato;

namespace App.Tests;

/// <summary>
/// Il pannello della jam col mondo di prova: fuori da una stanza (chi non ha sostenuto il progetto vede «Start a jam» e
/// l'invito ai sostenitori) e dentro una stanza col titolo, la riga e «Shown in Rooms for you». Salva gli scatti.
/// </summary>
public class PannelloJamScatti
{
    [AvaloniaFact]
    public void FuoriEDentro()
    {
        var (finestra, app) = Scatti.Prepara("pannello:jam", scuro: false);
        Scatti.Aspetta();
        var fuori = Scatti.Salva(finestra, "jam-fuori-chiaro");
        Assert.True(new FileInfo(fuori).Length > 10_000);
        var prova = (ProvaJam)app.Servizi.Jam;
        Scatti.Aspetta(() => prova.Riempi(mia: true));
        prova.Stato = prova.Stato! with { Annuncio = new AnnuncioStanza("Late night synths", "Slow electronic for the evening", Pubblica: true) };
        Scatti.Aspetta();
        var dentro = Scatti.Salva(finestra, "jam-dentro-chiaro");
        Assert.True(new FileInfo(dentro).Length > 10_000);
        finestra.Close();
    }
}
