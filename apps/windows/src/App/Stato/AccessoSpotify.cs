// Traduzione di apps/mac/Sources/App/Stato/AccessoSpotify.swift. Qui sta tutto quello che non tocca la vista web: le
// richieste del lettore viste passare, le attese, le richieste rifatte. La pagina vera (WebView2) sta dietro
// IPaginaSpotify, in AccessoWindows.cs, e c'è solo nella build per Windows; le prove gliene danno una finta.
using System.Text.Json;
using System.Text.Json.Nodes;
using PlayerImport;

namespace App.Stato;

/// <summary>
/// La pagina di Spotify come la vede <see cref="AccessoSpotify"/>. Si usa da qualunque filo: chi la fa (su Windows
/// sopra una finestra WebView2) passa da sé al filo della vista.
/// </summary>
public interface IPaginaSpotify
{
    void Carica(Uri indirizzo);
    /// <summary>La finestra d'accesso, visibile: solo mentre la persona entra.</summary>
    void Mostra();
    /// <summary>La pagina resta viva ma non si vede: serve per le richieste dell'importazione.</summary>
    void Nascondi();
    /// <summary>Fa girare un corpo di funzione nella pagina (può usare <c>await</c>) e dà il testo che torna; null se non risponde.</summary>
    Task<string?> Valuta(string corpo, IReadOnlyList<KeyValuePair<string, object?>> argomenti, CancellationToken annulla);
    /// <summary>Vero se nel profilo c'è la sessione di Spotify (il cookie <c>sp_dc</c>: se ne guarda solo il nome).</summary>
    Task<bool> HaAccesso();
    /// <summary>Chiude la pagina per sempre.</summary>
    void Chiudi();
    /// <summary>Cancella tutti i dati del profilo della pagina (cookie, archivi): l'uscita da Spotify dentro l'app.</summary>
    Task Svuota();
    /// <summary>Un messaggio del nostro script, solo dalla cornice principale di open.spotify.com.</summary>
    event Action<string>? Messaggio;
    /// <summary>La finestra è stata chiusa (dalla persona o dal codice): la pagina non c'è più.</summary>
    event Action? Chiusa;
}

/// <summary>
/// L'accesso a Spotify per l'importazione, nella pagina vera di Spotify dentro l'app.
///
/// La persona entra su accounts.spotify.com come farebbe nel browser (password, Google, Apple: decide lei, e lì non
/// gira nessuno script nostro). Tornata sul lettore web (open.spotify.com), uno script che vive solo su quella pagina
/// guarda le richieste che il lettore fa da sé per mostrare la Libreria e le playlist, e ne impara la forma
/// (operazione, intestazioni). L'app poi chiede, sempre dalla pagina e con il permesso del lettore, le stesse cose
/// con altre pagine e altri scostamenti: playlist (anche quelle seguite), brani piaciuti, album, artisti.
///
/// Le API pubbliche non si usano: rifiutano il permesso del lettore («troppe richieste», provato il 27 nov 2026), e
/// le app registrate dal 2026 accettano al massimo 5 persone. Questa strada va contro i termini di Spotify come il
/// lettore di YouTube va contro quelli di YouTube, e può smettere di funzionare se Spotify cambia il sito: allora
/// resta l'export dei dati. L'accesso resta nel profilo WebView2 della pagina: la seconda volta non si vede la finestra.
/// </summary>
public sealed class AccessoSpotify
{
    /// <summary>Il profilo della pagina di Spotify, separato da quello di YouTube (lo stesso identificativo del Mac).</summary>
    public const string Deposito = "2F7C1E0A-5B3D-4C8E-9A61-7D4B2E9F0C53";
    public const string Host = "open.spotify.com";
    public static readonly Uri Sito = new("https://open.spotify.com/");

    /// <summary>Vero se l'indirizzo è la pagina del lettore di Spotify, in https: solo lei manda messaggi e rifà richieste.</summary>
    public static bool DalLettore(Uri? indirizzo) => indirizzo is { IsAbsoluteUri: true, Scheme: "https" } && indirizzo.Host == Host;
    public static readonly Uri Ingresso = new("https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F");

