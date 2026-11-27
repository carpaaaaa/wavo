// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebAccount.swift su WebView2.
using System.Runtime.Versioning;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;

namespace PlayerWeb;

/// <summary>
/// L'account della persona sul sito. Qui c'è solo la tubatura: la finestra in cui la persona accede da sé, e l'uscita.
/// Nessuna credenziale passa dal codice: nella finestra dell'accesso non gira nessuno script nostro, si guarda solo
/// l'indirizzo per capire quando l'accesso è finito ed è tornata sul sito.
///
/// Domanda della Fase 0: Google lascia accedere dentro WebView2? Né Google né Microsoft lo sostengono; oggi in pratica
/// funziona. Se Google dice di no, non si aggira (niente identità finta del browser).
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WebAccount
{
    public WebEnvironment Environment { get; }
    public WebStore Store { get; }
    /// <summary>Se la pagina del sito dice che c'è un account dentro (<c>ytcfg.get('LOGGED_IN')</c>); <c>null</c> finché non si sa.</summary>
    public bool? IsSignedIn { get; private set; }
    /// <summary>Chiamato quando lo stato dell'accesso cambia: l'app aggiorna l'interfaccia.</summary>
    public event Action<bool>? Changed;
    /// <summary>Lo stesso avviso per il motore, che ricarica le piastre ferme: separato, così l'app non lo tocca.</summary>
    internal Action<bool>? EngineHook;
    /// <summary>Una vista viva sullo stesso profilo, per arrivare a cookie e dati quando si esce (la dà il motore).</summary>
    internal Func<CoreWebView2?>? AnyView;

    WebPageWindow? _signIn;

    public WebAccount(WebEnvironment environment, WebStore store)
    {
        Environment = environment; Store = store;
    }

    /// <summary>Lo stato letto da una pagina del sito (lo chiama il motore quando una piastra lo riferisce).</summary>
    public void Note(bool signedIn)
    {
        if (signedIn == IsSignedIn) return;
        IsSignedIn = signedIn;
        EngineHook?.Invoke(signedIn);
        Changed?.Invoke(signedIn);
    }

    /// <summary>
    /// Apre la finestra dell'accesso: una finestra vera, mostrata, sullo stesso profilo delle piastre, puntata
    /// all'ingresso del sito. La persona scrive lì. Se è già aperta la riporta davanti.
    /// </summary>
    /// <param name="owner">La finestra dell'app (resta sotto quella dell'accesso).</param>
    /// <param name="title">Il titolo, visibile.</param>
    /// <param name="closeWhenSignedIn">Chiude da sola quando la pagina del sito dice che l'accesso c'è.</param>
    public async Task<WebPageWindow> OpenSignInWindowAsync(IntPtr owner = default, string title = "Sign in", bool closeWhenSignedIn = true)
    {
        Environment.Dispatcher.VerifyAccess();
        if (_signIn is { IsClosed: false } open)
        {
            open.Show();
            return open;
        }
        var window = await WebPageWindow.CreateAsync(Environment, WebSite.SignIn, new WebPageWindow.Options
        {
            Title = title, Width = 480, Height = 640, Owner = owner, Store = Store,
        });
        _signIn = window;
        window.Closed += () => { if (_signIn == window) _signIn = null; };
        window.Navigated += async url =>
        {
            // tornata sul sito: l'accesso è finito (o è stato lasciato). Si chiede alla pagina del sito, e solo a quella.
            if (url.Host != WebSite.Host) return;
            var value = await window.EvaluateAsync(
                "return typeof ytcfg !== 'undefined' && ytcfg.get ? !!ytcfg.get('LOGGED_IN') : null", timeout: TimeSpan.FromSeconds(10));
            if (value is not { } v || v.ValueKind is not (JsonValueKind.True or JsonValueKind.False)) return;
            var signedIn = v.ValueKind == JsonValueKind.True;
            Note(signedIn);
            if (signedIn && closeWhenSignedIn) window.Close();
        };
        return window;
    }

    /// <summary>
    /// Esce dall'account: cancella i cookie degli indirizzi del sito e di chi gli fa l'accesso, poi i dati salvati dai
    /// siti nel profilo. WebView2 non sa cancellare i dati di un sito solo; il profilo delle piastre però apre solo
    /// questi siti, quindi è lo stesso.
    /// </summary>
    public async Task SignOutAsync()
    {
        Environment.Dispatcher.VerifyAccess();
        if (AnyView?.Invoke() is { } view)
        {
            var manager = view.CookieManager;
            var cookies = await manager.GetCookiesAsync("");
            foreach (var cookie in cookies)
            {
                var domain = cookie.Domain.TrimStart('.');
                if (WebSite.AccountDomains.Any(d => domain == d || domain.EndsWith("." + d, StringComparison.Ordinal))) manager.DeleteCookie(cookie);
            }
            await view.Profile.ClearBrowsingDataAsync(
                CoreWebView2BrowsingDataKinds.AllDomStorage | CoreWebView2BrowsingDataKinds.CacheStorage |
                CoreWebView2BrowsingDataKinds.ServiceWorkers | CoreWebView2BrowsingDataKinds.DiskCache);
        }
        Note(false);
    }
}
