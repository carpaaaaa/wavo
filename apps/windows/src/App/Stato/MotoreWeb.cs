// Il lettore web come lo vede il Lettore. Sul Mac il Lettore usa direttamente WebEngine e YouTubeMusicSource di
// PlayerWeb; qui PlayerWeb c'è solo nella build Windows (WebView2), quindi il Lettore parla con questa interfaccia e
// sulla build per il Mac il lettore web semplicemente non c'è (il risolutore chiede solo alle sorgenti aperte).
// Contiene anche SorgenteWeb.swift: il lettore web in fila con le altre sorgenti.
using PlayerCore;
using PlayerModels;
#if WINDOWS
using PlayerWeb;
#endif

namespace App.Stato;

/// <summary>Lo stato della piastra che suona, come <c>WebDeckState</c>.</summary>
public enum StatoWeb { Fermo, Carica, Suona, Pausa, Attesa, Finito, Pubblicita, Bloccato, Errore }

/// <summary>Le regolazioni del pannello Suono che valgono per il lettore web.</summary>
public sealed record RegolazioniWeb(double Dissolvenza, bool AlbumSenzaPause, double? BersaglioLufs, bool BloccaPubblicita,
                                    bool Equalizzatore, IReadOnlyList<double> Guadagni);

/// <summary>Il lettore web: le due piastre nascoste col sito vero, la sua ricerca, il suo account.</summary>
public interface IMotoreWeb
{
    StatoWeb Stato { get; }
    /// <summary>Il perché di un errore o di un blocco della piastra che suona, per il diario.</summary>
    string? Perche => null;
    /// <summary>Vero quando il sito ha bloccato il brano perché vuole un accesso (età, bot).</summary>
    bool BloccatoPerAccesso { get; }
    /// <summary>Il sito chiede «c'è ancora qualcuno?»: la piastra risponde da sé, non è un brano che non si può suonare.</summary>
    bool DomandaDelSito => false;
    double Durata { get; }
    /// <summary>La posizione adesso, calcolata dall'ultimo aggiornamento della pagina.</summary>
    double Posizione { get; }
    /// <summary>L'ultima posizione detta dalla pagina (qualche volta al secondo).</summary>
    double PosizioneAncora { get; }
    double Volume { set; }
    RegolazioniWeb Regolazioni { set; }
    /// <summary>Il lettore web in fila con le altre sorgenti, davanti al risolutore.</summary>
    IPlaybackSource Sorgente { get; }
    bool? Entrato { get; }

    /// <summary>
    /// Carica il brano e, con <paramref name="parte"/>, lo fa partire; falso se quello che ha trovato la sorgente non è
    /// una pagina del sito.
    /// </summary>
    Task<bool> Carica(string id, Playable trovato, string? album, bool parte = true);
    void Prepara(string id, Playable? trovato, string? album);
    /// <summary>
    /// Passa subito al brano preparato, se è quello e se è già caricato e fermo nella piastra di riserva; falso se no
    /// (allora non cambia niente). Il passaggio si annuncia con <see cref="Passato"/>.
    /// </summary>
    bool SaltaAlPreparato(string id);
    /// <summary>
    /// Play o pausa chiesti mentre il brano <paramref name="id"/> si carica: valgono per lui, anche se il caricamento
    /// non è ancora cominciato. Una pausa ferma anche il brano di prima, se suona ancora.
    /// </summary>
    void Vuole(string id, bool suona);
    void Suona();
    void Pausa();
    void Vai(double secondi);
    void Ferma();
    /// <summary>Apre il sito nelle piastre; vero se almeno una lo ha aperto.</summary>
    Task<bool> Scalda();
    /// <summary>Vero dopo che il sito si è aperto almeno una volta: da lì in poi la ricerca non ha più bisogno di aspettarlo.</summary>
    bool SitoAperto { get; }

    Task<IReadOnlyList<VersioneWeb>> Versioni(Track brano);
    void Scegli(VersioneWeb versione, Track brano);
    void Dimentica(Track brano);
    /// <summary>Vero se per quel brano il sito suona una versione scelta (a mano o da sola), non la stessa registrazione.</summary>
    bool VersioneScelta(Track brano) => false;
    /// <summary>Il video del sito di un audio trovato, se è una pagina del sito.</summary>
    string? VideoDi(Playable trovato) => null;
    /// <summary>Apre la finestra del sito per entrare; finisce quando la finestra è aperta.</summary>
    Task Entra();
    Task Esci();