    /// <summary>Una richiesta del lettore vista passare: dove va, con quali intestazioni, con quale corpo.</summary>
    sealed record Modello(string Indirizzo, Dictionary<string, string> Intestazioni, JsonObject Corpo);

    readonly Func<Task<IPaginaSpotify>>? apri;
    readonly object lucchetto = new();
    Task<IPaginaSpotify>? pagina;
    readonly Dictionary<string, Modello> modelli = new(StringComparer.Ordinal);
    bool dentro;
    /// <summary>Chi aspetta qualcosa dalla pagina: l'accesso (<c>""</c>) o una richiesta da imparare (il suo nome).</summary>
    readonly List<(string Cosa, TaskCompletionSource Attesa)> attese = [];

    /// <summary>Quanto si aspetta l'accesso già fatto, quello fatto adesso, una richiesta da imparare (le prove li accorciano).</summary>
    public TimeSpan AttesaSenzaFinestra { get; init; } = TimeSpan.FromSeconds(10);
    public TimeSpan AttesaAccesso { get; init; } = TimeSpan.FromSeconds(600);
    public TimeSpan AttesaInsegna { get; init; } = TimeSpan.FromSeconds(25);

    /// <param name="apri">Fa la pagina, nascosta, quando serve; null dove non c'è la vista web (la build per il Mac).</param>
    public AccessoSpotify(Func<Task<IPaginaSpotify>>? apri) { this.apri = apri; }

    /// <summary>Vero se in questa sessione dell'app l'accesso è fatto.</summary>
    public bool Collegato { get { lock (lucchetto) return dentro; } }

    // MARK: Collegare

    /// <summary>Entra (o ritrova l'accesso della volta prima) e torna la libreria di Spotify letta dalla pagina.</summary>
    public async Task<SpotifyWebLibrary> Collega(CancellationToken annulla = default)
    {
        var vista = await Pagina();
        if (!Collegato)
        {
            // con l'accesso già fatto basta aprire il lettore senza finestra: in un paio di secondi si sa
            vista.Carica(Sito);
            RegistroImport.Pulisci("spotify");
            var senzaFinestra = true;
            try { await Aspetta("", AttesaSenzaFinestra, annulla); }
            catch (OperationCanceledException) { senzaFinestra = false; }
            annulla.ThrowIfCancellationRequested();
            if (!senzaFinestra)
            {
                vista = await Pagina();
                vista.Mostra();
                vista.Carica(Ingresso);
                await Aspetta("", AttesaAccesso, annulla);
            }
            NascondiFinestra();
        }
        return new SpotifyWebLibrary(new TrasportoSpotify(this));
    }

    /// <summary>
    /// Esce da Spotify dentro l'app, come sul Mac: smette di leggere la libreria, cancella i dati del profilo della pagina
    /// (la sessione compresa) e la chiude. Il prossimo Connect chiede di nuovo l'accesso.
    /// </summary>
    public async Task Scollega()
    {
        Task<IPaginaSpotify>? vecchia;
        lock (lucchetto)
        {
            dentro = false;
            modelli.Clear();
            vecchia = pagina;
            pagina = null;
        }
        AnnullaTutto();
        IPaginaSpotify? daSvuotare = vecchia is { IsCompletedSuccessfully: true } ? vecchia.Result : null;
        try
        {
            // senza una pagina aperta se ne apre una nascosta solo per cancellare il profilo
            if (daSvuotare is null && apri is not null) daSvuotare = await apri().ConfigureAwait(false);
            if (daSvuotare is not null) await daSvuotare.Svuota().ConfigureAwait(false);
        }
        catch
        {
            // come sul Mac: uscire non fallisce mai; al peggio la sessione resta e il prossimo Connect la ritrova
        }
        finally
        {
            daSvuotare?.Chiudi();
        }
    }

