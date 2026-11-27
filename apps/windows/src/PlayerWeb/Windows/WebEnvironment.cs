using System.Runtime.Versioning;
using Microsoft.Web.WebView2.Core;

namespace PlayerWeb;

/// <summary>Come nasce l'ambiente WebView2 del lettore.</summary>
public sealed record WebEnvironmentOptions
{
    /// <summary>
    /// La cartella dei dati di WebView2 (cookie, cache, profili). Una sola per le due piastre e la finestra dell'accesso.
    /// L'app passa la sua (<c>%LOCALAPPDATA%\&lt;nome&gt;\WebView2</c>); senza, una cartella neutra accanto.
    /// </summary>
    public string? UserDataFolder { get; init; }

    /// <summary>
    /// Fa partire i media senza un gesto della persona: i comandi arrivano dal codice, non da un clic nella pagina.
    /// È l'equivalente di <c>mediaTypesRequiringUserActionForPlayback = []</c> sul Mac (vedi <see cref="WebEnvironment.AutoplayArgument"/>).
    /// Se Chromium lascia partire anche senza (domanda della Fase 0), si può spegnere.
    /// </summary>
    public bool AutoplayWithoutGesture { get; init; } = true;

    /// <summary>Altri argomenti per il processo del browser, separati da spazi. Per le prove e per la Fase 0.</summary>
    public string? ExtraArguments { get; init; }

    /// <summary>Chiamato per ogni vista appena nata, prima della prima navigazione: per le prove (un sito finto, per esempio).</summary>
    public Action<CoreWebView2>? ConfigureView { get; init; }
}

/// <summary>
/// L'ambiente WebView2 condiviso: un solo processo del browser, una sola cartella di dati, per le due piastre e la
/// finestra dell'accesso. Nasce sul filo del <see cref="WebDispatcher"/>.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WebEnvironment
{
    /// <summary>
    /// WebView2 registra da sé la sua voce nei controlli multimediali di Windows e prende i tasti multimediali: due
    /// voci per la stessa musica. Con questo flag la sua si spegne e resta solo quella dell'app (PlayerWindows).
    /// È nella pagina ufficiale dei flag di WebView2; Microsoft dice che i flag non sono un'API stabile, ma per
    /// questo non c'è altro.
    /// </summary>
    public const string MediaKeysArgument = "--disable-features=HardwareMediaKeyHandling";

    /// <summary>
    /// Le piastre suonano su comando del codice: senza questo, Chromium può rifiutare <c>play()</c> e far nascere il
    /// contesto audio sospeso finché non c'è un clic nella pagina, che in una vista nascosta non arriva mai.
    /// </summary>
    public const string AutoplayArgument = "--autoplay-policy=no-user-gesture-required";

    public WebDispatcher Dispatcher { get; }
    public CoreWebView2Environment Core { get; }
    public WebEnvironmentOptions Options { get; }
    public string UserDataFolder { get; }

    WebEnvironment(WebDispatcher dispatcher, CoreWebView2Environment core, WebEnvironmentOptions options, string folder)
    {
        Dispatcher = dispatcher; Core = core; Options = options; UserDataFolder = folder;
    }

    /// <summary>Gli argomenti del browser che danno queste opzioni.</summary>
    public static string Arguments(WebEnvironmentOptions options)
    {
        var parts = new List<string> { MediaKeysArgument };
        if (options.AutoplayWithoutGesture) parts.Add(AutoplayArgument);
        if (!string.IsNullOrWhiteSpace(options.ExtraArguments)) parts.Add(options.ExtraArguments.Trim());
        return string.Join(" ", parts);
    }

    /// <summary>La versione del runtime di WebView2 installato; <c>null</c> se non c'è.</summary>
    public static string? RuntimeVersion()
    {
        try { return CoreWebView2Environment.GetAvailableBrowserVersionString(); }
        catch (WebView2RuntimeNotFoundException) { return null; }
        catch (DllNotFoundException) { return null; }
    }

    /// <summary>Crea l'ambiente sul filo del dispatcher.</summary>
    public static Task<WebEnvironment> CreateAsync(WebDispatcher dispatcher, WebEnvironmentOptions? options = null) =>
        dispatcher.InvokeAsync(async () =>
        {
            var o = options ?? new WebEnvironmentOptions();
            var folder = o.UserDataFolder ?? Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PlayerWeb", "WebView2");
            Directory.CreateDirectory(folder);
            var coreOptions = new CoreWebView2EnvironmentOptions { AdditionalBrowserArguments = Arguments(o) };
            var core = await CoreWebView2Environment.CreateAsync(null, folder, coreOptions);
            return new WebEnvironment(dispatcher, core, o, folder);
        });

    /// <summary>Le opzioni del controller per un deposito: il profilo su disco col suo nome, o quello in memoria.</summary>
    internal CoreWebView2ControllerOptions ControllerOptions(WebStore store)
    {
        var options = Core.CreateCoreWebView2ControllerOptions();
        if (store.ProfileName is { } name) options.ProfileName = name;
        else
        {
            options.ProfileName = "inprivate";
            options.IsInPrivateModeEnabled = true;
        }
        return options;
    }

    /// <summary>Le impostazioni comuni a ogni vista: niente menu, niente scorciatoie del browser, niente moduli ricordati.</summary>
    internal static void Harden(CoreWebView2 view, bool forPeople)
    {
        var s = view.Settings;
        s.AreDefaultContextMenusEnabled = forPeople;
        s.AreDevToolsEnabled = false;
        s.IsStatusBarEnabled = false;
        s.IsZoomControlEnabled = forPeople;
        s.AreBrowserAcceleratorKeysEnabled = forPeople;
        s.IsGeneralAutofillEnabled = false;
        s.IsPasswordAutosaveEnabled = false;
        s.IsWebMessageEnabled = true;
        s.AreHostObjectsAllowed = false;
        s.AreDefaultScriptDialogsEnabled = forPeople;
    }

    /// <summary>Quanta memoria usano adesso i processi di questo ambiente, in byte (insieme di lavoro).</summary>
    public long WorkingSetBytes()
    {
        long total = 0;
        try
        {
            foreach (var info in Core.GetProcessInfos())
            {
                try { using var p = System.Diagnostics.Process.GetProcessById(info.ProcessId); total += p.WorkingSet64; }
                catch (ArgumentException) { }
                catch (InvalidOperationException) { }
            }
        }
        catch (System.Runtime.InteropServices.COMException) { }
        return total;
    }
}
