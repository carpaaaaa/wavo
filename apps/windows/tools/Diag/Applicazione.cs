// L'app vera, accesa da qui ma invisibile: finestra trasparente fuori da ogni schermo, mai attivata, fuori dalla barra
// delle applicazioni, dati di prova e una cartella dati nuova (mai il server, mai l'account di chi usa il PC). Si
// preme play su un brano vero come farebbe una persona e si guarda cosa dice il lettore, passo per passo.
//
//   Diag --app [--secondi 60] [--brano 0|1|2] [--cartella <dati>] [--con-audio]
//   Diag --app --movimento [--scatti <cartella>]   (vedi ProvaMovimento.cs)
//   Diag --app --barra ["ricerca" | dz:123] [--poi "ricerca"] [--sistema] [--finto-stallo]   (vedi Barra.cs)
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Threading;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace Diag;

static class Applicazione
{
    public static int Avvia(string[] args)
    {
        var secondi = 60;
        var quale = 0;
        for (var i = 0; i < args.Length - 1; i++)
        {
            if (args[i] == "--secondi") secondi = int.Parse(args[i + 1]);
            if (args[i] == "--brano") quale = int.Parse(args[i + 1]);
        }
        // --cartella: una cartella dati già pronta (per esempio una copia del profilo web di chi usa il PC, mai l'originale)
        var cartella = Path.Combine(Path.GetTempPath(), "wavo-diag-app-" + Guid.NewGuid().ToString("N"));
        for (var i = 0; i < args.Length - 1; i++) if (args[i] == "--cartella") cartella = args[i + 1];
        Directory.CreateDirectory(cartella);
        // --server <indirizzo> --sessione <token>: il server vero di un'altra macchina (quello di prova in locale), con
        // una persona già entrata. La sessione resta in memoria (PROVA_CARTELLA): quella di chi usa il PC non si tocca
        string? server = null, sessione = null;
        for (var i = 0; i < args.Length - 1; i++)
        {
            if (args[i] == "--server") server = args[i + 1];
            if (args[i] == "--sessione") sessione = args[i + 1];
        }
        if (server is null) Environment.SetEnvironmentVariable("DATI_PROVA", "1");
        else
        {
            if (server.Contains("charstudio.app", StringComparison.OrdinalIgnoreCase)) throw new InvalidOperationException("mai il server vero nelle prove");
            Environment.SetEnvironmentVariable("SERVER", server);
            Environment.SetEnvironmentVariable("PROVA_SESSIONE", sessione);
        }
        Environment.SetEnvironmentVariable("PROVA_CARTELLA", cartella);
        Program.Say("app data folder: " + cartella);

        var builder = global::App.Program.Configura(AppBuilder.Configure<global::App.App>()).UsePlatformDetect();
        return builder.StartWithClassicDesktopLifetime(args, lifetime =>
        {
            lifetime.Startup += (_, _) =>
            {
                // prima che la finestra si mostri: trasparente, fuori dagli schermi, senza prendersi il focus
                var w = lifetime.MainWindow!;
                w.Opacity = 0;
                w.ShowInTaskbar = false;
                w.ShowActivated = false;
                w.WindowStartupLocation = WindowStartupLocation.Manual;
                w.Position = new PixelPoint(-30000, -30000);
                // le piastre a -100 dB prima che il motore nasca: chi usa il PC non sente niente
                // sempre, salvo --con-audio: chi usa il PC non deve sentire le prove
                // --muto: le piastre come nell'app vera (non «in silenzio»), ma col volume a zero
                if (Array.IndexOf(Environment.GetCommandLineArgs(), "--muto") >= 0) ((Finestra)w).Modello.Lettore.Volume = 0;
                else if (Array.IndexOf(Environment.GetCommandLineArgs(), "--con-audio") < 0) ((Finestra)w).Modello.Lettore.InSilenzio = true;
                Program.Say("main window prepared (transparent, off screen)");
                w.Opened += (_, _) =>
                {
                    // Windows rimette la finestra dov'è nata: la si riporta fuori dagli schermi, trasparente
                    w.Position = new PixelPoint(-30000, -30000);
                    Dispatcher.UIThread.Post(() => Dopo((Finestra)w, lifetime, secondi, quale));
                };
            };
        });
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern IntPtr SendMessageW(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

    static readonly Dictionary<int, string> Zone = new()
    {
        [0] = "HTNOWHERE", [1] = "HTCLIENT", [2] = "HTCAPTION", [8] = "HTMINBUTTON", [9] = "HTMAXBUTTON", [20] = "HTCLOSE",
        [10] = "HTLEFT", [11] = "HTRIGHT", [12] = "HTTOP", [13] = "HTTOPLEFT", [14] = "HTTOPRIGHT", [15] = "HTBOTTOM",
        [-1] = "HTTRANSPARENT",
    };

    /// <summary>Per ogni pulsante e campo di testo: dove sta sullo schermo e cosa risponde Windows quando ci si passa sopra (HTCLIENT: riceve il clic; HTCAPTION: è la barra del titolo, il clic trascina la finestra).</summary>
    static void Mappa(Finestra finestra)
    {
        var hwnd = finestra.TryGetPlatformHandle()!.Handle;
        Program.Say($"window {finestra.Bounds.Width}x{finestra.Bounds.Height}, position {finestra.Position}, scaling {finestra.RenderScaling}");
        // i tre pulsanti della finestra in alto a destra, e i bordi per ridimensionare
        foreach (var (nome, x, y) in new[] { ("close", 1257.0, 16.0), ("maximize", 1211.0, 16.0), ("minimize", 1165.0, 16.0), ("top edge", 640.0, 1.0), ("right edge", 1279.0, 400.0), ("bottom edge", 640.0, 799.0), ("empty top bar", 900.0, 33.0), ("left 2px", 2.0, 400.0), ("right 3px", 1277.0, 400.0), ("bottom 3px", 640.0, 797.0), ("corner 3px", 1277.0, 797.0), ("left 6px", 6.0, 400.0), ("outside left", -3.0, 400.0), ("outside right", 1282.0, 400.0), ("outside bottom", 640.0, 803.0) })
        {
            var s = finestra.PointToScreen(new Avalonia.Point(x, y));
            var e = (int)(long)SendMessageW(hwnd, 0x0084, IntPtr.Zero, (IntPtr)(((s.Y & 0xFFFF) << 16) | (s.X & 0xFFFF)));
            Program.Say($"{nome,-14} at ({x:0},{y:0}) -> {(Zone.TryGetValue(e, out var z) ? z : e.ToString())}");
        }
        foreach (var c in Avalonia.VisualTree.VisualExtensions.GetVisualDescendants(finestra).OfType<Control>())
        {
            if (c is not (Button or TextBox)) continue;
            if (c.Bounds.Width < 4 || c.Bounds.Height < 4 || !c.IsEffectivelyVisible) continue;
            var centro = c.TranslatePoint(new Avalonia.Point(c.Bounds.Width / 2, c.Bounds.Height / 2), finestra);
            if (centro is not { } p) continue;
            var schermo = finestra.PointToScreen(p);
            var lparam = (IntPtr)(((schermo.Y & 0xFFFF) << 16) | (schermo.X & 0xFFFF));
            var esito = (int)(long)SendMessageW(hwnd, 0x0084, IntPtr.Zero, lparam);
            var nome = Avalonia.Automation.AutomationProperties.GetName(c);
            Program.Say($"{c.GetType().Name,-8} '{nome}' at ({p.X:0},{p.Y:0}) -> {(Zone.TryGetValue(esito, out var z) ? z : esito.ToString())}");
        }
    }

    static void Stato(Lettore l, string dopo) =>
        Program.Say($"{dopo,-22} -> corrente={l.Corrente?.Title} suonando={l.Suonando} caricamento={l.InCaricamento} avviso={l.AvvisoBrano} pos={l.Posizione:0.0}/{l.Durata:0.0}");

    static async Task<bool> Fino(Func<bool> condizione, int secondi = 20)
    {
        for (var i = 0; i < secondi * 10; i++)
        {
            if (condizione()) return true;
            await Task.Delay(100);
        }
        return condizione();
    }

    /// <summary>Il processo del browser di WebView2 che muore mentre suona (la sola cosa che ammazza anche le piastre), poi un altro play.</summary>
    static async Task Morte(Lettore l)
    {
        var brani = Program.Songs.Take(2).Select(s => new Track { Key = s.Key, Title = s.Title, Artists = [new ArtistRef(s.Artist)], DurationMs = s.Ms }).ToList();
        l.Continua = false;
        l.Suona(brani[0], brani);
        Program.Say(await Fino(() => l.Suonando && !l.InCaricamento && l.Posizione > 1, 45) ? "playing" : "DID NOT START");
        // il processo «browser» di WebView2 è quello senza --type, figlio di questo processo
        var io = Environment.ProcessId;
        using var ricerca = new System.Management.ManagementObjectSearcher($"SELECT ProcessId, CommandLine FROM Win32_Process WHERE Name='msedgewebview2.exe' AND ParentProcessId={io}");
        var morti = 0;
        foreach (System.Management.ManagementObject p in ricerca.Get())
            if (p["CommandLine"] is string riga && !riga.Contains("--type="))
            {
                try { System.Diagnostics.Process.GetProcessById(Convert.ToInt32(p["ProcessId"])).Kill(); morti++; } catch (Exception e) { Program.Say("kill failed: " + e.Message); }
            }
        Program.Say($"killed the browser process: {morti}");
        await Task.Delay(3000);
        Stato(l, "after the death");
        l.Suona(brani[1], brani);
        Program.Say(await Fino(() => l.Suonando && !l.InCaricamento && l.Posizione > 1, 60) ? "RECOVERED: the next song plays" : "DID NOT RECOVER");
        Stato(l, "second song");
    }

    /// <summary>I comandi della barra del lettore, uno dopo l'altro, sul motore vero.</summary>
    static async Task Comandi(Lettore l)
    {
        var brani = Program.Songs.Take(2).Select(s => new Track { Key = s.Key, Title = s.Title, Artists = [new ArtistRef(s.Artist)], DurationMs = s.Ms }).ToList();
        l.Continua = false;
        l.Suona(brani[0], brani);
        Program.Say("play " + brani[0].Title + " with a queue of two");
        Program.Say(await Fino(() => l.Suonando && !l.InCaricamento && l.Posizione > 1, 45) ? "started" : "DID NOT START");
        Stato(l, "playing");
        l.Alterna(); await Task.Delay(1500); Stato(l, "pause");
        var fermo = l.Posizione; await Task.Delay(1500);
        Program.Say(Math.Abs(l.Posizione - fermo) < 0.3 ? "position holds while paused: ok" : $"POSITION MOVED while paused ({fermo:0.0} -> {l.Posizione:0.0})");
        l.Alterna(); Program.Say(await Fino(() => l.Suonando && l.Posizione > fermo + 0.5) ? "resumed: ok" : "DID NOT RESUME"); Stato(l, "resume");
        l.Cerca(30); await Task.Delay(2500); Stato(l, "seek to 30");
        Program.Say(l.Posizione is > 29 and < 36 ? "seek: ok" : $"SEEK WRONG ({l.Posizione:0.0})");
        l.Volume = 0.5; await Task.Delay(500); Stato(l, "volume 0.5");
        l.Avanti();
        Program.Say(await Fino(() => l.Corrente?.Key == brani[1].Key && l.Suonando && !l.InCaricamento && l.Posizione > 1, 40) ? "next: ok" : "NEXT DID NOT PLAY");
        Stato(l, "next");
        l.Indietro(); await Task.Delay(500);
        Program.Say(await Fino(() => l.Corrente?.Key == brani[0].Key && l.Suonando && !l.InCaricamento, 40) ? "previous: ok" : "PREVIOUS DID NOT PLAY");
        Stato(l, "previous");
        l.Alterna(); await Task.Delay(1500); Stato(l, "pause at the end");
    }

    static async void Dopo(Finestra finestra, IClassicDesktopStyleApplicationLifetime lifetime, int secondi, int quale)
    {
        try
        {
            var modello = finestra.Modello;
            var lettore = modello.Lettore;
            Program.Say($"window opened, PerFinta={lettore.PerFinta}");
            // l'app accende il sistema e scalda il lettore web poco dopo l'apertura
            for (var i = 0; i < 100 && modello.Sistema is null; i++) await Task.Delay(100);
            Program.Say($"system bound: {modello.Sistema is not null}");
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--clic") >= 0)
            {
                await Task.Delay(1500);
                Mappa(finestra);
                return;
            }
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--morte") >= 0)
            {
                await Morte(modello.Lettore);
                return;
            }
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--movimento") >= 0)
            {
                var argomenti = Environment.GetCommandLineArgs();
                var dove = Array.IndexOf(argomenti, "--scatti");
                await ProvaMovimento.Prova(finestra, dove >= 0 && dove + 1 < argomenti.Length ? argomenti[dove + 1] : Path.Combine(Path.GetTempPath(), "wavo-movimento"));
                return;
            }
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--fluidita") >= 0)
            {
                await Fluidita.Prova(modello);
                return;
            }
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--jam") >= 0)
            {
                await Jam.Prova(modello, secondi == 60 ? 45 : secondi);
                return;
            }
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--barra") >= 0)
            {
                await Barra.Prova(finestra, secondi == 60 ? 30 : secondi);
                return;
            }
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--comandi") >= 0)
            {
                await Comandi(modello.Lettore);
                return;
            }
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--profilo") >= 0)
            {
                await Task.Delay(1500);
                // il clic sul pulsante in alto a destra, come lo darebbe Windows: arriva solo se sotto c'è un controllo
                var pulsante = Avalonia.VisualTree.VisualExtensions.GetVisualDescendants(finestra).OfType<Button>()
                    .First(b => Avalonia.Automation.AutomationProperties.GetName(b) == "Profile");
                pulsante.RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(Button.ClickEvent));
                await Task.Delay(2500);
                Program.Say($"page after click: {modello.PaginaAperta.Tipo}, profile page present: {Avalonia.VisualTree.VisualExtensions.GetVisualDescendants(finestra).OfType<VistaProfilo>().Any()}");
                Mappa(finestra);
                return;
            }
            var (key, titolo, artista, ms) = Program.Songs[quale];
            var brano = new Track { Key = key, Title = titolo, Artists = [new ArtistRef(artista)], DurationMs = ms };
            // con --cerca il brano arriva dal catalogo vero, con ISRC, album e riferimenti, come nell'app
            if (Array.IndexOf(Environment.GetCommandLineArgs(), "--cerca") is var posto and >= 0 && posto + 1 < Environment.GetCommandLineArgs().Length)
            {
                var testo = Environment.GetCommandLineArgs()[posto + 1];
                var risultati = await modello.Servizi.Catalogo.Cerca(testo);
                Program.Say($"catalog answered {risultati.Brani.Count} songs for '{testo}'");
                if (risultati.Brani.Count == 0) throw new InvalidOperationException("the catalogue found nothing");
                brano = risultati.Brani[0];
                Program.Say($"first: {brano.Key} '{brano.Title}' by {brano.ArtistLine}, isrc {brano.Isrc}, {brano.DurationMs} ms, album {brano.Album?.Title}, refs {string.Join(",", brano.Refs.Keys)}");
            }

            lettore.PropertyChanged += (_, e) =>
            {
                if (e.PropertyName is nameof(Lettore.Suonando) or nameof(Lettore.InCaricamento) or nameof(Lettore.AvvisoBrano) or nameof(Lettore.SorgenteCorrente))
                    Program.Say($"player: {e.PropertyName} -> suonando={lettore.Suonando} caricamento={lettore.InCaricamento} avviso={lettore.AvvisoBrano} sorgente={lettore.SorgenteCorrente}");
            };
            Program.Say($"press play on '{titolo}'");
            lettore.Suona(brano, [brano]);
            for (var s = 0; s < secondi; s++)
            {
                await Task.Delay(1000);
                if (s % 5 == 4)
                    Program.Say($"t+{s + 1,3}: suonando={lettore.Suonando} caricamento={lettore.InCaricamento} avviso={lettore.AvvisoBrano} sorgente={lettore.SorgenteCorrente} pos={lettore.Posizione:0.0}/{lettore.Durata:0.0}");
            }
        }
        catch (Exception e) { Program.Say("scenario FAILED: " + e); }
        finally { lifetime.Shutdown(); }
    }
}
