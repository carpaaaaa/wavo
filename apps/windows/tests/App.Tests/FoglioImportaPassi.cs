using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.Interactivity;
using Avalonia.VisualTree;
using App.Stato;
using App.Viste;
using PlayerModels;

namespace App.Tests;

/// <summary>
/// Il foglio dell'importazione passo per passo, nel mondo di prova e senza finestre: gli account, la strada dei file,
/// la scelta, l'importazione, i brani da rivedere. Si preme come farebbe una persona (i tasti per nome).
/// </summary>
public class FoglioImportaPassi
{
    static IEnumerable<string> Testi(Window finestra) =>
        finestra.GetVisualDescendants().OfType<TextBlock>().Where(t => t.IsEffectivelyVisible).Select(t => t.Text ?? "");

    /// <summary>Il tasto col nome detto a chi non vede, o con quella scritta.</summary>
    static Button? Tasto(Window finestra, string nome) =>
        finestra.GetVisualDescendants().OfType<Button>().FirstOrDefault(b =>
            b.IsEffectivelyVisible && (Avalonia.Automation.AutomationProperties.GetName(b) == nome
                || b.GetVisualDescendants().OfType<TextBlock>().Any(t => t.Text == nome)));

    static void Premi(Window finestra, string nome)
    {
        var tasto = Tasto(finestra, nome) ?? throw new Xunit.Sdk.XunitException($"no button «{nome}»");
        Assert.True(tasto.IsEffectivelyEnabled, $"«{nome}» is off");
        tasto.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
    }

    [AvaloniaFact]
    public void DagliAccountAllEsito()
    {
        var (finestra, app) = Scatti.PreparaFoglio("importa", scuro: false);
        // tre righe: Spotify e YouTube Music si collegano, Apple Music no (su Windows c'è solo il file)
        Assert.NotNull(Tasto(finestra, "Connect Spotify"));
        Assert.NotNull(Tasto(finestra, "Connect YouTube Music"));
        Assert.Null(Tasto(finestra, "Connect Apple Music"));
        Assert.Contains("Use the library file instead, from File, Library, Export Library in iTunes.", Testi(finestra));
        Assert.False(Tasto(finestra, "Continue")!.IsEffectivelyEnabled);

        Premi(finestra, "Connect Spotify");
        Assert.Contains("Connected. Your library will be in the list.", Testi(finestra));
        Assert.True(app.Servizi.Impostazioni.Collegato(ServizioMusica.Spotify));

        // file e link stanno sotto, chiusi
        Assert.DoesNotContain("Drag your exported files here", Testi(finestra));
        Premi(finestra, "Use a file or a link instead");
        Assert.Contains("Drag your exported files here", Testi(finestra));
        Premi(finestra, "Hide files and links");
        Assert.DoesNotContain("Drag your exported files here", Testi(finestra));

        Premi(finestra, "Continue");
        Assert.Contains("Choose what to import", Testi(finestra));
        Assert.Contains("All 10 selected", Testi(finestra));
        Premi(finestra, "Select none");
        Assert.Contains("0 of 10 selected", Testi(finestra));
        Assert.False(Tasto(finestra, "Import")!.IsEffectivelyEnabled);
        Premi(finestra, "Kitchen radio, 41 songs");
        Premi(finestra, "da corsa, 35 songs");
        Assert.Contains("2 of 10 selected", Testi(finestra));
        Premi(finestra, "Import 2 lists");

        Assert.Contains("Done", Testi(finestra));
        Assert.Contains("73 songs found, 1 to review, 2 not in the catalog.", Testi(finestra));
        Premi(finestra, "Review unsure songs");
        var questo = finestra.GetVisualDescendants().OfType<Button>()
            .First(b => Avalonia.Automation.AutomationProperties.GetName(b)?.StartsWith("This one: ", StringComparison.Ordinal) == true);
        questo.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Scatti.Aspetta();
        // il brano scelto passa fra i trovati, e non c'è più niente da rivedere
        Assert.Contains("74 songs found, 2 not in the catalog.", Testi(finestra));
        Assert.Null(Tasto(finestra, "Review unsure songs"));
        finestra.Close();
    }

    [AvaloniaFact]
    public void CancelFermaLAttesaDellAccesso()
    {
        var spia = default(ImpostazioniSpia);
        var (finestra, _) = Scatti.PreparaFoglio("importa", scuro: false, app =>
        {
            app.Servizi.Impostazioni = spia = new ImpostazioniSpia(app.Servizi.Impostazioni) { AccessoLento = true };
            return Task.CompletedTask;
        });
        Tasto(finestra, "Connect YouTube Music")!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Avalonia.Threading.Dispatcher.UIThread.RunJobs();
        Assert.Contains("Sign in to YouTube Music in the window that opened.", Testi(finestra));
        // mentre si aspetta, gli altri Connect non si premono
        Assert.False(Tasto(finestra, "Connect Spotify")!.IsEffectivelyEnabled);
        Premi(finestra, "Cancel");
        Assert.True(spia!.AccessoFermato);
        Assert.NotNull(Tasto(finestra, "Connect YouTube Music"));
        Assert.False(spia.Collegato(ServizioMusica.Youtube));
        finestra.Close();
    }

