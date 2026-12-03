using Avalonia;
using Avalonia.Headless;

[assembly: Avalonia.Headless.AvaloniaTestApplication(typeof(App.Tests.AvvioProve))]
// una finestra alla volta: il tema dell'app è uno solo
[assembly: CollectionBehavior(DisableTestParallelization = true)]

namespace App.Tests;

/// <summary>L'app senza finestre vere: Skia disegna davvero, così gli scatti sono immagini fedeli.</summary>
public static class AvvioProve
{
    public static AppBuilder BuildAvaloniaApp()
    {
        // nelle prove niente dissolvenze né molle: opacità e posizioni si leggono subito al valore finale, e gli scatti
        // non colgono un passaggio a metà (come con le animazioni di Windows spente)
        global::App.Design.Movimento.Fermo = true;
        return global::App.Program.Configura(AppBuilder.Configure<global::App.App>())
            .UseSkia()
            .UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false });
    }
}
