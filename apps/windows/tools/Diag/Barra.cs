// La barra del lettore mentre un brano suona: ogni secondo quello che mostra (tempo, durata, icona) e quante volte
// in quel secondo il lettore ha chiesto di ridisegnarla, con gli eventi del motore web che l'hanno causato. Le piastre
// suonano a -100 dB: non si sente niente.
//
//   Diag --app --barra ["ricerca"] [--secondi 30]
using System.Reflection;
using Avalonia.Controls;
using Avalonia.VisualTree;
using App.Stato;
using App.Viste;
using PlayerWeb;

namespace Diag;

static class Barra
{
    public static async Task Prova(Finestra finestra, int secondi)
    {
        var modello = finestra.Modello;
        var l = modello.Lettore;
        var args = Environment.GetCommandLineArgs();
        var posto = Array.IndexOf(args, "--barra");
        var ricerca = posto + 1 < args.Length && !args[posto + 1].StartsWith("--") ? args[posto + 1] : "Blinding Lights The Weeknd";
        // una chiave (dz:123) va diretta al risolutore, che la ritrova nella sua memoria; il resto si cerca nel catalogo
        PlayerModels.Track? brano;
        if (ricerca.StartsWith("dz:") || ricerca.StartsWith("isrc:")) brano = new PlayerModels.Track { Key = ricerca, Title = ricerca, Artists = [new PlayerModels.ArtistRef("?")] };
        else brano = (await modello.Servizi.Catalogo.Cerca(ricerca)).Brani.FirstOrDefault();
        if (brano is null) { Program.Say("NOTHING FOUND for " + ricerca); return; }
        Program.Say($"song: {brano.Title} ({brano.Key}) {brano.DurationMs} ms");

        var campo = typeof(Lettore).GetField("motore", BindingFlags.NonPublic | BindingFlags.Instance)!;
        IMotoreWeb? motore = null;
        for (var i = 0; i < 100 && (motore = (IMotoreWeb?)campo.GetValue(l)) is null; i++) await Task.Delay(100);
        WebEngine? web = motore is MotoreWebVero vero ? await vero.Motore : null;
        for (var i = 0; i < 400 && motore is { SitoAperto: false }; i++) await Task.Delay(100);
        Program.Say($"engine {(web is null ? "MISSING" : "ready")}, site open: {motore?.SitoAperto}");
        // --sistema: le piastre restano a -100 dB (deciso quando sono nate), ma il lettore torna a raccontare ai
        // controlli multimediali di Windows come fa l'app vera (in silenzio li salta)
        if (Array.IndexOf(args, "--sistema") >= 0) { l.InSilenzio = false; Program.Say("system media controls: on"); }

        var conti = new Dictionary<string, int>();
        void Conta(string chi) { lock (conti) conti[chi] = conti.GetValueOrDefault(chi) + 1; }
        l.PropertyChanged += (_, e) => Conta("lettore." + e.PropertyName);
        if (web is not null)
        {
            web.PropertyChanged += (_, e) =>
            {
                Conta("motore." + e.PropertyName);
                if (e.PropertyName == nameof(WebEngine.Duration)) Conta($"durata={web.Duration:0.000}");
                if (e.PropertyName == nameof(WebEngine.State)) Conta($"stato={web.State.Kind}");
            };
            foreach (var deck in web.Decks)
                deck.EventRaised += e =>
                {
                    var nome = e.GetType().Name;
                    if (e is WebDeckEvent.StateChanged s) nome += "=" + s.State.Kind;
                    Conta($"piastra {deck.Name} {nome}");
                };
        }

        var avanzamento = finestra.GetVisualDescendants().OfType<Avanzamento>().FirstOrDefault();
        var barra = finestra.GetVisualDescendants().OfType<LettoreBarra>().FirstOrDefault();
        var campoTempo = typeof(Avanzamento).GetField("tempo", BindingFlags.NonPublic | BindingFlags.Instance);
        var campoDurata = typeof(Avanzamento).GetField("durata", BindingFlags.NonPublic | BindingFlags.Instance);
        Program.Say($"bar found: {barra is not null}, progress found: {avanzamento is not null}");

        string Mostra()
        {
            var tempo = (campoTempo?.GetValue(avanzamento) as TextBlock)?.Text;
            var durata = (campoDurata?.GetValue(avanzamento) as TextBlock)?.Text;
            var tasto = barra?.GetVisualDescendants().OfType<Button>()
                .Select(b => Avalonia.Automation.AutomationProperties.GetName(b))
                .FirstOrDefault(n => n is "Play" or "Pause" or "Loading");
            return $"bar shows {tempo}/{durata} button={tasto}";
        }

        // --poi "ricerca": dopo 9 secondi si preme play su un altro brano mentre il primo suona
        var poiPosto = Array.IndexOf(args, "--poi");
        PlayerModels.Track? poi = poiPosto >= 0 && poiPosto + 1 < args.Length ? (await modello.Servizi.Catalogo.Cerca(args[poiPosto + 1])).Brani.FirstOrDefault() : null;
        if (poi is not null) Program.Say($"then: {poi.Title} ({poi.Key})");

        Program.Say($"press play on '{brano.Title}'");
        l.Suona(brano, [brano]);
        for (var s = 1; s <= secondi; s++)
        {
            if (s == 10 && poi is not null) { Program.Say($"press play on '{poi.Title}'"); l.Suona(poi, [poi]); }
            // --finto-stallo: a metà brano la piastra riceve un «buffering» che la pagina non risolverà mai (nessun
            // «playing» dopo, l'elemento non si è mai fermato): deve tornare a «suona» da sola, dal tempo che corre
            if (s == 6 && Array.IndexOf(args, "--finto-stallo") >= 0 && web is not null)
            {
                var deck = web.Decks.First(d => d.State.Kind == WebDeckStateKind.Playing);
                var gen = (int)typeof(WebDeck).GetField("_generation", BindingFlags.NonPublic | BindingFlags.Instance)!.GetValue(deck)!;
                var finto = System.Text.Json.JsonDocument.Parse($$"""{"type":"state","state":"buffering","token":{{gen}}}""").RootElement;
                typeof(WebDeck).GetMethod("Receive", BindingFlags.NonPublic | BindingFlags.Instance)!.Invoke(deck, ["state", finto]);
                Program.Say($"fake stall injected: deck {deck.Name} -> {deck.State.Kind}, engine {web.State.Kind}");
                for (var i = 0; i < 6; i++) { await Task.Delay(100); Program.Say($"  +{(i + 1) * 100} ms: deck {deck.State.Kind}, engine {web.State.Kind}"); }
            }
            await Task.Delay(1000);
            string riassunto;
            lock (conti)
            {
                riassunto = string.Join(", ", conti.OrderByDescending(c => c.Value).Select(c => $"{c.Key} x{c.Value}"));
                conti.Clear();
            }
            Program.Say($"t+{s,3}: pos={l.Posizione:0.0} ora={l.PosizioneOra():0.0} dur={l.Durata:0.0} suonando={l.Suonando} carica={l.InCaricamento} stato={motore?.Stato} | {Mostra()}");
            Program.Say($"        events: {riassunto}");
        }
    }
}
