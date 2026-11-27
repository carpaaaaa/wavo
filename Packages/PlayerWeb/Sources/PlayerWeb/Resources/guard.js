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
})();
