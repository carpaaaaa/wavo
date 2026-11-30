// Traduzione di apps/mac/Sources/App/Viste/VistaAccesso.swift. La riga «Can't reach the server» e il codice del server
// locale non ci sono ancora; l'avviso del server (un ritorno dal browser andato male, la sessione scaduta) sì.
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using App.Design;
using App.Stato;
using static App.Design.PezziSociali;
using static App.Design.Ui;

namespace App.Viste;

/// <summary>La porta dell'app: entrare o creare un account. Una colonna sola, al centro, senza altro attorno.</summary>
public sealed class VistaAccesso : UserControl
{
    enum Modo { Entra, Crea }

    readonly AppModel app;
    readonly StackPanel colonna = new() { Width = 320, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top };
    readonly Decorator statoHandle = new();
    Modo modo = Modo.Entra;
    /// <summary>Vero dopo «Create account»: si aspetta il codice arrivato per email.</summary>
    bool aspettaCodice;
    string login = "", email = "", password = "", handle = "", nome = "", codice = "";
    EsitoHandle? esitoHandle;
    string? errore;
    bool attesa, attesaGoogle, attesaDiscord;
    /// <summary>I secondi che mancano prima di poter chiedere un altro codice.</summary>
    int conto = 60;
    DispatcherTimer? orologio;
    CancellationTokenSource? handleAnnulla;
    CancellationTokenSource? nelBrowser;
    /// <summary>Il server, quando l'account è il suo (con i dati di prova no): come <c>conServer</c> sul Mac.</summary>
    readonly Server? server;

    /// <summary>L'errore da mostrare: quello dell'ultima azione, se no quello arrivato dal server (un ritorno dal browser, la sessione scaduta).</summary>
    string? Avviso => errore ?? server?.AvvisoAccesso;

    /// <param name="prova">Solo per le prove (<c>PROVA_ACCESSO</c>): «crea» o «codice».</param>
    public VistaAccesso(AppModel app, string? prova = null)
    {
        this.app = app;
        if (app.Servizi.Account is ServerAccount) server = Server.Comune;
        switch (prova)
        {
            case "crea":
                modo = Modo.Crea; email = "nuova@example.com"; password = "unaPasswordLunga7"; handle = "giuli"; nome = "Nuova";
                break;
            case "codice":
                email = "nuova@example.com"; aspettaCodice = true; codice = "1234"; errore = "That code isn't right. Check the email and try again.";
                break;
        }
        Content = new Panel { Children = { colonna } };
        this.Fondo("Fondo");
        Disegna();
        if (handle.Length > 0) ControllaHandle();
        if (aspettaCodice) Conta();
        DetachedFromVisualTree += (_, _) => orologio?.Stop();
        if (server is not null) this.Osserva(server, Disegna, nameof(Server.AvvisoAccesso), nameof(Server.Stato));
    }

    /// <summary>Il server non risponde: lo si dice sopra il modulo, con «Try again».</summary>
    Control RigaServer()
    {
        var titolo = Testo("Can't reach the server", 13, Peso.Semi, "Inchiostro2");
        var riprova = PulsanteParole("Try again", () => Lavori.Avvia(server!.Controlla), "AccentoTesto");
        titolo.HorizontalAlignment = riprova.HorizontalAlignment = HorizontalAlignment.Center;
        var riga = Pila(6, titolo, riprova);
        riga.Margin = new Thickness(0, 0, 0, 22);
        return riga;
    }

    /// <summary>Una nuova azione: via l'errore di prima e l'avviso del server.</summary>
    void PulisciAvvisi()
    {
        errore = null;
        if (server is not null) server.AvvisoAccesso = null;
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        // la colonna parte sempre dalla stessa altezza: cambiando scheda il nome e la scelta non si spostano
        colonna.Margin = new Thickness(0, Math.Max(72, e.NewSize.Height * 0.19), 0, 0);
    }

    public static TextBlock Nome()
    {
        var t = Testo(global::App.Marchio.Nome.ToLowerInvariant(), 34, Peso.Extra, stretto: -0.04);
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.Margin = new Thickness(0, 0, 0, 28);
        return t;
    }

    void Disegna()
    {
        colonna.Children.Clear();
        colonna.Children.Add(Nome());
        if (server?.Stato == Server.StatoServer.Irraggiungibile) colonna.Children.Add(RigaServer());
        // all'avvio, mentre si chiede al server se c'è e se la sessione salvata vale: solo il nome, niente modulo che
        // poi sparisce (come sul Mac)
        if (server?.Stato == Server.StatoServer.Controllo) return;
        if (aspettaCodice) { colonna.Children.Add(PassoCodice()); return; }
        var schede = new SegmentiPiano<Modo>([(Modo.Entra, "Sign in"), (Modo.Crea, "Create account")], modo, m => { modo = m; PulisciAvvisi(); Disegna(); })
        { Margin = new Thickness(0, 0, 0, 20) };
        colonna.Children.Add(schede);
        colonna.Children.Add(modo == Modo.Entra ? ModuloEntra() : ModuloCrea());
    }

