using System.Net;
using System.Reflection;
using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;

namespace App.Tests;

/// <summary>
/// L'uscita dall'account: prima l'invito a una jam e la jam stessa restavano lì, e chi entrava dopo si trovava nella
/// stanza e con l'invito dell'account di prima.
/// </summary>
public class UscitaPulita
{
    sealed class Spento : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable));
    }

    static bool Aspetta(Func<bool> condizione, double secondi = 5)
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

    [AvaloniaFact]
    public void UscendoSiLasciaLaJamESiDimenticaLInvito()
    {
        var server = Server.Comune;
        var proprieta = typeof(Server).GetProperty(nameof(Server.App))!;
        var appDiPrima = server.App;
        try
        {
            var app = new AppModel(new Rete(new HttpClient(new Spento())));
            server.Collega(app);
            var jam = new ProvaJam(app.Servizi.Mondo!);
            app.Servizi.Jam = jam;
            var apertura = jam.Apri();
            Assert.True(Aspetta(() => apertura.IsCompleted), "la jam di prova non si apre");
            Assert.NotNull(jam.Stato);
            server.InvitoJam = new InvitoJam("ABCDEF", app.Servizi.Mondo!.Io, DateTimeOffset.Now);

            server.Staccato(scaduta: false);

            Assert.Null(server.InvitoJam);
            Assert.True(Aspetta(() => jam.Stato is null), "la jam dell'account di prima resta aperta");
        }
        finally
        {
            server.InvitoJam = null;
            proprieta.SetValue(server, appDiPrima);
        }
    }
}
