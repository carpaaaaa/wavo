using System.Runtime.Versioning;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;
using PlayerWeb.Windows;

namespace PlayerWeb;

/// <summary>
/// Una finestra vera, mostrata, con dentro una vista WebView2 su un profilo dell'ambiente: per l'accesso all'account
/// del sito (<see cref="WebAccount"/>) e per le finestre dell'import (la libreria di Spotify letta dalla pagina del
/// suo lettore web). Può avere uno script che parte a ogni documento, solo su un sito e solo nella cornice
/// principale, e sa far girare un corpo di funzione nella pagina e ridarne il risultato in JSON.
///
/// Si crea e si usa dal filo del <see cref="WebDispatcher"/>.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WebPageWindow
{
    public sealed record Options
    {
        /// <summary>Il titolo della finestra, visibile: in inglese, iniziale maiuscola solo alla prima parola.</summary>
        public string Title { get; init; } = "";
        /// <summary>Misure in punti logici (a 100%): Windows le porta alla scala dello schermo.</summary>
        public int Width { get; init; } = 480;
        public int Height { get; init; } = 640;
        /// <summary>La finestra dell'app che la possiede (resta sopra di lei); zero per nessuna.</summary>
        public IntPtr Owner { get; init; }
        /// <summary>Il profilo: lo stesso delle piastre per l'accesso, uno suo per l'import.</summary>
        public WebStore Store { get; init; } = WebStore.Standard;
        /// <summary>Lo script da far girare a ogni documento, prima degli script della pagina; <c>null</c> per nessuno.</summary>
        public string? DocumentStartScript { get; init; }
        /// <summary>Il sito su cui vale <see cref="DocumentStartScript"/> (nome esatto, per esempio <c>open.spotify.com</c>).</summary>
        public string? ScriptHost { get; init; }
        /// <summary>Le finestre nuove che la pagina apre (un accesso con Google, per esempio) restano in questa vista.</summary>
        public bool PopupsInSameWindow { get; init; } = true;
        /// <summary>Si mostra appena pronta; falso per tenerla nascosta finché non serve (<see cref="Show"/>).</summary>
        public bool ShowWhenReady { get; init; } = true;
    }

    static readonly TimeSpan DefaultTimeout = TimeSpan.FromSeconds(30);

    public WebEnvironment Environment { get; }
    public CoreWebView2Controller Controller { get; }
    public CoreWebView2 View { get; }
    public Options Settings { get; }

    /// <summary>Una navigazione della cornice principale è finita bene: l'indirizzo dove si trova adesso.</summary>
    public event Action<Uri>? Navigated;
    /// <summary>
    /// Un messaggio della pagina (<c>window.chrome.webview.postMessage</c>), come testo, con l'indirizzo del documento
    /// che l'ha mandato: chi ascolta guarda quello, non la pagina di adesso.
    /// </summary>
    public event Action<string, Uri?>? MessageReceived;
    /// <summary>La finestra è stata chiusa, dalla persona o dal codice.</summary>
    public event Action? Closed;

    readonly WebHostWindow _host;
    readonly WebReplies _replies = new();
    bool _closed;

    WebPageWindow(WebEnvironment environment, Options options, WebHostWindow host, CoreWebView2Controller controller)
    {
        Environment = environment; Settings = options; _host = host; Controller = controller; View = controller.CoreWebView2;
    }

    public bool IsClosed => _closed;

    /// <summary>L'indirizzo della pagina adesso.</summary>
    public Uri? Source => Uri.TryCreate(View.Source, UriKind.Absolute, out var url) ? url : null;

    /// <summary>La finestra, la vista e lo script; poi va a <paramref name="start"/>.</summary>
    public static Task<WebPageWindow> CreateAsync(WebEnvironment environment, Uri start, Options? options = null) =>
        environment.Dispatcher.InvokeAsync(async () =>
        {
            var o = options ?? new Options();
            var host = WebHostWindow.CreateVisible(o.Title, o.Width, o.Height, o.Owner);
            CoreWebView2Controller controller;
            try
            {
                controller = await environment.Core.CreateCoreWebView2ControllerAsync(host.Handle, environment.ControllerOptions(o.Store));
            }
            catch
            {
                host.Dispose();
                throw;
            }
            var window = new WebPageWindow(environment, o, host, controller);
            await window.SetUpAsync();
            window.View.Navigate(start.AbsoluteUri);
            if (o.ShowWhenReady) window.Show();
            return window;
        });

    async Task SetUpAsync()
    {
        _host.Resized = Fit;
        _host.CloseRequested = Close;
        _host.Destroyed = () => Finish();
        Fit();
        Controller.IsVisible = true;
        WebEnvironment.Harden(View, forPeople: true);
        View.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            if (Settings.PopupsInSameWindow && Uri.TryCreate(e.Uri, UriKind.Absolute, out var url) && url.Scheme == "https") View.Navigate(url.AbsoluteUri);
        };
        View.PermissionRequested += (_, e) => e.State = CoreWebView2PermissionState.Deny;
        View.NavigationStarting += (_, _) => _replies.FailAll();
        View.NavigationCompleted += (_, e) =>
        {
            if ((e.IsSuccess || e.HttpStatusCode != 0) && Source is { } url) Navigated?.Invoke(url);
        };
        View.WebMessageReceived += (_, e) =>
        {
            string? text;
            try { text = e.TryGetWebMessageAsString(); }
            catch (ArgumentException) { return; }
            if (text is null) return;
            if (WebDeck.ParseObject(text) is { } m && _replies.Handle(m, WebSite.HttpsHost(e.Source))) return;
            MessageReceived?.Invoke(text, Uri.TryCreate(e.Source, UriKind.Absolute, out var source) ? source : null);
        };
        Environment.Options.ConfigureView?.Invoke(View);
        if (Settings.DocumentStartScript is { } script)
        {
            var source = Settings.ScriptHost is { } scriptHost ? WebScripts.ForHost(scriptHost, script) : script;
            await View.AddScriptToExecuteOnDocumentCreatedAsync(source);
        }
    }

    void Fit()
    {
        var (w, h) = _host.ClientSize;
        if (w > 0 && h > 0) Controller.Bounds = new System.Drawing.Rectangle(0, 0, w, h);
    }

    public void Navigate(Uri url)
    {
        Environment.Dispatcher.VerifyAccess();
        if (!_closed) View.Navigate(url.AbsoluteUri);
    }

    public void Show()
    {
        Environment.Dispatcher.VerifyAccess();
        if (_closed) return;
        _host.Show();
        Controller.MoveFocus(CoreWebView2MoveFocusReason.Programmatic);
    }

    public void Hide()
    {
        Environment.Dispatcher.VerifyAccess();
        if (!_closed) _host.Hide();
    }

    public void SetTitle(string title)
    {
        Environment.Dispatcher.VerifyAccess();
        if (!_closed) _host.SetTitle(title);
    }

    /// <summary>
    /// Fa girare un corpo di funzione nella pagina (può usare <c>await</c>; gli argomenti diventano parametri con lo stesso
    /// nome) e dà il valore che torna, in JSON. <c>null</c> se la pagina lancia un errore, cambia o non risponde in tempo.
    /// </summary>
    public async Task<JsonElement?> EvaluateAsync(string body, IReadOnlyList<KeyValuePair<string, object?>>? arguments = null,
                                                  TimeSpan? timeout = null, CancellationToken cancellationToken = default)
    {
        Environment.Dispatcher.VerifyAccess();
        if (_closed) return null;
        var raw = await _replies.RunAsync(View, body, arguments, timeout ?? DefaultTimeout, cancellationToken);
        if (raw is null) return null;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            return doc.RootElement.Clone();
        }
        catch (JsonException) { return null; }
    }

    /// <summary>I cookie che il profilo manderebbe a quell'indirizzo, con nome e dominio (per capire se c'è un accesso).</summary>
    public async Task<IReadOnlyList<(string Name, string Domain)>> CookiesAsync(Uri url)
    {
        Environment.Dispatcher.VerifyAccess();
        if (_closed) return [];
        var cookies = await View.CookieManager.GetCookiesAsync(url.AbsoluteUri);
        return cookies.Select(c => (c.Name, c.Domain)).ToList();
    }

    public void Close()
    {
        if (_closed) return;
        try { Controller.Close(); } catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        _host.Dispose();
        Finish();
    }

    void Finish()
    {
        if (_closed) return;
        _closed = true;
        _replies.FailAll();
        Closed?.Invoke();
    }
}