    // MARK: Entra

    Control ModuloEntra()
    {
        var pila = Pila(10,
            new Campo("Email or @name", login, t => login = t, altezza: 40, invio: Entra),
            new Campo("Password", password, t => password = t, sicuro: true, altezza: 40, invio: Entra));
        if (Avviso is { } avviso) pila.Children.Add(RigaAvviso(avviso).Margine(14, 0, 14, 0));
        pila.Children.Add(new PillolaLarga("Sign in", Entra, attesa: attesa) { Margin = new Thickness(0, 6, 0, 0) });
        pila.Children.Add(new PillolaLarga("Continue with Google", ConGoogle, quieta: true, logo: new LogoGoogle(), attesa: attesaGoogle));
        pila.Children.Add(new PillolaLarga("Continue with Discord", ConDiscord, quieta: true, attesa: attesaDiscord));
        if (attesaGoogle || attesaDiscord)
        {
            var nota = Pila(4, Testo("Finish signing in in your browser", 12, Peso.Medio, "Inchiostro2"), PulsanteParole("Cancel", () => nelBrowser?.Cancel()));
            foreach (var c in nota.Children) c.HorizontalAlignment = HorizontalAlignment.Center;
            nota.Margin = new Thickness(0, 4, 0, 0);
            pila.Children.Add(nota);
        }
        return pila;
    }

    // MARK: Crea account

    Control ModuloCrea()
    {
        statoHandle.Margin = new Thickness(14, 0);
        // la riga sotto il nome resta la stessa fra un disegno e l'altro: prima si stacca dalla pila vecchia, se no
        // Avalonia si ferma («already has a visual parent») al secondo disegno, per esempio premendo «Create account»
        (statoHandle.Parent as Panel)?.Children.Remove(statoHandle);
        StatoHandle();
        var forza = new Decorator { Child = Forza() };
        var pila = Pila(10,
            new Campo("Email", email, t => email = t, altezza: 40, invio: Crea),
            Pila(6, new Campo("Password", password, t => { password = t; forza.Child = Forza(); }, sicuro: true, altezza: 40, invio: Crea), forza),
            Pila(6, new Campo("name", handle, t =>
            {
                // il nome è sempre minuscolo e senza spazi: lo si sistema mentre si scrive
                handle = new string(t.ToLowerInvariant().Where(c => !char.IsWhiteSpace(c) && c != '@').ToArray());
                ControllaHandle();
            }, prefisso: "@", altezza: 40, invio: Crea), statoHandle),
            new Campo("Name others see", nome, t => nome = t, altezza: 40, invio: Crea));
        if (Avviso is { } avviso) pila.Children.Add(RigaAvviso(avviso).Margine(14, 0, 14, 0));
        pila.Children.Add(new PillolaLarga("Create account", Crea, attesa: attesa) { Margin = new Thickness(0, 6, 0, 0) });
        return pila;
    }

    /// <summary>Quanto regge la password: tre tacche e una parola.</summary>
    Control Forza()
    {
        var punti = ForzaDi(password);
        var parola = password.Length == 0 ? "At least 8 characters" : new[] { "Too short", "Weak", "Good", "Strong" }[punti];
        var tacche = Fila(3);
        for (var tacca = 1; tacca <= 3; tacca++)
            tacche.Children.Add(new Border { Width = 18, Height = 3, CornerRadius = new CornerRadius(1.5), VerticalAlignment = VerticalAlignment.Center }.Fondo(tacca <= punti ? "AccentoTesto" : "Filo"));
        var fila = Fila(8, tacche, Testo(parola, 12, Peso.Medio, "Inchiostro2"));
        fila.Margin = new Thickness(14, 0);
        Avalonia.Automation.AutomationProperties.SetName(fila, $"Password: {parola}");
        return fila;
    }

    public static int ForzaDi(string password)
    {
        if (password.Length < 8) return 0;
        var punti = 1;
        bool lettere = password.Any(char.IsLetter), numeri = password.Any(char.IsDigit);
        var misto = password.Any(char.IsUpper) && password.Any(char.IsLower);
        var segni = password.Any(c => !char.IsLetter(c) && !char.IsDigit(c));
        if (lettere && numeri && (misto || segni)) punti++;
        if (password.Length >= 12 && (misto || segni) && numeri) punti++;
        return Math.Min(3, punti);
    }

