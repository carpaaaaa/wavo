using Avalonia;
using Avalonia.Media;
using Avalonia.Media.Fonts;

namespace App;

public static class Program
{
    /// <summary>Il posto della copia unica, preso all'avvio; null nelle prove senza finestre, che non passano da Main.</summary>
    public static IstanzaSola? Istanza { get; private set; }

    [STAThread]
    public static void Main(string[] args)
    {
#if WINDOWS
        // Prima di tutto l'installatore (Velopack): installando e disinstallando avvia l'app con --veloapp-install o
        // --veloapp-uninstall e aspetta che esca; qui fa il suo lavoro ed esce subito, senza finestre. Avviata a mano,
        // o fuori da un'installazione, torna indietro e l'app parte come sempre.
        if (OperatingSystem.IsWindows()) Velopack.VelopackApp.Build().Run();
#endif
        // una copia sola: se c'è già, la si porta davanti e questa esce
        using var istanza = IstanzaSola.Prendi(Marchio.Identificativo);
        if (istanza is null) return;
        Istanza = istanza;
#if WINDOWS
        // un'identità sola per la barra delle applicazioni e per i controlli multimediali, prima di ogni finestra
        if (OperatingSystem.IsWindows())
        {
            try { PlayerWindows.AppIdentity.SetAppUserModelId(Marchio.Identificativo); } catch (Exception) { }
        }
#endif
        Configura(AppBuilder.Configure<App>()).UsePlatformDetect().StartWithClassicDesktopLifetime(args);
    }

    /// <summary>Quello che serve all'app e alle prove: i caratteri inclusi.</summary>
    public static AppBuilder Configura(AppBuilder costruttore) => costruttore.ConfigureFonts(caratteri =>
    {
        var assembly = typeof(Program).Assembly.GetName().Name;
        caratteri.AddFontCollection(new EmbeddedFontCollection(new Uri("fonts:App"), new Uri($"avares://{assembly}/Assets/Fonts")));
    });
}
