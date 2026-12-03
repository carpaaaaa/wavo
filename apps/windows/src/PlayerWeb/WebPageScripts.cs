// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebPageScripts.swift. Lo stesso JavaScript, parola per parola.
using System.Text.Json.Serialization;

namespace PlayerWeb;

/// <summary>
/// I pezzi di JavaScript che il nativo fa girare nel mondo della pagina: lì vivono le funzioni del lettore del sito
/// (<c>loadVideoById</c>, <c>playVideo</c>…) e la sua configurazione (<c>ytcfg</c>). Ognuno torna una stringa JSON.
/// Sono corpi di funzione: chi li chiama li avvolge con i suoi argomenti (vedi <c>WebScripts.Call</c>).
/// </summary>
internal static class WebPageScripts
{
    /// <summary>Che cosa c'è nella pagina: se il sito è pronto, se c'è il lettore, che video ha, se lo lascia suonare.</summary>
    public const string Info = """
var out = { ready: false };
try {
  out.ready = typeof ytcfg !== 'undefined' && !!ytcfg.get && !!ytcfg.get('INNERTUBE_CONTEXT');
  if (out.ready) { out.loggedIn = !!ytcfg.get('LOGGED_IN'); out.gl = ytcfg.get('GL') || null; }
  var p = document.getElementById('movie_player');
  out.player = !!p;
  out.api = !!(p && typeof p.loadVideoById === 'function' && typeof p.getPlayerState === 'function');
  if (out.api) {
    out.state = p.getPlayerState();
    var d = p.getVideoData ? (p.getVideoData() || {}) : {};
    out.videoId = d.video_id || null;
    out.duration = p.getDuration ? (p.getDuration() || 0) : 0;
    var r = p.getPlayerResponse ? (p.getPlayerResponse() || {}) : {};
    out.responseVideoId = (r.videoDetails || {}).videoId || null;
    var s = r.playabilityStatus || null;
    if (s) {
      out.status = s.status || null;
      out.reason = s.reason || null;
      var screen = s.errorScreen || {};
      var sub = (screen.playerErrorMessageRenderer || {}).subreason || {};
      out.subreason = sub.simpleText || (sub.runs || []).map(function (x) { return x.text; }).join('') || null;
      out.enforcement = !!screen.enforcementMessageViewModel;
      out.ageGate = !!s.desktopLegacyAgeGateReason;
    }
    var a = (r.playerConfig || {}).audioConfig || {};
    out.loudnessDb = typeof a.loudnessDb === 'number' ? a.loudnessDb : null;
    out.adsAnnounced = !!(r.adPlacements || r.playerAds || r.adSlots);
    var m = (r.microformat || {}).microformatDataRenderer || (r.microformat || {}).playerMicroformatRenderer || {};
    if (Array.isArray(m.availableCountries) && out.gl) out.inCountry = m.availableCountries.indexOf(out.gl) >= 0;
  }
  var there = document.querySelector('ytmusic-you-there-renderer');
  out.youThere = !!(there && there.offsetParent !== null);
} catch (e) { out.error = String(e); }
return JSON.stringify(out);
""";

    /// <summary>
    /// «Video paused. Continue watching?»: preme il pulsante della domanda come farebbe una persona. Solo su Windows:
    /// la piastra nascosta nessuno la tocca mai, e dopo ore di ascolto il sito ferma la musica per chiedere se c'è ancora qualcuno.
    /// </summary>
    public const string ConfirmYouThere = """
var there = document.querySelector('ytmusic-you-there-renderer');
if (!there) return JSON.stringify({ ok: false, why: 'no-prompt' });
var b = there.querySelector('button, tp-yt-paper-button, yt-button-renderer, [role="button"]');
if (!b) return JSON.stringify({ ok: false, why: 'no-button' });
b.click();
return JSON.stringify({ ok: true });
""";

    /// <summary>
    /// L'ultima volta che qualcuno ha usato il computer, scritta dove il sito tiene la sua (<c>_lact</c>, vedi
    /// <see cref="WebPresence"/>). <c>idle</c> sono i millisecondi da allora; -1 non tocca niente. Mai all'indietro, e
    /// solo dopo che il sito l'ha preparata.
    /// </summary>
    public const string Presence = """
if (idle >= 0 && typeof window._lact === 'number') { var seen = Date.now() - idle; if (seen > window._lact) window._lact = seen; }

""";