    void StatoHandle() => statoHandle.Child = StatoDelNome(handle, esitoHandle);

    /// <summary>Sotto il nome: le regole finché è vuoto, poi se è libero o cosa non va.</summary>
    public static Control StatoDelNome(string handle, EsitoHandle? esito)
    {
        if (handle.Length == 0) return Testo(RegoleHandle.Spiegazione, 12, Peso.Medio, "Inchiostro2", righe: 3);
        return esito?.Tipo switch
        {
            null => Testo("Checking", 12, Peso.Medio, "Inchiostro3"),
            EsitoHandleTipo.Libero => Fila(6, new Icona { Nome = "checkmark", Misura = 10.5, Peso = PesoIcona.Grassetto, VerticalAlignment = VerticalAlignment.Center }.Colore(Icona.ColoreProperty, "AccentoTesto"),
                                          Testo($"@{handle} is available", 12, Peso.Semi)),
            EsitoHandleTipo.Occupato => RigaAvviso($"@{handle} is already taken"),
            EsitoHandleTipo.Riservato => RigaAvviso("This name can't be used"),
            _ => RigaAvviso(esito.Difetto ?? ""),
        };
    }

    // MARK: Codice

    Control PassoCodice()
    {
        var titolo = Testo("Check your email", 21, Peso.Grassetto, stretto: -0.02);
        var spiega = Testo($"We sent a six-digit code to {email}.", 13, Peso.Medio, "Inchiostro2", righe: 3);
        spiega.TextAlignment = TextAlignment.Center;
        titolo.HorizontalAlignment = spiega.HorizontalAlignment = HorizontalAlignment.Center;
        var testa = Pila(4, titolo, spiega);
        testa.Margin = new Thickness(0, 0, 0, 22);
        var pila = new StackPanel { Children = { testa, new CampoCodice(codice, c => codice = c, Verifica) } };
        if (errore is not null) pila.Children.Add(RigaAvviso(errore, centrato: true).Margine(0, 10, 0, 0));
        pila.Children.Add(new PillolaLarga("Confirm", Verifica, attesa: attesa) { Margin = new Thickness(0, 20, 0, 0) });
        var rimanda = Fila(5, Testo("Didn't get it?", 12, Peso.Medio, "Inchiostro2"));
        rimanda.Children.Add(conto > 0 ? Testo($"Resend in {conto} s", 12, Peso.Semi, "Inchiostro3").Cifre() : PulsanteParole("Resend", Rimanda, "AccentoTesto"));
        rimanda.HorizontalAlignment = HorizontalAlignment.Center;
        rimanda.Margin = new Thickness(0, 16, 0, 0);
        pila.Children.Add(rimanda);
        var indietro = PulsanteParole("Go back", () => { aspettaCodice = false; errore = null; codice = ""; Disegna(); });
        indietro.HorizontalAlignment = HorizontalAlignment.Center;
        indietro.Margin = new Thickness(0, 10, 0, 0);
        pila.Children.Add(indietro);
        return pila;
    }

