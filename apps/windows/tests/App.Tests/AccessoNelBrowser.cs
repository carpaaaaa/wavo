using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Interactivity;
using Avalonia.Threading;
using Avalonia.VisualTree;
using App.Stato;
using App.Viste;
using PlayerCloud;

namespace App.Tests;

/// <summary>
/// L'accesso con Google e con Discord dall'inizio alla fine, com'è sul PC: la pagina d'accesso vera, un server finto su
/// 127.0.0.1 che fa la parte del server e di Google, il ricevitore vero, un «browser» che segue i rinvii fino a
/// 127.0.0.1, lo scambio del biglietto e la pagina che cambia. Le risposte hanno la forma di adesso: le ha scritte
/// <c>privateUser</c> di server/src/users.js (30 novembre 2026, coi bonus dei membri e lo stile neon).
/// </summary>
public sealed class AccessoNelBrowser : IDisposable
{
    const string Biglietto = "atk_abcdefghijklmnopqrstuvwxyz234567";
    const string Token = "ses_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    /// <summary>Un account appena nato da Google: niente password, un @nome provvisorio da scegliere.</summary>
    const string UtenteNuovo = """{"id":"5d0c3f7e-9a7e-4f43-9a51-2f7d3c1b8e20","handle":"user_k3m9q2","display_name":"Carpa","bio":"","pronouns":"","location":"","accent":null,"banner_color":null,"avatar":null,"banner":null,"background":null,"theme":null,"card":null,"plate":null,"name_effect":"none","avatar_ring":null,"status":null,"showcase":[],"anthem":null,"anthems":[],"links":[],"badges":[],"featured_badges":[],"created_at":1795999999000,"note":null,"views":0,"discord":null,"email":"carpa@example.com","email_verified":true,"has_password":false,"google":true,"taste":null,"needs_handle_review":true,"language":"it","privacy":{"share_listening":"friends","private_until":null,"friend_requests":"everyone","discoverable":true,"show_playlists":true,"leaderboard":true,"show_views":true,"show_discord":false,"share_taste":false,"follow_policy":"everyone","show_follow_counts":true,"song_reactions":"friends"}}""";

    /// <summary>Un membro con tutto: bordo e anello neon, decorazione, gusti, nota, stato, legami, canzoni, un badge sconosciuto.</summary>
    const string UtenteMembro = """{"id":"0b8d1c1e-5c5e-4d5f-9a59-0c3a5a6f2d10","handle":"carpa","display_name":"carpa","bio":"ciao","pronouns":"he/him","location":"Milano","accent":"#F71735","banner_color":"#101010","avatar":{"url":"/v1/media/avatarkey","type":"image/png","animated":false},"banner":null,"background":{"url":"/v1/media/bgkey","type":"image/gif","animated":true},"theme":{"colors":["#F71735","#FFFFFF"],"angle":135,"font":"grotesk","mix":64},"card":{"opacity":0.7,"blur":18},"plate":{"style":"neon"},"name_effect":"wave","avatar_ring":{"color":"#F2C14E","style":"neon","decoration":"orbit"},"status":{"emoji":"🎧","text":"in cuffia","expires_at":1796003600000},"showcase":[{"kind":"track","key":"isrc:TEST00000001","title":"Brano 1","artists":[{"name":"Artista"}],"album":{"title":"Disco"},"duration_ms":181234.5,"artwork":"https://cdn.example.com/a.jpg"},{"kind":"playlist","id":"p1","name":"Lista"}],"anthem":{"key":"isrc:TEST00000001","title":"Brano 1","artists":[{"name":"Artista"}],"album":{"title":"Disco"},"duration_ms":181234.5,"artwork":"https://cdn.example.com/a.jpg"},"anthems":[{"key":"isrc:TEST00000001","title":"Brano 1","artists":[{"name":"Artista"}],"album":{"title":"Disco"},"duration_ms":181234.5,"artwork":"https://cdn.example.com/a.jpg"},{"key":"isrc:TEST00000002","title":"Brano 2","artists":[{"name":"Artista"}],"album":{"title":"Disco"},"duration_ms":181234.5,"artwork":"https://cdn.example.com/a.jpg"}],"links":[{"kind":"website","url":"https://example.com","label":"Sito"},{"kind":"bluesky","url":"https://bsky.app/x"}],"badges":[{"id":"founder","awarded_at":1795999995000},{"id":"member","tier":2,"awarded_at":1795999996000},{"id":"season_top10","season":"2026-10","rank":7,"awarded_at":1795999997000},{"id":"nuovo_badge_futuro","awarded_at":1795999998000}],"featured_badges":[{"id":"member"}],"created_at":1795913600000,"note":{"text":"nuovo disco","expires_at":1796003600000,"created_at":1795999999000},"views":12,"discord":{"username":"carpa"},"email":"carpa@example.com","email_verified":true,"has_password":true,"google":true,"taste":{"top_artists":[{"name":"Artista","weight":1}],"top_genres":[{"name":"pop","weight":0.5}],"updated_at":1796000000000},"needs_handle_review":false,"language":"en","privacy":{"share_listening":"friends","private_until":1796000060000,"friend_requests":"everyone","discoverable":true,"show_playlists":true,"leaderboard":true,"show_views":true,"show_discord":false,"share_taste":true,"follow_policy":"approve","show_follow_counts":true,"song_reactions":"everyone"}}""";

