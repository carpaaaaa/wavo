// La prova di fattibilità: il sito vero in una vista web fuori schermo, e i fatti stampati in JSON.
//
// Non si vede niente e non si sente niente: finestra senza bordo lontana dallo schermo, trasparente, mai attivata;
// l'elemento parte muto, e dove deve non esserlo sta a -100 dB; l'audio che si misura finisce in un guadagno a zero.
// Il processo esce da solo. Va rifatta girare a ogni sistema nuovo: se `webAudioOnPageElementReceivesAudio`
// diventa vero, la strada `graph` (equalizzatore compreso) si può accendere anche per il lettore del sito.
//
//   webcheck                      la pagina nuda: consenso, ricerca, un brano, Web Audio
//     --video <id>                salta la ricerca e va dritto a quel video
//     --query "<parole>"          le parole della ricerca
//     --dump <cartella>           salva lì le risposte della ricerca
//     --unmuted                   l'elemento parte non muto (a -100 dB): dice se la pagina parte da sola anche così
//     --early-audio               aggancia il grafo all'elemento appena nasce
//     --then <id>                 poi un secondo brano dentro la pagina, pausa, salto e fine del brano
//     --block-ads                 con gli script della pubblicità
//   webcheck --deck               una piastra della libreria: carica, pausa, salto, prepara, fine, fermo
//   webcheck --engine-single      lo stesso con una piastra sola, come su iPhone
//   webcheck --engine             il motore intero: i comandi delle pagine attorno ai passaggi (EngineCheck.swift)
//   webcheck --engine-fail        il motore intero: un brano preparato che si rompe dopo la fine di quello prima
//     --cold                      solo il tempo di un caricamento a freddo
//     --ads                       senza trattamento della pubblicità, qualche brano di fila

#if os(macOS)
import AppKit
import WebKit
import PlayerWeb

