// Gli occhi e le mani di una piastra dentro la pagina. Gira nel nostro mondo: la pagina non lo vede.
//
// Guarda l'elemento video del lettore del sito e racconta al codice nativo che cosa fa (parte, si ferma, carica,
// finisce, a che punto è), tiene chiuso l'audio quando non si è chiesto di suonare, e sulla pagina del consenso
// rifiuta tutto il non essenziale col tasto del sito. I comandi al lettore (carica, suona, salta) li dà il nativo
// nel mondo della pagina, perché le funzioni del lettore vivono lì.
(function () {
  'use strict';
  if (window.__deck) return;
  var host = location.hostname;

  function post(message) {
    try { window.webkit.messageHandlers.deck.postMessage(JSON.stringify(message)); } catch (e) {}
  }

  // MARK: la pagina del consenso
  if (/^consent\./.test(host)) {
    var tried = false;
    var reject = function () {
      if (tried) return;
      var forms = Array.prototype.slice.call(document.querySelectorAll('form'));
      // il modulo «rifiuta tutto» è quello che manda set_eom=true: non dipende dalla lingua
      var form = forms.filter(function (f) { var i = f.querySelector('input[name="set_eom"]'); return i && i.value === 'true'; })[0];
      var how = null;
      if (form) {
        var button = form.querySelector('button, input[type=submit]');
        tried = true;
        if (button) { button.click(); how = 'reject-button'; } else { form.submit(); how = 'reject-form'; }
      } else if (document.readyState !== 'loading') {
        var words = ['reject all', 'rifiuta tutto', 'tout refuser', 'alle ablehnen', 'rechazar todo', 'rejeitar tudo', 'alles afwijzen', 'odrzuć wszystko'];
        var buttons = Array.prototype.slice.call(document.querySelectorAll('button, [role=button]'));
        var hit = buttons.filter(function (b) {
          var text = ((b.innerText || '') + ' ' + (b.getAttribute('aria-label') || '')).toLowerCase();
          return words.some(function (w) { return text.indexOf(w) >= 0; });
        })[0];
        if (hit) { tried = true; hit.click(); how = 'reject-label'; }
      }
      if (how) post({ type: 'consent', how: how });
      else if (document.readyState === 'complete') { tried = true; post({ type: 'consent', how: null }); }
    };
    document.addEventListener('DOMContentLoaded', reject);
    window.addEventListener('load', reject);
    if (document.readyState !== 'loading') reject();
    return;
  }

  if (host !== 'music.youtube.com') { post({ type: 'elsewhere', host: host }); return; }

  // MARK: la pagina del lettore

  // i comandi del sistema che la pagina ha ricevuto al posto dell'app (vedi guard.js): vanno al nativo, anche da una
  // piastra ferma, perché decide l'app che cosa suonare
  document.addEventListener('__wavoremote', function (event) {
    var what = typeof event.detail === 'string' ? event.detail : '';
    if (what) post({ type: 'remote', what: what.slice(0, 40) });
  });

  var sound = window.__sound;
  var soundMode = (window.__deckConfig || {}).sound === 'graph' ? 'graph' : 'volume';
  var video = null, player = null, classWatch = null;
  // che cosa si vuole: `playing` dice se deve suonare; quando è falso tutto quello che parte viene fermato
  // `stale` è vero fra un comando di caricamento e il momento in cui l'elemento lascia il brano di prima:
  // in quel tratto quello che l'elemento dice riguarda ancora il brano vecchio, e non si riferisce né si fa sentire
  var want = { token: 0, playing: false, stale: false };
  var ad = false;

  function inPlayer(element) {
    return element instanceof HTMLVideoElement && !!element.closest('#movie_player');
  }

  function adShowing() { return !!player && player.classList.contains('ad-showing'); }

  function buffered(element) {
    try {
      var t = element.currentTime, ranges = element.buffered;
      for (var i = 0; i < ranges.length; i++) if (ranges.start(i) <= t + 0.05 && ranges.end(i) >= t) return ranges.end(i) - t;
    } catch (e) {}
    return 0;
  }

  function time(why) {
    if (!video || want.stale) return;
    var d = video.duration;
    post({ type: 'time', why: why, token: want.token, t: video.currentTime, d: isFinite(d) ? d : 0, paused: video.paused, ended: video.ended,
           rate: video.playbackRate, ready: video.readyState, ahead: buffered(video), ad: ad, at: Date.now() });
  }

  function state(name) {
    if (want.stale) return;
    post({ type: 'state', state: name, token: want.token, ad: ad, at: Date.now() }); time(name);
  }

  // l'elemento ha lasciato il brano di prima: da qui in poi parla di quello nuovo
  function fresh() {
    if (want.stale) { want.stale = false; try { sound.hold(!want.playing); } catch (e) {} }
    renew();
    post({ type: 'loadstart', token: want.token });
  }

  // a ogni passo del caricamento il volume si riscrive: il lettore del motore è nuovo a ogni brano
  function renew() { try { sound.reassert(); } catch (e) {} }

  function attach(element) {
    if (video === element) return;
    video = element;
    try { soundMode = sound.attach(element, soundMode); } catch (e) {}
    post({ type: 'element', sound: soundMode });
  }

  function watchAd() {
    var now = adShowing();
    if (now === ad) return;
    ad = now;
    post({ type: 'ad', showing: ad, token: want.token });
    if (video && !video.paused) state(ad ? 'ad' : 'playing');
  }

  function find() {
    var p = document.getElementById('movie_player');
    if (p && p !== player) {
      player = p;
      if (classWatch) classWatch.disconnect();
      classWatch = new MutationObserver(watchAd);
      classWatch.observe(p, { attributes: true, attributeFilter: ['class'] });
      watchAd();
    }
    var v = p ? p.querySelector('video') : null;
    if (v) attach(v);
    return !!v;
  }

  // il lettore nasce dopo: si guarda il documento finché c'è, poi ogni tanto (il sito può rifare l'elemento)
  new MutationObserver(function () { if (!video || !video.isConnected || !player || !player.isConnected) find(); })
    .observe(document, { childList: true, subtree: true });

  function on(type, handler) {
    document.addEventListener(type, function (event) {
      if (!inPlayer(event.target)) return;
      if (event.target !== video) { find(); if (event.target !== video) attach(event.target); }
      watchAd();
      handler(event.target);
    }, true);
  }

  on('loadstart', fresh);
  on('emptied', fresh);
  on('loadedmetadata', function () { renew(); post({ type: 'meta', token: want.token }); time('meta'); });
  on('durationchange', function () { time('duration'); });
  on('canplay', function () { renew(); time('canplay'); });
  on('playing', function (v) {
    renew();
    // non voluto: lo si ferma appena parte. L'audio è già chiuso, e intanto il brano si è caricato: così una
    // piastra preparata ha i primi secondi pronti e riparte subito.
    if (!want.playing) { try { v.pause(); } catch (e) {} return; }
    state(ad ? 'ad' : 'playing');
  });
  on('pause', function (v) {
    // la pausa che precede la fine non è una pausa
    if (v.ended || (isFinite(v.duration) && v.duration > 0 && v.currentTime >= v.duration - 0.25)) return;
    state('paused');
  });
  on('waiting', function () { if (want.playing) state('buffering'); });
  on('stalled', function (v) { if (want.playing && v.readyState < 3) state('buffering'); });
  on('seeking', function () { time('seeking'); });
  on('seeked', function () { time('seeked'); });
  on('ratechange', function () { time('rate'); });
  on('timeupdate', function () { time('tick'); });
  on('ended', function () {
    // la fine di una pubblicità non è la fine del brano
    if (ad) return;
    // da qui in poi niente deve suonare da solo: se il sito attacca un altro brano, resta chiuso e fermo
    want.playing = false;
    try { sound.hold(true); } catch (e) {}
    state('ended');
  });
  on('error', function (v) {
    var code = v.error ? v.error.code : 0;
    post({ type: 'error', token: want.token, code: code, message: v.error && v.error.message ? String(v.error.message).slice(0, 200) : '' });
  });

  window.__deck = {
    // che cosa si vuole adesso. `playing` falso chiude l'audio e ferma quello che suona. `loading` vero dice che
    // sta per arrivare un brano nuovo: quello di prima si ferma e tace subito, falso che non ne arriva nessuno.
    want: function (token, playing, loading) {
      want.token = token; want.playing = !!playing;
      if (loading === true) want.stale = true; else if (loading === false) want.stale = false;
      find();
      var closed = !playing || want.stale;
      try { sound.hold(closed); } catch (e) {}
      if (closed && video && !video.paused) { try { video.pause(); } catch (e) {} }
      return !!video;
    },
    // la strada del suono, decisa dal nativo prima che l'elemento nasca
    sound: function (mode) { soundMode = mode === 'graph' ? 'graph' : 'volume'; if (video) { try { soundMode = sound.attach(video, soundMode); } catch (e) {} } return soundMode; },
    // salto e ripresa fatti sull'elemento, quando il lettore non risponde
    seek: function (seconds) { if (!video) return false; try { video.currentTime = seconds; return true; } catch (e) { return false; } },
    status: function () {
      find();
      return { element: !!video, player: !!player, ad: ad, token: want.token, playing: want.playing,
               paused: video ? video.paused : null, t: video ? video.currentTime : null, d: video && isFinite(video.duration) ? video.duration : 0,
               ready: video ? video.readyState : 0, ahead: video ? buffered(video) : 0, muted: video ? video.muted : null, rate: video ? video.playbackRate : null,
               visibility: document.visibilityState, sound: sound ? sound.snapshot() : null };
    },
    report: function () { time('asked'); }
  };

  find();
  document.addEventListener('DOMContentLoaded', function () { find(); post({ type: 'page', ready: true }); });
})();