    readonly ServerFinto finto = new();
    readonly Server server = Server.Comune;
    readonly Action<Uri> browserDiPrima;
    readonly string cartella = Path.Combine(Path.GetTempPath(), "accesso-" + Guid.NewGuid().ToString("N"));
    /// <summary>Le pagine che il «browser» ha mostrato alla fine, dopo tutti i rinvii.</summary>
    readonly ConcurrentQueue<(Uri Dove, string Pagina)> pagine = new();
    Window? finestra;

    public AccessoNelBrowser()
    {
        Directory.CreateDirectory(cartella);
        browserDiPrima = server.ApriNelBrowser;
        server.Staccato(scaduta: false);
        server.AvvisoAccesso = null;
        // il controllo dell'avvio è già andato (qui non si chiede al server vero): la pagina mostra il modulo
        server.Stato = Server.StatoServer.Pronto;
        UsaDeposito(new InMemorySessionStore());
        server.ApriNelBrowser = Browser;
        DiarioAccesso.Percorso = Path.Combine(cartella, DiarioAccesso.NomeFile);
    }

    void UsaDeposito(ISessionStore deposito) => server.Ricostruisci(finto.Indirizzo, deposito);

    public void Dispose()
    {
        finestra?.Close();
        server.ApriNelBrowser = browserDiPrima;
        server.Staccato(scaduta: false);
        server.AvvisoAccesso = null;
        server.Stato = Server.StatoServer.Controllo;
        server.Ricostruisci();
        DiarioAccesso.Percorso = null;
        finto.Dispose();
        try { Directory.Delete(cartella, recursive: true); } catch (Exception) { }
    }

    string Diario() => File.Exists(DiarioAccesso.Percorso) ? File.ReadAllText(DiarioAccesso.Percorso!) : "";

    /// <summary>Il diario non porta mai niente di segreto: né il biglietto, né il token, né il segreto PKCE, né l'email.</summary>
    void DiarioPulito()
    {
        var diario = Diario();
        Assert.DoesNotContain("atk_", diario);
        Assert.DoesNotContain("ses_", diario);
        Assert.DoesNotContain("@example.com", diario);
        foreach (var segreto in finto.Segreti) Assert.DoesNotContain(segreto, diario);
    }

    /// <summary>Un deposito del token che non scrive, come la Gestione credenziali di Windows quando dice di no.</summary>
    sealed class DepositoRotto : ISessionStore
    {
        public string? Load() => null;
        public void Save(string token) => throw new System.ComponentModel.Win32Exception(1312);
        public void Clear() { }
    }

