using System.Globalization;
using System.Text;
using System.Text.Json;

namespace PlayerWeb;

/// <summary>
/// Gli script della piastra e come si montano in WebView2.
///
/// I tre file (<c>guard.js</c>, <c>sound.js</c>, <c>deck.js</c>) sono quelli del pacchetto Swift, identici, collegati
/// come risorse. Cambia solo il contorno:
/// <list type="bullet">
/// <item>il ponte dei messaggi: <c>deck.js</c> scrive a <c>window.webkit.messageHandlers.deck</c>. Qui quel percorso
/// esiste solo dentro <c>deck.js</c> (gli si passa un <c>window</c> che lo aggiunge sopra quello vero) e porta a
/// <c>window.chrome.webview.postMessage</c>. Non si mette <c>window.webkit</c> fra le cose della pagina: il sito
/// potrebbe crederci una vista di iPhone;</item>
/// <item>i mondi: WebView2 non ha <c>WKContentWorld</c>, quindi per ora tutto gira nel mondo della pagina (vedi il TODO
/// sotto). La conseguenza: <c>guard.js</c> trattiene anche le scritture di volume e muto dei nostri script, che sul Mac
/// passano dal loro mondo. Le si fa arrivare all'elemento con un contatore: mentre gira una funzione nostra (i metodi
/// di <c>window.__sound</c> e il saltapubblicità) le scritture vanno all'elemento, le altre al ricordo di <c>guard.js</c>;</item>
/// <item>solo la cornice principale: WebView2 mette gli script anche nelle cornici interne, qui si esce subito
/// (come <c>forMainFrameOnly</c> sul Mac).</item>
/// </list>
///
/// TODO Fase 0: dove devono stare gli script. Tre strade da provare su Windows vero:
/// 1. estensione del browser (mondo isolato vero come sul Mac; il dialogo con l'app non è documentato);
/// 2. protocollo DevTools (<c>Page.createIsolatedWorld</c> e <c>Runtime.addBinding</c>): mondo isolato, ma lascia
///    un'impronta da automazione che può dar fastidio all'accesso a Google;
/// 3. mondo della pagina (questa, oggi): semplice, ma la pagina vede <c>window.__deck</c>, <c>window.__sound</c>
///    e il ponte, e può cambiare i prototipi prima di noi.
/// </summary>
internal static class WebScripts
{
    /// <summary>Uno dei tre file, com'è. Vuoto se manca (non succede: sono dentro la libreria).</summary>
    public static string Resource(string name)
    {
        // mancante è un errore, non uno script vuoto: senza, le piastre suonavano senza mai dirlo all'app
        using var stream = typeof(WebScripts).Assembly.GetManifestResourceStream($"PlayerWeb.Resources.{name}.js")
            ?? throw new InvalidOperationException($"script della piastra mancante: {name}.js");
        using var reader = new StreamReader(stream, Encoding.UTF8);
        return reader.ReadToEnd();
    }

    /// <summary>Prima di tutto: si ricordano i veri volume e muto dell'elemento, prima che <c>guard.js</c> li copra.</summary>
    const string Prelude = """
  var own = 0, natives = {}, proto = HTMLMediaElement.prototype;
  ['volume', 'muted'].forEach(function (name) { try { natives[name] = Object.getOwnPropertyDescriptor(proto, name); } catch (e) {} });
  // una funzione nostra: mentre gira, volume e muto vanno all'elemento e non al ricordo di guard.js
  function ours(fn) { return function () { own++; try { return fn.apply(this, arguments); } finally { own--; } }; }
""";

    /// <summary>Dopo <c>guard.js</c>: le scritture nostre passano, quelle del lettore del sito restano un ricordo.</summary>
    const string Seal = """
  ['volume', 'muted'].forEach(function (name) {
    try {
      var native = natives[name], guarded = Object.getOwnPropertyDescriptor(proto, name);
      if (!native || !guarded || guarded.set === native.set) return;
      Object.defineProperty(proto, name, {
        get: function () { return own > 0 ? native.get.call(this) : guarded.get.call(this); },
        set: function (value) { if (own > 0) native.set.call(this, value); else guarded.set.call(this, value); },
        enumerable: guarded.enumerable, configurable: true
      });
    } catch (e) {}
  });
""";