    // MARK: Richieste

    /// <summary>
    /// Rifà dalla pagina una richiesta del lettore, con le variabili cambiate. Se non la si è ancora vista, si apre la
    /// pagina del lettore che la fa (<paramref name="insegna"/>) e la si aspetta.
    /// </summary>
    /// <summary>Le attese, in secondi, prima di rifare una richiesta andata male: le prove le azzerano.</summary>
    internal IReadOnlyList<double> Attese { get; set; } = [3, 8, 20];

    public async Task<byte[]> Richiesta(string operazione, string cambi, string? insegna, CancellationToken annulla = default)
    {
        var rifatta = false;
        // «troppe richieste», un errore del server o una pagina che per un attimo non risponde: si aspetta e si rifà.
        // Prima la playlist si perdeva al primo intoppo, e con una libreria grande qualche intoppo c'è sempre.
        var attese = Attese;
        var tentativo = 0;
        async Task Riprova(ImportError errore)
        {
            if (tentativo >= attese.Count) throw new ImportException(errore);
            await Task.Delay(TimeSpan.FromSeconds(attese[tentativo]), annulla);
            tentativo++;
        }
        while (true)
        {
            Modello? modello;
            lock (lucchetto) modelli.TryGetValue(operazione, out modello);
            if (modello is null)
            {
                if (insegna is null) throw new ImportException(new ImportError.ShapeChanged($"the Spotify page never asked for {operazione}"));
                (await Pagina()).Carica(new Uri(Sito, insegna));
                try { await Aspetta(operazione, AttesaInsegna, annulla); }
                catch (OperationCanceledException) when (!annulla.IsCancellationRequested)
                {
                    throw new ImportException(new ImportError.ShapeChanged($"the Spotify page didn't ask for {operazione}"));
                }
            }
            IPaginaSpotify? vista;
            lock (lucchetto)
            {
                modelli.TryGetValue(operazione, out modello);
                vista = pagina is { IsCompletedSuccessfully: true } p ? p.Result : null;
            }
            if (modello is null || vista is null) throw new ImportException(ImportError.Unauthorized);
            var testo = await vista.Valuta(Rifai,
                [new("url", modello.Indirizzo), new("headers", modello.Intestazioni), new("body", Corpo(modello.Corpo, cambi))], annulla);
            annulla.ThrowIfCancellationRequested();
            if (Leggi(testo) is not { } risposta)
            {
                await Riprova(new ImportError.ShapeChanged("the Spotify page didn't answer"));
                continue;
            }
            switch (risposta.Stato)
            {
                case >= 200 and < 300:
                    var dati = System.Text.Encoding.UTF8.GetBytes(risposta.Corpo);
                    RegistroImport.Salva("spotify", operazione, dati);
                    return dati;
                case 401 or 403:
                    // il permesso del lettore è scaduto: si ricarica la pagina per prenderne uno nuovo, una volta
                    lock (lucchetto)
                    {
                        if (rifatta) dentro = false;
                        modelli.Clear();
                    }
                    if (rifatta) throw new ImportException(ImportError.Unauthorized);
                    rifatta = true;
                    break;
                case 429:
                    await Riprova(new ImportError.RateLimited(null));
                    break;
                case 0 or (>= 500 and < 600):
                    await Riprova(new ImportError.Http(risposta.Stato, modello.Indirizzo));
                    break;
                default:
                    throw new ImportException(new ImportError.Http(risposta.Stato, modello.Indirizzo));
            }
        }
    }

    /// <summary>
    /// Il corpo da rifare: quello visto, con le variabili cambiate. Si cambiano solo quelle che il lettore usa già, più
    /// quelle che dicono cosa e quale pagina.
    /// </summary>
    internal static string Corpo(JsonObject visto, string cambi)
    {
        var corpo = visto.DeepClone().AsObject();
        if (corpo["variables"] is not JsonObject variabili)
        {
            variabili = new JsonObject();
            corpo["variables"] = variabili;
        }
        JsonObject nuove;
        try { nuove = JsonNode.Parse(cambi) as JsonObject ?? new JsonObject(); }
        catch (JsonException) { nuove = new JsonObject(); }
        foreach (var (chiave, valore) in nuove)
            if (chiave is "uri" or "offset" or "limit" || variabili.ContainsKey(chiave)) variabili[chiave] = valore?.DeepClone();
        return corpo.ToJsonString();
    }