    /// <summary>Il motore non ha un brano pronto per dopo.</summary>
    Action? ServeProssimo { get; set; }
    /// <summary>Il brano che si sente è cambiato da solo: la chiave del nuovo.</summary>
    Action<string>? Passato { get; set; }
    /// <summary>Un brano è finito: la sua chiave.</summary>
    Action<string>? Finito { get; set; }
    /// <summary>Il brano preparato non si può suonare: la sua chiave.</summary>
    Action<string>? PreparatoRifiutato { get; set; }
    /// <summary>Stato, durata o accesso cambiati: chi disegna rilegge.</summary>
    Action? Cambiato { get; set; }
    /// <summary>Un comando del sistema ricevuto da una pagina del lettore web (play, pause, next, previous, seek:s, skip:s).</summary>
    Action<string>? ComandoDiSistema { get => null; set { } }
}

/// <summary>
/// I comandi dati al lettore web mentre si apre ancora (le piastre nascono dopo): un caricamento rimasto in attesa vale
/// solo se dopo non sono arrivati un altro caricamento o un Ferma, e una pausa chiesta intanto lo fa caricare fermo.
/// Senza, un brano del web partiva da solo sopra un brano del motore dei file scelto nel frattempo.
/// </summary>
public sealed class ComandiInAttesa
{
    readonly Lock gate = new();
    int turno;
    bool parte = true;

    /// <summary>Un caricamento, che parte da solo o arriva fermo: il suo turno. Quelli chiesti prima non valgono più.</summary>
    public int Carica(bool suona = true)
    {
        lock (gate)
        {
            parte = suona;
            return ++turno;
        }
    }

    /// <summary>Ferma: nessun caricamento in attesa vale più.</summary>
    public void Ferma()
    {
        lock (gate) turno++;
    }

    /// <summary>Pausa: il caricamento in attesa si fa, ma senza partire.</summary>
    public void Pausa()
    {
        lock (gate) parte = false;
    }

    /// <summary>Suona: il caricamento in attesa parte appena fatto.</summary>
    public void Suona()
    {
        lock (gate) parte = true;
    }

    /// <summary>Se il caricamento di quel turno vale ancora, e se deve partire da solo.</summary>
    public (bool Vale, bool Parte) Esito(int mio)
    {
        lock (gate) return (mio == turno, parte);
    }
}

/// <summary>
/// Quello che l'importazione chiede al lettore web: le pagine della libreria di YouTube Music di chi ha fatto
/// l'accesso, l'accesso stesso, e la pagina di Spotify (che vive nello stesso ambiente WebView2, su un profilo suo).
/// </summary>
public interface ISitoImportazione
{
    /// <summary>Se il sito dice che c'è un account dentro; null finché non si sa.</summary>
    bool? Entrato { get; }
    /// <summary>
    /// Una pagina della libreria, chiesta dalla pagina del sito: il JSON com'è. Un rifiuto arriva come
    /// <c>ImportException</c> (401 e 403 <c>Unauthorized</c>, 404 <c>NotFound</c>) o come <see cref="Avviso"/>.
    /// </summary>
    Task<byte[]> SfogliaLibreria(string? browseId, string? continuation, CancellationToken annulla);
    /// <summary>Apre la finestra per entrare su YouTube e aspetta l'accesso; chiuderla o annullare ferma l'attesa.</summary>
    Task EntraEAspetta(CancellationToken annulla);
    /// <summary>La pagina di Spotify, nascosta finché non serve.</summary>
    Task<IPaginaSpotify> ApriPaginaSpotify();
}

