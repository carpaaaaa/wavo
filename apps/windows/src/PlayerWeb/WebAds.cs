// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebAds.swift, che a sua volta viene da Search, il browser di
// Office Commun (Sources/Search/YouTubeAds.swift, licenza MIT: il testo è in Packages/PlayerWeb/THIRD_PARTY_NOTICES.md),
// ridotto a quello che serve per music.youtube.com. Come sul Mac mancano di proposito il riavvio del primo video e il
// pezzo che tiene in piedi il brano quando il sito scrive il suo avviso contro i blocchi: qui quell'avviso non si
// aggira, la piastra lo riferisce come Blocked(AdBlockerRefused) e chi usa l'app può spegnere blockAds.
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PlayerWeb;

/// <summary>
/// La pubblicità del lettore web, quando l'impostazione <c>blockAds</c> è accesa.
///
/// Il sito annuncia le pubblicità nei dati del lettore e le suona dagli stessi server del brano. Servono tre pezzi:
/// <list type="number">
/// <item>uno script nel mondo della pagina che toglie il programma delle pubblicità da quei dati prima che il lettore
/// li legga, e che risponde da sé, con un 200 vuoto, alle richieste di prova che le regole fermerebbero;</item>
/// <item>uno script che, se una pubblicità suona lo stesso, la lascia passare muta e veloce e rimette volume e
/// velocità appena finisce. Non salta mai avanti;</item>
/// <item>le regole sugli indirizzi dove il lettore riferisce e prende le pubblicità, mai il brano. Sul Mac sono una
/// lista di WebKit; qui sono gli stessi filtri, controllati in <see cref="ShouldBlock"/> dentro il richiamo
/// <c>WebResourceRequested</c> di WebView2 (i filtri di <see cref="ResourceFilters"/> fanno solo da setaccio).</item>
/// </list>
/// Una risposta di forma diversa passa com'è: se il sito cambia, il brano suona con le sue pubblicità invece di rompersi.
/// </summary>
public static class WebAds
{
    /// <summary>Dove lavorano gli script: il nome esatto, niente sottodomini di servizio.</summary>
    public static readonly IReadOnlyList<string> Hosts = ["music.youtube.com"];

    internal static string HostList(IReadOnlyList<string> hosts) => JsonSerializer.Serialize(hosts);

    /// <summary>Nel mondo della pagina, prima di ogni suo script.</summary>
    public static string Page(IReadOnlyList<string>? hosts = null) =>
        """
(function () {
  'use strict';
  if (
""" + HostList(hosts ?? Hosts) + """
.indexOf(location.hostname) < 0) return;
  // presi adesso, prima che la pagina giri: quello che la pagina mette al loro posto dopo non è mai ciò che si chiama qui
  var apply = Reflect.apply, owns = Object.prototype.hasOwnProperty,
      define = Object.defineProperty, isArray = Array.isArray;
  var ads = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams'];
  var marks = ['responseContext', 'playabilityStatus', 'streamingData', 'videoDetails'];
  function plain(o) { return o !== null && typeof o === 'object' && !isArray(o); }
  function ofTheSite(o) {
    for (var i = 0; i < marks.length; i++) if (apply(owns, o, [marks[i]])) return true;
    return false;
  }
  function strip(o) {
    if (!plain(o) || !ofTheSite(o)) return false;
    var cut = false;
    for (var i = 0; i < ads.length; i++) if (apply(owns, o, [ads[i]])) { delete o[ads[i]]; cut = true; }
    return cut;
  }
  function one(o) {
    if (!plain(o)) return;
    strip(o);
    if (apply(owns, o, ['playerResponse']) && plain(o.playerResponse)) strip(o.playerResponse);
  }
  // qualunque cosa succeda qui dentro, la pagina riceve quello che ha chiesto
  function prune(value) {
    try {
      if (isArray(value)) {
        for (var i = 0; i < value.length && i < 8; i++) one(value[i]);
      } else {
        one(value);
      }
    } catch (e) {}
    return value;
  }
  try {
    var parse = JSON.parse;
    if (typeof parse === 'function') {
      define(JSON, 'parse', {
        value: ({ parse(text, reviver) { return prune(apply(parse, JSON, arguments)); } }).parse,
        writable: true, enumerable: false, configurable: true
      });
    }
  } catch (e) {}
  try {
    var json = typeof Response === 'function' && Response.prototype.json;
    var then = Promise.prototype.then;
    if (typeof json === 'function') {
      define(Response.prototype, 'json', {
        value: ({ json() { return apply(then, apply(json, this, []), [prune]); } }).json,
        writable: true, enumerable: true, configurable: true
      });
    }
  } catch (e) {}
  // le richieste di prova che le regole fermano, risposte qui con un 200 vuoto invece di fallire. Non parte niente.
  var tested =
""" + StandInPattern + """
;
  function answered(u) {
    try { return tested.test(String(new URL(u, location.href))); } catch (e) { return false; }
  }
  try {
    var fetch = window.fetch;
    if (typeof fetch === 'function') {
      window.fetch = ({ fetch(input, init) {
        var u = typeof input === 'string' || input instanceof URL ? input : input && input.url;
        if (u && answered(u)) return Promise.resolve(new Response('', { status: 200, statusText: 'OK' }));
        return apply(fetch, this, arguments);
      } }).fetch;
    }
  } catch (e) {}
  try {
    var X = XMLHttpRequest.prototype, open = X.open, send = X.send, asked = new WeakMap();
    X.open = ({ open(method, u) {
      if (answered(u)) asked.set(this, String(new URL(u, location.href))); else asked.delete(this);
      return apply(open, this, arguments);
    } }).open;
    X.send = ({ send() {
      var u = asked.get(this);
      if (!u) return apply(send, this, arguments);
      var request = this;
      define(request, 'readyState', { value: 4 });
      define(request, 'status', { value: 200 });
      define(request, 'statusText', { value: 'OK' });
      define(request, 'responseText', { value: '' });
      define(request, 'response', { value: '' });
      define(request, 'responseURL', { value: u });
      setTimeout(function () {
        request.dispatchEvent(new Event('readystatechange'));
        request.dispatchEvent(new ProgressEvent('load'));
        request.dispatchEvent(new ProgressEvent('loadend'));
      }, 0);
    } }).send;
  } catch (e) {}
  try {
    var beacon = navigator.sendBeacon;
    if (typeof beacon === 'function') {
      navigator.sendBeacon = ({ sendBeacon(u) {
        return answered(u) ? true : apply(beacon, this, arguments);
      } }).sendBeacon;
    }
  } catch (e) {}
  // i dati della prima pagina sono un `var ytInitial… = {…}` in uno script: un setter già lì è ciò per cui passa
  ['ytInitialPlayerResponse', 'ytInitialData'].forEach(function (name) {
    try {
      if (apply(owns, window, [name])) return;
      var held;
      define(window, name, {
        get: function () { return held; },
        set: function (value) { held = prune(value); },
        enumerable: true, configurable: true
      });
    } catch (e) {}
  });
})();
""";