    /// <summary>Il saltapubblicità scrive muto e velocità dai suoi ascoltatori: li si registra come funzioni nostre.</summary>
    const string OursListenersStart = """
  (function () {
    var add = document.addEventListener;
    document.addEventListener = function (type, fn, options) { return add.call(this, type, typeof fn === 'function' ? ours(fn) : fn, options); };
    try {
""";

    const string OursListenersEnd = """
    } finally { try { delete document.addEventListener; } catch (e) {} }
  })();
""";

    /// <summary>Dopo <c>sound.js</c>: i suoi metodi diventano funzioni nostre. <c>deck.js</c> li chiama sullo stesso oggetto.</summary>
    const string WrapSound = """
  if (window.__sound) Object.keys(window.__sound).forEach(function (key) {
    var f = window.__sound[key];
    if (typeof f === 'function') window.__sound[key] = ours(f);
  });
""";

    /// <summary>
    /// Il <c>window</c> che vede <c>deck.js</c>: quello vero, più <c>webkit.messageHandlers.deck</c> che manda a
    /// <c>chrome.webview</c>. I metodi del vero <c>window</c> (<c>addEventListener</c>) restano legati a lui.
    /// </summary>
    const string DeckWindow = """
  var deckWindow = (function () {
    var view = window.chrome && window.chrome.webview;
    var post = view && typeof view.postMessage === 'function' ? view.postMessage.bind(view) : function () {};
    var webkit = { messageHandlers: { deck: { postMessage: function (message) { post(message); } } } };
    try {
      return new Proxy(window, {
        get: function (target, key) {
          if (key === 'webkit') return webkit;
          var value = Reflect.get(target, key);
          return typeof value === 'function' && typeof key === 'string' && /^[a-z]/.test(key) ? value.bind(target) : value;
        },
        set: function (target, key, value) { return Reflect.set(target, key, value); }
      });
    } catch (e) { return window; }
  })();
""";

    /// <summary>
    /// Lo script unico che va a ogni documento, prima degli script della pagina. L'ordine è quello del Mac:
    /// <c>guard.js</c>, pubblicità (se accese), configurazione, <c>sound.js</c>, <c>deck.js</c>.
    /// </summary>
    public static string DocumentStart(bool blockAds, WebSoundPath soundPath, bool silent)
    {
        var quiet = silent ? WebDeck.SilentScale : 1;
        var config = $"  window.__deckConfig = {{ sound: '{(soundPath == WebSoundPath.Graph ? "graph" : "volume")}', quiet: {Number(quiet)} }};";
        var b = new StringBuilder();
        b.AppendLine("(function () {");
        // solo la cornice principale, come forMainFrameOnly sul Mac, e solo sul sito o sulla pagina del consenso: niente
        // ponte né suono sull'accesso di Google o sulle pagine /sorry (WebSite.IsDeckPage)
        b.AppendLine("  if (window.top !== window || location.protocol !== 'https:') return;");
        b.AppendLine($"  if (location.hostname !== {Literal(WebSite.Host)} && !/{WebSite.ConsentHostPattern}/.test(location.hostname)) return;");
        b.AppendLine(Prelude);
        b.AppendLine(Resource("guard"));
        b.AppendLine(Seal);
        if (blockAds)
        {
            b.AppendLine(WebAds.Page());
            b.AppendLine(OursListenersStart);
            b.AppendLine(WebAds.Skipper());
            b.AppendLine(OursListenersEnd);
        }
        b.AppendLine(config);
        b.AppendLine(Resource("sound"));
        b.AppendLine(WrapSound);
        b.AppendLine(DeckWindow);
        b.AppendLine("  (function (window) {");
        b.AppendLine(Resource("deck"));
        b.AppendLine("  })(deckWindow);");
        b.AppendLine("})();");
        return b.ToString();
    }

