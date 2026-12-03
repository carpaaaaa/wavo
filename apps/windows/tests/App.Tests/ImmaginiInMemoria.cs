using System.Net;
using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;

namespace App.Tests;

/// <summary>
/// Le immagini tenute in memoria da <see cref="Rete"/>: una copertina mancata per un attimo torna, e la memoria ha un tetto.
/// </summary>
public class ImmaginiInMemoria
{
    /// <summary>Un PNG vero di un pixel.</summary>
    static readonly byte[] Pixel = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==");

    /// <summary>Una rete che fallisce le prime <c>rotte</c> richieste, poi risponde col pixel.</summary>
    sealed class Ballerina(int rotte) : HttpMessageHandler
    {
        public int Richieste;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c) =>
            Task.FromResult(Interlocked.Increment(ref Richieste) <= rotte
                ? new HttpResponseMessage(HttpStatusCode.ServiceUnavailable)
                : new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(Pixel) });
    }

    static T Aspetta<T>(Task<T> lavoro)
    {
        var limite = DateTime.UtcNow.AddSeconds(10);
        while (!lavoro.IsCompleted && DateTime.UtcNow < limite) { Dispatcher.UIThread.RunJobs(); Thread.Sleep(5); }
        return lavoro.GetAwaiter().GetResult();
    }

    [AvaloniaFact]
    public void UnaCopertinaMancataPerUnAttimoTorna()
    {
        var rete = new Rete(new HttpClient(new Ballerina(rotte: 1))) { AttesaDopoErrore = TimeSpan.FromMilliseconds(80) };
        var url = new Uri("https://cdn.example.com/copertina.jpg");
        Assert.Null(Aspetta(rete.Immagine(url)));
        // subito dopo resta il «niente»: chi si ridisegna a ogni play non martella un indirizzo che non risponde
        Assert.Null(Aspetta(rete.Immagine(url)));
        Thread.Sleep(200);
        Assert.NotNull(Aspetta(rete.Immagine(url)));
        Assert.NotNull(rete.ImmaginePronta(url));
    }

    [AvaloniaFact]
    public void LeImmaginiInMemoriaHannoUnTetto()
    {
        var gestore = new Ballerina(rotte: 0);
        var rete = new Rete(new HttpClient(gestore)) { Massimo = 3 };
        var indirizzi = Enumerable.Range(0, 6).Select(i => new Uri($"https://cdn.example.com/{i}.jpg")).ToList();
        foreach (var url in indirizzi) Assert.NotNull(Aspetta(rete.Immagine(url)));
        // le più vecchie sono uscite, le ultime restano pronte
        Assert.Null(rete.ImmaginePronta(indirizzi[0]));
        Assert.NotNull(rete.ImmaginePronta(indirizzi[5]));
        Assert.Equal(3, indirizzi.Count(u => rete.ImmaginePronta(u) is not null));
        // la stessa immagine chiesta di nuovo, finché c'è, non si rilegge
        var prima = gestore.Richieste;
        Assert.NotNull(Aspetta(rete.Immagine(indirizzi[5])));
        Assert.Equal(prima, gestore.Richieste);
    }
}
