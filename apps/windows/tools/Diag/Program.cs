// La diagnosi del lettore web sul PC vero. Fa quello che fa l'app quando si preme play: apre il sito in due piastre
// nascoste e silenziose, cerca il brano, lo carica e guarda se suona. Dice a voce ogni passo, con i tempi, e come
// finisce quando qualcosa non va. Non apre finestre e non si sente niente (le piastre sono a -100 dB).
//
//   Diag [cartella-dati] [--senza-ricerca]
using System.Diagnostics;
using PlayerModels;
using PlayerWeb;

namespace Diag;

static class Program
{
    static readonly Stopwatch Clock = Stopwatch.StartNew();

    internal static void Say(string text) => Console.WriteLine($"[{Clock.Elapsed.TotalSeconds,6:0.0}] {text}");

    internal static readonly (string Key, string Title, string Artist, int Ms)[] Songs =
    [
        ("dz:1109731", "Blinding Lights", "The Weeknd", 200000),
        ("dz:116348452", "Bohemian Rhapsody", "Queen", 355000),
        ("dz:2314444155", "Shape of You", "Ed Sheeran", 234000),
        ("dz:4350411742", "Housewife", "Tate McRae", 208000),
    ];

    [STAThread]
    static int Main(string[] args)
    {
        if (args.Contains("--app")) return Applicazione.Avvia(args);
        if (args.Contains("--file")) return ProvaFile.Avvia().GetAwaiter().GetResult();
        if (args.Contains("--aggiorna")) return ProvaAggiornamento.Avvia(args).GetAwaiter().GetResult();
        return MainEngine(args).GetAwaiter().GetResult();
    }

    static async Task<int> MainEngine(string[] args)
    {
        var folder = args.FirstOrDefault(a => !a.StartsWith("--")) ?? Path.Combine(Path.GetTempPath(), "wavo-diag-" + Guid.NewGuid().ToString("N"));
        Say("WebView2 runtime: " + (WebEnvironment.RuntimeVersion() ?? "missing"));
        Say("data folder: " + folder);
        using var dispatcher = WebDispatcher.StartThread("diag");
        try
        {
            await dispatcher.InvokeAsync(() => RunAsync(dispatcher, folder));
            return 0;
        }
        catch (Exception e)
        {
            Say("FAILED: " + e);
            return 1;
        }
    }

    static async Task RunAsync(WebDispatcher dispatcher, string folder)
    {
        var started = Stopwatch.StartNew();
        var env = await WebEnvironment.CreateAsync(dispatcher, new WebEnvironmentOptions { UserDataFolder = folder });
        Say($"environment ready ({started.Elapsed.TotalSeconds:0.0} s), arguments: {WebEnvironment.Arguments(env.Options)}");
        started.Restart();
        var engine = await WebEngine.CreateAsync(env, deck: new WebDeck.Configuration { Silent = true });
        Say($"engine created ({started.Elapsed.TotalSeconds:0.0} s)");
        engine.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(WebEngine.State)) Say($"engine state -> {engine.State}");
        };

        started.Restart();
        try
        {
            await engine.WarmUpAsync().WaitAsync(TimeSpan.FromSeconds(40));
            Say($"warm up done ({started.Elapsed.TotalSeconds:0.0} s), signed in: {engine.IsSignedIn}");
        }
        catch (Exception e) { Say($"warm up FAILED after {started.Elapsed.TotalSeconds:0.0} s: {e.GetType().Name}: {e.Message}"); }
        foreach (var deck in engine.Decks)
        {
            try { Say($"deck {deck.Name}: state {deck.State}, status {await deck.DiagnosticsAsync()}"); }
            catch (Exception e) { Say($"deck {deck.Name}: diagnostics FAILED: {e.Message}"); }
        }

        var source = new YouTubeMusicSource(engine, Path.Combine(folder, "memoria"));
        foreach (var (key, title, artist, ms) in Songs.Reverse())
        {
            var track = new Track { Key = key, Title = title, Artists = [new ArtistRef(artist)], DurationMs = ms };
            started.Restart();
            Playable? found;
            try
            {
                found = await source.ResolveAsync(track).WaitAsync(TimeSpan.FromSeconds(30));
                Say($"resolve '{title}': {(found is null ? "NOT FOUND" : found.Url.ToString())} ({started.Elapsed.TotalSeconds:0.0} s)");
            }
            catch (Exception e)
            {
                Say($"resolve '{title}' FAILED after {started.Elapsed.TotalSeconds:0.0} s: {e.GetType().Name}: {e.Message}");
                continue;
            }
            if (found is null || WebItem.From(key, found) is not { } item) continue;

            started.Restart();
            try
            {
                await engine.LoadAsync(item, autoplay: true).WaitAsync(TimeSpan.FromSeconds(40));
                Say($"load '{title}': state {engine.State} ({started.Elapsed.TotalSeconds:0.0} s), reason {engine.State.Reason?.Kind}, message {engine.State.Message}");
            }
            catch (Exception e)
            {
                Say($"load '{title}' FAILED after {started.Elapsed.TotalSeconds:0.0} s: {e.GetType().Name}: {e.Message}");
                continue;
            }
            await Task.Delay(4000);
            Say($"after 4 s: state {engine.State}, position {engine.Position:0.0}, duration {engine.Duration:0.0}, rms {engine.Levels.Rms:0.0000}");
            try { Say("status: " + await engine.Decks[0].DiagnosticsAsync()); } catch (Exception e) { Say("status FAILED: " + e.Message); }
            engine.Stop();
            break;
        }
        engine.Invalidate();
    }
}
