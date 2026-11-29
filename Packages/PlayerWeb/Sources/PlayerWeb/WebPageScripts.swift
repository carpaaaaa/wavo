import Foundation

/// I pezzi di JavaScript che il nativo fa girare nel mondo della pagina: lì vivono le funzioni del lettore del sito
/// (`loadVideoById`, `playVideo`…) e la sua configurazione (`ytcfg`). Ognuno torna una stringa JSON.
enum WebPageScripts {
    /// Che cosa c'è nella pagina: se il sito è pronto, se c'è il lettore, che video ha, se lo lascia suonare.
    static let info = """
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
    """

    /// L'ultima volta che qualcuno ha usato il computer, scritta dove il sito tiene la sua (`_lact`, vedi `WebPresence`).
    /// `idle` sono i millisecondi da allora; -1 non tocca niente. Mai all'indietro, e solo dopo che il sito l'ha
    /// preparata (prima, la pagina non metterebbe i suoi ascoltatori di tastiera e mouse).
    static let presence = """
    if (idle >= 0 && typeof window._lact === 'number') { var seen = Date.now() - idle; if (seen > window._lact) window._lact = seen; }
    """

    /// La presenza da sola, mentre il brano suona.
    static let notePresence = presence + """

    return JSON.stringify({ ok: true });
    """

    /// Un brano col lettore del sito: `cue` vero lo mette solo in attesa, senza caricare l'audio. La presenza va
    /// prima, nello stesso giro: il sito la legge quando chiede il brano.
    static let load = presence + """

    var p = document.getElementById('movie_player');
    if (!p || typeof p.loadVideoById !== 'function') return JSON.stringify({ ok: false, why: 'no-player' });
    try {
      if (cue && typeof p.cueVideoById === 'function') p.cueVideoById({ videoId: id, startSeconds: start });
      else p.loadVideoById({ videoId: id, startSeconds: start });
      return JSON.stringify({ ok: true });
    } catch (e) { return JSON.stringify({ ok: false, why: String(e) }); }
    """

    /// Titolo, artista e copertina per il sistema (`guard.js`): `meta` nullo li toglie.
    static let setMetadata = """
    if (typeof window.__wavoMeta !== 'function') return JSON.stringify({ ok: false });
    window.__wavoMeta(meta);
    return JSON.stringify({ ok: true });
    """

    static let play = presence + """

    var p = document.getElementById('movie_player');
    if (!p || typeof p.playVideo !== 'function') return JSON.stringify({ ok: false });
    p.playVideo();
    return JSON.stringify({ ok: true });
    """

    static let pause = """
    var p = document.getElementById('movie_player');
    if (!p || typeof p.pauseVideo !== 'function') return JSON.stringify({ ok: false });
    p.pauseVideo();
    return JSON.stringify({ ok: true });
    """

    static let seek = """
    var p = document.getElementById('movie_player');
    if (!p || typeof p.seekTo !== 'function') return JSON.stringify({ ok: false });
    p.seekTo(seconds, true);
    return JSON.stringify({ ok: true });
    """

    /// Fermo del tutto: il lettore smette anche di scaricare.
    static let stop = """
    var p = document.getElementById('movie_player');
    if (!p) return JSON.stringify({ ok: false });
    try { if (typeof p.pauseVideo === 'function') p.pauseVideo(); if (typeof p.stopVideo === 'function') p.stopVideo(); } catch (e) {}
    return JSON.stringify({ ok: true });
    """

