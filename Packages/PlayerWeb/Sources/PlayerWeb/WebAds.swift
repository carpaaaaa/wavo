// Portato da Search, il browser di Office Commun (Sources/Search/YouTubeAds.swift, licenza MIT: il testo
// è in THIRD_PARTY_NOTICES.md), ridotto a quello che serve per music.youtube.com. Rispetto all'originale mancano
// due cose, di proposito: il riavvio del primo video (là è già escluso per questo sito) e il pezzo che tiene in
// piedi il brano quando il sito scrive il suo avviso contro i blocchi. Qui quell'avviso non si aggira: la piastra
// lo riferisce come `blocked(.adBlockerRefused)` e chi usa l'app può spegnere `blockAds`.

import Foundation
import WebKit

/// La pubblicità del lettore web, quando l'impostazione `blockAds` è accesa.
///
/// Il sito non prende le pubblicità da un altro server: le annuncia nei dati del lettore (il
/// `ytInitialPlayerResponse` della pagina, poi ogni risposta di `/youtubei/v1/player`) e le suona dagli stessi server
/// del brano. Una lista di regole da sola non basta. Servono tre pezzi:
///
/// 1. uno script nel mondo della pagina che toglie il programma delle pubblicità da quei dati prima che il lettore
///    li legga (`adPlacements`, `adSlots`, `playerAds`, `adBreakHeartbeatParams`, in cima a una risposta che ha la
///    forma di quelle del sito), e che risponde da sé, con un 200 vuoto, alle richieste di prova che le regole
///    fermerebbero: niente parte, niente fallisce;
/// 2. uno script nel nostro mondo che, se una pubblicità suona lo stesso, la lascia passare muta e veloce e rimette
///    volume e velocità appena finisce. Non salta mai avanti: una pubblicità cucita dentro al brano farebbe del
///    salto «alla fine» la fine del brano;
/// 3. una lista di regole per i percorsi dove il lettore riferisce e prende le pubblicità, mai il brano.
///
/// Una risposta di forma diversa passa com'è: se il sito cambia, il brano suona con le sue pubblicità invece di rompersi.
public enum WebAds {
    /// Dove lavorano gli script: il nome esatto, niente sottodomini di servizio.
    public static let hosts = ["music.youtube.com"]

    /// Gli script da mettere nella vista: il primo nel mondo della pagina, il secondo in quello dato.
    @MainActor
    public static func userScripts(world: WKContentWorld = .defaultClient, hosts: [String] = WebAds.hosts) -> [WKUserScript] {
        [
            WKUserScript(source: page(hosts: hosts), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page),
            WKUserScript(source: skipper(hosts: hosts), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world),
        ]
    }

    static func hostList(_ hosts: [String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: hosts)) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    /// Nel mondo della pagina, prima di ogni suo script.
    static func page(hosts: [String]) -> String {
        """
        (function () {
          'use strict';
          if (\(hostList(hosts)).indexOf(location.hostname) < 0) return;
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
          var tested = \(standInPattern);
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
        """
    }

    /// Nel nostro mondo: una pubblicità che suona lo stesso passa muta e veloce, poi il brano torna com'era.
    static func skipper(hosts: [String]) -> String {
        """
        (function () {
          'use strict';
          if (\(hostList(hosts)).indexOf(location.hostname) < 0) return;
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
        """
    }

    /// I percorsi, sugli indirizzi del sito, dove il lettore riferisce le pubblicità e le prende. Mai il brano.
    static let paths = [
        "/api/stats/ads", "/pagead/", "/ptracking", "/get_midroll_info",
        "/youtubei/v1/player/ad_break", "/pcs/activeview",
    ]

    /// Gli indirizzi di pubblicità di Google che sulle pagine del sito sono terze parti.
    static let adHosts = ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "googletagservices.com", "adservice.google.com"]

    /// Le richieste a cui lo script della pagina risponde da sé: solo quelle che le regole fermano comunque.
    static let standInPattern = #"/^https?:\/\/(?:googleads\.g\.doubleclick\.net\/pagead\/id|(?:[^\/]+\.)?youtube\.com(?:\/api\/stats\/ads|\/pagead\/|\/ptracking|\/api\/stats\/qoe\?.*adformat=))/"#

    static func filter(path: String) -> String {
        "^https?://([^/]+\\.)?youtube\\.com" + path.replacingOccurrences(of: ".", with: "\\.")
    }

    static func filter(host: String) -> String {
        // gli indirizzi canonici di WebKit chiudono il nome con una porta o una barra
        "^https?://([^/]+\\.)?" + host.replacingOccurrences(of: ".", with: "\\.") + "[:/]"
    }

    /// Le regole, nel formato delle liste di contenuto di WebKit.
    static var rules: [[String: Any]] {
        let site = ["*youtube.com", "*youtube-nocookie.com"]
        var rules: [[String: Any]] = paths.map { path in
            ["trigger": ["url-filter": filter(path: path)], "action": ["type": "block"]]
        }
        // i rapporti di qualità di una pubblicità, mai quelli del brano
        rules.append([
            "trigger": ["url-filter": "^https?://([^/]+\\.)?youtube\\.com/api/stats/qoe\\?.*adformat="],
            "action": ["type": "block"],
        ])
        // i percorsi di pubblicità di Google e i suoi server, solo dalle pagine del sito
        for filter in ["^https?://([^/]+\\.)?google\\.com/pagead/", "^https?://imasdk\\.googleapis\\.com/"] + adHosts.map(filter(host:)) {
            rules.append([
                "trigger": ["url-filter": filter, "if-domain": site],
                "action": ["type": "block"],
            ])
        }
        // la prova del sito per vedere se c'è un blocco è uno script di una riga: passa
        rules.append([
            "trigger": ["url-filter": "^https?://static\\.doubleclick\\.net/instream/ad_status\\.js", "if-domain": site],
            "action": ["type": "ignore-previous-rules"],
        ])
        return rules
    }

    static var encodedRules: String {
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    /// La lista compilata; `store` è dove WebKit la conserva (`nil`: il suo posto di serie). Si ricompila solo se le
    /// regole sono cambiate, perché il nome porta la loro impronta.
    @MainActor
    public static func ruleList(in store: WKContentRuleListStore? = nil) async throws -> WKContentRuleList? {
        let store = store ?? WKContentRuleListStore.default()
        let json = encodedRules
        let name = "web-ads-" + fingerprint(json)
        if let ready = try? await store?.contentRuleList(forIdentifier: name) { return ready }
        return try await store?.compileContentRuleList(forIdentifier: name, encodedContentRuleList: json)
    }

    /// FNV-1a a 64 bit: basta per dare un nome diverso a regole diverse.
    static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
