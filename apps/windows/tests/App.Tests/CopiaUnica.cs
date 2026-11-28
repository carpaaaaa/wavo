namespace App.Tests;

/// <summary>Una copia sola dell'app: la seconda chiama la prima ed esce. Con nomi a caso, mai quello dell'app vera.</summary>
public class CopiaUnica
{
    /// <summary>Su un filo suo: il mutex è di chi l'ha preso, e lo stesso filo lo riprenderebbe.</summary>
    static T SuUnAltroFilo<T>(Func<T> lavoro)
    {
        T risultato = default!;
        var filo = new Thread(() => risultato = lavoro());
        filo.Start();
        Assert.True(filo.Join(TimeSpan.FromSeconds(10)));
        return risultato;
    }

    [Fact]
    public void LaSecondaCopiaChiamaLaPrimaEdEsce()
    {
        var nome = "prova-" + Guid.NewGuid().ToString("N")[..8];
        var prima = IstanzaSola.Prendi(nome);
        Assert.NotNull(prima);
        try
        {
            using var davanti = new ManualResetEventSlim();
            var volte = 0;
            // una chiamata arrivata prima che la finestra ci sia aspetta, e arriva appena c'è chi la porta davanti
            Assert.Null(SuUnAltroFilo(() => IstanzaSola.Prendi(nome)));
            Thread.Sleep(200);
            prima.QuandoChiamata(() => { Interlocked.Increment(ref volte); davanti.Set(); });
            Assert.True(davanti.Wait(TimeSpan.FromSeconds(5)), "la prima copia non è stata chiamata");
            davanti.Reset();
            Assert.Null(SuUnAltroFilo(() => IstanzaSola.Prendi(nome)));
            Assert.True(davanti.Wait(TimeSpan.FromSeconds(5)), "la seconda chiamata non è arrivata");
            Assert.Equal(2, Volatile.Read(ref volte));
        }
        finally { prima.Dispose(); }
        // chiusa la prima, il posto è libero
        Assert.True(SuUnAltroFilo(() =>
        {
            using var dopo = IstanzaSola.Prendi(nome);
            return dopo is not null;
        }));
    }
}