#if WINDOWS
/// <summary>
/// Il lettore web vero: <see cref="WebEngine"/> sul filo dell'interfaccia (<see cref="WebDispatcher.FromCurrent"/>),
/// con <see cref="YouTubeMusicSource"/> davanti. Nasce subito ma le piastre si aprono dopo (sono asincrone): fino ad
/// allora i comandi aspettano o non fanno niente, e la sorgente aspetta il motore.
/// </summary>
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public sealed partial class MotoreWebVero : IMotoreWeb, IWebSearchTransport
{
    Task<WebEngine> pronto;
    readonly object gatePronto = new();
    /// <summary>Il filo dell'interfaccia, preso alla nascita: da lì il motore si rifà anche se a chiederlo è un filo del pool (la ricerca).</summary>
    readonly WebDispatcher? filo;
    readonly string datiWebView2;
    readonly bool silenzioso;
    /// <summary>Il processo del browser di WebView2 si è chiuso: le piastre non tornano, il motore va rifatto.</summary>
    volatile bool browserMorto;
    volatile bool apertoUnaVolta;
    readonly ComandiInAttesa comandi = new();
    WebEngine? motore;
    readonly YouTubeMusicSource sito;
    RegolazioniWeb? regolazioni;
    double volume = 1;
    readonly Func<IntPtr> finestra;

    public IPlaybackSource Sorgente { get; }
    public Action? ServeProssimo { get; set; }
    public Action<string>? Passato { get; set; }
    public Action<string>? Finito { get; set; }
    public Action<string>? PreparatoRifiutato { get; set; }
    public Action? Cambiato { get; set; }
    public Action<string>? ComandoDiSistema { get; set; }

    /// <param name="cartella">Dove tenere la memoria dei video trovati.</param>
    /// <param name="datiWebView2">La cartella dei dati di WebView2 (cookie, cache, profili): %LOCALAPPDATA%\&lt;nome&gt;\WebView2.</param>
    /// <param name="silenzioso">Per le prove col motore vero: suona a un livello che non si sente.</param>
    /// <param name="finestra">La finestra dell'app, per tenere sopra quella dell'accesso.</param>
    public MotoreWebVero(string cartella, string datiWebView2, RegolazioniWeb? regolazioni, bool silenzioso, Func<IntPtr> finestra)
    {
        this.regolazioni = regolazioni;
        this.finestra = finestra;
        sito = new YouTubeMusicSource(this, cartella);
        Sorgente = new SorgenteWeb(sito);
        this.datiWebView2 = datiWebView2;
        this.silenzioso = silenzioso;
        // il filo dell'interfaccia di Avalonia fa già girare i messaggi di Windows: il motore vive lì, come sul Mac
        try { filo = WebDispatcher.FromCurrent(); }
        catch (Exception e) { DiarioAccesso.Scrivi("player", $"no interface thread for the web engine: {e.Message}"); }
        pronto = Apri();
    }

    /// <summary>
    /// Il motore pronto. Se la prima apertura è fallita (la cartella dei dati tenuta da un browser rimasto da una copia
    /// chiusa male, per esempio) o il processo del browser si è chiuso, si rifà da capo: senza, ogni brano restava
    /// «non raggiungibile» fino al riavvio dell'app.
    /// </summary>
    Task<WebEngine> Pronto()
    {
        lock (gatePronto)
        {
            if (filo is null || !(pronto.IsFaulted || pronto.IsCanceled || browserMorto)) return pronto;
            var vecchio = motore;
            motore = null;
            browserMorto = false;
            apertoUnaVolta = false;
            if (vecchio is not null) filo.Post(() => { try { vecchio.Invalidate(); } catch (Exception) { } });
            DiarioAccesso.Scrivi("player", "web engine restarted");
            pronto = Apri();
            return pronto;
        }
    }

    /// <summary>Vero dopo che il sito si è aperto almeno una volta in questo motore: da lì in poi non serve più aspettarlo.</summary>
    public bool SitoAperto => apertoUnaVolta && !browserMorto;

    Task<WebEngine> Apri()
    {
        if (filo is null) return Task.FromException<WebEngine>(new InvalidOperationException("no interface thread"));
        return filo.InvokeAsync(ApriConDiario);
    }

    async Task<WebEngine> ApriConDiario()
    {
        var inizio = DateTimeOffset.UtcNow;
        try { return await ApriDavvero(filo!, datiWebView2, silenzioso, inizio); }
        catch (Exception e)
        {
            // senza questa riga un lettore web che non nasce si vede solo come «non trovato» su ogni brano
            DiarioAccesso.Scrivi("player", $"web engine did not start after {(DateTimeOffset.UtcNow - inizio).TotalSeconds:0.0} s: {DiarioAccesso.Descrivi(e)} {e.Message}");
            throw;
        }
    }

    async Task<WebEngine> ApriDavvero(WebDispatcher filo, string datiWebView2, bool silenzioso, DateTimeOffset inizio)
    {
        var ambiente = await WebEnvironment.CreateAsync(filo, new WebEnvironmentOptions { UserDataFolder = datiWebView2 });
        ambiente.Core.BrowserProcessExited += (_, e) =>
        {
            // il processo del browser non c'è più: le piastre non tornano, la prossima richiesta rifà il motore
            browserMorto = true;
            DiarioAccesso.Scrivi("player", $"web browser process exited ({e.BrowserProcessExitKind})");
            Cambiato?.Invoke();
        };
        var nuovo = await WebEngine.CreateAsync(ambiente, settings: regolazioni is { } r ? Impostazioni(r) : null,
                                                deck: new WebDeck.Configuration { Silent = silenzioso });
        DiarioAccesso.Scrivi("player", $"web engine started in {(DateTimeOffset.UtcNow - inizio).TotalSeconds:0.0} s, WebView2 {WebEnvironment.RuntimeVersion()}");
        nuovo.Volume = volume;
        nuovo.OnNeedsNext = () => ServeProssimo?.Invoke();
        nuovo.OnRemoteCommand = comando => ComandoDiSistema?.Invoke(comando);
        nuovo.OnTransition = (_, nuova) => Passato?.Invoke(nuova.Id);
        nuovo.OnItemEnded = finito => Finito?.Invoke(finito.Id);
        nuovo.OnPrepareFailed = (rifiutato, _) => PreparatoRifiutato?.Invoke(rifiutato.Id);
        nuovo.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(WebEngine.State) or nameof(WebEngine.Duration) or nameof(WebEngine.IsSignedIn)) Cambiato?.Invoke();
        };
        motore = nuovo;
        return nuovo;
    }

    static WebEngine.EngineSettings Impostazioni(RegolazioniWeb r) => new()
    {
        CrossfadeSeconds = r.Dissolvenza, SmartCrossfade = r.AlbumSenzaPause, LoudnessTargetLufs = r.BersaglioLufs, BlockAds = r.BloccaPubblicita,
        Sound = new WebSoundSettings { EqEnabled = r.Equalizzatore, Gains = r.Guadagni.ToArray() },
    };

    public StatoWeb Stato => motore?.State.Kind switch
    {
        null or WebDeckStateKind.Idle => StatoWeb.Fermo,
        WebDeckStateKind.Loading => StatoWeb.Carica,
        WebDeckStateKind.Playing => StatoWeb.Suona,
        WebDeckStateKind.Paused => StatoWeb.Pausa,
        WebDeckStateKind.Buffering => StatoWeb.Attesa,
        WebDeckStateKind.Ended => StatoWeb.Finito,
        WebDeckStateKind.AdPlaying => StatoWeb.Pubblicita,
        WebDeckStateKind.Blocked => StatoWeb.Bloccato,
        _ => StatoWeb.Errore,
    };

    public string? Perche => motore?.State.Message ?? motore?.State.Reason?.Kind.ToString();
    public bool BloccatoPerAccesso => motore?.State.Reason?.NeedsSignIn ?? false;
    /// <summary>Il sito chiede «c'è ancora qualcuno?»: la piastra risponde da sé, non è un brano che non si può suonare.</summary>
    public bool DomandaDelSito => motore?.State.Reason?.Kind == WebBlockKind.IdleCheck;
    public double Durata => motore?.Duration ?? 0;
    public double Posizione => motore?.Position ?? 0;
    public double PosizioneAncora => motore?.Anchor.Position ?? 0;
    public bool? Entrato => motore?.Account.IsSignedIn ?? motore?.IsSignedIn;

    public double Volume
    {
        set { volume = value; if (motore is not null) motore.Volume = value; }
    }

    public RegolazioniWeb Regolazioni
    {
        set { regolazioni = value; if (motore is not null) motore.Settings = Impostazioni(value); }
    }

    public async Task<bool> Carica(string id, Playable trovato, string? album, bool parte = true)
    {
        if (WebItem.From(id, trovato, album) is not { } voce) return false;
        var mio = comandi.Carica(parte);
        var m = await Pronto();
        // mentre le piastre si aprivano può essere arrivato un altro brano, un Ferma o una pausa
        var (vale, ancoraParte) = comandi.Esito(mio);
        if (!vale) return true;
        await m.LoadAsync(voce, autoplay: ancoraParte);
        return true;
    }

    public void Prepara(string id, Playable? trovato, string? album) =>
        motore?.PrepareNext(trovato is null ? null : WebItem.From(id, trovato, album));

    public bool SaltaAlPreparato(string id) => motore?.TrySkipToPrepared(id) ?? false;

    public void Vuole(string id, bool suona)
    {
        if (suona) comandi.Suona(); else comandi.Pausa();
        if (motore?.Current is not { } ora) return;
        // il brano nuovo è già nella piastra: il comando va a lui
        if (ora.Id == id) { if (suona) motore.Play(); else motore.Pause(); }
        // c'è ancora quello di prima: si ferma su una pausa, e non riparte su un play (partirà il nuovo, appena caricato)
        else if (!suona) motore.Pause();
    }

    public void Suona() { comandi.Suona(); motore?.Play(); }
    public void Pausa() { comandi.Pausa(); motore?.Pause(); }
    public void Vai(double secondi) => motore?.Seek(secondi);
    public void Ferma() { comandi.Ferma(); motore?.Stop(); }

    public async Task<bool> Scalda()
    {
        var m = await Pronto();
        var aperto = await m.WarmUpAsync();
        if (aperto && ReferenceEquals(m, motore) && !browserMorto) apertoUnaVolta = true;
        return aperto;
    }

    public async Task<string> SearchJsonAsync(string query, string? searchParams, CancellationToken cancellationToken = default)
    {
        var m = await Pronto().WaitAsync(cancellationToken);
        return await m.SearchJsonAsync(query, searchParams, cancellationToken);
    }

    public async Task<IReadOnlyList<VersioneWeb>> Versioni(Track brano)
    {
        var trovate = await sito.VersionsAsync(brano);
        return trovate.Select(v => new VersioneWeb(v.VideoId, v.Title, v.ArtistLine, v.DurationMs, v.IsOfficial, v.Artwork)).ToList();
    }

    public void Scegli(VersioneWeb versione, Track brano) =>
        sito.Choose(new WebVersion(versione.VideoId, versione.Title, versione.ArtistLine, versione.DurationMs, versione.Artwork, versione.IsOfficial), brano);

    public void Dimentica(Track brano) => sito.Forget(brano);

    public bool VersioneScelta(Track brano) => sito.IsAlternate(brano);

    public string? VideoDi(Playable trovato) => sito.Reference(trovato);

    public async Task Entra()
    {
        var m = await Pronto();
        await m.Account.OpenSignInWindowAsync(finestra(), "Sign in to YouTube");
    }

    public async Task Esci()
    {
        var m = await Pronto();
        await m.Account.SignOutAsync();
        Cambiato?.Invoke();
    }

    /// <summary>Il motore vero, per l'importazione (la libreria di chi ha fatto l'accesso).</summary>
    public Task<WebEngine> Motore => Pronto();
}

/// <summary>Il lettore web sa già fare quello che chiede una sorgente: qui lo si mette in fila con le altre.</summary>
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public sealed class SorgenteWeb(YouTubeMusicSource sito) : IPlaybackSource
{
    public string Id => sito.Id;
    public string DisplayName => sito.DisplayName;
    public bool IsPreviewOnly => false;
    public Task<Playable?> ResolveAsync(Track track, CancellationToken cancellationToken = default) => sito.ResolveAsync(track, cancellationToken);
    public Task<IReadOnlyList<Track>> SearchAsync(string query, int limit, CancellationToken cancellationToken = default) => sito.SearchAsync(query, limit, cancellationToken);
    public string? Reference(Playable playable) => sito.Reference(playable);
    public Task<Playable?> PlayableAsync(string reference, Track track, CancellationToken cancellationToken = default) => sito.PlayableAsync(reference, track);
    public bool Claims(Track track) => false;
}
#endif