    /// <summary>La presenza da sola, mentre il brano suona.</summary>
    public const string NotePresence = Presence + """
return JSON.stringify({ ok: true });
""";

    /// <summary>
    /// Un brano col lettore del sito: <c>cue</c> vero lo mette solo in attesa, senza caricare l'audio. La presenza va
    /// prima, nello stesso giro: il sito la legge quando chiede il brano.
    /// </summary>
    public const string Load = Presence + """
var p = document.getElementById('movie_player');
if (!p || typeof p.loadVideoById !== 'function') return JSON.stringify({ ok: false, why: 'no-player' });
try {
  if (cue && typeof p.cueVideoById === 'function') p.cueVideoById({ videoId: id, startSeconds: start });
  else p.loadVideoById({ videoId: id, startSeconds: start });
  return JSON.stringify({ ok: true });
} catch (e) { return JSON.stringify({ ok: false, why: String(e) }); }
""";

    public const string Play = Presence + """
var p = document.getElementById('movie_player');
if (!p || typeof p.playVideo !== 'function') return JSON.stringify({ ok: false });
p.playVideo();
return JSON.stringify({ ok: true });
""";

    public const string Pause = """
var p = document.getElementById('movie_player');
if (!p || typeof p.pauseVideo !== 'function') return JSON.stringify({ ok: false });
p.pauseVideo();
return JSON.stringify({ ok: true });
""";

    public const string Seek = """
var p = document.getElementById('movie_player');
if (!p || typeof p.seekTo !== 'function') return JSON.stringify({ ok: false });
p.seekTo(seconds, true);
return JSON.stringify({ ok: true });
""";

    /// <summary>Fermo del tutto: il lettore smette anche di scaricare.</summary>
    public const string Stop = """
var p = document.getElementById('movie_player');
if (!p) return JSON.stringify({ ok: false });
try { if (typeof p.pauseVideo === 'function') p.pauseVideo(); if (typeof p.stopVideo === 'function') p.stopVideo(); } catch (e) {}
return JSON.stringify({ ok: true });
""";

    /// <summary>La ricerca, fatta dalla pagina come la fa il sito: stessa porta, stessa configurazione, stessi cookie.</summary>
    public const string Search = """
if (typeof ytcfg === 'undefined' || !ytcfg.get('INNERTUBE_CONTEXT')) return JSON.stringify({ status: 0, error: 'not-ready' });
var body = { context: ytcfg.get('INNERTUBE_CONTEXT'), query: query };
if (params) body.params = params;
try {
  var r = await fetch('/youtubei/v1/search?prettyPrint=false', { method: 'POST', credentials: 'include',
    headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
  var text = await r.text();
  return JSON.stringify({ status: r.status, body: text });
} catch (e) { return JSON.stringify({ status: 0, error: String(e) }); }
""";

    /// <summary>
    /// Una pagina della libreria di chi ha fatto l'accesso (le playlist, i brani di una playlist, «Liked music»),
    /// chiesta dalla pagina come la chiede il sito: stessa porta, stessa configurazione, stessi cookie, e la firma
    /// <c>SAPISIDHASH</c> che il sito mette alle sue richieste fatte con l'accesso. Solo lettura.
    /// </summary>
    public const string Browse = """
if (typeof ytcfg === 'undefined' || !ytcfg.get('INNERTUBE_CONTEXT')) return JSON.stringify({ status: 0, error: 'not-ready' });
if (!ytcfg.get('LOGGED_IN')) return JSON.stringify({ status: 401, error: 'signed-out' });
var body = { context: ytcfg.get('INNERTUBE_CONTEXT') };
if (browseId) body.browseId = browseId;
if (continuation) body.continuation = continuation;
var headers = { 'content-type': 'application/json', 'x-origin': location.origin,
  'x-goog-authuser': String(ytcfg.get('SESSION_INDEX') || 0) };
try {
  var match = document.cookie.match(/(?:^|;\s*)SAPISID=([^;]+)/) || document.cookie.match(/(?:^|;\s*)__Secure-3PAPISID=([^;]+)/);
  if (match) {
    var stamp = Math.floor(Date.now() / 1000);
    var bytes = new TextEncoder().encode(stamp + ' ' + match[1] + ' ' + location.origin);
    var digest = new Uint8Array(await crypto.subtle.digest('SHA-1', bytes));
    var hex = Array.prototype.map.call(digest, function (b) { return ('0' + b.toString(16)).slice(-2); }).join('');
    headers.authorization = 'SAPISIDHASH ' + stamp + '_' + hex;
  }
  var r = await fetch('/youtubei/v1/browse?prettyPrint=false', { method: 'POST', credentials: 'include',
    headers: headers, body: JSON.stringify(body) });
  var text = await r.text();
  return JSON.stringify({ status: r.status, body: text });
} catch (e) { return JSON.stringify({ status: 0, error: String(e) }); }
""";
}