    /// <summary>La risposta dello script <see cref="Rifai"/>: lo stato e il testo.</summary>
    static (int Stato, string Corpo)? Leggi(string? testo)
    {
        if (testo is null) return null;
        try
        {
            if (JsonNode.Parse(testo) is not JsonObject oggetto) return null;
            var stato = oggetto["status"] is JsonValue s && s.TryGetValue<int>(out var n) ? n : 0;
            var corpo = oggetto["body"] is JsonValue b && b.TryGetValue<string>(out var t) ? t : "";
            return (stato, corpo);
        }
        catch (JsonException) { return null; }
    }

    // MARK: Pagina

    async Task<IPaginaSpotify> Pagina()
    {
        Task<IPaginaSpotify> compito;
        lock (lucchetto)
        {
            if (pagina is null || pagina.IsFaulted || pagina.IsCanceled)
            {
                if (apri is null) throw new Avviso("Spotify can't be connected here.");
                pagina = Nuova(apri);
            }
            compito = pagina;
        }
        return await compito;
    }

    async Task<IPaginaSpotify> Nuova(Func<Task<IPaginaSpotify>> fai)
    {
        var nuova = await fai();
        nuova.Messaggio += Ricevuto;
        nuova.Chiusa += () => Chiusa(nuova);
        return nuova;
    }

    /// <summary>
    /// Chi chiude la finestra senza entrare ferma l'attesa. Su Windows chiudere la finestra chiude anche la pagina: la
    /// prossima richiesta ne apre un'altra, sullo stesso profilo, e reimpara le richieste del lettore.
    /// </summary>
    void Chiusa(IPaginaSpotify chiusa)
    {
        lock (lucchetto)
        {
            if (pagina is not { IsCompletedSuccessfully: true } p || p.Result != chiusa) return;
            pagina = null;
            modelli.Clear();
        }
        AnnullaTutto();
    }

    void NascondiFinestra()
    {
        IPaginaSpotify? vista;
        lock (lucchetto) vista = pagina is { IsCompletedSuccessfully: true } p ? p.Result : null;
        vista?.Nascondi();
    }

    // MARK: Attese

    async Task Aspetta(string cosa, TimeSpan quanto, CancellationToken annulla)
    {
        var attesa = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (lucchetto)
        {
            if (cosa.Length == 0 ? dentro : modelli.ContainsKey(cosa)) return;
            attese.Add((cosa, attesa));
        }
        using var tempo = new CancellationTokenSource(quanto);
        // il tempo scaduto è una fermata come le altre
        using var scade = tempo.Token.Register(() => attesa.TrySetCanceled());
        // «Cancel» nel foglio (o il foglio chiuso) ferma l'attesa e nasconde la finestra d'accesso
        using var ferma = annulla.Register(() => { attesa.TrySetCanceled(annulla); NascondiFinestra(); });
        try { await attesa.Task; }
        finally { lock (lucchetto) attese.RemoveAll(a => a.Attesa == attesa); }
    }

    void Sveglia(string cosa)
    {
        List<TaskCompletionSource> pronte;
        lock (lucchetto)
        {
            pronte = attese.Where(a => a.Cosa == cosa).Select(a => a.Attesa).ToList();
            attese.RemoveAll(a => a.Cosa == cosa);
        }
        foreach (var attesa in pronte) attesa.TrySetResult();
    }

    void AnnullaTutto()
    {
        List<TaskCompletionSource> pronte;
        lock (lucchetto)
        {
            pronte = attese.Select(a => a.Attesa).ToList();
            attese.Clear();
        }
        foreach (var attesa in pronte) attesa.TrySetCanceled();
    }

