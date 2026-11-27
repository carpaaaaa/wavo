// Il suono di una piastra, dentro la pagina. Gira nel nostro mondo, non in quello della pagina.
//
// Due strade, scelte da chi lo monta:
//
//  «graph»   il grafo Web Audio sull'elemento della pagina:
//            sorgente → (mono) → guadagno di volume percepito → dieci bande → preamplificatore → limitatore
//            → dissolvenza → analizzatore → uscita (volume, muto) → casse
//  «volume»  niente grafo: dissolvenza, volume e volume percepito diventano il `volume` dell'elemento.
//            Niente equalizzatore, niente limitatore, niente livelli.
//
// La seconda esiste perché in WebKit un elemento alimentato da MediaSource non consegna i suoi campioni a
// Web Audio: il grafo riceve silenzio (misurato dalla prova di fattibilità). Un elemento che suona un file sì.
//
// I parametri arrivano dal codice nativo in un solo messaggio JSON (`apply`). La dissolvenza la guida il nativo,
// un valore alla volta: i timer di una pagina nascosta rallentano, quelli nativi no.
(function () {
  'use strict';
  if (window.__sound) return;

  // le bande di spec/eq-presets.json: la prima e l'ultima a scaffale, le altre a campana
  var FREQUENCIES = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
  var Q = 1.414, LIMIT = 12;
  // costante di tempo per ammorbidire ogni cambio: abbastanza corta da non sentirsi, abbastanza lunga da non fare clic
  var SMOOTH = 0.03, FADE_SMOOTH = 0.008;
  // il limitatore: soglia a -1,5 dB (un compressore lascia passare qualcosa sopra: i picchi arrivano vicino a -1),
  // senza ginocchio, attacco di due millisecondi
  var CEILING = -1.5, RATIO = 20, ATTACK = 0.002, RELEASE = 0.08;

  // quello che il nativo ha scritto prima di questo script: la scala delle prove silenziose
  var config = window.__deckConfig || {};
  var state = {
    mode: 'volume', element: null,
    // si nasce chiusi: finché il nativo non dice di suonare non esce niente
    fade: 1, volume: 1, muted: false, hold: true, quiet: typeof config.quiet === 'number' ? config.quiet : 1,
    settings: { eq: false, gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0], preampDB: 0, normalizationGainDB: 0, limiter: true, mono: false }
  };
  var graph = null;
  var elementVolume = typeof config.elementVolume === 'number' ? config.elementVolume : 1;

  function linear(db) { return Math.pow(10, db / 20); }
  function clamp(x, lo, hi) { return x < lo ? lo : (x > hi ? hi : x); }
  function number(x, otherwise) { return typeof x === 'number' && isFinite(x) ? x : otherwise; }

  // quanto guadagno aggiunge da solo il compressore di Web Audio (dipende da soglia e rapporto): si toglie dopo,
  // così sotto la soglia il limitatore non cambia il volume
  function makeup(threshold, ratio) {
    var full = linear(threshold + (0 - threshold) / ratio);
    return Math.pow(1 / full, 0.6);
  }

  function build(element) {
    var AC = window.AudioContext || window.webkitAudioContext;
    var ctx = new AC({ latencyHint: 'playback' });
    var g = { ctx: ctx, bands: [] };
    g.source = ctx.createMediaElementSource(element);
    // sempre due canali in ingresso (un file mono diventa sinistra = destra), fissati alla nascita
    g.stereo = ctx.createGain();
    g.stereo.channelCount = 2; g.stereo.channelCountMode = 'explicit'; g.stereo.channelInterpretation = 'speakers';
    // la strada del mono: i due canali divisi, sommati a metà, e la somma rimessa su tutti e due
    g.split = ctx.createChannelSplitter(2);
    g.sum = ctx.createGain(); g.sum.gain.value = 0.5;
    g.join = ctx.createChannelMerger(2);
    g.loudness = ctx.createGain();
    var tail = g.loudness;
    g.source.connect(g.stereo);
    g.split.connect(g.sum, 0); g.split.connect(g.sum, 1);
    g.sum.connect(g.join, 0, 0); g.sum.connect(g.join, 0, 1);
    g.join.connect(g.loudness);
    g.summing = null;
    width(g, state.settings.mono);
    for (var i = 0; i < FREQUENCIES.length; i++) {
      var band = ctx.createBiquadFilter();
      band.type = i === 0 ? 'lowshelf' : (i === FREQUENCIES.length - 1 ? 'highshelf' : 'peaking');
      band.frequency.value = FREQUENCIES[i];
      band.Q.value = Q;
      band.gain.value = 0;
      tail.connect(band); tail = band; g.bands.push(band);
    }
    g.preamp = ctx.createGain();
    g.limiter = ctx.createDynamicsCompressor();
    g.trim = ctx.createGain();
    g.fade = ctx.createGain();
    g.analyser = ctx.createAnalyser();
    // niente media nel tempo qui: WebKit la fa a ogni lettura, non a ogni istante, e il risultato dipenderebbe da
    // quante volte si legge. Chi mostra i livelli li ammorbidisce da sé.
    g.analyser.fftSize = 2048; g.analyser.smoothingTimeConstant = 0;
    g.output = ctx.createGain();
    g.limiter.threshold.value = CEILING; g.limiter.knee.value = 0; g.limiter.ratio.value = RATIO;
    g.limiter.attack.value = ATTACK; g.limiter.release.value = RELEASE;
    tail.connect(g.preamp); g.limiter.connect(g.trim); g.trim.connect(g.fade);
    g.fade.connect(g.analyser); g.analyser.connect(g.output); g.output.connect(ctx.destination);
    g.limiting = null;
    route(g, state.settings.limiter);
    g.fade.gain.value = state.fade;
    g.output.gain.value = outputGain();
    g.time = new Float32Array(g.analyser.fftSize);
    g.spectrum = new Float32Array(g.analyser.frequencyBinCount);
    return g;
  }

  // il limitatore si mette e si toglie cambiando i fili: un compressore «a rapporto uno» in WebKit non è trasparente
  // (alza di un paio di dB e sopra il fondo scala si spegne), quindi quando è spento il segnale gli passa accanto
  function route(g, on) {
    if (g.limiting === on) return;
    g.limiting = on;
    try { g.preamp.disconnect(); } catch (e) {}
    if (on) { g.preamp.connect(g.limiter); g.trim.gain.value = 1 / makeup(CEILING, RATIO); }
    else { g.preamp.connect(g.trim); g.trim.gain.value = 1; }
  }

  // mono acceso o spento: anche qui si cambiano i fili (cambiare il numero di canali a un nodo vivo, in WebKit, lo zittisce)
  function width(g, mono) {
    if (g.summing === mono) return;
    g.summing = mono;
    try { g.stereo.disconnect(); } catch (e) {}
    g.stereo.connect(mono ? g.split : g.loudness);
  }

  function outputGain() { return (state.muted || state.hold ? 0 : 1) * clamp(state.volume, 0, 1) * state.quiet; }

  // i parametri sul grafo, ammorbiditi
  function applyGraph(now) {
    var g = graph, s = state.settings, t = g.ctx.currentTime;
    function set(param, value, tau) { if (now) { param.cancelScheduledValues(t); param.value = value; } else param.setTargetAtTime(value, t, tau || SMOOTH); }
    set(g.loudness.gain, linear(s.normalizationGainDB));
    for (var i = 0; i < g.bands.length; i++) set(g.bands[i].gain, s.eq ? clamp(s.gains[i] || 0, -LIMIT, LIMIT) : 0);
    set(g.preamp.gain, s.eq ? linear(s.preampDB) : 1);
    route(g, s.limiter);
    width(g, s.mono);
    set(g.fade.gain, state.fade, FADE_SMOOTH);
    set(g.output.gain, outputGain(), FADE_SMOOTH);
  }

  // senza grafo: tutto nel volume dell'elemento. Si può solo abbassare: un guadagno sopra zero dB resta a zero.
  function applyVolume() {
    var element = state.element;
    if (!element) return;
    var v = state.fade * outputGain() * Math.min(1, linear(state.settings.normalizationGainDB));
    try { element.volume = clamp(v, 0, 1); } catch (e) {}
  }

  // Il volume scritto di nuovo, con un valore diverso in mezzo. Un volume uguale a quello di prima il motore non lo
  // rimanda al suo lettore, e un lettore appena nato (brano nuovo) potrebbe non aver preso quello scritto prima che
  // esistesse: così gli arriva di sicuro. Il valore in mezzo è un millesimo più basso (non si sente), o
  // insignificante se si è a zero.
  function reassert() {
    var element = state.element;
    if (!element) return;
    try {
      var v = element.volume;
      element.volume = v > 0 ? v * 0.999 : 1e-9;
      element.volume = v;
    } catch (e) {}
  }

  function apply(now) {
    if (state.mode === 'graph' && graph) {
      applyGraph(now);
      // il volume dell'elemento entra nel grafo: deve restare pieno (le prove lo tengono basso apposta e ne tengono conto)
      try { if (state.element && state.element.volume !== elementVolume) state.element.volume = elementVolume; } catch (e) {}
    } else applyVolume();
  }

  function levels() {
    if (!(state.mode === 'graph' && graph)) return { available: false };
    var g = graph, sum = 0, peak = 0, i;
    g.analyser.getFloatTimeDomainData(g.time);
    for (i = 0; i < g.time.length; i++) { var x = g.time[i]; sum += x * x; if (x > peak) peak = x; else if (-x > peak) peak = -x; }
    g.analyser.getFloatFrequencyData(g.spectrum);
    // uno spettro piccolo: sedici bande larghe uguali su scala logaritmica, da 40 Hz a 16 kHz, in dB
    var bands = [], hz = g.ctx.sampleRate / 2 / g.spectrum.length, count = 16, low = 40, high = 16000;
    for (var b = 0; b < count; b++) {
      var from = low * Math.pow(high / low, b / count), to = low * Math.pow(high / low, (b + 1) / count);
      var a = Math.max(1, Math.floor(from / hz)), z = Math.min(g.spectrum.length - 1, Math.max(a, Math.ceil(to / hz))), power = 0, n = 0;
      for (i = a; i <= z; i++) { power += Math.pow(10, g.spectrum[i] / 10); n++; }
      var value = n ? 10 * Math.log10(power / n) : -200;
      bands.push(isFinite(value) ? Math.max(-200, Math.round(value * 10) / 10) : -200);
    }
    return { available: true, rms: Math.sqrt(sum / g.time.length), peak: peak, spectrum: bands,
             reduction: number(g.limiter.reduction, 0), context: g.ctx.state };
  }

  window.__sound = {
    frequencies: FREQUENCIES, q: Q,

    // un elemento nuovo: in «graph» nasce il grafo (una volta sola per elemento), in «volume» si prende solo il volume
    attach: function (element, mode) {
      if (state.element === element && (mode !== 'graph' || graph)) { apply(true); return state.mode; }
      state.element = element;
      state.mode = 'volume';
      if (mode === 'graph') {
        try { graph = build(element); state.mode = 'graph'; } catch (e) { graph = null; state.error = String(e); }
      }
      apply(true);
      return state.mode;
    },

    // il messaggio unico dei parametri, dal nativo: {eq, gains[10], preampDB, normalizationGainDB, limiter, mono}
    apply: function (json) {
      var m = typeof json === 'string' ? JSON.parse(json) : json, s = state.settings;
      if (typeof m.eq === 'boolean') s.eq = m.eq;
      if (Array.isArray(m.gains)) for (var i = 0; i < 10; i++) s.gains[i] = clamp(number(m.gains[i], 0), -LIMIT, LIMIT);
      s.preampDB = number(m.preampDB, s.preampDB);
      s.normalizationGainDB = number(m.normalizationGainDB, s.normalizationGainDB);
      if (typeof m.limiter === 'boolean') s.limiter = m.limiter;
      if (typeof m.mono === 'boolean') s.mono = m.mono;
      apply(false);
      return state.mode;
    },

    // la dissolvenza, un valore alla volta
    fade: function (value) { state.fade = clamp(number(value, 1), 0, 1); apply(false); },

    // volume, muto e la scala delle prove silenziose (dieci alla meno cinque: per il motore non è muto, per le orecchie sì)
    output: function (volume, muted, quiet) {
      state.volume = clamp(number(volume, 1), 0, 1); state.muted = !!muted; state.quiet = number(quiet, 1);
      apply(false);
    },

    // chiuso: non esce niente qualunque cosa suoni l'elemento (brano non voluto, piastra ferma)
    hold: function (on) { state.hold = !!on; apply(true); },

    // il contesto audio parte solo da un gesto: il nativo lo chiama dentro i suoi comandi, che valgono come gesto
    wake: function () { if (graph && graph.ctx.state !== 'running') { try { graph.ctx.resume(); } catch (e) {} } return graph ? graph.ctx.state : 'none'; },
    sleep: function () { if (graph && graph.ctx.state === 'running') { try { graph.ctx.suspend(); } catch (e) {} } },

    // da chiamare quando l'elemento comincia un brano nuovo
    reassert: function () { if (state.mode !== 'graph') applyVolume(); reassert(); },

    levels: levels,
    mode: function () { return state.mode; },
    snapshot: function () {
      return { mode: state.mode, fade: state.fade, volume: state.volume, muted: state.muted, hold: state.hold, quiet: state.quiet,
               elementVolume: state.element ? state.element.volume : null, settings: state.settings,
               context: graph ? graph.ctx.state : 'none', sampleRate: graph ? graph.ctx.sampleRate : null, error: state.error || null };
    },
    // la risposta teorica delle dieci bande a certe frequenze, in dB: serve alle prove per confrontarla con quella nativa
    response: function (frequencies) {
      if (!graph) return null;
      var f = new Float32Array(frequencies), total = new Float64Array(f.length), m = new Float32Array(f.length), p = new Float32Array(f.length);
      for (var i = 0; i < graph.bands.length; i++) {
        graph.bands[i].getFrequencyResponse(f, m, p);
        for (var k = 0; k < f.length; k++) total[k] += 20 * Math.log10(m[k]);
      }
      return Array.prototype.slice.call(total);
    }
  };
})();
