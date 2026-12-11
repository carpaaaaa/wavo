using System.Net;
using System.Reflection;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Threading;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Una playlist nuova il cui Save si rompe a metà (creata sì, impostazioni no) e poi si riprova: prima ogni Save ne
/// creava un'altra, e restavano due playlist con lo stesso nome.
/// </summary>
public class PlaylistSenzaDoppioni
{
    /// <summary>La libreria di prova, con il primo salvataggio delle impostazioni che fallisce.</summary>
    public class Ballerina : DispatchProxy
    {
        public IServizioLibreria Vera = null!;
        public int Create, Aggiunte, SalvaRotti = 1;
        public readonly List<string> Chiamate = [];
        protected override object? Invoke(MethodInfo? metodo, object?[]? argomenti)
        {
            lock (Chiamate) Chiamate.Add(metodo!.Name + ":" + SalvaRotti);
            switch (metodo!.Name)
            {
                case nameof(IServizioLibreria.Crea): Create++; break;
                case nameof(IServizioLibreria.Aggiungi): Aggiunte++; break;
                case nameof(IServizioLibreria.Salva) when SalvaRotti-- > 0:
                    return Task.FromException(new HttpRequestException("offline"));
            }
            return metodo.Invoke(Vera, argomenti);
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

    static void Salva(FoglioPlaylist foglio)
    {
        typeof(FoglioPlaylist).GetMethod("Salva", BindingFlags.NonPublic | BindingFlags.Instance)!.Invoke(foglio, null);
        Assert.True(Aspetta(() => !Campo<bool>(foglio, "salvando")), "il salvataggio non finisce");
    }

    [AvaloniaFact]
    public void RiprovandoDopoUnErroreNonNasceUnaSecondaPlaylist()
    {
        var app = new AppModel(new Rete(new HttpClient(new Spento())));
        var libreria = DispatchProxy.Create<IServizioLibreria, Ballerina>();
        var conta = (Ballerina)(object)libreria;
        conta.Vera = app.Servizi.Libreria;
        app.Servizi.Libreria = libreria;
        var brano = new Track { Key = "isrc:TEST00000009", Title = "Uno", Artists = [new ArtistRef("Artista")], DurationMs = 180_000 };
        var chiuso = false;
        var foglio = new FoglioPlaylist(app, id: null, chiudi: () => chiuso = true, conBrani: [brano]);
        var finestra = new Window { Width = 700, Height = 800, Content = foglio };
        finestra.Show();
        // il nome si scrive nella casella, come farebbe una persona
        Campo<TextBox>(foglio, "campoNome").Text = "Serata";
        Dispatcher.UIThread.RunJobs();
        Assert.Equal("Serata", Campo<string>(foglio, "nome"));

        Salva(foglio);
        Assert.False(chiuso);
        Assert.NotNull(Campo<string?>(foglio, "errore"));
        Assert.Equal("Serata", Campo<string>(foglio, "nome"));

        Salva(foglio);
        Assert.True(Aspetta(() => chiuso), "il secondo Save non chiude il foglio: " + string.Join(", ", conta.Chiamate));
        Assert.Equal(1, conta.Create);
        Assert.Equal(1, conta.Aggiunte);
        finestra.Close();
    }
}
