using System.Net;
using System.Reflection;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;
using App.Viste;

namespace App.Tests;

/// <summary>
/// Modifica profilo aperto mentre la lettura della riservatezza fallisce, poi Salva: prima si salvavano i valori di serie
/// interi, e chi aveva tolto la classifica o la ricerca se le ritrovava accese senza saperlo.
/// </summary>
public class RiservatezzaNonLetta
{
    /// <summary>Il servizio sociale di prova, con le prime letture della riservatezza che falliscono.</summary>
    public class Rotto : DispatchProxy
    {
        public IServizioSociale Vero = null!;
        public int Fallite;
        protected override object? Invoke(MethodInfo? metodo, object?[]? argomenti)
        {
            if (metodo!.Name == nameof(IServizioSociale.Riservatezza) && Fallite-- > 0)
                return Task.FromException<Riservatezza>(new HttpRequestException("offline"));
            return metodo.Invoke(Vero, argomenti);
        }
    }

    sealed class Spento : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable));
    }

    static bool Aspetta(Func<bool> condizione, double secondi = 10)
    {
        var limite = DateTime.UtcNow.AddSeconds(secondi);
        while (DateTime.UtcNow < limite)
        {
            Dispatcher.UIThread.RunJobs();
            if (condizione()) return true;
            Thread.Sleep(10);
        }
        Dispatcher.UIThread.RunJobs();
        return condizione();
    }

    static T Campo<T>(object o, string nome) => (T)o.GetType().GetField(nome, BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(o)!;
    static void Metti(object o, string nome, object valore) => o.GetType().GetField(nome, BindingFlags.NonPublic | BindingFlags.Instance)!.SetValue(o, valore);

    /// <summary>Apre il foglio con la riservatezza vera già scelta e le prime <paramref name="fallite"/> letture rotte.</summary>
    static (FoglioModificaProfilo Foglio, MondoProva Mondo, Window Finestra) Apri(int fallite)
    {
        var app = new AppModel(new Rete(new HttpClient(new Spento())));
        var mondo = app.Servizi.Mondo!;
        mondo.Riservatezza = new Riservatezza { InClassifica = false, Trovabile = false, Richieste = Richieste.Nessuno };
        var sociale = DispatchProxy.Create<IServizioSociale, Rotto>();
        var rotto = (Rotto)(object)sociale;
        rotto.Vero = app.Servizi.Sociale;
        rotto.Fallite = fallite;
        app.Servizi.Sociale = sociale;
        var foglio = new FoglioModificaProfilo(app);
        var finestra = new Window { Width = 900, Height = 800, Content = foglio };
        finestra.Show();
        Assert.True(Aspetta(() => Campo<bool>(foglio, "pronto")), "il foglio non si apre");
        return (foglio, mondo, finestra);
    }

    static void Salva(FoglioModificaProfilo foglio)
    {
        typeof(FoglioModificaProfilo).GetMethod("Salva", BindingFlags.NonPublic | BindingFlags.Instance)!.Invoke(foglio, null);
        Assert.True(Aspetta(() => !Campo<bool>(foglio, "attesa")), "il salvataggio non finisce");
    }

    [AvaloniaFact]
    public void SenzaToccarlaLaRiservatezzaNonTornaAiValoriDiSerie()
    {
        // la lettura fallisce all'apertura e anche al salvataggio: la riservatezza resta com'è sul server
        var (foglio, mondo, finestra) = Apri(fallite: 2);
        Salva(foglio);
        Assert.False(mondo.Riservatezza.InClassifica);
        Assert.False(mondo.Riservatezza.Trovabile);
        Assert.Equal(Richieste.Nessuno, mondo.Riservatezza.Richieste);
        finestra.Close();
    }

    [AvaloniaFact]
    public void SiSalvaSoloQuelloCheSiETocccato()
    {
        // all'apertura fallisce, al salvataggio si legge: vale solo l'interruttore toccato, il resto resta del server
        var (foglio, mondo, finestra) = Apri(fallite: 1);
        Metti(foglio, "riservatezza", Campo<Riservatezza>(foglio, "riservatezza") with { CondividiAscolto = false });
        Salva(foglio);
        Assert.False(mondo.Riservatezza.CondividiAscolto);
        Assert.False(mondo.Riservatezza.InClassifica);
        Assert.False(mondo.Riservatezza.Trovabile);
        Assert.Equal(Richieste.Nessuno, mondo.Riservatezza.Richieste);
        finestra.Close();
    }
}