    /// <summary>Il browser predefinito: segue i rinvii (dal server a «Google», da lì a 127.0.0.1) come Chrome o Edge.</summary>
    void Browser(Uri url) => _ = Task.Run(async () =>
    {
        using var http = new HttpClient(new SocketsHttpHandler { UseCookies = false, AllowAutoRedirect = true }) { Timeout = TimeSpan.FromSeconds(20) };
        try
        {
            using var risposta = await http.GetAsync(url);
            pagine.Enqueue((risposta.RequestMessage!.RequestUri!, await risposta.Content.ReadAsStringAsync()));
        }
        catch (Exception errore)
        {
            pagine.Enqueue((url, "browser: " + errore.Message));
        }
    });

    /// <summary>La pagina d'accesso vera dentro una finestra senza schermo, con l'account del server vero.</summary>
    AppModel Apri()
    {
        var app = new AppModel(new Rete(new HttpClient(new Spento()))) { };
        app.Servizi.Account = server.Account;
        finestra = new Window { Width = 1280, Height = 800, Content = new Ingresso(app) };
        finestra.Show();
        Scatti.Aspetta();
        return app;
    }

    IEnumerable<string> Testi() =>
        finestra?.GetVisualDescendants().OfType<TextBlock>().Where(t => t.IsEffectivelyVisible).Select(t => t.Text ?? "") ?? [];

    void Premi(string nome)
    {
        var tasto = finestra!.GetVisualDescendants().OfType<Button>().FirstOrDefault(b =>
            b.IsEffectivelyVisible && (Avalonia.Automation.AutomationProperties.GetName(b) == nome || b.GetVisualDescendants().OfType<TextBlock>().Any(t => t.Text == nome)))
            ?? throw new Xunit.Sdk.XunitException($"no button «{nome}»");
        tasto.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Dispatcher.UIThread.RunJobs();
    }

    /// <summary>Fa girare l'interfaccia finché la condizione vale (al massimo qualche secondo).</summary>
    static bool Finche(Func<bool> condizione, double secondi = 15)
    {
        var limite = DateTime.UtcNow.AddSeconds(secondi);
        while (DateTime.UtcNow < limite)
        {
            Dispatcher.UIThread.RunJobs();
            if (condizione()) return true;
            Thread.Sleep(15);
        }
        Dispatcher.UIThread.RunJobs();
        return condizione();
    }

    string Stato() =>
        $"Texts: {string.Join(" | ", Testi())}. Server: {string.Join(", ", finto.Richieste)}. Pages: {string.Join(", ", pagine.Select(p => p.Dove))}. " +
        $"Notice: {server.AvvisoAccesso}. In use: {server.InUso}. Log: {Diario()}";

    /// <summary>
    /// Il caso di carpa sul PC: Google nel browser va, si torna all'app e non succede niente. Prima della correzione
    /// <c>Server.Comune.InUso</c> era falso (l'ordine dei campi statici) e il biglietto si buttava via: questa prova restava
    /// sulla pagina d'accesso, senza scambio e senza una parola.
    /// </summary>
    [AvaloniaFact]
    public void ConGoogleSiEntraFinoAllaSceltaDelNome()
    {
        Apri();
        Assert.Contains("Continue with Google", Testi());
        Premi("Continue with Google");

        Assert.True(Finche(() => Testi().Contains("Choose your @name")), "still on the sign-in page. " + Stato());
        Assert.Equal("user_k3m9q2", server.Account.Account?.Handle);
        Assert.True(server.Account.Account?.ScegliHandle);
        // il browser ha visto la paginetta del ricevitore, e il server lo scambio col segreto giusto
        Assert.Contains(pagine, p => p.Dove.Host == "127.0.0.1" && p.Dove.AbsolutePath == "/callback" && p.Pagina.Contains("You're in"));
        Assert.Contains("POST /v1/auth/exchange", finto.Richieste);
        Assert.Null(server.DiscordInCorso);
        // il diario racconta i passi, senza niente di segreto
        var diario = Diario();
        Assert.Contains("google    receiver listening on 127.0.0.1:", diario);
        Assert.Contains("google    start url answered 302", diario);
        Assert.Contains("google    browser came back with a ticket", diario);
        Assert.Contains("google    exchange ok, session saved", diario);
        Assert.Contains("google    signed in, @name still to choose", diario);
        DiarioPulito();
    }