    /// <summary>Un messaggio dello script: una richiesta del lettore da ricordare.</summary>
    internal void Ricevuto(string testo)
    {
        if (Modellato(testo) is { } visto)
        {
            var (operazione, modello) = visto;
            var sveglie = new List<string> { operazione };
            lock (lucchetto)
            {
                modelli[operazione] = modello;
                // la Libreria la chiede solo il lettore con l'accesso: è un secondo segno, oltre al cookie
                if (operazione.StartsWith("library", StringComparison.Ordinal) && !dentro)
                {
                    dentro = true;
                    sveglie.Add("");
                }
                // se Spotify cambia il numero della versione («libraryV4»), la richiesta vale lo stesso
                foreach (var (nome, prefisso) in new[] { ("libraryV3", "library"), ("fetchLibraryTracks", "fetchLibraryTracks") })
                {
                    if (operazione != nome && operazione.StartsWith(prefisso, StringComparison.Ordinal) && !operazione.Contains("Folder", StringComparison.Ordinal)
                        && !modelli.ContainsKey(nome))
                    {
                        modelli[nome] = modello;
                        sveglie.Add(nome);
                    }
                }
            }
            foreach (var cosa in sveglie) Sveglia(cosa);
        }
        // anche il lettore senza accesso fa richieste (con un permesso anonimo): l'accesso c'è solo se nel profilo
        // c'è la sessione di Spotify, il cookie `sp_dc` che il sito mette dopo l'accesso (se ne guarda solo il nome)
        if (!Collegato) _ = ControllaAccesso();
    }

    async Task ControllaAccesso()
    {
        IPaginaSpotify? vista;
        lock (lucchetto) vista = pagina is { IsCompletedSuccessfully: true } p ? p.Result : null;
        if (vista is null) return;
        bool ha;
        try { ha = await vista.HaAccesso(); }
        catch (Exception) { return; }
        if (!ha) return;
        lock (lucchetto)
        {
            if (dentro) return;
            dentro = true;
        }
        Sveglia("");
    }

