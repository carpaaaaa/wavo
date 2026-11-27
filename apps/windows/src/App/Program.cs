using Avalonia;
using Avalonia.Media;
using Avalonia.Media.Fonts;

namespace App;

public static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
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
