// Gli aggiornamenti su Windows, con Velopack (MIT): lo stesso che installa l'app (Scripts/pacchetto.sh). Sul Mac lo fa
// Sparkle (apps/mac/Sources/App/Aggiornamenti.swift).
namespace App.Stato;

/// <summary>
/// Da dove arrivano gli aggiornamenti. Su Windows è Velopack (<see cref="FonteVelopack"/>); nelle prove una finta, così
/// la logica si prova anche sul Mac, dove Velopack non c'è.
/// </summary>
public interface IFonteAggiornamenti
{
    /// <summary>Vero solo per l'app installata dal Setup: avviata da <c>dotnet run</c>, nelle prove o sul Mac non si aggiorna.</summary>
    bool Installata { get; }
    /// <summary>La versione già scaricata che aspetta un riavvio, o null.</summary>
    string? Pronta { get; }
    /// <summary>Chiede al sito se c'è una versione nuova: il suo numero, o null.</summary>
    Task<string?> Cerca(CancellationToken annulla);
    /// <summary>Scarica in sottofondo la versione trovata da <see cref="Cerca"/> (il delta se c'è, se no il pacchetto intero).</summary>
    Task Scarica(CancellationToken annulla);
    /// <summary>Fa partire l'installatore, che aspetta l'uscita dell'app, aggiorna e la riapre.</summary>
    void InstallaAllUscita();
}

/// <summary>
/// Gli aggiornamenti: si cerca poco dopo l'avvio e poi ogni quattro ore; la versione nuova si scarica in sottofondo e
/// si installa al prossimo avvio (lo fa da sola <c>VelopackApp.Run()</c> in testa a Program.Main). Intanto in alto e
/// nelle impostazioni c'è «Restart to update», per non aspettare.
/// </summary>
public sealed class Aggiornamenti : Osservabile
{
    public enum Fase { Spenti, Fermi, Cerca, Scarica, Pronto, Errore }

    /// <summary>L'elenco delle versioni sul sito, un file per canale (win-x64, win-arm64): li scrive Scripts/pacchetto.sh.</summary>
    public static string Indirizzo => Marchio.Server.TrimEnd('/') + "/download/windows";
    public static readonly TimeSpan PrimaAttesa = TimeSpan.FromSeconds(15);
    public static readonly TimeSpan Ogni = TimeSpan.FromHours(4);

    /// <summary>Quelli dell'app vera. Finché <see cref="Avvia"/> non parte (prove, scatti, Mac) restano spenti.</summary>
    public static Aggiornamenti Comune { get; } = new(Nessuna.Fonte);

    IFonteAggiornamenti fonte;
    readonly SemaphoreSlim uno = new(1, 1);
    Action? esci;
    CancellationTokenSource? giro;
    Fase fase = Fase.Spenti;
    string? versioneNuova;

    public Aggiornamenti(IFonteAggiornamenti fonte) => this.fonte = fonte;

    public Fase Stato { get => fase; private set => Imposta(ref fase, value); }
    /// <summary>La versione trovata, o già scaricata e pronta.</summary>
    public string? VersioneNuova { get => versioneNuova; private set => Imposta(ref versioneNuova, value); }
    public static string VersioneInstallata => Marchio.Versione;

    /// <summary>
    /// Accende i controlli, una volta, solo nell'app vera installata. <paramref name="esci"/> chiude l'app come la chiude
    /// chi la usa (cronologia salvata, controlli di sistema spenti): serve a «Restart to update».
    /// </summary>
    public static void Avvia(Action esci)
    {
#if WINDOWS
        if (!OperatingSystem.IsWindows() || Comune.fonte is not Nessuna) return;
        try { Comune.Accendi(new FonteVelopack(Indirizzo), esci, PrimaAttesa); }
        catch (Exception e) { System.Diagnostics.Debug.WriteLine(e); }
#endif
    }