    [AvaloniaFact]
    public void ConDiscordSiEntraNellApp()
    {
        finto.Utente = UtenteMembro;
        Apri();
        Premi("Continue with Discord");

        Assert.True(Finche(() => finestra!.GetVisualDescendants().OfType<Guscio>().Any()), "still on the sign-in page. " + Stato());
        Assert.Equal("carpa", server.Account.Account?.Handle);
        Assert.Contains("GET /v1/auth/discord/start", finto.Richieste);
        DiarioPulito();
    }

    /// <summary>
    /// Elimina account con la password: prima la password si chiedeva con una funzione che su Windows nessuno impostava,
    /// e «Delete forever» non faceva niente e non diceva niente. Ora la pagina la fa scrivere e la passa.
    /// </summary>
    [AvaloniaFact]
    public void EliminareUnAccountConLaPasswordFunziona()
    {
        finto.Utente = UtenteMembro;
        Apri();
        Premi("Continue with Discord");
        Assert.True(Finche(() => finestra!.GetVisualDescendants().OfType<Guscio>().Any()), "still on the sign-in page. " + Stato());
        Assert.True(server.Account.Account?.Password);

        // senza password lo dice, e al server non arriva niente
        var senza = Assert.Throws<Avviso>(() => Aspetta(server.Account.Elimina()));
        Assert.Equal("Enter your password to delete your account.", senza.Message);
        Assert.DoesNotContain("DELETE /v1/me", finto.Richieste);

        Aspetta(server.Account.Elimina("unaPasswordLunga7"));
        Assert.Contains("DELETE /v1/me", finto.Richieste);
        Assert.Equal("unaPasswordLunga7", finto.PasswordEliminazione);
        Assert.Null(server.Account.Account);
        DiarioPulito();
    }

    /// <summary>
    /// Esci e rientra con le Impostazioni aperte: il guscio dell'app resta da parte mentre si è fuori e torna lo stesso.
    /// Prima tornava con la scheda Account disegnata da uscito (vuota), perché fuori dalla finestra non ascoltava.
    /// </summary>
    [AvaloniaFact]
    public void DopoEsciERientraLeImpostazioniMostranoLAccount()
    {
        finto.Utente = UtenteMembro;
        var app = Apri();
        Premi("Continue with Discord");
        Assert.True(Finche(() => finestra!.GetVisualDescendants().OfType<Guscio>().Any()), "still on the sign-in page. " + Stato());
        app.Vai(Pagina.Impostazioni);
        Assert.True(Finche(() => Testi().Contains("@carpa")), "no account in Settings. " + Stato());

        Premi("Sign out");
        Assert.True(Finche(() => !finestra!.GetVisualDescendants().OfType<Guscio>().Any()), "still in the app. " + Stato());
        Premi("Continue with Discord");
        Assert.True(Finche(() => finestra!.GetVisualDescendants().OfType<Guscio>().Any()), "still on the sign-in page. " + Stato());
        Assert.True(Finche(() => Testi().Contains("@carpa") && Testi().Contains("Sign out"), 3), "Settings came back without the account. " + Stato());
        DiarioPulito();
    }

    /// <summary>Un lavoro asincrono portato a termine mentre il thread della pagina continua a girare.</summary>
    static void Aspetta(Task lavoro)
    {
        Assert.True(Finche(() => lavoro.IsCompleted), "still deleting");
        lavoro.GetAwaiter().GetResult();
    }

    [Fact]
    public void IlServerEInUsoFinDallAvvio()
    {
        // senza DATI_PROVA l'app usa il server: prima InUso partiva falso e Apri e Controlla non facevano niente
        Assert.True(Server.Scelto);
        Assert.True(Server.Comune.InUso);
    }