    [AvaloniaFact]
    public void ChiudereIlFoglioFermaLImportazione()
    {
        var spia = default(ImpostazioniSpia);
        var (finestra, _) = Scatti.PreparaFoglio("importa", scuro: false, app =>
        {
            app.Servizi.Impostazioni = spia = new ImpostazioniSpia(app.Servizi.Impostazioni);
            return Task.CompletedTask;
        });
        Premi(finestra, "Use a file or a link instead");
        finestra.GetVisualDescendants().OfType<TextBox>().Single().Text = Importazione.LinkDiProva;
        Scatti.Aspetta();
        Premi(finestra, "Continue");
        Tasto(finestra, "Import 1 list")!.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Avalonia.Threading.Dispatcher.UIThread.RunJobs();
        Assert.Contains("Importing", Testi(finestra));
        // come sul Mac: chi chiude il foglio a metà ferma l'importazione
        finestra.Content = null;
        Scatti.Aspetta();
        Assert.True(spia!.ImportazioneFermata);
        finestra.Close();
    }

    [AvaloniaFact]
    public void UnTempoScadutoNonEUnaFermata()
    {
        var (finestra, _) = Scatti.PreparaFoglio("importa", scuro: false, app =>
        {
            app.Servizi.Impostazioni = new ImpostazioniSpia(app.Servizi.Impostazioni) { TempoScaduto = true };
            return Task.CompletedTask;
        });
        Premi(finestra, "Connect Spotify");
        Premi(finestra, "Continue");
        Premi(finestra, "Import 10 lists");
        // si torna alla scelta, e si dice cosa è successo
        Assert.Contains("Choose what to import", Testi(finestra));
        Assert.Contains("The connection timed out. Check it and try again.", Testi(finestra));
        finestra.Close();
    }
}

/// <summary>Il servizio delle impostazioni di prova, con gli occhi su quello che viene fermato.</summary>
sealed class ImpostazioniSpia(IServizioImpostazioni dentro) : IServizioImpostazioni
{
    /// <summary>L'accesso non finisce da solo: aspetta finché non lo si ferma.</summary>
    public bool AccessoLento { get; init; }
    /// <summary>La scrittura si ferma per un tempo scaduto della rete, che su .NET arriva come fermata.</summary>
    public bool TempoScaduto { get; init; }
    public bool AccessoFermato { get; private set; }
    public bool ImportazioneFermata { get; private set; }

    public Task<IReadOnlyList<VoceSorgente>> Sorgenti() => dentro.Sorgenti();
    public Task ImpostaSorgente(string id, bool accesa) => dentro.ImpostaSorgente(id, accesa);
    public Task OrdinaSorgenti(IReadOnlyList<string> ids) => dentro.OrdinaSorgenti(ids);
    public Task ImpostaBloccaPubblicita(string id, bool bloccaPubblicita) => dentro.ImpostaBloccaPubblicita(id, bloccaPubblicita);
    public Task ImpostaAccessoFatto(string id, bool accessoFatto) => dentro.ImpostaAccessoFatto(id, accessoFatto);
    public Task<EsitoImportazione> Importa(IReadOnlyList<Uri> file, string? link, Action<double, string> avanzamento, CancellationToken annulla = default) =>
        dentro.Importa(file, link, avanzamento, annulla);
    public Task<AnteprimaImportazione> AnteprimaImportazione(IReadOnlyList<Uri> file, string? link, CancellationToken annulla = default) =>
        dentro.AnteprimaImportazione(file, link, annulla);

    public async Task<EsitoImportazione> Importa(IReadOnlySet<string> scelte, Action<double, string> avanzamento, CancellationToken annulla = default)
    {
        if (TempoScaduto) throw new TaskCanceledException("The request was canceled due to the configured HttpClient.Timeout of 100 seconds elapsing.");
        try { return await dentro.Importa(scelte, avanzamento, annulla); }
        catch (OperationCanceledException) { ImportazioneFermata = true; throw; }
    }

    public async Task Collega(ServizioMusica musica, CancellationToken annulla = default)
    {
        try
        {
            if (AccessoLento) await Task.Delay(Timeout.Infinite, annulla);
            await dentro.Collega(musica, annulla);
        }
        catch (OperationCanceledException) { AccessoFermato = true; throw; }
    }

    public Task Scollega(ServizioMusica musica) => dentro.Scollega(musica);
    public bool Collegato(ServizioMusica musica) => dentro.Collegato(musica);
    public Task Risolvi(string incerto, Track? brano) => dentro.Risolvi(incerto, brano);
}