/// <summary>Quello che <see cref="WebPageScripts.Info"/> racconta.</summary>
internal sealed record WebPageInfo
{
    [JsonPropertyName("ready")] public bool Ready { get; init; }
    [JsonPropertyName("loggedIn")] public bool? LoggedIn { get; init; }
    [JsonPropertyName("gl")] public string? Gl { get; init; }
    [JsonPropertyName("player")] public bool? Player { get; init; }
    [JsonPropertyName("api")] public bool? Api { get; init; }
    [JsonPropertyName("state")] public int? State { get; init; }
    [JsonPropertyName("videoId")] public string? VideoId { get; init; }
    [JsonPropertyName("responseVideoId")] public string? ResponseVideoId { get; init; }
    [JsonPropertyName("duration")] public double? Duration { get; init; }
    [JsonPropertyName("status")] public string? Status { get; init; }
    [JsonPropertyName("reason")] public string? Reason { get; init; }
    [JsonPropertyName("subreason")] public string? Subreason { get; init; }
    [JsonPropertyName("enforcement")] public bool? Enforcement { get; init; }
    [JsonPropertyName("ageGate")] public bool? AgeGate { get; init; }
    [JsonPropertyName("loudnessDb")] public double? LoudnessDb { get; init; }
    [JsonPropertyName("adsAnnounced")] public bool? AdsAnnounced { get; init; }
    [JsonPropertyName("inCountry")] public bool? InCountry { get; init; }
    [JsonPropertyName("youThere")] public bool? YouThere { get; init; }
    [JsonPropertyName("error")] public string? Error { get; init; }

    /// <summary>Lo stato di riproducibilità vale per questo video? La risposta del lettore può essere ancora quella del brano prima.</summary>
    public bool SpeaksOf(string videoId)
    {
        if (ResponseVideoId is not null) return ResponseVideoId == videoId;
        return VideoId == videoId && Status is not null;
    }

    /// <summary>Perché il sito non lo fa suonare; <c>null</c> se lo fa suonare o non si sa ancora.</summary>
    public WebBlockReason? Block =>
        Status is not { } status || status == "OK"
            ? null
            : Classify(status, Reason, Subreason, AgeGate ?? false, Enforcement ?? false, InCountry);

    /// <summary>
    /// Dallo stato che il sito dà al motivo che si dice all'app. Le parole del sito cambiano con la lingua: si guarda
    /// prima la struttura, e solo dopo qualche parola che resta uguale in molte lingue.
    /// </summary>
    public static WebBlockReason Classify(string status, string? reason, string? subreason, bool ageGate, bool enforcement, bool? inCountry)
    {
        var words = new[] { reason, subreason }.Where(w => !string.IsNullOrEmpty(w)).ToList();
        var message = words.Count == 0 ? null : string.Join(" ", words);
        var lower = (message ?? "").ToLowerInvariant();
        if (enforcement) return new WebBlockReason(WebBlockKind.AdBlockerRefused, message);
        switch (status)
        {
            case "LOGIN_REQUIRED":
                if (ageGate) return new WebBlockReason(WebBlockKind.AgeGate, message);
                if (lower.Contains("bot", StringComparison.Ordinal)) return new WebBlockReason(WebBlockKind.BotCheck, message);
                return new WebBlockReason(WebBlockKind.SignInRequired, message);
            case "AGE_VERIFICATION_REQUIRED" or "AGE_CHECK_REQUIRED" or "CONTENT_CHECK_REQUIRED":
                return new WebBlockReason(WebBlockKind.AgeGate, message);
            case "UNPLAYABLE":
                if (inCountry == false) return new WebBlockReason(WebBlockKind.RegionBlocked, message);
                if (new[] { "country", "paese", "pays", "land", "país", "region" }.Any(w => lower.Contains(w, StringComparison.Ordinal)))
                    return new WebBlockReason(WebBlockKind.RegionBlocked, message);
                return new WebBlockReason(WebBlockKind.Unavailable, message);
            default:
                return new WebBlockReason(WebBlockKind.Unavailable, message);
        }
    }
}
