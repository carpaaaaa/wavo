using App.Stato;

namespace App.Tests;

/// <summary>
/// Il volume fra un avvio e l'altro: prima ogni avvio ripartiva dal massimo, qualunque livello si fosse lasciato.
/// Le preferenze qui restano in memoria.
/// </summary>
public class VolumeRicordato
{
    [Fact]
    public void IlVolumeLasciatoTornaAlLancioDopo()
    {
        try
        {
            var prima = new Lettore();
            prima.Volume = 0.35;

            var dopo = new Lettore();
            Assert.Equal(1, dopo.Volume);
            dopo.RicordaVolume();
            Assert.Equal(0.35, dopo.Volume, 6);
        }
        finally { Preferenze.Imposta("volume", (string?)null); }
    }

    /// <summary>Come all'avvio vero: il volume passa dal file delle preferenze su disco e si rilegge da lì.</summary>
    [Theory]
    [InlineData(0.0)]
    [InlineData(0.35)]
    [InlineData(1.0)]
    public void IlVolumePassaDalFileSuDisco(double livello)
    {
        var cartella = Path.Combine(Path.GetTempPath(), "volume-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(cartella);
        var file = Path.Combine(cartella, "impostazioni.json");
        try
        {
            Preferenze.Usa(file);
            // si parte da un livello diverso, così il valore cambia e si scrive anche per 1
            var prima = new Lettore { Volume = livello == 0.5 ? 0.6 : 0.5 };
            prima.Volume = livello;
            Assert.True(File.Exists(file));

            // un altro avvio: le preferenze si rileggono dal file (0 e 1 ci stanno scritti come numeri interi)
            Preferenze.Usa(file);
            Assert.Equal(livello, Preferenze.Numero("volume"));
            var dopo = new Lettore();
            dopo.RicordaVolume();
            Assert.Equal(livello, dopo.Volume, 6);
        }
        finally
        {
            Preferenze.SoloInMemoria();
            try { Directory.Delete(cartella, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void AncheIlSilenzioResta()
    {
        try
        {
            new Lettore { Volume = 0 };
            var dopo = new Lettore();
            dopo.RicordaVolume();
            Assert.Equal(0, dopo.Volume);
        }
        finally { Preferenze.Imposta("volume", (string?)null); }
    }

    [Fact]
    public void SenzaNienteSalvatoParteDalMassimo()
    {
        Preferenze.Imposta("volume", (string?)null);
        var lettore = new Lettore();
        lettore.RicordaVolume();
        Assert.Equal(1, lettore.Volume);
    }

    [Fact]
    public void UnValoreFuoriScalaSiRiporta()
    {
        try
        {
            Preferenze.Imposta("volume", 7.5);
            var lettore = new Lettore();
            lettore.RicordaVolume();
            Assert.Equal(1, lettore.Volume);
            Preferenze.Imposta("volume", "rotto");
            var altro = new Lettore { Volume = 0.5 };
            Preferenze.Imposta("volume", "rotto");
            altro.RicordaVolume();
            Assert.Equal(0.5, altro.Volume);
        }
        finally { Preferenze.Imposta("volume", (string?)null); }
    }
}