    /// <summary>Una pubblicità che suona lo stesso passa muta e veloce, poi il brano torna com'era.</summary>
    public static string Skipper(IReadOnlyList<string>? hosts = null) =>
        """
(function () {
  'use strict';
  if (
""" + HostList(hosts ?? Hosts) + """
.indexOf(location.hostname) < 0) return;
  var held = new WeakMap();
  function look(event) {
    var video = event.target;
    if (!(video instanceof HTMLVideoElement)) return;
    var player = video.closest('.html5-video-player');
    var ad = !!player && player.classList.contains('ad-showing');
    var was = held.get(video);
    try {
      if (ad) {
        if (!was) {
          was = { muted: video.muted, rate: video.playbackRate };
          held.set(video, was);
          video.muted = true;
        }
        if (video.playbackRate !== 16) video.playbackRate = 16;
      } else if (was) {
        held.delete(video);
        video.playbackRate = was.rate;
        video.muted = was.muted;
      }
    } catch (e) {}
  }
  ['playing', 'timeupdate', 'durationchange', 'emptied'].forEach(function (type) {
    document.addEventListener(type, look, true);
  });
})();
""";

    /// <summary>I percorsi, sugli indirizzi del sito, dove il lettore riferisce le pubblicità e le prende. Mai il brano.</summary>
    internal static readonly IReadOnlyList<string> Paths =
        ["/api/stats/ads", "/pagead/", "/ptracking", "/get_midroll_info", "/youtubei/v1/player/ad_break", "/pcs/activeview"];

    /// <summary>Gli indirizzi di pubblicità di Google che sulle pagine del sito sono terze parti.</summary>
    internal static readonly IReadOnlyList<string> AdHosts =
        ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com", "adservice.google.com"];

    /// <summary>Le richieste a cui lo script della pagina risponde da sé: solo quelle che le regole fermano comunque.</summary>
    internal const string StandInPattern =
        @"/^https?:\/\/(?:googleads\.g\.doubleclick\.net\/pagead\/id|(?:[^\/]+\.)?youtube\.com(?:\/api\/stats\/ads|\/pagead\/|\/ptracking|\/api\/stats\/qoe\?.*adformat=))/";

    internal static string FilterForPath(string path) => "^https?://([^/]+\\.)?youtube\\.com" + path.Replace(".", "\\.");

    // gli indirizzi canonici chiudono il nome con una porta o una barra
    internal static string FilterForHost(string host) => "^https?://([^/]+\\.)?" + host.Replace(".", "\\.") + "[:/]";

    /// <summary>Una regola come quelle delle liste di contenuto di WebKit: filtro, siti dove vale, e cosa fare.</summary>
    public sealed record Rule(string UrlFilter, IReadOnlyList<string>? IfDomain, string Action)
    {
        internal Regex Pattern { get; } = new(UrlFilter, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    }

    static readonly string[] SiteDomains = ["*youtube.com", "*youtube-nocookie.com"];

    /// <summary>Le regole, nello stesso ordine del Mac: i blocchi, poi l'eccezione per la prova del sito.</summary>
    public static readonly IReadOnlyList<Rule> Rules = MakeRules();

