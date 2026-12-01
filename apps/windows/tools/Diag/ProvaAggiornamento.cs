// L'aggiornamento automatico con la libreria vera di Velopack (quella dell'app), senza installare niente: un'installazione
// finta alla versione data (con il suo pacchetto intero dentro a una cartella di lavoro) e un elenco di versioni su disco.
// Cerca, scarica (il pacchetto di differenza se c'è, e ne controlla l'impronta) e dice cosa trova.
//
//   Diag --aggiorna <cartella-elenco> <cartella-pacchetti-installati> [versione-installata]
using Velopack;
using Velopack.Locators;
using Velopack.Sources;

namespace Diag;

static class ProvaAggiornamento
{
    public static async Task<int> Avvia(string[] args)
    {
        var posizione = args.Where(a => !a.StartsWith("--")).ToArray();
        if (posizione.Length < 2) { Console.Error.WriteLine("uso: Diag --aggiorna <elenco> <pacchetti> [versione]"); return 64; }
        var feed = posizione[0];
        var versione = posizione.Length > 2 ? posizione[2] : "0.1.1";
        var lavoro = Path.Combine(Path.GetTempPath(), "wavo-diag-agg-" + Guid.NewGuid().ToString("N"));
        var pacchetti = Path.Combine(lavoro, "packages");
        Directory.CreateDirectory(pacchetti);
        var installato = $"com.carpa.wavo-{versione}-full.nupkg";
        // il pacchetto intero della versione installata: col nome che ha nella cartella dell'app, o quello con il canale del feed
        var origine = Path.Combine(posizione[1], installato);
        if (!File.Exists(origine)) origine = Path.Combine(posizione[1], $"com.carpa.wavo-{versione}-win-x64-full.nupkg");
        File.Copy(origine, Path.Combine(pacchetti, installato));
        Program.Say($"installation: com.carpa.wavo {versione}, packages in {pacchetti}");

        var locator = new TestVelopackLocator("com.carpa.wavo", versione, pacchetti);
        IUpdateSource fonte = feed.StartsWith("http", StringComparison.OrdinalIgnoreCase) ? new SimpleWebSource(feed) : new SimpleFileSource(new DirectoryInfo(feed));
        var gestore = new UpdateManager(fonte, new UpdateOptions { ExplicitChannel = "win-x64" }, locator);
        Program.Say($"installed: {gestore.IsInstalled}, current {gestore.CurrentVersion}");
        var trovato = await gestore.CheckForUpdatesAsync();
        if (trovato is null) { Program.Say("CHECK: no update found"); return 2; }
        Program.Say($"CHECK: found {trovato.TargetFullRelease.Version}, {(trovato.DeltasToTarget.Length > 0 ? $"{trovato.DeltasToTarget.Length} delta(s) of {trovato.DeltasToTarget.Sum(d => d.Size)} bytes" : "full package only")}, full {trovato.TargetFullRelease.Size} bytes");
        await gestore.DownloadUpdatesAsync(trovato, p => { if (p % 50 == 0) Program.Say($"download {p}%"); });
        var pronta = gestore.UpdatePendingRestart;
        Program.Say($"DOWNLOAD: pending restart {pronta?.Version}, file {pronta?.FileName}");
        foreach (var f in Directory.GetFiles(pacchetti)) Program.Say($"  {Path.GetFileName(f)} {new FileInfo(f).Length} bytes");
        try { Directory.Delete(lavoro, recursive: true); } catch (Exception) { }
        return pronta is null ? 3 : 0;
    }
}