@MainActor
final class Probe: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let window: NSWindow
    var facts: [String: Any] = [:]
    var chain: [String] = []
    var finishes = 0
    var failures: [String] = []
    var crashes = 0
    /// Vero: l'elemento parte non muto, a -100 dB (non si sente, ma per il motore non è muto).
    let unmuted: Bool

    init(blockAds: Bool, earlyAudio: Bool, unmuted: Bool) {
        self.unmuted = unmuted
        let config = WKWebViewConfiguration()
        // niente resta sul disco: la prova è sempre anonima
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.applicationNameForUserAgent = WebIdentity.applicationName
        let early = Probe.early.replacingOccurrences(of: "/*EARLY_AUDIO*/false", with: earlyAudio ? "true" : "false")
            .replacingOccurrences(of: "{ volume: 1, muted: true }", with: unmuted ? "{ volume: 0.00001, muted: false }" : "{ volume: 1, muted: true }")
        config.userContentController.addUserScript(WKUserScript(source: early, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .page))
        if blockAds {
            for script in WebAds.userScripts() { config.userContentController.addUserScript(script) }
        }
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        window = NSWindow(contentRect: NSRect(x: -32000, y: -32000, width: 1280, height: 800), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        super.init()
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces]
        window.contentView = web
        window.setFrameOrigin(NSPoint(x: -32000, y: -32000))
        // in fondo alla pila e senza attivare niente: la finestra esiste per il motore, non per chi guarda
        window.orderBack(nil)
        web.navigationDelegate = self
    }

    // MARK: Navigazione

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let url = webView.url?.absoluteString { chain.append(Probe.short(url)) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishes += 1 }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failures.append(error.localizedDescription); finishes += 1
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failures.append(error.localizedDescription); finishes += 1
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { crashes += 1 }

    /// Carica e aspetta la fine del caricamento (o il tempo massimo).
    func load(_ address: String, timeout: Double = 30) async {
        let before = finishes
        web.load(URLRequest(url: URL(string: address)!))
        _ = await wait(timeout) { self.finishes > before }
    }

    func wait(_ timeout: Double, every: Double = 0.1, _ done: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if await done() { return true }
            try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
        }
        return await done()
    }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    /// Un pezzo di JavaScript nel mondo della pagina; torna sempre una stringa JSON.
    func js(_ body: String, _ arguments: [String: Any] = [:]) async -> [String: Any] {
        do {
            let value = try await web.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
            guard let text = value as? String, let data = text.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ["_raw": String(describing: value)] }
            return object
        } catch {
            return ["_error": "\(error)"]
        }
    }

    static func short(_ url: String) -> String { url.count > 160 ? String(url.prefix(160)) + "…" : url }

    var host: String { web.url?.host ?? "" }

    // MARK: I passi

    func run(video wanted: String?, query: String, dump: URL?, seconds: Double) async {
        facts["userAgentTail"] = WebIdentity.applicationName
        facts["window"] = ["frame": NSStringFromRect(window.frame), "visible": window.isVisible, "key": window.isKeyWindow,
                           "onAScreen": NSScreen.screens.contains { $0.frame.intersects(window.frame) },
                           "appActive": NSApp.isActive]

        // 1. la porta del sito
        var videoID = wanted
        if videoID == nil {
            await load("https://music.youtube.com/")
            await settleConsent()
            guard host == "music.youtube.com" else {
                facts["stoppedAt"] = "home"; facts["finalURL"] = Probe.short(web.url?.absoluteString ?? ""); return
            }
            _ = await wait(15) { (await self.js("return JSON.stringify({ok: typeof ytcfg !== 'undefined' && !!ytcfg.get('INNERTUBE_CONTEXT')})"))["ok"] as? Bool == true }
            var home = await js(Probe.pageFacts)
            home["userAgent"] = (await js("return JSON.stringify({ua: navigator.userAgent})"))["ua"]
            facts["home"] = home
        }

        // 2. la ricerca, fatta dalla pagina come la farebbe il sito
        if videoID == nil {
            let plain = await js(Probe.search, ["query": query, "params": ""])
            var songs: [String: Any] = [:]
            var searchFacts: [String: Any] = ["status": plain["status"] ?? NSNull(), "bytes": (plain["body"] as? String)?.count ?? 0,
                                              "chips": plain["chips"] ?? NSNull()]
            if let dump, let body = plain["body"] as? String { try? body.write(to: dump.appendingPathComponent("search-plain.json"), atomically: true, encoding: .utf8) }
            if let chips = plain["chips"] as? [[String: Any]],
               let chip = chips.first(where: { ($0["id"] as? String) == "Songs" }) ?? chips.first, let params = chip["params"] as? String {
                searchFacts["songsParams"] = params
                await pause(0.6)
                songs = await js(Probe.search, ["query": query, "params": params])
                searchFacts["songsStatus"] = songs["status"] ?? NSNull()
                searchFacts["songsBytes"] = (songs["body"] as? String)?.count ?? 0
                if let dump, let body = songs["body"] as? String { try? body.write(to: dump.appendingPathComponent("search-songs.json"), atomically: true, encoding: .utf8) }
            }
            let rows = (songs["rows"] as? [[String: Any]]) ?? (plain["rows"] as? [[String: Any]]) ?? []
            searchFacts["firstRows"] = Array(rows.prefix(4))
            facts["search"] = searchFacts
            videoID = rows.first?["videoId"] as? String
        }
        guard let videoID else { facts["stoppedAt"] = "search: no video id"; return }
        facts["videoID"] = videoID

        // 3. la pagina del brano
        await load("https://music.youtube.com/watch?v=\(videoID)")
        await settleConsent()
        facts["finalURL"] = Probe.short(web.url?.absoluteString ?? "")
        guard host == "music.youtube.com" else { facts["stoppedAt"] = "watch: left the site"; return }

        let hasVideo = await wait(20) { (await self.js(Probe.pageFacts))["video"] as? Bool == true }
        var first = await js(Probe.pageFacts)
        facts["watchAtLoad"] = first
        guard hasVideo else { facts["stoppedAt"] = "watch: no video element"; return }

        // parte da sola? se dopo qualche secondo è ferma lo si chiede al lettore
        var started = await wait(8, every: 0.25) {
            let f = await self.js(Probe.pageFacts)
            return (f["paused"] as? Bool == false) && ((f["currentTime"] as? Double ?? 0) > 0.05)
        }
        facts["autoplayedByItself"] = started
        if !started {
            _ = await js("var p = document.getElementById('movie_player'); if (p && p.playVideo) p.playVideo(); return JSON.stringify({ok: true})")
            started = await wait(8, every: 0.25) {
                let f = await self.js(Probe.pageFacts)
                return (f["paused"] as? Bool == false) && ((f["currentTime"] as? Double ?? 0) > 0.05)
            }
            facts["playedWhenAsked"] = started
        }
        first = await js(Probe.pageFacts)
        facts["watchWhenStarted"] = first
        if let playability = first["playability"] as? [String: Any], (playability["status"] as? String) != "OK" {
            // il sito rifiuta: ci si ferma qui e si dice che cosa si è visto
            facts["stoppedAt"] = "watch: playability is not OK"
            return
        }

        // una pubblicità? la si lascia passare (muta) e si aspetta il brano
        var adSeen = first["ad"] as? Bool == true
        if adSeen {
            let gone = await wait(45, every: 0.5) { (await self.js(Probe.pageFacts))["ad"] as? Bool != true }
            facts["adEndedWithin45s"] = gone
        }

        // 4. il tempo avanza? otto secondi, muto
        _ = await js("__probe.counters(); return JSON.stringify({ok: true})")
        let a = await js(Probe.pageFacts)
        var adSamples = 0
        let steps = Int(seconds / 0.25)
        for _ in 0..<steps {
            await pause(0.25)
            if (await js("var p = document.getElementById('movie_player'); return JSON.stringify({ad: !!(p && p.classList.contains('ad-showing'))})"))["ad"] as? Bool == true { adSamples += 1 }
        }
        let b = await js(Probe.pageFacts)
        let counters = await js("return JSON.stringify(__probe.counters())")
        adSeen = adSeen || adSamples > 0
        facts["advance"] = ["from": a["currentTime"] ?? NSNull(), "to": b["currentTime"] ?? NSNull(), "wallSeconds": seconds,
                            "timeupdateEvents": counters["timeupdate"] ?? NSNull(), "pageTimerTicks250ms": counters["ticks"] ?? NSNull(),
                            "visibility": b["visibility"] ?? NSNull()]
        facts["adPlayed"] = adSeen
        facts["adSamples"] = adSamples
        facts["duration"] = b["duration"] ?? NSNull()
        facts["watchAfter"] = b

        // 5. Web Audio sull'elemento: arriva qualcosa? e un filtro lo cambia come deve?
        facts["webAudio"] = await webAudio()
        facts["webAudioControl"] = await js("return JSON.stringify(await __probe.control())")
        if let next = option("--then") { facts["inPage"] = await inPage(next) }

        // il riassunto: le risposte alle domande della prova, in poche righe
        let audio = facts["webAudio"] as? [String: Any] ?? [:]
        let control = facts["webAudioControl"] as? [String: Any] ?? [:]
        let moved = ((b["currentTime"] as? Double ?? 0) - (a["currentTime"] as? Double ?? 0))
        facts["summary"] = [
            "consentPageAppeared": (facts["consent"] as? [String: Any])?["appeared"] ?? false,
            "consentSettledBy": (facts["consent"] as? [String: Any])?["settledBy"] ?? NSNull(),
            "playabilityStatus": (b["playability"] as? [String: Any])?["status"] ?? NSNull(),
            "signedIn": b["loggedIn"] ?? NSNull(),
            "playerAndVideoExist": (b["player"] as? Bool == true) && (b["video"] as? Bool == true),
            "secondsAdvancedIn\(Int(seconds))s": (moved * 100).rounded() / 100,
            "anonymousPlaybackWorks": moved > seconds * 0.8 && (b["playability"] as? [String: Any])?["status"] as? String == "OK",
            "startedByItself": facts["autoplayedByItself"] ?? NSNull(),
            "getDuration": b["duration"] ?? NSNull(),
            "adPlayed": adSeen,
            "adsAnnouncedInPlayerData": b["adsAnnounced"] ?? NSNull(),
            "webAudioOnPageElementReceivesAudio": audio["graphReceivesAudio"] ?? NSNull(),
            "webAudioOnAFileElementReceivesAudio": control["fileElementReachesGraph"] ?? NSNull(),
            "elementUsesMediaSource": (b["src"] as? String ?? "").hasPrefix("blob:"),
        ]

        // 6. fine: tutto fermo
        _ = await js("var p = document.getElementById('movie_player'); if (p && p.pauseVideo) p.pauseVideo(); var v = document.querySelector('video'); if (v) v.pause(); return JSON.stringify({ok: true})")
        facts["navigations"] = chain
        if !failures.isEmpty { facts["navigationErrors"] = failures }
        facts["webProcessCrashes"] = crashes
    }

    /// La pagina del consenso: si rifiuta tutto il non essenziale col tasto del sito.
    func settleConsent() async {
        var rounds = 0
        var consent = (facts["consent"] as? [String: Any]) ?? ["appeared": false]
        while host.hasPrefix("consent."), rounds < 2 {
            rounds += 1
            consent["appeared"] = true
            consent["url"] = Probe.short(web.url?.absoluteString ?? "")
            let before = finishes
            let result = await js(Probe.rejectAll)
            consent["forms"] = result["forms"] ?? NSNull()
            consent["settledBy"] = result["how"] ?? NSNull()
            _ = await wait(20) { self.finishes > before && !self.host.hasPrefix("consent.") }
        }
        if host.hasPrefix("consent.") { consent["stuck"] = true }
        // lo stesso avviso può arrivare come finestra dentro la pagina
        if host == "music.youtube.com" {
            let inPage = await js("var d = document.querySelector('ytmusic-consent-bump-v2-renderer, ytd-consent-bump-v2-lightbox, tp-yt-paper-dialog #consent-bump'); return JSON.stringify({there: !!d})")
            consent["inPageDialog"] = inPage["there"] ?? false
        }
        consent["rounds"] = rounds
        facts["consent"] = consent
    }

    /// Un altro brano col `loadVideoById` del lettore, poi pausa, salto e ripresa sull'elemento, poi la fine del brano.
    func inPage(_ next: String) async -> [String: Any] {
        var out: [String: Any] = [:]
        _ = await js("__probe.log(true); return JSON.stringify({ok: true})")
        let t0 = Date()
        _ = await js("document.getElementById('movie_player').loadVideoById({ videoId: id, startSeconds: 30 }); return JSON.stringify({ok: true})", ["id": next])
        let playing = await wait(15, every: 0.05) {
            let f = await self.js("var v = document.querySelector('video'); var p = document.getElementById('movie_player'); return JSON.stringify({t: v.currentTime, paused: v.paused, id: (p.getVideoData() || {}).video_id, ad: p.classList.contains('ad-showing')})")
            return (f["id"] as? String) == next && (f["paused"] as? Bool) == false && (f["t"] as? Double ?? 0) > 30.05
        }
        out["loadVideoByIdToPlayingSeconds"] = playing ? (Date().timeIntervalSince(t0) * 100).rounded() / 100 : NSNull()
        await pause(1.5)
        // pausa, salto e ripresa direttamente sull'elemento: il lettore li segue?
        out["afterElementPause"] = await js("var v = document.querySelector('video'); v.pause(); await new Promise(function (r) { v.addEventListener('pause', r, { once: true }); setTimeout(r, 1500); }); return JSON.stringify({ paused: v.paused, state: document.getElementById('movie_player').getPlayerState() })")
        out["afterElementSeek"] = await js("var v = document.querySelector('video'); var d = v.duration; v.currentTime = d - 3; await new Promise(function (r) { v.addEventListener('seeked', r, { once: true }); setTimeout(r, 4000); }); return JSON.stringify({ t: v.currentTime, duration: d, readyState: v.readyState, playerTime: document.getElementById('movie_player').getCurrentTime() })")
        _ = await js("var v = document.querySelector('video'); v.play(); return JSON.stringify({ok: true})")
        await pause(7)
        out["afterEnd"] = await js(Probe.pageFacts)
        out["events"] = (await js("return JSON.stringify({ log: __probe.log(false) })"))["log"] ?? NSNull()
        return out
    }

    func webAudio() async -> [String: Any] {
        var out: [String: Any] = [:]
        let setup = await js("return JSON.stringify(__probe.audioSetup())")
        out["setup"] = setup
        guard setup["ok"] as? Bool == true else { return out }
        await pause(0.4)

        func level(_ seconds: Double) async -> [String: Any] {
            var rms: [Double] = [], post: [Double] = []
            var bands: [[String: Any]] = []
            var pausedSamples = 0, times: [Double] = []
            let n = Int(seconds / 0.1)
            for _ in 0..<n {
                let s = await js("return JSON.stringify(__probe.sample())")
                if let r = s["rmsPre"] as? Double { rms.append(r) }
                if let r = s["rmsPost"] as? Double { post.append(r) }
                if s["paused"] as? Bool == true { pausedSamples += 1 }
                if let t = s["time"] as? Double { times.append(t) }
                if let b = s["bands"] as? [String: Any] { bands.append(b) }
                await pause(0.1)
            }
            func mean(_ x: [Double]) -> Double { x.isEmpty ? 0 : x.reduce(0, +) / Double(x.count) }
            var result: [String: Any] = ["rmsPre": mean(rms), "rmsPost": mean(post), "samples": rms.count, "maxPre": rms.max() ?? 0,
                                         "pausedSamples": pausedSamples, "elementTimeFrom": times.first ?? -1, "elementTimeTo": times.last ?? -1]
            // la differenza fra dopo e prima del filtro, banda per banda, in dB
            var diff: [String: Double] = [:]
            for key in ["100", "1000", "8000"] {
                let values = bands.compactMap { $0[key] as? Double }.filter { $0.isFinite }
                diff[key] = mean(values)
            }
            result["postMinusPreDB"] = diff
            return result
        }

        // com'è partito (muto, o a un millesimo con --unmuted)
        out[unmuted ? "asStartedUnmutedAtMinus100dB" : "mutedElement"] = await level(0.8)
        // non muto ma a -100 dB: se il grafo non prendesse l'audio, dalle casse non uscirebbe comunque niente che si senta
        _ = await js("__probe.set(0.00001, false); return JSON.stringify({ok: true})")
        await pause(0.3)
        let quiet = await level(1.0)
        out["unmutedAtMinus100dB"] = quiet
        let hears = (quiet["maxPre"] as? Double ?? 0) > 1e-10
        out["graphReceivesAudio"] = hears
        if hears {
            // il grafo ha l'audio e finisce in uno zero: si può dare all'elemento il volume pieno senza che si senta
            _ = await js("__probe.set(1, false); return JSON.stringify({ok: true})")
            await pause(0.3)
            let full = await level(1.0)
            out["volume1"] = full
            let ratio = (full["rmsPre"] as? Double ?? 0) / max(quiet["rmsPre"] as? Double ?? 0, 1e-12)
            out["volumeReachesGraph"] = ratio > 30   // mille volte più forte: il volume dell'elemento entra nel grafo
            // il filtro: campana a 1 kHz, +12 dB
            let expected = await js("return JSON.stringify(__probe.filter(12))")
            await pause(0.5)
            let boosted = await level(1.5)
            out["peaking12dBAt1k"] = ["measured": boosted["postMinusPreDB"] ?? NSNull(), "expected": expected["expected"] ?? NSNull()]
            _ = await js("__probe.filter(0); return JSON.stringify({ok: true})")
        }
        if !unmuted { _ = await js("__probe.set(1, true); return JSON.stringify({ok: true})") } else { _ = await js("__probe.set(0.00001, false); return JSON.stringify({ok: true})") }
        out["contextState"] = (await js("return JSON.stringify(__probe.audioState())"))["state"] ?? NSNull()
        return out
    }

    // MARK: JavaScript

    /// Prima di ogni script della pagina: il volume e il muto dell'elemento li decide la prova, non il lettore.
    static let early = """
    (function () {
      'use strict';
      if (location.hostname !== 'music.youtube.com') return;
      var proto = HTMLMediaElement.prototype;
      var dv = Object.getOwnPropertyDescriptor(proto, 'volume'), dm = Object.getOwnPropertyDescriptor(proto, 'muted');
      var nativePlay = proto.play;
      var asked = new WeakMap();
      var ours = { volume: 1, muted: true };
      var seen = [];
      function note(el) { if (seen.indexOf(el) < 0) seen.push(el); }
      function applyTo(el) {
        var fresh = seen.indexOf(el) < 0;
        note(el); try { dv.set.call(el, ours.volume); dm.set.call(el, ours.muted); } catch (e) {}
        // il grafo agganciato appena l'elemento esiste, prima che carichi qualcosa
        if (fresh && earlyAudio && el instanceof HTMLVideoElement && !ctx) { try { earlyState = build(el); } catch (e) { earlyState = { ok: false, why: String(e) }; } }
      }
      function build(v) {
        var AC = window.AudioContext || window.webkitAudioContext;
        ctx = new AC();
        src = ctx.createMediaElementSource(v);
        pre = ctx.createAnalyser(); pre.fftSize = 8192; pre.smoothingTimeConstant = 0;
        filt = ctx.createBiquadFilter(); filt.type = 'peaking'; filt.frequency.value = 1000; filt.Q.value = 1.414; filt.gain.value = 0;
        post = ctx.createAnalyser(); post.fftSize = 8192; post.smoothingTimeConstant = 0;
        zero = ctx.createGain(); zero.gain.value = 0;
        src.connect(pre); pre.connect(filt); filt.connect(post); post.connect(zero); zero.connect(ctx.destination);
        bufA = new Float32Array(pre.fftSize); bufB = new Float32Array(post.fftSize);
        fA = new Float32Array(pre.frequencyBinCount); fB = new Float32Array(post.frequencyBinCount);
        ctx.resume();
        return { ok: true, state: ctx.state, sampleRate: ctx.sampleRate, baseLatency: ctx.baseLatency || null, channels: src.channelCount, early: true };
      }
      function want(el) { var w = asked.get(el); if (!w) { w = { volume: 1, muted: false }; asked.set(el, w); } return w; }
      Object.defineProperty(proto, 'volume', {
        get: function () { return want(this).volume; },
        set: function (v) { want(this).volume = +v; applyTo(this); }, configurable: true, enumerable: true });
      Object.defineProperty(proto, 'muted', {
        get: function () { return want(this).muted; },
        set: function (v) { want(this).muted = !!v; applyTo(this); }, configurable: true, enumerable: true });
      proto.play = function () { applyTo(this); return nativePlay.apply(this, arguments); };
      new MutationObserver(function (list) {
        for (var i = 0; i < list.length; i++) for (var j = 0; j < list[i].addedNodes.length; j++) {
          var n = list[i].addedNodes[j];
          if (n instanceof HTMLMediaElement) applyTo(n);
          else if (n.querySelectorAll) { var all = n.querySelectorAll('video, audio'); for (var k = 0; k < all.length; k++) applyTo(all[k]); }
        }
      }).observe(document, { childList: true, subtree: true });
      ['loadstart', 'play', 'playing'].forEach(function (t) {
        document.addEventListener(t, function (e) { if (e.target instanceof HTMLMediaElement) applyTo(e.target); }, true);
      });

      var earlyAudio = /*EARLY_AUDIO*/false, earlyState = null;
      var logging = false, events = [], t0 = 0;
      ['loadstart', 'emptied', 'durationchange', 'loadedmetadata', 'canplay', 'play', 'playing', 'pause', 'waiting', 'seeking', 'seeked', 'ended', 'error', 'ratechange', 'stalled'].forEach(function (t) {
        document.addEventListener(t, function (e) {
          if (!logging || !(e.target instanceof HTMLMediaElement)) return;
          var p = document.getElementById('movie_player');
          events.push([Math.round(performance.now() - t0), t, Math.round(e.target.currentTime * 100) / 100, p && p.getVideoData ? (p.getVideoData() || {}).video_id : null,
                       p ? p.classList.contains('ad-showing') : null, p && p.getPlayerState ? p.getPlayerState() : null]);
        }, true);
      });
      var count = { timeupdate: 0, ticks: 0 }, ticking = false;
      document.addEventListener('timeupdate', function () { count.timeupdate++; }, true);
      var ctx, src, pre, filt, post, zero, bufA, bufB, fA, fB;
      function video() { var p = document.getElementById('movie_player'); return (p && p.querySelector('video')) || document.querySelector('video'); }
      function rms(buf) { var s = 0; for (var i = 0; i < buf.length; i++) s += buf[i] * buf[i]; return Math.sqrt(s / buf.length); }
      function band(f, lo, hi) {
        var hz = ctx.sampleRate / 2 / f.length, s = 0, n = 0;
        for (var i = Math.floor(lo / hz); i <= Math.ceil(hi / hz) && i < f.length; i++) { s += Math.pow(10, f[i] / 10); n++; }
        return n ? 10 * Math.log10(s / n) : -Infinity;
      }
      Object.defineProperty(window, '__probe', { enumerable: false, configurable: true, value: {
        set: function (volume, muted) { ours.volume = volume; ours.muted = muted; seen.forEach(applyTo); var v = video(); if (v) applyTo(v); },
        real: function (el) { return { volume: dv.get.call(el), muted: dm.get.call(el) }; },
        counters: function () {
          if (!ticking) { ticking = true; setInterval(function () { count.ticks++; }, 250); }
          var c = { timeupdate: count.timeupdate, ticks: count.ticks }; count.timeupdate = 0; count.ticks = 0; return c;
        },
        audioSetup: function () {
          try {
            if (ctx) { ctx.resume(); earlyState.stateNow = ctx.state; return earlyState; }
            var v = video(); if (!v) return { ok: false, why: 'no video' };
            return build(v);
          } catch (e) { return { ok: false, why: String(e) }; }
        },
        audioState: function () { return { state: ctx ? ctx.state : 'none' }; },
        log: function (on) { if (on) { events = []; t0 = performance.now(); logging = true; return []; } logging = false; return events; },
        // il controllo: lo stesso grafo su un oscillatore e su un elemento audio normale (un file, non MediaSource),
        // piano e dentro uno zero. Dice se il metodo di misura funziona in questa vista.
        control: async function () {
          var out = {};
          try {
            var AC = window.AudioContext || window.webkitAudioContext;
            var c = new AC(); await c.resume();
            var z = c.createGain(); z.gain.value = 0; z.connect(c.destination);
            function meter() { var a = c.createAnalyser(); a.fftSize = 8192; a.smoothingTimeConstant = 0; return a; }
            function level(a) { var b = new Float32Array(a.fftSize); a.getFloatTimeDomainData(b); return rms(b); }
            function bandOf(a, lo, hi) { var f = new Float32Array(a.frequencyBinCount); a.getFloatFrequencyData(f);
              var hz = c.sampleRate / 2 / f.length, s = 0, n = 0;
              for (var i = Math.floor(lo / hz); i <= Math.ceil(hi / hz) && i < f.length; i++) { s += Math.pow(10, f[i] / 10); n++; }
              return 10 * Math.log10(s / n); }
            function wait(ms) { return new Promise(function (r) { var end = c.currentTime + ms / 1000; (function spin() { if (c.currentTime >= end) r(); else Promise.resolve().then(function () { setTimeout(spin, 0); }); })(); }); }
            out.state = c.state;
            // 1. un oscillatore
            var osc = c.createOscillator(); osc.frequency.value = 1000; var g = c.createGain(); g.gain.value = 0.05; var m0 = meter();
            osc.connect(g); g.connect(m0); m0.connect(z); osc.start();
            await wait(400);
            out.oscillatorRms = level(m0); osc.stop();
            // 2. un file audio vero: tre toni (100 Hz, 1 kHz, 8 kHz) a -26 dB, in un WAV fatto qui, suonato a -100 dB
            var rate = 44100, n = rate * 4, buf = new ArrayBuffer(44 + n * 2), dv2 = new DataView(buf);
            function str(o, t) { for (var i = 0; i < t.length; i++) dv2.setUint8(o + i, t.charCodeAt(i)); }
            str(0, 'RIFF'); dv2.setUint32(4, 36 + n * 2, true); str(8, 'WAVE'); str(12, 'fmt '); dv2.setUint32(16, 16, true); dv2.setUint16(20, 1, true);
            dv2.setUint16(22, 1, true); dv2.setUint32(24, rate, true); dv2.setUint32(28, rate * 2, true); dv2.setUint16(32, 2, true); dv2.setUint16(34, 16, true);
            str(36, 'data'); dv2.setUint32(40, n * 2, true);
            for (var i = 0; i < n; i++) { var t = i / rate; var x = 0.05 * (Math.sin(2 * Math.PI * 100 * t) + Math.sin(2 * Math.PI * 1000 * t) + Math.sin(2 * Math.PI * 8000 * t)) / 3;
              dv2.setInt16(44 + i * 2, Math.round(x * 32767), true); }
            var a = document.createElement('audio');
            dv.set.call(a, 0.00001); dm.set.call(a, false);
            a.src = URL.createObjectURL(new Blob([buf], { type: 'audio/wav' })); a.loop = true;
            var s = c.createMediaElementSource(a), before = meter(), f = c.createBiquadFilter(), after = meter();
            f.type = 'peaking'; f.frequency.value = 1000; f.Q.value = 1.414; f.gain.value = 0;
            s.connect(before); before.connect(f); f.connect(after); after.connect(z);
            out.play = {};
            try { await nativePlay.call(a); out.play.detachedUnmuted = 'ok'; } catch (e) { out.play.detachedUnmuted = String(e).slice(0, 60); }
            if (a.paused) { document.body.appendChild(a); try { await nativePlay.call(a); out.play.inDocumentUnmuted = 'ok'; } catch (e) { out.play.inDocumentUnmuted = String(e).slice(0, 60); } }
            if (a.paused) { dm.set.call(a, true); try { await nativePlay.call(a); out.play.muted = 'ok'; } catch (e) { out.play.muted = String(e).slice(0, 60); } }
            out.play.mutedNow = dm.get.call(a);
            await wait(700);
            out.fileElementRmsQuiet = level(before);
            out.fileElementReachesGraph = out.fileElementRmsQuiet > 1e-10;
            if (out.fileElementReachesGraph) {
              dv.set.call(a, 0.0005); await wait(500);
              out.fileElementRmsFiftyTimesLouder = level(before);
              out.elementVolumeChangesGraphLevel = out.fileElementRmsFiftyTimesLouder / out.fileElementRmsQuiet > 5;
              f.gain.value = 12; await wait(600);
              var fr = new Float32Array([100, 1000, 8000]), mg = new Float32Array(3), ph = new Float32Array(3); f.getFrequencyResponse(fr, mg, ph);
              out.peaking = { measured: { '100': bandOf(after, 90, 110) - bandOf(before, 90, 110), '1000': bandOf(after, 950, 1050) - bandOf(before, 950, 1050), '8000': bandOf(after, 7800, 8200) - bandOf(before, 7800, 8200) },
                              expected: { '100': 20 * Math.log10(mg[0]), '1000': 20 * Math.log10(mg[1]), '8000': 20 * Math.log10(mg[2]) } };
            }
            a.pause(); URL.revokeObjectURL(a.src); a.removeAttribute('src'); a.load(); if (a.parentNode) a.parentNode.removeChild(a);
            await c.close();
          } catch (e) { out.error = String(e); }
          return out;
        },
        sample: function () {
          pre.getFloatTimeDomainData(bufA); post.getFloatTimeDomainData(bufB);
          pre.getFloatFrequencyData(fA); post.getFloatFrequencyData(fB);
          var el = video();
          return { rmsPre: rms(bufA), rmsPost: rms(bufB), state: ctx.state, paused: el ? el.paused : null, time: el ? el.currentTime : null,
                   bands: { '100': band(fB, 70, 140) - band(fA, 70, 140), '1000': band(fB, 900, 1100) - band(fA, 900, 1100),
                            '8000': band(fB, 6000, 10000) - band(fA, 6000, 10000) } };
        },
        filter: function (db) {
          filt.gain.value = db;
          var f = new Float32Array([100, 1000, 8000]), m = new Float32Array(3), p = new Float32Array(3);
          filt.getFrequencyResponse(f, m, p);
          return { expected: { '100': 20 * Math.log10(m[0]), '1000': 20 * Math.log10(m[1]), '8000': 20 * Math.log10(m[2]) } };
        }
      } });
    })();
    """

    static let pageFacts = """
    var out = { href: location.href.slice(0, 160), visibility: document.visibilityState };
    try {
      out.ytcfg = typeof ytcfg !== 'undefined';
      if (out.ytcfg) { out.loggedIn = !!ytcfg.get('LOGGED_IN'); out.gl = ytcfg.get('GL') || null; out.hl = ytcfg.get('HL') || null;
        var c = (ytcfg.get('INNERTUBE_CONTEXT') || {}).client || {}; out.client = (c.clientName || '') + ' ' + (c.clientVersion || ''); }
      var p = document.getElementById('movie_player');
      var v = (p && p.querySelector('video')) || document.querySelector('video');
      out.player = !!p; out.playerApi = !!(p && typeof p.loadVideoById === 'function'); out.video = !!v;
      out.mediaElements = document.querySelectorAll('video, audio').length;
      if (p && p.getPlayerState) out.state = p.getPlayerState();
      if (p && p.getDuration) out.duration = p.getDuration();
      if (p) out.ad = p.classList.contains('ad-showing');
      if (v) { out.currentTime = v.currentTime; out.paused = v.paused; out.readyState = v.readyState; out.src = (v.currentSrc || v.src || '').slice(0, 12);
               out.real = window.__probe ? __probe.real(v) : null; out.elementDuration = isFinite(v.duration) ? v.duration : null; }
      if (p && p.getVideoData) { var d = p.getVideoData() || {}; out.videoData = { id: d.video_id || null, title: d.title || null, author: d.author || null }; }
      if (p && p.getPlayerResponse) {
        var r = p.getPlayerResponse() || {};
        var s = r.playabilityStatus || {};
        out.playability = { status: s.status || null, reason: s.reason || null };
        var a = (r.playerConfig || {}).audioConfig || {};
        out.loudnessDb = typeof a.loudnessDb === 'number' ? a.loudnessDb : null;
        out.perceptualLoudnessDb = typeof a.perceptualLoudnessDb === 'number' ? a.perceptualLoudnessDb : null;
        out.adsAnnounced = !!(r.adPlacements || r.playerAds || r.adSlots);
        out.musicVideoType = (r.videoDetails || {}).musicVideoType || null;
      }
      var e = document.querySelector('.ytp-error, ytmusic-player-error-message-renderer, yt-player-error-message-renderer');
      if (e && e.offsetParent !== null) out.errorText = (e.innerText || '').slice(0, 200);
      var link = document.querySelector('a.sign-in-link, a[href*="ServiceLogin"]');
      if (link) out.signInLink = link.href.slice(0, 300);
      out.title = document.title.slice(0, 80);
    } catch (err) { out.error = String(err); }
    return JSON.stringify(out);
    """

    static let rejectAll = """
    var forms = Array.prototype.slice.call(document.querySelectorAll('form'));
    var seen = forms.map(function (f) {
      var o = { action: (f.getAttribute('action') || '').slice(0, 60), button: ((f.querySelector('button, input[type=submit]') || {}).innerText || '').trim().slice(0, 40) };
      Array.prototype.forEach.call(f.querySelectorAll('input[type=hidden]'), function (i) { if (/^set_/.test(i.name)) o[i.name] = i.value; });
      return o;
    });
    var how = null;
    var f = forms.find(function (f) { var i = f.querySelector('input[name="set_eom"]'); return i && i.value === 'true'; });
    if (f) {
      var b = f.querySelector('button, input[type=submit]');
      if (b) { b.click(); how = 'clicked the page own reject button (form with set_eom=true)'; } else { f.submit(); how = 'submitted the page own reject form'; }
    } else {
      var words = ['reject all', 'rifiuta tutto', 'tout refuser', 'alle ablehnen', 'rechazar todo', 'rejeitar tudo', 'alles afwijzen'];
      var all = Array.prototype.slice.call(document.querySelectorAll('button, [role=button]'));
      var hit = all.find(function (b) { var t = ((b.innerText || '') + ' ' + (b.getAttribute('aria-label') || '')).toLowerCase(); return words.some(function (w) { return t.indexOf(w) >= 0; }); });
      if (hit) { hit.click(); how = 'clicked the button labelled reject all'; }
    }
    return JSON.stringify({ how: how, forms: seen });
    """

    static let search = """
    var body = { context: ytcfg.get('INNERTUBE_CONTEXT'), query: query };
    if (params) body.params = params;
    var r = await fetch('/youtubei/v1/search?prettyPrint=false', { method: 'POST', credentials: 'include',
      headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
    var text = await r.text();
    var out = { status: r.status, body: text, chips: [], rows: [] };
    try {
      var j = JSON.parse(text);
      var tabs = (((j.contents || {}).tabbedSearchResultsRenderer || {}).tabs || []);
      var section = ((tabs[0] || {}).tabRenderer || {}).content || {};
      var list = (section.sectionListRenderer || {});
      var chips = ((list.header || {}).chipCloudRenderer || {}).chips || [];
      out.chips = chips.map(function (c) { var r = c.chipCloudChipRenderer || {};
        return { id: r.uniqueId || null, text: (((r.text || {}).runs || [])[0] || {}).text || null,
                 params: (((r.navigationEndpoint || {}).searchEndpoint || {}).params) || null }; });
      (list.contents || []).forEach(function (s) {
        var shelf = s.musicShelfRenderer; if (!shelf) return;
        (shelf.contents || []).forEach(function (it) {
          var row = it.musicResponsiveListItemRenderer; if (!row) return;
          var cols = (row.flexColumns || []).map(function (c) { return (((c.musicResponsiveListItemFlexColumnRenderer || {}).text || {}).runs || []).map(function (x) { return x.text; }).join(''); });
          out.rows.push({ videoId: (row.playlistItemData || {}).videoId || null, columns: cols });
        });
      });
    } catch (e) { out.parseError = String(e); }
    return JSON.stringify(out);
    """
}

