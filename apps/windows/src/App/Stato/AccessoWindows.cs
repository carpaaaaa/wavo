// La parte dell'importazione che tocca WebView2, solo nella build per Windows: la libreria di YouTube Music chiesta
// alla pagina del lettore web (sul Mac TrasportoYouTube e entraSuYouTube in ImpostazioniVere.swift) e la pagina di
// Spotify in una finestra sua (sul Mac la WKWebView di AccessoSpotify.swift). La logica sta in AccessoSpotify.cs e
// in ImpostazioniVere.cs, che qui arrivano solo attraverso ISitoImportazione e IPaginaSpotify.
#if WINDOWS
using System.Runtime.Versioning;
using System.Text;
using System.Text.Json;
using PlayerImport;
using PlayerWeb;

namespace App.Stato;

public sealed partial class MotoreWebVero : ISitoImportazione
{
    public async Task<byte[]> SfogliaLibreria(string? browseId, string? continuation, CancellationToken annulla)
    {
        var m = await Pronto().WaitAsync(annulla);
        try
        {
            return Encoding.UTF8.GetBytes(await m.BrowseJsonAsync(browseId, continuation, annulla));
        }
        catch (WebSearchException e) when (e.Kind == WebSearchErrorKind.Http && e.Status is 401 or 403)
        {
            throw new ImportException(ImportError.Unauthorized);
        }
        catch (WebSearchException e) when (e.Kind == WebSearchErrorKind.Http && e.Status == 404)
        {
            throw new ImportException(ImportError.NotFound);
        }
        catch (WebSearchException e) when (e.Kind == WebSearchErrorKind.Blocked)
        {
            throw new Avviso("YouTube Music refused the request. Open the web player once, then try again.");
        }
    }

    /// <summary>Apre la pagina d'accesso di YouTube e aspetta che la persona entri; chiudere la finestra ferma l'attesa.</summary>
    public async Task EntraEAspetta(CancellationToken annulla)
    {
        var m = await Pronto().WaitAsync(annulla);
        var attesa = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        void Cambiato(bool dentro) { if (dentro) attesa.TrySetResult(); }
        await m.Environment.Dispatcher.InvokeAsync(async () =>
        {
            m.Account.Changed += Cambiato;
            try
            {
                // a accesso fatto la finestra si chiude da sola (OpenSignInWindowAsync), dopo aver avvisato
                var pagina = await m.Account.OpenSignInWindowAsync(finestra(), "Sign in to YouTube");
                pagina.Closed += () => attesa.TrySetCanceled();
                if (pagina.IsClosed) attesa.TrySetCanceled();
                // «Cancel» nel foglio (o il foglio chiuso) chiude la finestra, e la chiusura ferma l'attesa
                using var ferma = annulla.Register(() => m.Environment.Dispatcher.Post(pagina.Close));
                await attesa.Task;
            }
            finally { m.Account.Changed -= Cambiato; }
        });
    }

    public async Task<IPaginaSpotify> ApriPaginaSpotify()
    {
        var m = await Pronto();
        return await PaginaSpotifyWindows.Crea(m.Environment, finestra());
    }
}

/// <summary>
/// La pagina di Spotify in una finestra WebView2 sua, su un profilo suo (separato da quello di YouTube): nascosta
/// finché la persona non deve entrare. Lo script del Mac gira solo su open.spotify.com, nella cornice principale.
/// Ogni comando passa al filo della vista.
/// </summary>
[SupportedOSPlatform("windows")]
sealed class PaginaSpotifyWindows : IPaginaSpotify
{
    readonly WebPageWindow pagina;
    readonly WebDispatcher filo;

    public event Action<string>? Messaggio;
    public event Action? Chiusa;

    PaginaSpotifyWindows(WebPageWindow pagina)
    {
        this.pagina = pagina;
        filo = pagina.Environment.Dispatcher;
        // solo dalla pagina del lettore: conta il documento che ha mandato il messaggio, non quello aperto adesso
        pagina.MessageReceived += (testo, origine) => { if (AccessoSpotify.DalLettore(origine)) Messaggio?.Invoke(testo); };
        pagina.Closed += () => Chiusa?.Invoke();
    }

    public static async Task<IPaginaSpotify> Crea(WebEnvironment ambiente, IntPtr proprietaria)
    {
        var finestra = await WebPageWindow.CreateAsync(ambiente, new Uri("about:blank"), new WebPageWindow.Options
        {
            Title = "Sign in to Spotify", Width = 520, Height = 700, Owner = proprietaria,
            Store = WebStore.Persistent(AccessoSpotify.Deposito),
            DocumentStartScript = AccessoSpotify.Copione, ScriptHost = AccessoSpotify.Host,
            // «Continue with Google/Apple» aprono una finestra nuova: la si apre nella stessa vista
            PopupsInSameWindow = true, ShowWhenReady = false,
        });
        // l'ambiente è quello del lettore, che suona senza gesto: la pagina di Spotify non deve mai farsi sentire
        await ambiente.Dispatcher.InvokeAsync(() => finestra.View.IsMuted = true);
        return new PaginaSpotifyWindows(finestra);
    }

    public void Carica(Uri indirizzo) => filo.Post(() => pagina.Navigate(indirizzo));
    public void Mostra() => filo.Post(pagina.Show);
    public void Nascondi() => filo.Post(pagina.Hide);
    public void Chiudi() => filo.Post(pagina.Close);
    public Task Svuota() => filo.InvokeAsync(async () => await pagina.View.Profile.ClearBrowsingDataAsync());

    public Task<string?> Valuta(string corpo, IReadOnlyList<KeyValuePair<string, object?>> argomenti, CancellationToken annulla) =>
        filo.InvokeAsync(async () =>
        {
            // il corpo porta le intestazioni del lettore di Spotify (il suo permesso): gira solo sulla sua pagina
            if (!AccessoSpotify.DalLettore(pagina.Source)) return null;
            // lo script torna un testo JSON: il valore è una stringa che contiene il JSON
            if (await pagina.EvaluateAsync(corpo, argomenti, TimeSpan.FromSeconds(60), annulla) is not { } valore) return null;
            return valore.ValueKind == JsonValueKind.String ? valore.GetString() : valore.GetRawText();
        });

    public Task<bool> HaAccesso() =>
        filo.InvokeAsync(async () => (await pagina.CookiesAsync(AccessoSpotify.Sito))
            .Any(c => c.Name == "sp_dc" && c.Domain.EndsWith("spotify.com", StringComparison.OrdinalIgnoreCase)));
}
#endif