    /// <summary>Quello che può andare storto dopo il browser: ogni caso si vede sulla pagina d'accesso con una frase chiara.</summary>
    [AvaloniaTheory]
    [InlineData("biglietto scaduto", "The Google sign-in expired. Try again.")]
    [InlineData("risposta illeggibile", "The server sent something unexpected. Try again.")]
    [InlineData("server occupato", "The server is busy right now. Try again in a moment.")]
    [InlineData("google dice no", "Google didn't confirm the sign-in. Try again.")]
    [InlineData("deposito rotto", "Windows couldn't save your sign-in. Try again, or restart the app.")]
    public void UnAccessoCheNonVaLoDice(string caso, string frase)
    {
        switch (caso)
        {
            case "biglietto scaduto": finto.Scambio = (401, """{"error":"invalid_ticket","message":"Missing, used or expired ticket."}"""); break;
            case "risposta illeggibile": finto.Scambio = (200, """{"session_token":"ses_x","user":{"id":42}}"""); break;
            case "server occupato": finto.Scambio = (503, "<html>busy</html>"); break;
            case "google dice no": finto.ErroreDalBrowser = "google_denied"; break;
            case "deposito rotto": UsaDeposito(new DepositoRotto()); break;
        }
        Apri();
        Premi("Continue with Google");

        Assert.True(Finche(() => Testi().Contains(frase)), $"no «{frase}». " + Stato());
        Assert.Null(server.Account.Account);
        Assert.Null(server.DiscordInCorso);
        // finito l'attesa: niente più «Finish signing in in your browser», i tasti si possono ripremere
        Assert.DoesNotContain("Finish signing in in your browser", Testi());
        Assert.Contains(caso == "google dice no" ? "browser came back with error google_denied" : "exchange failed:", Diario());
        DiarioPulito();
    }

    /// <summary>Windows non apre il browser (nessun browser predefinito): lo si dice subito, non dopo cinque minuti.</summary>
    [AvaloniaFact]
    public void UnBrowserCheNonSiApreLoDice()
    {
        server.ApriNelBrowser = _ => throw new System.ComponentModel.Win32Exception(1155);
        Apri();
        Premi("Continue with Discord");

        var frase = "Can't open your browser for Discord. Check that Windows has a default browser and try again.";
        Assert.True(Finche(() => Testi().Contains(frase)), Stato());
        Assert.Null(server.DiscordInCorso);
        Assert.Contains("discord   browser did not open: Win32Exception 1155", Diario());
    }

    /// <summary>All'avvio, mentre si controlla il server, solo il nome; se il server non risponde, la riga per riprovare.</summary>
    [AvaloniaFact]
    public void LaPaginaSegueIlControlloDellAvvio()
    {
        server.Stato = Server.StatoServer.Controllo;
        Apri();
        Assert.DoesNotContain("Continue with Google", Testi());
        Assert.Contains(global::App.Marchio.Nome.ToLowerInvariant(), Testi());

        server.Stato = Server.StatoServer.Irraggiungibile;
        Assert.True(Finche(() => Testi().Contains("Can't reach the server")), Stato());
        Assert.Contains("Try again", Testi());
        Assert.Contains("Continue with Google", Testi());

        server.Stato = Server.StatoServer.Pronto;
        Assert.True(Finche(() => !Testi().Contains("Can't reach the server")), Stato());
    }

    /// <summary>Un ritorno che riapre l'app senza un accesso in corso: l'avviso del server arriva sulla pagina d'accesso.</summary>
    [AvaloniaFact]
    public void UnRitornoSenzaAccessoSiVede()
    {
        Apri();
        server.Apri(new Uri(global::App.Marchio.Schema + "://accesso?ticket=" + Biglietto));
        Assert.True(Finche(() => Testi().Contains("This sign-in has expired. Try again.")), Stato());
        // una nuova azione lo toglie
        Premi("Create account");
        Assert.True(Finche(() => !Testi().Contains("This sign-in has expired. Try again.")), Stato());
    }

