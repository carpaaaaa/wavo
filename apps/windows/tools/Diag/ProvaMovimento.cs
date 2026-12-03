// Le animazioni dell'app misurate senza guardarla: la finestra invisibile disegna lo stesso. Si segnano i tempi di ogni
// fotogramma mentre la copertina vola dalla barra al testo (e torna), e si salvano alcuni scatti del contenuto in una
// cartella: l'apertura a metà, alla fine, il profilo di un'amica che ascolta. Il brano suona per finta: niente audio.
// Fuori dagli schermi Windows dà il passo a circa 32 fotogrammi al secondo anche a finestra ferma (non è l'app: lo fa anche
// in pausa e senza niente che si muove), quindi contano i buchi lunghi, non la mediana.
//
//   Diag --app --movimento [--scatti <cartella>] [--opaca]
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media.Imaging;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace Diag;

static class ProvaMovimento
{
    public static async Task Prova(Finestra finestra, string cartella)
    {
        Directory.CreateDirectory(cartella);
        Program.Say("shots folder: " + cartella);
        // --opaca: la finestra resta fuori dagli schermi ma non più trasparente (trasparente è una finestra a strati)
        if (Array.IndexOf(Environment.GetCommandLineArgs(), "--opaca") >= 0) finestra.Opacity = 1;
        Program.Say($"window opacity {finestra.Opacity}, motion off: {App.Design.Movimento.Fermo}");
        var app = finestra.Modello;
        var lettore = app.Lettore;
        lettore.PerFinta = true;
        lettore.Continua = false;
        var trovati = await app.Servizi.Catalogo.Cerca("Blinding Lights The Weeknd");
        var brano = trovati.Brani.FirstOrDefault() ?? new Track { Key = "prova:1", Title = "Blinding Lights", Artists = [new ArtistRef("The Weeknd")], DurationMs = 200_000 };
        Program.Say($"song: {brano.Title} ({brano.Key}), artwork {(brano.Artwork is null ? "missing" : "yes")}");
        lettore.Suona(brano, [brano]);
        // il testo e la copertina arrivano dalla rete: si aspetta un poco
        await Task.Delay(4000);
        Program.Say($"lyrics: {lettore.Righe.Count} lines");
        Scatta(finestra, cartella, "1-barra");
        await Misura(finestra, "idle", () => { }, cartella);

        await Misura(finestra, "open lyrics", () => app.TestoAperto = true, cartella);
        await Task.Delay(600);
        await Misura(finestra, "close lyrics", () => app.TestoAperto = false, cartella);
        await Task.Delay(600);
        // di nuovo, con gli scatti a metà
        await Misura(finestra, "open lyrics (with shot)", () => app.TestoAperto = true, cartella, "2-apre");
        await Task.Delay(600);
        Scatta(finestra, cartella, "3-testo");
        await Misura(finestra, "close lyrics (with shot)", () => app.TestoAperto = false, cartella, "4-chiude");

        // il pannello delle versioni e la coda: entrano con la molla
        await Misura(finestra, "open queue", () => app.Pannello = Pannello.Coda, cartella);
        Scatta(finestra, cartella, "5-coda");
        app.Pannello = null;
        await Task.Delay(500);

        // il profilo di un'amica che ascolta: la scheda dal vivo. Ci si arriva premendo la sua riga in «Friends listening»,
        // come farebbe una persona (il clic del pulsante, non la pagina aperta da qui)
        var riga = Avalonia.VisualTree.VisualExtensions.GetVisualDescendants(finestra).OfType<Button>()
            .FirstOrDefault(b => Avalonia.Automation.AutomationProperties.GetName(b) == "Giulia, @giuli");
        if (riga is null) { Program.Say("friend row NOT FOUND, opening the page directly"); app.Vai(Pagina.Persona("giuli")); }
        else
        {
            riga.RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(Button.ClickEvent));
            Program.Say($"friend row clicked -> page {app.PaginaAperta.Tipo} {app.PaginaAperta.Id}");
        }
        await Task.Delay(3000);
        Scatta(finestra, cartella, "6-profilo-giuli");
    }

    /// <summary>
    /// Fa partire il movimento e segna l'intervallo fra un fotogramma e l'altro per un secondo. Con <paramref name="scatto"/>
    /// anche uno scatto a metà, che però ferma il filo dell'interfaccia per il tempo di disegnare tutto (e si vede nei tempi).
    /// </summary>
    static async Task Misura(Finestra finestra, string nome, Action parti, string cartella, string? scatto = null)
    {
        var top = TopLevel.GetTopLevel(finestra)!;
        var tempi = new List<double>();
        var basta = false;
        void Fotogramma(TimeSpan t)
        {
            tempi.Add(t.TotalMilliseconds);
            if (!basta) top.RequestAnimationFrame(Fotogramma);
        }
        top.RequestAnimationFrame(Fotogramma);
        var orologio = System.Diagnostics.Stopwatch.StartNew();
        // quando la vista del testo entra nella finestra (prima del volo), e a quale fotogramma
        var segni = new List<string>();
        void Segna(object? _, System.ComponentModel.PropertyChangedEventArgs e)
        {
            if (e.PropertyName == nameof(AppModel.TestoInVista)) segni.Add($"lyrics view {(finestra.Modello.TestoInVista ? "in" : "out")} at {orologio.Elapsed.TotalMilliseconds:0} ms (frame {tempi.Count})");
        }
        finestra.Modello.PropertyChanged += Segna;
        parti();
        var costruito = orologio.Elapsed.TotalMilliseconds;
        await Task.Delay(160);
        if (scatto is not null) Scatta(finestra, cartella, scatto + "-160ms");
        await Task.Delay(840);
        basta = true;
        finestra.Modello.PropertyChanged -= Segna;
        foreach (var s in segni) Program.Say("  " + s);
        var salti = tempi.Zip(tempi.Skip(1), (a, b) => b - a).ToList();
        if (salti.Count == 0) { Program.Say($"{nome}: NO FRAMES"); return; }
        var ordinati = salti.OrderBy(x => x).ToList();
        double Quantile(double q) => ordinati[Math.Min(ordinati.Count - 1, (int)(q * ordinati.Count))];
        Program.Say($"{nome}: built in {costruito:0} ms, {salti.Count} frames in 1 s, median {Quantile(0.5):0.0} ms, p95 {Quantile(0.95):0.0} ms, " +
                    $"worst {ordinati[^1]:0.0} ms, over 25 ms: {salti.Count(x => x > 25)}, first gaps: {string.Join(" ", salti.Take(8).Select(x => x.ToString("0")))}");
    }

    /// <summary>Lo scatto del contenuto (la finestra è trasparente apposta, il contenuto no).</summary>
    static void Scatta(Finestra finestra, string cartella, string nome)
    {
        if (finestra.Content is not Visual contenuto) return;
        var lato = contenuto.Bounds.Size;
        var px = new PixelSize(Math.Max(1, (int)lato.Width), Math.Max(1, (int)lato.Height));
        using var immagine = new RenderTargetBitmap(px, new Vector(96, 96));
        immagine.Render(contenuto);
        immagine.Save(Path.Combine(cartella, nome + ".png"));
    }
}
