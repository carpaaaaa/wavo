using App.Stato;

namespace App.Tests;

/// <summary>
/// Le regolazioni del suono fra un avvio e l'altro: prima a ogni avvio tornavano quelle di serie (dissolvenza di 6 s,
/// curva piatta, volume uniforme normale), qualunque cosa si fosse scelto. Le preferenze qui restano in memoria.
/// </summary>
public class SuonoRicordato
{
    [Fact]
    public void LeRegolazioniSceltePrimaTornanoAlLancioDopo()
    {
        try
        {
            var prima = new Suono();
            prima.Ricorda();
            prima.Dissolvenza = 0;
            prima.Volume = VolumeUniforme.Alto;
            prima.AlbumSenzaPause = false;
            prima.RicordaPerUscita = false;
            prima.ImpostaBanda(3, 4.5);
            // la seconda banda arriva con la curva già personalizzata: si salva lo stesso
            prima.ImpostaBanda(7, -2);

            var dopo = new Suono();
            dopo.Ricorda();
            Assert.Equal(0, dopo.Dissolvenza);
            Assert.Equal(VolumeUniforme.Alto, dopo.Volume);
            Assert.False(dopo.AlbumSenzaPause);
            Assert.False(dopo.RicordaPerUscita);
            Assert.Equal(4.5, dopo.Guadagni[3]);
            Assert.Equal(-2, dopo.Guadagni[7]);
            Assert.Null(dopo.Curva);
        }
        finally { Preferenze.Imposta("suono", (string?)null); }
    }

    [Fact]
    public void UnaPreferenzaRottaLasciaQuelleDiSerie()
    {
        try
        {
            Preferenze.Imposta("suono", "{non e json");
            var suono = new Suono();
            suono.Ricorda();
            Assert.Equal(6, suono.Dissolvenza);
            Assert.Equal(VolumeUniforme.Normale, suono.Volume);
        }
        finally { Preferenze.Imposta("suono", (string?)null); }
    }
}
