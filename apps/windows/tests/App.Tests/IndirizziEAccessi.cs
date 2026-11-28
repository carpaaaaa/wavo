using System.Net;
using System.Net.Sockets;
using App.Stato;
using PlayerCloud;

namespace App.Tests;

/// <summary>
/// Quello che arriva da fuori (copertine, legami, indirizzi del server), l'accesso nel browser annullato e i comandi dati
/// al lettore web mentre si apre ancora.
/// </summary>
public class IndirizziEAccessi : IDisposable
{
    readonly string cartella = Path.Combine(Path.GetTempPath(), "indirizzi-" + Guid.NewGuid().ToString("N"));

    public IndirizziEAccessi() => Directory.CreateDirectory(cartella);

    public void Dispose()
    {
        try { Directory.Delete(cartella, recursive: true); } catch (Exception) { }
    }

    /// <summary>Una rete che conta le richieste e risponde con pochi byte.</summary>
    sealed class Contata : HttpMessageHandler
    {
        public int Richieste;
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c)
        {
            Interlocked.Increment(ref Richieste);
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent([1, 2, 3]) });
        }
    }

    [Fact]
    public async Task UnFileSiLeggeSoloSeScelto()
    {
        var gestore = new Contata();
        var rete = new Rete(new HttpClient(gestore));
        var percorso = Path.Combine(cartella, "copertina.png");
        await File.WriteAllBytesAsync(percorso, [9, 8, 7], TestContext.Current.CancellationToken);
        var file = new Uri(percorso);
        // lo stesso file, arrivato come indirizzo da fuori (una copertina di un amico): non si apre
        Assert.False(rete.SiApre(file));
        Assert.Null(await rete.Dati(file));
        Assert.Null(await rete.Dati(new Uri("file://attacker.example/s/a.jpg")));
        Assert.Null(await rete.Immagine(new Uri("file://attacker.example/s/a.jpg")));
        // né http, né altro che non sia https
        Assert.Null(await rete.Dati(new Uri("http://cdn.example.com/a.jpg")));
        Assert.Equal(0, gestore.Richieste);
        // scelto qui con il selettore dei file: si legge
        Assert.Equal(file, rete.FileScelto(file));
        Assert.Equal([9, 8, 7], await rete.Dati(file));
        // un file su un'altra macchina non si registra neanche se scelto
        rete.FileScelto(new Uri("file://attacker.example/s/a.jpg"));
        Assert.False(rete.SiApre(new Uri("file://attacker.example/s/a.jpg")));
        // https passa
        Assert.Equal([1, 2, 3], await rete.Dati(new Uri("https://cdn.example.com/a.jpg")));
        Assert.Equal(1, gestore.Richieste);
    }

    [Fact]
    public void IlBrowserApreSoloHttpsOIlServerScelto()
    {
        Assert.True(Server.SiApreNelBrowser(new Uri("https://discord.com/oauth2/authorize?x=1")));
        Assert.True(Server.SiApreNelBrowser(new Uri(Server.Indirizzo, "/v1/auth/google/start")));
        Assert.False(Server.SiApreNelBrowser(new Uri("file://attacker.example/s/setup.exe")));
        Assert.False(Server.SiApreNelBrowser(new Uri("http://attacker.example/")));
        Assert.False(Server.SiApreNelBrowser(new Uri("ms-settings:privacy")));
    }

    [Fact]
    public void LeIntestazioniDiSpotifySoloSullaSuaPagina()
    {
        // Rifai porta il permesso del lettore di Spotify: la finestra lo fa girare solo su open.spotify.com, e lo script
        // stesso si rifiuta altrove (se la pagina cambia fra il controllo e la chiamata).
        Assert.True(AccessoSpotify.DalLettore(new Uri("https://open.spotify.com/collection/tracks")));
        Assert.False(AccessoSpotify.DalLettore(new Uri("http://open.spotify.com/")));
        Assert.False(AccessoSpotify.DalLettore(new Uri("https://accounts.google.com/")));
        Assert.False(AccessoSpotify.DalLettore(new Uri("https://open.spotify.com.attacker.example/")));
        Assert.False(AccessoSpotify.DalLettore(null));
        Assert.StartsWith("if (location.protocol !== 'https:' || location.hostname !== 'open.spotify.com') return", AccessoSpotify.Rifai.TrimStart());
    }

    [Fact]
    public async Task AnnullareLAccessoNelBrowserChiudeTutto()
    {
        // Prima «Cancel» fermava solo l'attesa: il ricevitore ascoltava ancora cinque minuti e il tentativo (col segreto)
        // restava, così un accesso dopo trovava il segreto sbagliato. Ora si chiude tutto, come sul Mac.
        var server = Server.Comune;
        var prima = server.ApriNelBrowser;
        var aperti = new List<Uri>();
        server.ApriNelBrowser = aperti.Add;
        try
        {
            using var ricevitore = new LoopbackReceiver("prova");
            var porta = await ricevitore.StartAsync();
            var tentativo = new DiscordAttempt(DiscordAttemptKind.SignIn, new Uri("https://server.test/v1/auth/google/start"), "segreto");
            using var annulla = new CancellationTokenSource();
            var attesa = server.Account.AspettaIlBrowser(ricevitore, tentativo, "Google", annulla.Token);
            Assert.Same(tentativo, server.DiscordInCorso);
            Assert.Single(aperti);
            annulla.Cancel();
            await attesa.WaitAsync(TimeSpan.FromSeconds(5), TestContext.Current.CancellationToken);
            Assert.Null(server.DiscordInCorso);
            Assert.True(await NessunoAscolta(porta), "il ricevitore ascolta ancora");

            // un tentativo partito dopo non lo toglie chi annulla il suo
            using var altro = new LoopbackReceiver("prova");
            await altro.StartAsync();
            using var ferma = new CancellationTokenSource();
            var vecchio = new DiscordAttempt(DiscordAttemptKind.SignIn, new Uri("https://server.test/a"), "vecchio");
            var nuovo = new DiscordAttempt(DiscordAttemptKind.SignIn, new Uri("https://server.test/b"), "nuovo");
            var attesaVecchia = server.Account.AspettaIlBrowser(altro, vecchio, "Discord", ferma.Token);
            server.DiscordInCorso = nuovo;
            ferma.Cancel();
            await attesaVecchia.WaitAsync(TimeSpan.FromSeconds(5), TestContext.Current.CancellationToken);
            Assert.Same(nuovo, server.DiscordInCorso);
        }
        finally
        {
            server.ApriNelBrowser = prima;
            server.DiscordInCorso = null;
        }
    }

    /// <summary>Vero se, entro qualche secondo, sulla porta non risponde più nessuno.</summary>
    static async Task<bool> NessunoAscolta(int porta)
    {
        var limite = DateTime.UtcNow.AddSeconds(3);
        while (DateTime.UtcNow < limite)
        {
            using var tcp = new TcpClient();
            try { await tcp.ConnectAsync(IPAddress.Loopback, porta); }
            catch (SocketException) { return true; }
            await Task.Delay(50);
        }
        return false;
    }

    [Fact]
    public void UnCaricamentoInAttesaLoSuperaIlComandoDopo()
    {
        // Il lettore web si apre ancora: Carica aspetta. Un Ferma (è partito un brano dal disco) o un altro brano lo
        // tolgono; una pausa lo lascia caricare fermo.
        var comandi = new ComandiInAttesa();
        var primo = comandi.Carica();
        comandi.Ferma();
        Assert.False(comandi.Esito(primo).Vale);

        var secondo = comandi.Carica();
        var terzo = comandi.Carica();
        Assert.False(comandi.Esito(secondo).Vale);
        Assert.Equal((true, true), comandi.Esito(terzo));

        comandi.Pausa();
        Assert.Equal((true, false), comandi.Esito(terzo));
        comandi.Suona();
        Assert.Equal((true, true), comandi.Esito(terzo));
        // un brano nuovo riparte da solo, anche dopo una pausa
        comandi.Pausa();
        var quarto = comandi.Carica();
        Assert.Equal((true, true), comandi.Esito(quarto));
    }
}