    /// <summary>Il messaggio, se è una richiesta del lettore a un indirizzo https di Spotify con intestazioni e corpo.</summary>
    static (string Operazione, Modello Modello)? Modellato(string testo)
    {
        JsonObject? messaggio;
        try { messaggio = JsonNode.Parse(testo) as JsonObject; }
        catch (JsonException) { return null; }
        if (messaggio is null) return null;
        if (messaggio["operation"] is not JsonValue op || !op.TryGetValue<string>(out var operazione)) return null;
        if (messaggio["url"] is not JsonValue u || !u.TryGetValue<string>(out var indirizzo)) return null;
        if (!indirizzo.StartsWith("https://", StringComparison.Ordinal) || !Uri.TryCreate(indirizzo, UriKind.Absolute, out var url)
            || !url.Host.EndsWith(".spotify.com", StringComparison.Ordinal)) return null;
        if (messaggio["headers"] is not JsonObject h || messaggio["body"] is not JsonObject corpo) return null;
        var intestazioni = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var (chiave, valore) in h)
        {
            if (valore is not JsonValue v || !v.TryGetValue<string>(out var s)) return null;
            intestazioni[chiave] = s;
        }
        return (operazione, new Modello(indirizzo, intestazioni, corpo.DeepClone().AsObject()));
    }

    // MARK: Gli script

    /// <summary>
    /// Gira solo su open.spotify.com, nella cornice principale (mai sulle pagine d'accesso): per ogni richiesta che il
    /// lettore fa da sé alla sua porta delle domande (<c>pathfinder</c>) passa all'app il nome dell'operazione,
    /// l'indirizzo, le intestazioni e il corpo. Non cambia le richieste e non ne fa di sue. È lo script del Mac:
    /// cambia solo il canale (su WebView2 <c>window.chrome.webview</c>).
    /// </summary>
    public const string Copione = """
    (function () {
      'use strict';
      if (location.hostname !== 'open.spotify.com' || window.__playerSpotify) return;
      window.__playerSpotify = true;
      function plain(h) {
        var o = {};
        try {
          if (!h) return o;
          if (typeof Headers !== 'undefined' && h instanceof Headers) { h.forEach(function (v, k) { o[k.toLowerCase()] = String(v); }); return o; }
          if (Array.isArray(h)) { h.forEach(function (p) { o[String(p[0]).toLowerCase()] = String(p[1]); }); return o; }
          Object.keys(h).forEach(function (k) { o[k.toLowerCase()] = String(h[k]); });
        } catch (e) {}
        return o;
      }
      var originalFetch = window.fetch;
      window.fetch = function (input, init) {
        try {
          var url = typeof input === 'string' ? input : (input && input.url) || '';
          var body = init && typeof init.body === 'string' ? init.body : null;
          if (/\/pathfinder\//.test(url) && body) {
            var parsed = JSON.parse(body);
            var headers = Object.assign({}, plain(input && input.headers), plain(init && init.headers));
            if (parsed && parsed.operationName && headers.authorization) {
              window.chrome.webview.postMessage(JSON.stringify({ operation: parsed.operationName, url: url, headers: headers, body: parsed }));
            }
          }
        } catch (e) {}
        return originalFetch.apply(this, arguments);
      };
    })();
    """;

    /// <summary>Rifà una richiesta dalla pagina, con le intestazioni del lettore. Torna lo stato e il testo.</summary>
    public const string Rifai = """
    if (location.protocol !== 'https:' || location.hostname !== 'open.spotify.com') return JSON.stringify({ status: 0, error: 'elsewhere' });
    try {
      var r = await fetch(url, { method: 'POST', headers: headers, body: body, credentials: 'include' });
      return JSON.stringify({ status: r.status, body: await r.text() });
    } catch (e) { return JSON.stringify({ status: 0, error: String(e) }); }
    """;
}

/// <summary>Le richieste della libreria passano dalla pagina di Spotify dentro l'app.</summary>
public sealed class TrasportoSpotify(AccessoSpotify accesso) : ISpotifyWebQuerying
{
    public Task<byte[]> QueryAsync(string operation, string patch, string? teach, CancellationToken cancellationToken = default) =>
        accesso.Richiesta(operation, patch, teach, cancellationToken);
}

/// <summary>
/// Le risposte grezze dell'ultimo collegamento, nella cartella dei dati (RegistroImport): se una lettura va storta si
/// guarda cosa ha risposto il servizio, senza dover rifare la prova. Si cancellano a ogni nuovo collegamento; al
/// massimo 60 file per servizio. Senza cartella (le prove) non si scrive niente.
/// </summary>
public static class RegistroImport
{
    static readonly object lucchetto = new();
    static readonly Dictionary<string, int> contatori = new(StringComparer.Ordinal);

    /// <summary>La mette l'app quando parte davvero.</summary>
    public static string? Cartella { get; set; }

    public static void Pulisci(string servizio)
    {
        lock (lucchetto) contatori[servizio] = 0;
        if (Cartella is not { } cartella || !Directory.Exists(cartella)) return;
        try
        {
            foreach (var file in Directory.GetFiles(cartella, servizio + "-*")) File.Delete(file);
        }
        catch (Exception) { }
    }

    public static void Salva(string servizio, string nome, byte[] dati)
    {
        int numero;
        lock (lucchetto) contatori[servizio] = numero = contatori.GetValueOrDefault(servizio) + 1;
        if (numero > 60 || Cartella is not { } cartella) return;
        var pulito = new string(nome.Where(c => char.IsLetterOrDigit(c) || c == '_').Take(40).ToArray());
        try
        {
            Directory.CreateDirectory(cartella);
            File.WriteAllBytes(Path.Combine(cartella, $"{servizio}-{numero:00}-{pulito}.json"), dati);
        }
        catch (Exception) { }
    }
}