    static List<Rule> MakeRules()
    {
        var rules = Paths.Select(p => new Rule(FilterForPath(p), null, "block")).ToList();
        // i rapporti di qualità di una pubblicità, mai quelli del brano
        rules.Add(new Rule("^https?://([^/]+\\.)?youtube\\.com/api/stats/qoe\\?.*adformat=", null, "block"));
        // i percorsi di pubblicità di Google e i suoi server, solo dalle pagine del sito
        foreach (var filter in new[] { "^https?://([^/]+\\.)?google\\.com/pagead/", "^https?://imasdk\\.googleapis\\.com/" }.Concat(AdHosts.Select(FilterForHost)))
            rules.Add(new Rule(filter, SiteDomains, "block"));
        // la prova del sito per vedere se c'è un blocco è uno script di una riga: passa
        rules.Add(new Rule("^https?://static\\.doubleclick\\.net/instream/ad_status\\.js", SiteDomains, "ignore-previous-rules"));
        return rules;
    }

    /// <summary>Le regole nel formato JSON delle liste di WebKit, con le chiavi in ordine: le stesse del Mac.</summary>
    public static string EncodedRules
    {
        get
        {
            using var stream = new MemoryStream();
            using (var w = new Utf8JsonWriter(stream, new JsonWriterOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
            {
                w.WriteStartArray();
                foreach (var rule in Rules)
                {
                    w.WriteStartObject();
                    w.WriteStartObject("action");
                    w.WriteString("type", rule.Action);
                    w.WriteEndObject();
                    w.WriteStartObject("trigger");
                    if (rule.IfDomain is { } domains)
                    {
                        w.WriteStartArray("if-domain");
                        foreach (var d in domains) w.WriteStringValue(d);
                        w.WriteEndArray();
                    }
                    w.WriteString("url-filter", rule.UrlFilter);
                    w.WriteEndObject();
                    w.WriteEndObject();
                }
                w.WriteEndArray();
            }
            return Encoding.UTF8.GetString(stream.ToArray());
        }
    }

    /// <summary>
    /// Se una richiesta va fermata, con le regole in ordine come fa WebKit: un blocco che combacia ferma, l'eccezione
    /// che combacia annulla i blocchi di prima. <paramref name="documentHost"/> è il sito della pagina che chiede
    /// (le regole con <c>if-domain</c> valgono solo dalle pagine del sito); nelle piastre è sempre il sito.
    /// </summary>
    public static bool ShouldBlock(string url, string? documentHost = WebSite.Host)
    {
        var blocked = false;
        foreach (var rule in Rules)
        {
            if (rule.IfDomain is { } domains && !domains.Any(d => DomainMatches(d, documentHost))) continue;
            if (!rule.Pattern.IsMatch(url)) continue;
            blocked = rule.Action == "block" || (rule.Action != "ignore-previous-rules" && blocked);
        }
        return blocked;
    }

    /// <summary>«*youtube.com» vale per youtube.com e per tutti i suoi sottodomini, come in WebKit.</summary>
    internal static bool DomainMatches(string pattern, string? host)
    {
        if (string.IsNullOrEmpty(host)) return false;
        var h = host.ToLowerInvariant();
        if (pattern.StartsWith('*'))
        {
            var bare = pattern[1..];
            return h == bare || h.EndsWith("." + bare, StringComparison.Ordinal);
        }
        return h == pattern;
    }

    /// <summary>
    /// I filtri da dare a <c>AddWebResourceRequestedFilter</c>: larghi (il carattere jolly prende anche i punti),
    /// solo per non far passare dal codice ogni richiesta della pagina. La decisione vera la prende <see cref="ShouldBlock"/>.
    /// </summary>
    public static readonly IReadOnlyList<string> ResourceFilters =
    [
        "*://*youtube.com/api/stats/ads*",
        "*://*youtube.com/pagead/*",
        "*://*youtube.com/ptracking*",
        "*://*youtube.com/get_midroll_info*",
        "*://*youtube.com/youtubei/v1/player/ad_break*",
        "*://*youtube.com/pcs/activeview*",
        "*://*youtube.com/api/stats/qoe?*",
        "*://*google.com/pagead/*",
        "*://imasdk.googleapis.com/*",
        "*://*doubleclick.net*",
        "*://*googlesyndication.com*",
        "*://*googleadservices.com*",
        "*://*googletagservices.com*",
        "*://*adservice.google.com*",
    ];

    /// <summary>Il carattere jolly di WebView2: <c>*</c> vale qualunque sequenza, il resto vale sé stesso (senza maiuscole).</summary>
    internal static bool WildcardMatches(string pattern, string url) =>
        Regex.IsMatch(url, "^" + Regex.Escape(pattern).Replace("\\*", ".*") + "$", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>FNV-1a a 64 bit: basta per dare un nome diverso a regole diverse.</summary>
    internal static string Fingerprint(string text)
    {
        ulong hash = 0xcbf29ce484222325;
        foreach (var b in Encoding.UTF8.GetBytes(text))
        {
            hash ^= b;
            unchecked { hash *= 0x100000001b3; }
        }
        return hash.ToString("x");
    }
}