    /// <summary>Entra con Google senza la pagina (per le prove del collegamento), facendo girare l'interfaccia.</summary>
    void EntraConGoogle()
    {
        var accesso = server.Account.EntraConGoogle();
        Assert.True(Finche(() => accesso.IsCompleted), Stato());
        accesso.GetAwaiter().GetResult();
        Assert.NotNull(server.Account.Account);
    }

    [AvaloniaFact]
    public void CollegareDiscordVaFinoInFondo()
    {
        finto.Utente = UtenteMembro;
        EntraConGoogle();
        var collega = server.Account.Collega(AccountEsterno.Discord);
        Assert.True(Finche(() => collega.IsCompleted), Stato());
        collega.GetAwaiter().GetResult();
        Assert.Contains("POST /v1/me/discord/link/start", finto.Richieste);
        Assert.Contains("POST /v1/me/discord/link/finish", finto.Richieste);
        Assert.Contains("GET /v1/me", finto.Richieste);
        Assert.Equal("carpa", server.Account.Account?.Discord);
        Assert.Contains("discord   link: connected", Diario());
        DiarioPulito();
    }

    [AvaloniaTheory]
    [InlineData(409, "discord_taken", "This Discord account is already connected to another {app} account.")]
    [InlineData(400, "invalid_ticket", "Connecting Discord expired. Try again.")]
    public void CollegareDiscordCheNonVaLoDice(int stato, string codice, string frase)
    {
        finto.Utente = UtenteMembro;
        EntraConGoogle();
        finto.Scambio = (stato, $$"""{"error":"{{codice}}","message":"no"}""");
        var collega = server.Account.Collega(AccountEsterno.Discord);
        Assert.True(Finche(() => collega.IsCompleted), Stato());
        var errore = Assert.Throws<Avviso>(() => collega.GetAwaiter().GetResult());
        Assert.Equal(frase.Replace("{app}", global::App.Marchio.Nome), errore.Testo);
        Assert.Contains($"link: finish failed: ", Diario());
        DiarioPulito();
    }

    [AvaloniaFact]
    public void CollegareGoogleVaFinoInFondo()
    {
        finto.Utente = UtenteMembro;
        EntraConGoogle();
        var collega = server.Account.Collega(AccountEsterno.Google);
        Assert.True(Finche(() => collega.IsCompleted), Stato());
        collega.GetAwaiter().GetResult();
        Assert.Contains("POST /v1/me/google/link/finish", finto.Richieste);
        Assert.True(server.Account.Account?.Google);
        DiarioPulito();
    }

