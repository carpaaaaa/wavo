// Quanto è fluido il lettore, misurato come lo vive chi lo usa: si preme play su brani veri del catalogo e si segna, al
// millesimo di secondo, quando cambia l'icona play/pausa della barra, quando cambia lo stato della piastra web e quando
// il tempo del brano comincia davvero a correre. Le piastre suonano a -100 dB: non si sente niente.
//
//   Diag --app --fluidita
using System.Diagnostics;
using System.Reflection;
using App.Stato;
using PlayerModels;
using PlayerWeb;

namespace Diag;

static class Fluidita
{
    static readonly Stopwatch Orologio = new();
    static string T => $"{Orologio.Elapsed.TotalMilliseconds,7:0} ms";

    static readonly string[] Ricerche = ["Dracula Tame Impala", "Blinding Lights The Weeknd", "Espresso Sabrina Carpenter", "Housewife Tate McRae", "Pink Pony Club Chappell Roan"];

    public static async Task Prova(AppModel modello)
    {
        var l = modello.Lettore;
        var brani = new List<Track>();
        foreach (var ricerca in Ricerche)
        {
            var trovati = await modello.Servizi.Catalogo.Cerca(ricerca);
            if (trovati.Brani.FirstOrDefault() is { } b) brani.Add(b);
        }
        Program.Say($"songs from the catalogue: {string.Join(" | ", brani.Select(b => $"{b.Title} ({b.Key})"))}");
        if (brani.Count < 4) { Program.Say("NOT ENOUGH SONGS"); return; }
        l.Continua = false;

        // il motore vero, preso da dentro il lettore: serve a vedere lo stato della piastra oltre a quello che mostra la barra
        var motore = (IMotoreWeb?)typeof(Lettore).GetField("motore", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(l);
        for (var i = 0; i < 100 && motore is null; i++)
        {
            await Task.Delay(100);
            motore = (IMotoreWeb?)typeof(Lettore).GetField("motore", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(l);
        }
        WebEngine? web = motore is MotoreWebVero vero ? await vero.Motore : null;
        Program.Say($"engine: {(web is null ? "MISSING" : "ready")}");
        Motore = web;
        var icona = l.Suonando ? "pause" : "play";
        l.PropertyChanged += (_, e) =>
        {
            if (!Orologio.IsRunning) return;
            if (e.PropertyName is nameof(Lettore.Suonando) or nameof(Lettore.InCaricamento))
            {
                var ora = l.InCaricamento ? "loading" : l.Suonando ? "pause" : "play";
                if (ora != icona) { Program.Say($"{T}  bar button -> {ora}"); icona = ora; }
            }
            if (e.PropertyName == nameof(Lettore.AvvisoBrano) && l.AvvisoBrano is { } avviso) Program.Say($"{T}  notice: {avviso}");
        };
        if (web is not null)
        {
            web.PropertyChanged += (_, e) =>
            {
                if (Orologio.IsRunning && e.PropertyName == nameof(WebEngine.State)) Program.Say($"{T}  engine state -> {web.State.Kind}");
            };
            foreach (var deck in web.Decks)
                deck.EventRaised += e =>
                {
                    if (Orologio.IsRunning && e is WebDeckEvent.StateChanged s) Program.Say($"{T}  deck {deck.Name} -> {s.State.Kind}");
                };
        }

        // aspetta che il sito sia aperto, come dopo un avvio normale dell'app
        for (var i = 0; i < 400 && motore is { SitoAperto: false }; i++) await Task.Delay(100);
        Program.Say($"site open: {motore?.SitoAperto}");
        if (web is not null)
            foreach (var deck in web.Decks) Program.Say($"deck {deck.Name}: {deck.State.Kind} {deck.State.Message} {deck.State.Reason?.Kind}");

        // senza dissolvenza i brani si passano il testimone senza pause: è la strada di «album senza pause» e di chi la spegne
        if (Array.IndexOf(Environment.GetCommandLineArgs(), "--senza-dissolvenza") >= 0) modello.Suono.Dissolvenza = 0;
        Program.Say($"crossfade: {modello.Suono.Dissolvenza} s");

        if (Array.IndexOf(Environment.GetCommandLineArgs(), "--stallo") >= 0 && web is not null)
        {
            // le richieste dell'audio che restano appese (mai una risposta), come quando la rete o il sito si piantano
            // solo la piastra che suona quando si blocca: l'altra, col brano dopo, risponde
            WebDeck? bloccata = null;
            var blocca = false;
            var appese = new List<Microsoft.Web.WebView2.Core.CoreWebView2Deferral>();
            foreach (var deck in web.Decks)
            {
                deck.View.AddWebResourceRequestedFilter("*videoplayback*", Microsoft.Web.WebView2.Core.CoreWebView2WebResourceContext.All);
                deck.View.WebResourceRequested += (_, e) =>
                {
                    if (blocca && deck == bloccata && e.Request.Uri.Contains("videoplayback")) appese.Add(e.GetDeferral());
                };
            }
            WebDeck Suonante() => web.Decks.First(d => d.State.Kind is WebDeckStateKind.Playing or WebDeckStateKind.Buffering);
            await Passo("song for the end stall", () => l.Suona(brani[0], [brani[0], brani[1]]), l, brani[0]);
            await Task.Delay(6000);
            bloccata = Suonante();
            blocca = true;
            l.Cerca(Math.Max(0, l.Durata - 4.5));
            Program.Say($"{T}  requests now hang; seek to {l.Durata - 4.5:0.0} of {l.Durata:0.0}");
            await Passo("stall near the end: the next song must start", () => { }, l, brani[1], 30);
            blocca = false;
            await Task.Delay(3000);
            await Passo("song for the middle stall", () => l.Suona(brani[2], [brani[2], brani[3]]), l, brani[2]);
            await Task.Delay(3000);
            bloccata = Suonante();
            blocca = true;
            l.Cerca(90);
            Program.Say($"{T}  requests now hang; seek to 90");
            _ = Task.Delay(5000).ContinueWith(_ => { blocca = false; Program.Say($"{T}  new requests pass again (the hung ones stay hung)"); });
            await Passo("stall in the middle: it must resume by itself", () => { }, l, brani[2], 40);
            Program.Say($"stall recoveries: {string.Join(", ", web.Decks.Select(d => $"{d.Name}={d.StallRecoveries}"))}, hung requests: {appese.Count}");
            Orologio.Stop();
            return;
        }

        if (Array.IndexOf(Environment.GetCommandLineArgs(), "--fine") >= 0)
        {
            // la fine di tre brani, lasciati finire da soli: il brano dopo deve partire senza fermarsi
            for (var i = 0; i < 3; i++)
            {
                var coppia = new List<Track> { brani[i], brani[i + 1] };
                await Passo($"song {i + 1}", () => l.Suona(brani[i], coppia), l, brani[i]);
                l.Cerca(Math.Max(0, l.Durata - 15));
                Program.Say($"{T}  seek to {l.Durata - 15:0.0} of {l.Durata:0.0}");
                await Passo($"end of song {i + 1}", () => { }, l, brani[i + 1], 45);
            }
            Orologio.Stop();
            return;
        }

        await Passo("first play", () => l.Suona(brani[0], brani), l, brani[0]);
        await Task.Delay(5000);
        await Passo("click another song while one plays", () => l.Suona(brani[2], brani), l, brani[2]);
        await Task.Delay(7000);
        await Passo("next, a few seconds in (should be instant)", l.Avanti, l, brani[3]);
        await Task.Delay(1000);
        await Passo("next again right away", l.Avanti, l, brani[4]);
        await Task.Delay(4000);
        // il doppio clic sul tasto play di una riga: il primo clic fa partire, il secondo cade sul tasto che ora mostra la
        // pausa, e il doppio clic della riga chiede di nuovo lo stesso brano
        await Passo("double click on a row's play button", async () =>
        {
            l.Suona(brani[3], brani);
            await Task.Delay(180);
            l.Alterna();
            l.Suona(brani[3], brani);
        }, l, brani[3]);
        await Task.Delay(4000);
        await Passo("two clicks 300 ms apart", async () => { l.Suona(brani[0], brani); await Task.Delay(300); l.Suona(brani[1], brani); }, l, brani[1]);
        await Task.Delay(4000);
        Orologio.Restart();
        Program.Say("--- pause");
        l.Alterna();
        await Task.Delay(1500);
        Program.Say($"{T}  paused: suonando={l.Suonando} pos={l.Posizione:0.0}");
        var fermo = l.PosizioneOra();
        Orologio.Restart();
        Program.Say("--- resume");
        l.Alterna();
        var ripreso = await Fino(() => l.PosizioneOra() > fermo + 0.15, 20);
        Program.Say($"{T}  {(ripreso ? "AUDIO MOVING again" : "DID NOT RESUME")}");
        await Task.Delay(3000);
        // il passaggio da solo al brano dopo, preparato prima
        l.Cerca(Math.Max(0, l.Durata - 6));
        await Task.Delay(1000);
        await Passo("song ends by itself", () => { }, l, brani[2], 30);
        Orologio.Stop();
    }

    static WebEngine? Motore;

    /// <summary>Quello che fa la pagina mentre si aspetta: l'elemento video, i dati che ha, le ultime richieste dell'audio.</summary>
    const string Sonda = """
(function () {
  var p = document.getElementById('movie_player'), v = p ? p.querySelector('video') : null, o = { vis: document.visibilityState };
  if (p && p.getPlayerState) o.ps = p.getPlayerState();
  if (p) o.adShowing = p.classList.contains('ad-showing');
  try { if (p && p.getPlaybackQuality) o.q = p.getPlaybackQuality(); } catch (e) {}
  if (p) o.size = p.clientWidth + 'x' + p.clientHeight;
  if (v) {
    o.vsize = v.videoWidth + 'x' + v.videoHeight;
    o.rs = v.readyState; o.ns = v.networkState; o.t = Math.round(v.currentTime * 100) / 100; o.paused = v.paused; o.rate = v.playbackRate;
    var b = []; for (var i = 0; i < v.buffered.length; i++) b.push(Math.round(v.buffered.start(i) * 10) / 10 + '-' + Math.round(v.buffered.end(i) * 10) / 10);
    o.buf = b.join(',');
  }
  var r = performance.getEntriesByType('resource').filter(function (e) { return /videoplayback|\/player\b|youtubei\/v1\/(player|next)/.test(e.name); }).slice(-4);
  o.net = r.map(function (e) {
    var n = /videoplayback/.test(e.name) ? 'media' : (/youtubei\/v1\/(\w+)/.exec(e.name) || [, 'player'])[1];
    return n + '@' + Math.round(e.startTime) + '+' + Math.round(e.duration) + 'ms';
  }).join(' ');
  o.now = Math.round(performance.now());
  return JSON.stringify(o);
})()
""";

    /// <summary>Un'azione di chi usa l'app: da lì si conta fino a quando il brano giusto suona davvero (il tempo corre).</summary>
    static async Task Passo(string nome, Func<Task> azione, Lettore l, Track atteso, int secondi = 40)
    {
        Program.Say($"--- {nome}: expecting '{atteso.Title}'");
        Orologio.Restart();
        await azione();
        double? partenza = null;
        var passo = TimeSpan.FromMilliseconds(nome.StartsWith("end of") ? 1000 : 400);
        var prossimaSonda = passo;
        var ok = await Fino(() =>
        {
            if (Motore is not null && Orologio.Elapsed >= prossimaSonda)
            {
                prossimaSonda = Orologio.Elapsed + passo;
                foreach (var deck in Motore.Decks) _ = Sonda1(deck);
            }
            if (l.Corrente?.Key != atteso.Key || l.InCaricamento) return false;
            var pos = l.PosizioneOra();
            partenza ??= pos;
            return pos > partenza + 0.15 && l.Suonando;
        }, secondi);
        Program.Say($"{T}  {(ok ? "AUDIO MOVING" : "DID NOT START")} '{l.Corrente?.Title}' pos={l.PosizioneOra():0.00} suonando={l.Suonando} avviso={l.AvvisoBrano}");
    }

    static async Task Sonda1(WebDeck deck)
    {
        try
        {
            var testo = await deck.View.ExecuteScriptAsync(Sonda);
            Program.Say($"{T}    page {deck.Name} [{deck.State.Kind}]: {System.Text.Json.JsonSerializer.Deserialize<string>(testo)}");
        }
        catch (Exception e) { Program.Say($"{T}    page {deck.Name}: probe failed {e.Message}"); }
    }

    static Task Passo(string nome, Action azione, Lettore l, Track atteso, int secondi = 40) =>
        Passo(nome, () => { azione(); return Task.CompletedTask; }, l, atteso, secondi);

    static async Task<bool> Fino(Func<bool> condizione, int secondi)
    {
        var fine = Orologio.Elapsed + TimeSpan.FromSeconds(secondi);
        while (Orologio.Elapsed < fine)
        {
            if (condizione()) return true;
            await Task.Delay(20);
        }
        return condizione();
    }
}
