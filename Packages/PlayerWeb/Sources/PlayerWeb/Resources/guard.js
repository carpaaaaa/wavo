// Nel mondo della pagina, prima di ogni suo script: volume e muto dell'elemento li decide la piastra, non il lettore.
//
// Il lettore del sito scrive il volume dell'elemento a ogni brano (il suo cursore, e il suo livellamento: abbassa i
// brani forti). Qui quelle scritture si ricordano e basta: il lettore rilegge ciò che ha scritto e resta coerente,
// ma il volume vero lo scrive solo il nostro mondo, che ha i suoi oggetti e non passa di qui. Così dissolvenze e
// volume percepito hanno una sola mano.
(function () {
  'use strict';
  if (location.hostname !== 'music.youtube.com') return;
  var proto = HTMLMediaElement.prototype;
  ['volume', 'muted'].forEach(function (name) {
    try {
      var native = Object.getOwnPropertyDescriptor(proto, name);
      if (!native || !native.set || !native.get) return;
      var asked = new WeakMap();
      Object.defineProperty(proto, name, {
        get: function () { return asked.has(this) ? asked.get(this) : native.get.call(this); },
        set: function (value) { asked.set(this, name === 'muted' ? !!value : Math.min(1, Math.max(0, +value || 0))); },
        enumerable: native.enumerable, configurable: true
      });
    } catch (e) {}
  });

  // Titolo, artista e copertina che il sistema legge li scrive solo l'app (`window.__wavoMeta`). Il sito li scrive
  // quando un brano parte dalla sua interfaccia, ma noi cambiamo brano dal programma: li lascerebbe fermi al primo.
  // Le sue scritture si ignorano; le nostre passano dal vero setter.
  try {
    var session = navigator.mediaSession;
    var real = session && Object.getOwnPropertyDescriptor(Object.getPrototypeOf(session), 'metadata');
    if (real && real.set && real.get) {
      var ours = null;
      window.__wavoMeta = function (m) {
        try {
          ours = m && m.title ? new MediaMetadata({ title: m.title, artist: m.artist || '', album: m.album || '', artwork: m.artwork || [] }) : null;
          real.set.call(session, ours);
        } catch (e) {}
      };
      Object.defineProperty(session, 'metadata', {
        get: function () { return ours; },
        set: function () {},
        enumerable: true, configurable: true
      });
    }
  } catch (e) {}

  // I comandi del sistema (tasti multimediali, Centro di Controllo, app del notch come Charland) arrivano alla sessione
  // della pagina, perché è lei che il Mac vede suonare. Il sito li darebbe al suo lettore e alla sua coda: «avanti»
  // suonava il brano dopo di YouTube Music dentro la piastra, pausa e salto passavano sotto al lettore dell'app. Le sue
  // mani si ignorano; le nostre girano il comando all'app con un evento del documento, che deck.js raccoglie nel suo mondo.
  try {
    var media = navigator.mediaSession;
    var setHandler = media && media.setActionHandler && media.setActionHandler.bind(media);
    if (setHandler) {
      var tell = function (what) {
        try { document.dispatchEvent(new CustomEvent('__wavoremote', { detail: String(what) })); } catch (e) {}
      };
      var step = function (d) { return d && isFinite(d.seekOffset) && d.seekOffset > 0 ? d.seekOffset : 10; };
      var mine = {
        play: function () { tell('play'); },
        pause: function () { tell('pause'); },
        stop: function () { tell('pause'); },
        nexttrack: function () { tell('next'); },
        previoustrack: function () { tell('previous'); },
        seekto: function (d) { if (d && isFinite(d.seekTime)) tell('seek:' + d.seekTime); },
        seekforward: function (d) { tell('skip:' + step(d)); },
        seekbackward: function (d) { tell('skip:' + (-step(d))); }
      };
      // Sull'iPhone, se la pagina risponde ai salti, il Centro di Controllo e il blocco schermo mostrano i salti di
      // 15 secondi al posto di brano precedente e successivo: lì i salti non si offrono.
      if (window.__wavoSenzaSalti) {
        delete mine.seekforward;
        delete mine.seekbackward;
      }
      var register = function () { Object.keys(mine).forEach(function (action) { try { setHandler(action, mine[action]); } catch (e) {} }); };
      register();
      // WebKit passa al sistema le mani della pagina solo se un elemento audio è già vivo: quelle date qui, prima del
      // sito, le perde, e il sistema riceve i comandi di serie (salti di 15 secondi, niente brano precedente e successivo;
      // visto nel registro di mediaremoted il 15 dic). Sull'iPhone si ridanno quando un elemento carica o parte, anche
      // quando WebKit rifà da capo la sua lista.
      if (window.__wavoSenzaSalti) {
        ['loadedmetadata', 'play', 'playing'].forEach(function (type) { document.addEventListener(type, register, true); });
      }
      Object.defineProperty(media, 'setActionHandler', { value: function () {}, writable: true, configurable: true });
    }
  } catch (e) {}
})();