    /// <summary>Un codice nuovo si può chiedere una volta al minuto.</summary>
    void Conta()
    {
        conto = 60;
        orologio?.Stop();
        orologio = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, (_, _) =>
        {
            conto--;
            if (conto <= 0) orologio!.Stop();
            if (aspettaCodice) Disegna();
        });
        orologio.Start();
    }

    // MARK: Azioni

    void ControllaHandle()
    {
        esitoHandle = null;
        StatoHandle();
        handleAnnulla?.Cancel();
        if (handle.Length == 0) return;
        var annulla = handleAnnulla = new CancellationTokenSource();
        var cercato = handle;
        Lavori.Avvia(async () =>
        {
            // si aspetta che la scrittura si fermi
            await Task.Delay(280, annulla.Token);
            var esito = await app.Servizi.Account.HandleLibero(cercato);
            if (annulla.IsCancellationRequested) return;
            await Dispatcher.UIThread.InvokeAsync(() => { esitoHandle = esito; StatoHandle(); });
        });
    }

    void Entra() => Esegui(() => app.Servizi.Account.Entra(login, password));

    /// <summary>Apre Google nel browser e aspetta che l'accesso torni all'app: se la persona è entrata, la pagina cambia da sola.</summary>
    void ConGoogle() => NelBrowser(google: true);

    void ConDiscord() => NelBrowser(google: false);

    void NelBrowser(bool google)
    {
        if (attesaGoogle || attesaDiscord) return;
        if (google) attesaGoogle = true; else attesaDiscord = true;
        PulisciAvvisi();
        nelBrowser = new CancellationTokenSource();
        var annulla = nelBrowser;
        Disegna();
        Lavori.Avvia(async () =>
        {
            try
            {
                // il gettone arriva fino al ricevitore: «Cancel» smette di ascoltare e dimentica il tentativo
                await (google ? app.Servizi.Account.EntraConGoogle(annulla.Token) : app.Servizi.Account.EntraConDiscord(annulla.Token));
            }
            catch (OperationCanceledException) { }
            catch (Exception e) { errore = e.Message; }
            attesaGoogle = attesaDiscord = false;
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        });
    }

    void Crea() => Esegui(async () =>
    {
        await app.Servizi.Account.Registra(email, password, handle, nome);
        codice = "";
        aspettaCodice = true;
        await Dispatcher.UIThread.InvokeAsync(Conta);
    });

    void Verifica()
    {
        if (codice.Length != 6) { errore = "The code has six digits."; Disegna(); return; }
        Esegui(() => app.Servizi.Account.Verifica(email, codice));
    }

    void Rimanda()
    {
        errore = null;
        Conta();
        Lavori.Avvia(async () =>
        {
            try { await app.Servizi.Account.RimandaCodice(email); }
            catch (Exception e) { errore = e.Message; await Dispatcher.UIThread.InvokeAsync(Disegna); }
        });
    }

    /// <summary>Fa una richiesta al servizio: una alla volta, e se va male lo dice sotto il modulo.</summary>
    void Esegui(Func<Task> azione)
    {
        if (attesa) return;
        attesa = true;
        PulisciAvvisi();
        Disegna();
        Lavori.Avvia(async () =>
        {
            try { await azione(); }
            catch (Exception e) { errore = e.Message; }
            attesa = false;
            await Dispatcher.UIThread.InvokeAsync(Disegna);
        });
    }
}

/// <summary>
/// Le sei caselle del codice. Dietro c'è un campo solo: così si avanza da soli, incollando si riempie tutto e
/// cancellando si torna indietro.
/// </summary>
public sealed class CampoCodice : Panel
{
    readonly TextBox campo;
    readonly Grid caselle = new() { ColumnSpacing = 8 };
    string codice;
    readonly Action<string> cambia;
    readonly Action invio;

    public CampoCodice(string codice, Action<string> cambia, Action invio)
    {
        this.codice = codice;
        this.cambia = cambia;
        this.invio = invio;
        // il campo vero: invisibile, prende tastiera e incolla
        campo = new TextBox { Text = codice, Width = 2, Height = 2, Opacity = 0.02, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
        Avalonia.Automation.AutomationProperties.SetName(campo, "Six-digit code");
        campo.TextChanged += (_, _) =>
        {
            // solo cifre, al massimo sei: vale anche per quello che si incolla
            var pulito = new string((campo.Text ?? "").Where(char.IsDigit).Take(6).ToArray());
            if (pulito != campo.Text) { campo.Text = pulito; campo.CaretIndex = pulito.Length; return; }
            this.codice = pulito;
            cambia(pulito);
            Disegna();
            if (pulito.Length == 6) invio();
        };
        campo.KeyDown += (_, e) => { if (e.Key == Key.Enter) invio(); };
        campo.GotFocus += (_, _) => Disegna();
        campo.LostFocus += (_, _) => Disegna();
        for (var i = 0; i < 6; i++) caselle.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
        Children.Add(campo);
        Children.Add(caselle);
        Background = Brushes.Transparent;
        PointerPressed += (_, _) => campo.Focus();
        AttachedToVisualTree += (_, _) => campo.Focus();
        Disegna();
    }

    void Disegna()
    {
        caselle.Children.Clear();
        var fuoco = campo.IsFocused;
        for (var posto = 0; posto < 6; posto++)
        {
            var corrente = fuoco && posto == Math.Min(5, codice.Length);
            var cifra = Testo(posto < codice.Length ? codice[posto].ToString() : " ", 22, Peso.Grassetto).Cifre();
            cifra.HorizontalAlignment = HorizontalAlignment.Center;
            cifra.VerticalAlignment = VerticalAlignment.Center;
            var casella = new Panel { Height = 54, Children = { new Border { CornerRadius = new CornerRadius(14) }.Fondo("Piano"), cifra } };
            if (corrente) casella.Children.Add(new Border { CornerRadius = new CornerRadius(14), BorderThickness = new Thickness(1.5) }.Colore(Border.BorderBrushProperty, "AccentoTesto"));
            Grid.SetColumn(casella, posto);
            caselle.Children.Add(casella);
        }
    }
}