    /// La ricerca, fatta dalla pagina come la fa il sito: stessa porta, stessa configurazione, stessi cookie.
    static let search = """
    if (typeof ytcfg === 'undefined' || !ytcfg.get('INNERTUBE_CONTEXT')) return JSON.stringify({ status: 0, error: 'not-ready' });
    var body = { context: ytcfg.get('INNERTUBE_CONTEXT'), query: query };
    if (params) body.params = params;
    try {
      var r = await fetch('/youtubei/v1/search?prettyPrint=false', { method: 'POST', credentials: 'include',
        headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
      var text = await r.text();
      return JSON.stringify({ status: r.status, body: text });
    } catch (e) { return JSON.stringify({ status: 0, error: String(e) }); }
    """
    /// Una pagina della libreria di chi ha fatto l'accesso (le playlist, i brani di una playlist, «Liked music»),
    /// chiesta dalla pagina come la chiede il sito: stessa porta, stessa configurazione, stessi cookie, e la firma
    /// `SAPISIDHASH` che il sito mette alle sue richieste fatte con l'accesso. Solo lettura.
    static let browse = """
    if (typeof ytcfg === 'undefined' || !ytcfg.get('INNERTUBE_CONTEXT')) return JSON.stringify({ status: 0, error: 'not-ready' });
    if (!ytcfg.get('LOGGED_IN')) return JSON.stringify({ status: 401, error: 'signed-out' });
    var body = { context: ytcfg.get('INNERTUBE_CONTEXT') };
    if (browseId) body.browseId = browseId;
    if (continuation) body.continuation = continuation;
    var headers = { 'content-type': 'application/json', 'x-origin': location.origin,
      'x-goog-authuser': String(ytcfg.get('SESSION_INDEX') || 0) };
    try {
      var match = document.cookie.match(/(?:^|;\\s*)SAPISID=([^;]+)/) || document.cookie.match(/(?:^|;\\s*)__Secure-3PAPISID=([^;]+)/);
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
    """
}


/// Quello che `WebPageScripts.info` racconta.
struct WebPageInfo: Decodable, Sendable, Equatable {
    var ready: Bool = false
    var loggedIn: Bool?
    var gl: String?
    var player: Bool?
    var api: Bool?
    var state: Int?
    var videoId: String?
    var responseVideoId: String?
    var duration: Double?
    var status: String?
    var reason: String?
    var subreason: String?
    var enforcement: Bool?
    var ageGate: Bool?
    var loudnessDb: Double?
    var adsAnnounced: Bool?
    var inCountry: Bool?
    var youThere: Bool?
    var error: String?

    /// Lo stato di riproducibilità vale per questo video? La risposta del lettore può essere ancora quella del brano prima.
    func speaks(of videoID: String) -> Bool {
        if let responseVideoId { return responseVideoId == videoID }
        return videoId == videoID && status != nil
    }

    /// Perché il sito non lo fa suonare; `nil` se lo fa suonare o non si sa ancora.
    var block: WebBlockReason? {
        guard let status, status != "OK" else { return nil }
        return WebPageInfo.classify(status: status, reason: reason, subreason: subreason, ageGate: ageGate ?? false,
                                    enforcement: enforcement ?? false, inCountry: inCountry)
    }

    /// Dallo stato che il sito dà al motivo che si dice all'app. Le parole del sito cambiano con la lingua: si guarda
    /// prima la struttura, e solo dopo qualche parola che resta uguale in molte lingue.
    static func classify(status: String, reason: String?, subreason: String?, ageGate: Bool, enforcement: Bool, inCountry: Bool?) -> WebBlockReason {
        let words = [reason, subreason].compactMap { $0 }.filter { !$0.isEmpty }
        let message = words.isEmpty ? nil : words.joined(separator: " ")
        let lower = (message ?? "").lowercased()
        if enforcement { return WebBlockReason(.adBlockerRefused, message: message) }
        switch status {
        case "LOGIN_REQUIRED":
            if ageGate { return WebBlockReason(.ageGate, message: message) }
            if lower.contains("bot") { return WebBlockReason(.botCheck, message: message) }
            return WebBlockReason(.signInRequired, message: message)
        case "AGE_VERIFICATION_REQUIRED", "AGE_CHECK_REQUIRED", "CONTENT_CHECK_REQUIRED":
            return WebBlockReason(.ageGate, message: message)
        case "UNPLAYABLE":
            if inCountry == false { return WebBlockReason(.regionBlocked, message: message) }
            if ["country", "paese", "pays", "land", "país", "region"].contains(where: { lower.contains($0) }) {
                return WebBlockReason(.regionBlocked, message: message)
            }
            return WebBlockReason(.unavailable, message: message)
        default:
            return WebBlockReason(.unavailable, message: message)
        }
    }
}