    /// <summary>
    /// Uno script limitato a un sito e alla cornice principale, per le finestre che lo chiedono (vedi <c>WebPageWindow</c>).
    /// </summary>
    public static string ForHost(string host, string source) =>
        "(function () {\n  if (window.top !== window || location.hostname !== " + Literal(host) + ") return;\n" + source + "\n})();";

    /// <summary>
    /// Un corpo di funzione con i suoi argomenti, da far girare con <c>ExecuteScriptAsync</c>: torna quello che il corpo
    /// torna. Gli argomenti diventano parametri con lo stesso nome, come in <c>callAsyncJavaScript</c> di WebKit.
    /// </summary>
    public static string Call(string body, IReadOnlyList<KeyValuePair<string, object?>>? arguments = null)
    {
        var (names, values) = Split(arguments);
        return $"(function ({names}) {{\n{body}\n}})({values});";
    }

    /// <summary>
    /// Come <see cref="Call"/>, per i corpi che usano <c>await</c>: <c>ExecuteScriptAsync</c> non aspetta le promesse,
    /// quindi la risposta torna con un messaggio <c>{ type: '__reply', call, value | error }</c>.
    /// </summary>
    public static string CallWithReply(string body, long call, IReadOnlyList<KeyValuePair<string, object?>>? arguments = null)
    {
        var (names, values) = Split(arguments);
        return "(function () {\n" +
               "  var view = window.chrome && window.chrome.webview;\n" +
               "  function reply(m) { m.type = '__reply'; m.call = " + call.ToString(CultureInfo.InvariantCulture) + "; try { view.postMessage(JSON.stringify(m)); } catch (e) {} }\n" +
               $"  Promise.resolve().then(function () {{ return (async function ({names}) {{\n{body}\n  }})({values}); }})\n" +
               "    .then(function (v) { reply({ value: v === undefined ? null : v }); }, function (e) { reply({ error: String(e) }); });\n" +
               "})(); void 0;";
    }

    static (string Names, string Values) Split(IReadOnlyList<KeyValuePair<string, object?>>? arguments)
    {
        if (arguments is null || arguments.Count == 0) return ("", "");
        return (string.Join(", ", arguments.Select(a => a.Key)), string.Join(", ", arguments.Select(a => Value(a.Value))));
    }

    /// <summary>Un valore come letterale JavaScript.</summary>
    static string Value(object? value) => value switch
    {
        null => "null",
        bool v => v ? "true" : "false",
        string s => Literal(s),
        int i => i.ToString(CultureInfo.InvariantCulture),
        long l => l.ToString(CultureInfo.InvariantCulture),
        double d => Number(d),
        IEnumerable<double> list => "[" + string.Join(",", list.Select(Number)) + "]",
        _ => JsonSerializer.Serialize(value),
    };

    /// <summary>Un numero come lo scrive JavaScript (punto decimale, niente infiniti).</summary>
    public static string Number(double value) =>
        double.IsFinite(value) ? value.ToString("R", CultureInfo.InvariantCulture) : "0";

    /// <summary>Una stringa come letterale JavaScript: tra virgolette, con gli stessi segni protetti di Swift (anche «/»).</summary>
    public static string Literal(string text)
    {
        var b = new StringBuilder(text.Length + 2);
        b.Append('"');
        foreach (var c in text)
        {
            switch (c)
            {
                case '"': b.Append("\\\""); break;
                case '\\': b.Append("\\\\"); break;
                case '/': b.Append("\\/"); break;
                case '\n': b.Append("\\n"); break;
                case '\r': b.Append("\\r"); break;
                case '\t': b.Append("\\t"); break;
                case '\b': b.Append("\\b"); break;
                case '\f': b.Append("\\f"); break;
                // le due fini di riga di Unicode: dentro un letterale vecchio stile chiuderebbero la riga
                case (char)0x2028: b.Append("\\u2028"); break;
                case (char)0x2029: b.Append("\\u2029"); break;
                default:
                    if (c < 0x20) b.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                    else b.Append(c);
                    break;
            }
        }
        b.Append('"');
        return b.ToString();
    }
}