    /// <summary>Con <paramref name="primaAttesa"/> null (le prove) niente giro automatico: si cerca solo con <see cref="CercaOra"/>.</summary>
    internal void Accendi(IFonteAggiornamenti nuova, Action chiudi, TimeSpan? primaAttesa)
    {
        fonte = nuova;
        esci = chiudi;
        if (!nuova.Installata) return;
        if (nuova.Pronta is { } pronta) { VersioneNuova = pronta; Stato = Fase.Pronto; return; }
        Stato = Fase.Fermi;
        if (primaAttesa is not { } attesa) return;
        giro = new CancellationTokenSource();
        var annulla = giro.Token;
        // non con Lavori: un giro lungo quanto l'app terrebbe sempre qualcosa «in corso» per gli scatti
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(attesa, annulla);
                while (Stato != Fase.Pronto)
                {
                    await CercaOra(annulla);
                    await Task.Delay(Ogni, annulla);
                }
            }
            catch (OperationCanceledException) { }
        }, annulla);
    }

    /// <summary>
    /// Cerca adesso e, se c'è una versione nuova, la scarica. Un giro alla volta; un errore (niente rete, il sito che
    /// non risponde) non ferma niente: si riprova al giro dopo.
    /// </summary>
    public async Task CercaOra(CancellationToken annulla = default)
    {
        var f = fonte;
        if (!f.Installata || Stato == Fase.Pronto) return;
        if (!await uno.WaitAsync(0, annulla)) return;
        try
        {
            Stato = Fase.Cerca;
            var trovata = await f.Cerca(annulla);
            if (trovata is null) { Stato = Fase.Fermi; return; }
            VersioneNuova = trovata;
            Stato = Fase.Scarica;
            await f.Scarica(annulla);
            VersioneNuova = f.Pronta ?? trovata;
            Stato = Fase.Pronto;
        }
        catch (OperationCanceledException) { Stato = Fase.Fermi; }
        catch (Exception e)
        {
            System.Diagnostics.Debug.WriteLine(e);
            // senza questa riga un aggiornamento che non arriva non lascia nessuna traccia
            DiarioAccesso.Scrivi("update", $"check failed: {DiarioAccesso.Descrivi(e)} {e.Message}");
            Stato = Fase.Errore;
        }
        finally { uno.Release(); }
    }

    /// <summary>«Restart to update»: l'installatore aspetta che l'app esca, aggiorna e la riapre.</summary>
    public void Riavvia()
    {
        if (Stato != Fase.Pronto) return;
        giro?.Cancel();
        try { fonte.InstallaAllUscita(); }
        catch (Exception e) { System.Diagnostics.Debug.WriteLine(e); Stato = Fase.Errore; return; }
        esci?.Invoke();
    }

    /// <summary>La fonte di chi non si aggiorna: prove, scatti, Mac.</summary>
    sealed class Nessuna : IFonteAggiornamenti
    {
        public static readonly Nessuna Fonte = new();
        public bool Installata => false;
        public string? Pronta => null;
        public Task<string?> Cerca(CancellationToken annulla) => Task.FromResult<string?>(null);
        public Task Scarica(CancellationToken annulla) => Task.CompletedTask;
        public void InstallaAllUscita() { }
    }
}

#if WINDOWS
/// <summary>
/// Velopack: l'elenco <c>releases.&lt;canale&gt;.json</c> sotto <see cref="Aggiornamenti.Indirizzo"/>; il canale è quello
/// con cui l'app è stata impacchettata (win-x64 o win-arm64, Scripts/pacchetto.sh). Scarica il delta se c'è, se no il
/// pacchetto intero, e ne controlla l'impronta.
/// </summary>
sealed class FonteVelopack(string indirizzo) : IFonteAggiornamenti
{
    readonly Velopack.UpdateManager gestore = new(indirizzo);
    Velopack.UpdateInfo? trovato;

    public bool Installata => gestore.IsInstalled;
    public string? Pronta => gestore.UpdatePendingRestart?.Version.ToString();

    public async Task<string?> Cerca(CancellationToken annulla)
    {
        trovato = await gestore.CheckForUpdatesAsync();
        return trovato?.TargetFullRelease.Version.ToString();
    }

    public Task Scarica(CancellationToken annulla) =>
        trovato is null ? Task.CompletedTask : gestore.DownloadUpdatesAsync(trovato, null, annulla);

    public void InstallaAllUscita()
    {
        if (gestore.UpdatePendingRestart is { } pronto) gestore.WaitExitThenApplyUpdates(pronto, silent: true, restart: true, []);
    }
}
#endif