    /// <summary>Una rete che non risponde: il catalogo e le immagini restano fuori dalla prova.</summary>
    sealed class Spento : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r, CancellationToken c) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable));
    }

    /// <summary>
    /// Il server finto: le rotte dell'accesso dal browser con le regole di quello vero (la challenge PKCE, il biglietto
    /// monouso, il ritorno su <c>return_port</c>), e «Google» o «Discord» che dicono subito di sì.
    /// </summary>
    sealed class ServerFinto : IDisposable
    {
        readonly TcpListener ascolto = new(IPAddress.Loopback, 0);
        readonly CancellationTokenSource fine = new();
        string? challenge;
        int porta;
        bool speso;

        public Uri Indirizzo { get; }
        /// <summary>Le richieste arrivate, come «GET /v1/health».</summary>
        public ConcurrentQueue<string> Richieste { get; } = new();
        /// <summary>I segreti PKCE arrivati con gli scambi: non devono finire nel diario.</summary>
        public ConcurrentQueue<string> Segreti { get; } = new();
        /// <summary>L'utente che lo scambio restituisce.</summary>
        public string Utente { get; set; } = UtenteNuovo;
        /// <summary>Se dato, lo scambio risponde così (stato e corpo) invece di aprire la sessione.</summary>
        public (int Stato, string Corpo)? Scambio { get; set; }
        /// <summary>La password arrivata con l'eliminazione dell'account.</summary>
        public string? PasswordEliminazione { get; private set; }
        /// <summary>Se dato, «Google» torna all'app con questo errore invece del biglietto.</summary>
        public string? ErroreDalBrowser { get; set; }

        public ServerFinto()
        {
            ascolto.Start();
            Indirizzo = new Uri($"http://127.0.0.1:{((IPEndPoint)ascolto.LocalEndpoint).Port}");
            _ = Accetta();
        }

        public void Dispose()
        {
            fine.Cancel();
            ascolto.Stop();
        }

        async Task Accetta()
        {
            while (!fine.IsCancellationRequested)
            {
                TcpClient cliente;
                try { cliente = await ascolto.AcceptTcpClientAsync(fine.Token); }
                catch (Exception) { return; }
                _ = Servi(cliente);
            }
        }

        async Task Servi(TcpClient cliente)
        {
            using (cliente)
            {
                var flusso = cliente.GetStream();
                var dati = new List<byte>();
                var pezzo = new byte[8192];
                int fineTesta;
                while (true)
                {
                    var letti = await flusso.ReadAsync(pezzo);
                    if (letti == 0) return;
                    dati.AddRange(pezzo.AsSpan(0, letti).ToArray());
                    fineTesta = Encoding.ASCII.GetString(dati.ToArray()).IndexOf("\r\n\r\n", StringComparison.Ordinal);
                    if (fineTesta >= 0) break;
                }
                var testa = Encoding.ASCII.GetString(dati.ToArray(), 0, fineTesta).Split("\r\n");
                var lunghezza = testa.Skip(1).Select(r => r.Split(':', 2)).Where(p => p.Length == 2 && p[0].Trim().Equals("Content-Length", StringComparison.OrdinalIgnoreCase))
                    .Select(p => int.Parse(p[1].Trim())).FirstOrDefault();
                while (dati.Count < fineTesta + 4 + lunghezza)
                {
                    var letti = await flusso.ReadAsync(pezzo);
                    if (letti == 0) break;
                    dati.AddRange(pezzo.AsSpan(0, letti).ToArray());
                }
                var corpo = Encoding.UTF8.GetString(dati.ToArray(), fineTesta + 4, Math.Max(0, dati.Count - fineTesta - 4));
                var riga = testa[0].Split(' ');
                var bersaglio = new Uri(Indirizzo, riga[1]);
                var autorizzato = testa.Any(r => r.StartsWith("Authorization: Bearer " + Token, StringComparison.Ordinal));
                Richieste.Enqueue($"{riga[0]} {bersaglio.AbsolutePath}");
                var (stato, testo, dove) = Rispondi(riga[0], bersaglio, corpo, autorizzato);
                var uscita = Encoding.UTF8.GetBytes(testo);
                var risposta = $"HTTP/1.1 {stato} X\r\nContent-Type: application/json\r\nContent-Length: {uscita.Length}\r\nConnection: close\r\n" +
                               (dove is null ? "" : $"Location: {dove}\r\n") + "\r\n";
                await flusso.WriteAsync(Encoding.ASCII.GetBytes(risposta));
                await flusso.WriteAsync(uscita);
                await flusso.FlushAsync();
            }
        }

        static string? Parametro(Uri url, string nome) =>
            url.Query.TrimStart('?').Split('&').Select(p => p.Split('=', 2)).Where(p => p[0] == nome).Select(p => Uri.UnescapeDataString(p.Length > 1 ? p[1] : "")).FirstOrDefault();

        static (int, string, string?) Errore(int stato, string codice) => (stato, $$"""{"error":"{{codice}}","message":"{{codice}}"}""", null);

        (int Stato, string Corpo, string? Dove) Rispondi(string metodo, Uri url, string corpo, bool autorizzato)
        {
            var percorso = url.AbsolutePath;
            switch (metodo, percorso)
            {
                case ("GET", "/v1/health"):
                    return (200, """{"ok":true}""", null);
                case ("GET", "/v1/auth/google/start" or "/v1/auth/discord/start"):
                    challenge = Parametro(url, "challenge");
                    porta = int.Parse(Parametro(url, "return_port") ?? "0");
                    speso = false;
                    return (302, "", $"{Indirizzo}finto/consenso");
                case ("POST", "/v1/me/google/link/start" or "/v1/me/discord/link/start"):
                    if (!autorizzato) return Errore(401, "unauthorized");
                    using (var richiesta = JsonDocument.Parse(corpo))
                    {
                        challenge = richiesta.RootElement.GetProperty("challenge").GetString();
                        porta = richiesta.RootElement.GetProperty("return_port").GetInt32();
                    }
                    speso = false;
                    return (200, $$"""{"url":"{{Indirizzo}}finto/consenso"}""", null);
                case ("GET", "/finto/consenso"):
                    // «Google» ha detto di sì: il server riporta il browser al ricevitore dell'app
                    return (302, "", ErroreDalBrowser is { } errore
                        ? $"http://127.0.0.1:{porta}/callback?error={errore}"
                        : $"http://127.0.0.1:{porta}/callback?ticket={Biglietto}");
                case ("POST", "/v1/auth/exchange"):
                    if (Scambio is { } fisso) { RicordaSegreto(corpo); return (fisso.Stato, fisso.Corpo, null); }
                    if (!Vale(corpo)) return Errore(401, "invalid_ticket");
                    return (200, """{"session_token":""" + $"\"{Token}\"" + ""","user":""" + Utente + ""","needs_handle_review":""" +
                                 (Utente.Contains("\"needs_handle_review\":true") ? "true" : "false") + "}", null);
                case ("POST", "/v1/me/google/link/finish"):
                    if (!autorizzato) return Errore(401, "unauthorized");
                    if (Scambio is { } fissoG) { RicordaSegreto(corpo); return (fissoG.Stato, fissoG.Corpo, null); }
                    return Vale(corpo) ? (200, """{"google":true}""", null) : Errore(400, "invalid_ticket");
                case ("POST", "/v1/me/discord/link/finish"):
                    if (!autorizzato) return Errore(401, "unauthorized");
                    if (Scambio is { } fissoD) { RicordaSegreto(corpo); return (fissoD.Stato, fissoD.Corpo, null); }
                    return Vale(corpo) ? (200, """{"discord":{"username":"carpa"}}""", null) : Errore(400, "invalid_ticket");
                case ("DELETE", "/v1/me"):
                    if (!autorizzato) return Errore(401, "unauthorized");
                    using (var richiesta = JsonDocument.Parse(corpo))
                        PasswordEliminazione = richiesta.RootElement.TryGetProperty("password", out var parola) ? parola.GetString() : null;
                    return (200, """{"ok":true}""", null);
                case ("GET", "/v1/me"):
                    if (!autorizzato) return Errore(401, "unauthorized");
                    return (200, """{"user":""" + Utente + ""","counts":{"friends":0,"friend_requests":0,"playlists":0,"unread_notifications":0,"media_bytes":0,"media_allowance_bytes":67108864,"views_today":0,"followers":0,"following":0},"handle_changes_left":2,"perks":{"member":true}}""", null);
                default:
                    return Errore(404, "not_found");
            }
        }

        void RicordaSegreto(string corpo)
        {
            using var richiesta = JsonDocument.Parse(corpo);
            if (richiesta.RootElement.TryGetProperty("verifier", out var segreto) && segreto.GetString() is { } testo) Segreti.Enqueue(testo);
        }

        /// <summary>Il biglietto giusto, una volta sola, col segreto di cui la challenge è lo SHA-256 (come <c>spendTicket</c>).</summary>
        bool Vale(string corpo)
        {
            using var richiesta = JsonDocument.Parse(corpo);
            var biglietto = richiesta.RootElement.GetProperty("ticket").GetString();
            var segreto = richiesta.RootElement.GetProperty("verifier").GetString() ?? "";
            Segreti.Enqueue(segreto);
            if (speso || biglietto != Biglietto || Pkce.ChallengeFor(segreto) != challenge) return false;
            speso = true;
            return true;
        }
    }
}