// MARK: Avvio

let arguments = CommandLine.arguments
@MainActor func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

let app = NSApplication.shared
// niente icona nel Dock, niente attivazione
app.setActivationPolicy(.accessory)

let probe = Probe(blockAds: arguments.contains("--block-ads"), earlyAudio: arguments.contains("--early-audio"),
                  unmuted: arguments.contains("--unmuted"))
let started = Date()

@MainActor func finish(_ code: Int32) -> Never {
    probe.facts["elapsedSeconds"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
    probe.facts["appActiveAtEnd"] = NSApp.isActive
    if let data = try? JSONSerialization.data(withJSONObject: probe.facts, options: [.prettyPrinted, .sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
    probe.web.stopLoading()
    probe.window.orderOut(nil)
    exit(code)
}

// il tempo massimo: qualunque cosa succeda il processo esce
DispatchQueue.main.asyncAfter(deadline: .now() + (arguments.contains("--engine") || arguments.contains("--engine-fail") ? 240 : 150)) {
    MainActor.assumeIsolated {
        probe.facts["timedOut"] = true
        finish(2)
    }
}

Task { @MainActor in
    if arguments.contains("--engine-fail") {
        probe.facts = await EngineCheck.runFailure(videos: [option("--video") ?? "BSTsnWoslP4", "xQQxllqJXLc"])
        finish(0)
    }
    if arguments.contains("--engine-single") {
        // lo stesso giro con una piastra sola, come su iPhone: niente dissolvenza, il brano dopo nella stessa pagina
        probe.facts = await EngineCheck.run(videos: [option("--video") ?? "BSTsnWoslP4", "xQQxllqJXLc", "BaxnrepwXck", "Kr4EQDVETuA", "fJ9rUzIMcZQ"], singleDeck: true)
        finish(0)
    }
    if arguments.contains("--engine") {
        // il motore intero: i comandi che le pagine girano all'app attorno ai passaggi da un brano all'altro
        probe.facts = await EngineCheck.run(videos: [option("--video") ?? "BSTsnWoslP4", "xQQxllqJXLc", "BaxnrepwXck", "Kr4EQDVETuA", "fJ9rUzIMcZQ"])
        finish(0)
    }
    if arguments.contains("--deck") {
        // la piastra della libreria al posto della pagina nuda
        probe.facts = await DeckCheck.run(first: option("--video") ?? "BSTsnWoslP4", second: option("--then") ?? "xQQxllqJXLc",
                                          more: ["BaxnrepwXck", "Kr4EQDVETuA"], blockAds: !arguments.contains("--ads"),
                                          cold: arguments.contains("--cold"))
        finish(0)
    }
    await probe.run(video: option("--video"), query: option("--query") ?? "Queen Bohemian Rhapsody",
                    dump: option("--dump").map { URL(fileURLWithPath: $0) }, seconds: Double(option("--seconds") ?? "8") ?? 8)
    finish(0)
}

app.run()
#else
print("webcheck gira solo su macOS")
#endif
