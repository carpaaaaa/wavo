// Solo su iPhone e iPad. iOS ferma da sé ogni video con audio quando l'app va in secondo piano e non ne lascia suonare
// due insieme; un elemento con solo audio invece va avanti. Sul telefono il sito manda audio e video in due code
// separate (ManagedMediaSource, `audio/webm` e `video/webm`): qui il lettore del sito riceve per il video una coda
// finta che accetta i dati e li butta, e l'elemento resta con il solo audio. Il brano lo suona sempre il lettore del
// sito: non si estrae niente, manca solo l'immagine. La coda finta dice di avere quello che ha la coda dell'audio,
// così il lettore non resta ad aspettare il video; i fotogrammi contati avanzano col tempo, così il lettore non crede
// di essersi bloccato.
(() => {
  const C = window.ManagedMediaSource || window.MediaSource;
  if (!C || C.prototype.__soloAudio) return;
  C.prototype.__soloAudio = true;
  const vuoto = { length: 0, start() { throw new DOMException('', 'IndexSizeError'); }, end() { throw new DOMException('', 'IndexSizeError'); } };
  class CodaMuta extends EventTarget {
    constructor(ms) {
      super();
      this._ms = ms; this.mode = 'segments'; this.timestampOffset = 0; this.appendWindowStart = 0; this.appendWindowEnd = Infinity;
      this.updating = false; this.audioTracks = []; this.videoTracks = []; this.textTracks = [];
      for (const t of ['updatestart', 'update', 'updateend', 'error', 'abort', 'bufferedchange']) this['on' + t] = null;
    }
    get buffered() { const a = this._ms.__codaAudio; try { return a ? a.buffered : vuoto; } catch (e) { return vuoto; } }
    _manda(tipo) { const e = new Event(tipo); this.dispatchEvent(e); const h = this['on' + tipo]; if (typeof h === 'function') h.call(this, e); }
    _giro() {
      if (this._ms.readyState !== 'open') throw new DOMException('', 'InvalidStateError');
      if (this.updating) throw new DOMException('', 'InvalidStateError');
      this.updating = true;
      setTimeout(() => { this._manda('updatestart'); this.updating = false; this._manda('update'); this._manda('updateend'); }, 0);
    }
    appendBuffer(dati) { this._giro(); }
    remove(da, a) { this._giro(); }
    abort() { if (this.updating) { this.updating = false; this._manda('abort'); this._manda('updateend'); } }
    changeType(tipo) {}
  }
  const aggiungi = C.prototype.addSourceBuffer;
  C.prototype.addSourceBuffer = function (tipo) {
    if (/^video\//i.test(String(tipo))) return new CodaMuta(this);
    const sb = aggiungi.apply(this, arguments);
    if (/^audio\//i.test(String(tipo))) this.__codaAudio = sb;
    return sb;
  };
  const rimuovi = C.prototype.removeSourceBuffer;
  C.prototype.removeSourceBuffer = function (sb) { if (sb instanceof CodaMuta) return; return rimuovi.apply(this, arguments); };
  // il sito guarda se i fotogrammi avanzano: senza video si fermerebbe credendo il lettore bloccato
  const qualita = HTMLVideoElement.prototype.getVideoPlaybackQuality;
  if (qualita) HTMLVideoElement.prototype.getVideoPlaybackQuality = function () {
    const q = qualita.call(this);
    const finti = Math.floor((this.currentTime || 0) * 30);
    return { creationTime: q.creationTime, totalVideoFrames: Math.max(q.totalVideoFrames, finti), droppedVideoFrames: q.droppedVideoFrames, corruptedVideoFrames: q.corruptedVideoFrames || 0 };
  };
})();
