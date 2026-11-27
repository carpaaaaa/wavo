using System.Text;

namespace Probe.Sito;

/// <summary>
/// Un sito finto che fa le veci di music.youtube.com per la prova: la stessa pagina che le piastre si aspettano
/// (<c>ytcfg</c>, <c>#movie_player</c> con le funzioni del lettore, un elemento video alimentato da MediaSource),
/// ma col tono di <see cref="ToneFile"/> al posto dei brani. Così gli script veri della piastra (guard, sound, deck)
/// e tutto il motore girano senza toccare il sito vero: nessuna richiesta esce (lo garantisce anche
/// <see cref="NoNetworkArgument"/>), e in CI nessun indirizzo di GitHub parla con YouTube.
///
/// Il video <see cref="BlockedId"/> risponde come un video non disponibile, per provare la strada del rifiuto.
/// </summary>
public sealed class FakeSite
{
    /// <summary>Ogni nome si risolve in «non trovato»: le pagine finte arrivano dal codice, la rete non serve mai.</summary>
    public const string NoNetworkArgument = "--host-resolver-rules=\"MAP * ~NOTFOUND\"";
    public const string BlockedId = "blockedvid0";
    public const string Origin = "https://music.youtube.com";

    readonly Dictionary<string, (byte[] Body, string Type)> _files = new(StringComparer.Ordinal);

    /// <summary>I brani finti: identificativo di undici caratteri, frequenza del tono, durata in secondi.</summary>
    public FakeSite(IEnumerable<(string VideoId, double Frequency, double Seconds)> tracks)
    {
        _files["/"] = (Encoding.UTF8.GetBytes(Html()), "text/html; charset=utf-8");
        foreach (var (id, frequency, seconds) in tracks)
            _files[$"/media/{id}.mp4"] = (ToneFile.FlacMp4(seconds, frequency), "audio/mp4");
    }

    /// <summary>Il file per un percorso del sito finto; <c>null</c> se non c'è (risponde 404).</summary>
    public (byte[] Body, string Type)? File(string path)
    {
        var clean = path.Split('?', '#')[0];
        return _files.TryGetValue(clean, out var file) ? file : null;
    }

    public IEnumerable<string> Paths => _files.Keys;

    /// <summary>La pagina: configurazione del sito e un lettore che fa il minimo che le piastre usano.</summary>
    public static string Html() => """
<!doctype html>
<html><head><meta charset="utf-8"><title>Probe</title>
<script>
window.ytcfg = { d: { INNERTUBE_CONTEXT: { client: { clientName: 'PROBE' } }, LOGGED_IN: false, GL: 'IT' },
  get: function (k) { return this.d[k]; } };
</script></head>
<body>
<div id="movie_player" class="html5-video-player"><video></video></div>
<script>
(function () {
  var p = document.getElementById('movie_player'), v = p.querySelector('video');
  var current = null, response = {};
  var probe = window.__probe = { autoplay: null, autoplayError: null, loads: 0, appendError: null, supported: MediaSource.isTypeSupported('audio/mp4; codecs="flac"') };
  function respond(id) {
    if (id === 'blockedvid0') return { videoDetails: { videoId: id }, playabilityStatus: { status: 'UNPLAYABLE', reason: 'Video unavailable' } };
    return { videoDetails: { videoId: id }, playabilityStatus: { status: 'OK' }, playerConfig: { audioConfig: { loudnessDb: -2.5 } } };
  }
  function tryPlay() {
    var r;
    try { r = v.play(); } catch (e) { probe.autoplay = 'refused'; probe.autoplayError = String(e); return; }
    if (r && r.then) r.then(function () { probe.autoplay = 'ok'; }, function (e) { probe.autoplay = 'refused'; probe.autoplayError = e && e.name; });
  }
  function feed(id, start, play) {
    current = id; response = respond(id); probe.loads++;
    if (response.playabilityStatus.status !== 'OK') { v.removeAttribute('src'); v.load(); return; }
    var ms = new MediaSource();
    v.src = URL.createObjectURL(ms);
    ms.addEventListener('sourceopen', function () {
      var sb;
      try { sb = ms.addSourceBuffer('audio/mp4; codecs="flac"'); } catch (e) { probe.appendError = String(e); return; }
      fetch('/media/' + id + '.mp4').then(function (r) { return r.arrayBuffer(); }).then(function (buf) {
        sb.addEventListener('updateend', function () {
          try { ms.endOfStream(); } catch (e) {}
          if (start > 0) v.currentTime = start;
        }, { once: true });
        sb.appendBuffer(buf);
      }).catch(function (e) { probe.appendError = String(e); });
    }, { once: true });
    if (play) tryPlay();
  }
  p.loadVideoById = function (o) { feed(o.videoId, o.startSeconds || 0, true); };
  p.cueVideoById = function (o) { feed(o.videoId, o.startSeconds || 0, false); };
  p.playVideo = function () { tryPlay(); };
  p.pauseVideo = function () { v.pause(); };
  p.stopVideo = function () { v.pause(); };
  p.seekTo = function (s) { v.currentTime = s; };
  p.getPlayerState = function () { return v.ended ? 0 : (v.paused ? 2 : 1); };
  p.getVideoData = function () { return { video_id: current }; };
  p.getDuration = function () { return isFinite(v.duration) ? v.duration : 0; };
  p.getPlayerResponse = function () { return response; };
})();
</script>
</body></html>
""";
}
