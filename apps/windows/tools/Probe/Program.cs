// La prova della Fase 0 del motore web su Windows. Risponde da sola, dove può, a queste domande:
//  a) due piastre nascoste suonano un elemento alimentato da MediaSource, e Web Audio ne riceve i campioni
//     (sound.js in modo «graph», livelli diversi da zero)?
//  b) parte senza un gesto? in che stato nasce il contesto audio? (con e senza il flag dell'autoplay)
//  c) dopo N secondi in pausa e nascosta, la piastra riparte? (di serie 300, in CI meno)
//  d) c'è il runtime di WebView2, e quale?
// Il sito è finto (Sito/FakeSite.cs) e servito dal codice: nessuna richiesta esce. Solo con --youtube si prova il
// sito vero, a mano, sul PC di carpa: mai in CI, dove gli indirizzi di GitHub finiscono spesso nel controllo anti-bot.
//
//   Probe [--out report.json] [--pause-seconds 300] [--host offscreen|hidden|messageonly] [--occlusion-off]
//         [--youtube [--video <id>]] [--strict] [--dump-site <cartella>]
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using PlayerWeb;
using Probe.Sito;

namespace Probe;

static class Program
{
    const string TrackA = "probeaaaaaa";
    const string TrackB = "probebbbbbb";

    sealed record Options
    {
        public string Out { get; init; } = "probe-report.json";
        public double PauseSeconds { get; init; } = 300;
        public WebHostKind Host { get; init; } = WebHostKind.Offscreen;
        public bool OcclusionOff { get; init; }
        public bool YouTube { get; init; }
        public string? Video { get; init; }
        public bool Strict { get; init; }
        public string? DumpSite { get; init; }

        public static Options Parse(string[] args)
        {
            var o = new Options();
            for (var i = 0; i < args.Length; i++)
            {
                string Next() => i + 1 < args.Length ? args[++i] : throw new ArgumentException($"missing value after {args[i]}");
                o = args[i] switch
                {
                    "--out" => o with { Out = Next() },
                    "--pause-seconds" => o with { PauseSeconds = double.Parse(Next(), System.Globalization.CultureInfo.InvariantCulture) },
                    "--host" => o with { Host = Enum.Parse<WebHostKind>(Next(), ignoreCase: true) },
                    "--occlusion-off" => o with { OcclusionOff = true },
                    "--youtube" => o with { YouTube = true },
                    "--video" => o with { Video = Next() },
                    "--strict" => o with { Strict = true },
                    "--dump-site" => o with { DumpSite = Next() },
                    _ => throw new ArgumentException($"unknown argument {args[i]}"),
                };
            }
            return o;
        }
    }

    static readonly Stopwatch Clock = Stopwatch.StartNew();

    static void Say(string text) => Console.Error.WriteLine($"[{Clock.Elapsed.TotalSeconds,7:0.0}] {text}");

    static async Task<int> Main(string[] args)
    {
        Options options;
        try { options = Options.Parse(args); }
        catch (Exception e) { Console.Error.WriteLine(e.Message); return 64; }
        if (options.DumpSite is { } folder) return DumpSite(folder);

        var report = new JsonObject
        {
            ["tool"] = "probe",
            ["startedAt"] = DateTimeOffset.UtcNow.ToString("o"),
            ["machine"] = new JsonObject
            {
                ["os"] = RuntimeInformation.OSDescription,
                ["osArchitecture"] = RuntimeInformation.OSArchitecture.ToString(),
                ["processArchitecture"] = RuntimeInformation.ProcessArchitecture.ToString(),
                ["dotnet"] = RuntimeInformation.FrameworkDescription,
                ["ci"] = Environment.GetEnvironmentVariable("CI") == "true",
            },
            ["options"] = new JsonObject
            {
                ["pauseSeconds"] = options.PauseSeconds,
                ["host"] = options.Host.ToString(),
                ["occlusionOff"] = options.OcclusionOff,
                ["youtube"] = options.YouTube,
            },
        };
        var ok = true;
        if (!OperatingSystem.IsWindows())
        {
            report["error"] = "Windows only";
            Write(report, options.Out);
            return options.Strict ? 1 : 0;
        }

        // senza nessuna uscita audio Chromium suona su un'uscita finta: lo si scrive, per leggere bene i livelli
        report["machine"]!["audioOutputDevices"] = waveOutGetNumDevs();

        // d) il runtime
        var version = WebEnvironment.RuntimeVersion();
        report["runtime"] = new JsonObject { ["present"] = version is not null, ["version"] = version };
        Say($"WebView2 runtime: {version ?? "missing"}");
        if (version is null)
        {
            Write(report, options.Out);
            return options.Strict ? 1 : 0;
        }

        var site = new FakeSite([(TrackA, 440, 30), (TrackB, 660, 30), (FakeSite.BlockedId, 220, 2)]);
        using var dispatcher = WebDispatcher.StartThread("probe");
        var temp = Path.Combine(Path.GetTempPath(), "player-probe-" + Guid.NewGuid().ToString("N"));
        try
        {
            var main = await dispatcher.InvokeAsync(() => Guarded(() => MainPhaseAsync(dispatcher, site, options, Path.Combine(temp, "a"))));
            report["engine"] = main;
            ok &= main["ok"]?.GetValue<bool>() == true;
            var plain = await dispatcher.InvokeAsync(() => Guarded(() => AutoplayPhaseAsync(dispatcher, site, options, Path.Combine(temp, "b"))));
            report["autoplayWithoutFlag"] = plain;
            if (options.YouTube)
                report["youtube"] = await dispatcher.InvokeAsync(() => Guarded(() => YouTubePhaseAsync(dispatcher, options, Path.Combine(temp, "c"))));
        }
        finally
        {
            try { Directory.Delete(temp, recursive: true); } catch (Exception) { }
        }
        report["ok"] = ok;
        report["finishedAt"] = DateTimeOffset.UtcNow.ToString("o");
        Write(report, options.Out);
        return options.Strict && !ok ? 1 : 0;
    }

    static async Task<JsonObject> Guarded(Func<Task<JsonObject>> phase)
    {
        try { return await phase(); }
        catch (Exception e)
        {
            Say("phase failed: " + e);
            return new JsonObject { ["ok"] = false, ["error"] = e.ToString() };
        }
    }

    static void Write(JsonObject report, string path)
    {
        var text = report.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
        Console.WriteLine(text);
        try
        {
            var full = Path.GetFullPath(path);
            Directory.CreateDirectory(Path.GetDirectoryName(full)!);
            File.WriteAllText(full, text);
            Say("report written to " + full);
        }
        catch (Exception e) { Say("could not write the report: " + e.Message); }
    }

    static string Arguments(Options options) =>
        FakeSite.NoNetworkArgument + (options.OcclusionOff ? " --disable-features=CalculateNativeWinOcclusion" : "");

    // a), c) e il resto: due piastre, il motore, una dissolvenza, una pausa lunga, un rifiuto

    static async Task<JsonObject> MainPhaseAsync(WebDispatcher dispatcher, FakeSite site, Options options, string folder)
    {
        var result = new JsonObject();
        WebEnvironment? env = null;
        env = await WebEnvironment.CreateAsync(dispatcher, new WebEnvironmentOptions
        {
            UserDataFolder = folder,
            ExtraArguments = Arguments(options),
            ConfigureView = view => FakeSiteHost.Install(view, env!.Core, site),
        });
        result["browserVersion"] = env.Core.BrowserVersionString;
        result["arguments"] = WebEnvironment.Arguments(env.Options);
        var engine = await WebEngine.CreateAsync(env, WebStore.Persistent("probe"),
            new WebEngine.EngineSettings { CrossfadeSeconds = 3 },
            new WebDeck.Configuration { Silent = true, Host = options.Host, LoadTimeout = 20 });
        var a = new WebItem("a", TrackA, 30, "album-a");
        var b = new WebItem("b", TrackB, 30, "album-b");
        engine.OnNeedsNext = () => { if (engine.Current == a) engine.PrepareNext(b); };
        try
        {
            // il sito nelle due piastre
            var warm = Stopwatch.StartNew();
            var ready = await Task.WhenAll(engine.Decks.Select(d => d.WarmUpAsync()));
            result["warmUp"] = new JsonObject { ["ok"] = ready.All(x => x), ["seconds"] = Round(warm.Elapsed.TotalSeconds) };
            Say($"warm up: {string.Join(", ", ready)} in {warm.Elapsed.TotalSeconds:0.0} s");

            // a) parte, e Web Audio riceve i campioni
            var load = Stopwatch.StartNew();
            await engine.LoadAsync(a, autoplay: true);
            var deck = engine.Decks.First(d => d.VideoId == TrackA);
            result["load"] = new JsonObject
            {
                ["state"] = engine.State.ToString(),
                ["seconds"] = Round(load.Elapsed.TotalSeconds),
                ["loadToFirstAudio"] = Round(deck.Timings.LoadToFirstAudio),
            };
            Say($"load: {engine.State} in {load.Elapsed.TotalSeconds:0.00} s");
            await Task.Delay(1500);
            var levels = await BestLevelsAsync(deck);
            var page = await PageReportAsync(deck);
            var status = await deck.DiagnosticsAsync();
            var graphOk = levels.Available && levels.Rms > 0.01;
            result["graph"] = new JsonObject
            {
                ["ok"] = graphOk,
                ["available"] = levels.Available,
                ["rms"] = Round(levels.Rms, 5),
                ["peak"] = Round(levels.Peak, 5),
                ["expectedRms"] = Round(0.3 / Math.Sqrt(2), 5),
                ["context"] = Text(status, "sound", "context"),
                ["mode"] = Text(status, "sound", "mode"),
                ["visibility"] = Text(status, "visibility"),
                ["mseFlacSupported"] = page?["supported"]?.DeepClone(),
                ["autoplay"] = page?["autoplay"]?.DeepClone(),
                ["autoplayError"] = page?["autoplayError"]?.DeepClone(),
            };
            Say($"graph: rms {levels.Rms:0.0000}, context {Text(status, "sound", "context")}, visibility {Text(status, "visibility")}");

            // la dissolvenza incrociata: vicino alla fine, il brano dopo si prepara e sfuma dentro
            engine.Seek(Math.Max(0, engine.Duration - 8));
            var crossed = await WaitAsync(25, () => engine.LastTransition is not null && engine.Current == b);
            result["crossfade"] = new JsonObject
            {
                ["ok"] = crossed && engine.LastTransition?.Kind == WebTransitionReport.TransitionKind.Crossfade,
                ["kind"] = engine.LastTransition?.Kind.ToString(),
                ["fadeSeconds"] = Round(engine.LastTransition?.FadeSeconds),
                ["startLatency"] = Round(engine.LastTransition?.StartLatency),
                ["overlap"] = Round(engine.LastTransition?.Overlap),
                ["state"] = engine.State.ToString(),
            };
            Say($"crossfade: {engine.LastTransition?.Kind} overlap {engine.LastTransition?.Overlap:0.00}");
            await WaitAsync(5, () => engine.State == WebDeckState.Playing);

            // c) in pausa e nascosta per un po', poi riparte?
            engine.Pause();
            var paused = engine.Decks.First(d => d.VideoId == TrackB);
            var before = Text(await paused.DiagnosticsAsync(), "visibility");
            Say($"paused for {options.PauseSeconds:0} s");
            var samples = new JsonArray();
            var pauseClock = Stopwatch.StartNew();
            while (pauseClock.Elapsed.TotalSeconds < options.PauseSeconds)
            {
                var step = Math.Min(60, options.PauseSeconds - pauseClock.Elapsed.TotalSeconds);
                await Task.Delay(TimeSpan.FromSeconds(Math.Max(0.1, step)));
                samples.Add(new JsonObject
                {
                    ["at"] = Round(pauseClock.Elapsed.TotalSeconds),
                    ["visibility"] = Text(await paused.DiagnosticsAsync(), "visibility"),
                    ["state"] = paused.State.ToString(),
                });
            }
            var resume = Stopwatch.StartNew();
            var startPosition = engine.Position;
            engine.Play();
            var playing = await WaitAsync(10, () => engine.State == WebDeckState.Playing);
            var resumeSeconds = resume.Elapsed.TotalSeconds;
            var moved = await WaitAsync(10, () => engine.Position > startPosition + 0.5);
            var resumedLevels = await BestLevelsAsync(paused);
            result["resume"] = new JsonObject
            {
                ["ok"] = playing && moved,
                ["pausedSeconds"] = Round(options.PauseSeconds),
                ["secondsToPlaying"] = Round(resumeSeconds),
                ["positionAdvanced"] = moved,
                ["rmsAfter"] = Round(resumedLevels.Rms, 5),
                ["visibilityBefore"] = before,
                ["samples"] = samples,
            };
            Say($"resume: playing {playing} in {resumeSeconds:0.00} s, moving {moved}");

            // il rifiuto del sito: la piastra si ferma e lo dice, non riprova
            var spare = engine.Decks.First(d => d.VideoId != TrackB);
            var refused = await spare.LoadAsync(FakeSite.BlockedId, 0, autoplay: true);
            result["blocked"] = new JsonObject
            {
                ["ok"] = refused.Kind == WebDeckStateKind.Blocked && refused.Reason?.Kind == WebBlockKind.Unavailable,
                ["state"] = refused.ToString(),
            };
            Say($"blocked: {refused}");

            result["memoryBytes"] = env.WorkingSetBytes();
            result["ok"] = (result["warmUp"]?["ok"]?.GetValue<bool>() ?? false) && graphOk &&
                           (result["crossfade"]?["ok"]?.GetValue<bool>() ?? false) &&
                           (result["resume"]?["ok"]?.GetValue<bool>() ?? false) &&
                           (result["blocked"]?["ok"]?.GetValue<bool>() ?? false);
        }
        finally
        {
            engine.Invalidate();
        }
        return result;
    }

    // b) senza il flag dell'autoplay: Chromium lascia partire lo stesso?

    static async Task<JsonObject> AutoplayPhaseAsync(WebDispatcher dispatcher, FakeSite site, Options options, string folder)
    {
        var result = new JsonObject();
        WebEnvironment? env = null;
        env = await WebEnvironment.CreateAsync(dispatcher, new WebEnvironmentOptions
        {
            UserDataFolder = folder,
            AutoplayWithoutGesture = false,
            ExtraArguments = Arguments(options),
            ConfigureView = view => FakeSiteHost.Install(view, env!.Core, site),
        });
        result["arguments"] = WebEnvironment.Arguments(env.Options);
        var deck = await WebDeck.CreateAsync(env, "solo", WebStore.NonPersistent,
            new WebDeck.Configuration { Silent = true, Host = options.Host, LoadTimeout = 15 });
        try
        {
            var state = await deck.LoadAsync(TrackA, 0, autoplay: true);
            await Task.Delay(1000);
            var page = await PageReportAsync(deck);
            var status = await deck.DiagnosticsAsync();
            var levels = await BestLevelsAsync(deck);
            result["state"] = state.ToString();
            result["autoplay"] = page?["autoplay"]?.DeepClone();
            result["autoplayError"] = page?["autoplayError"]?.DeepClone();
            result["context"] = Text(status, "sound", "context");
            result["rms"] = Round(levels.Rms, 5);
            result["ok"] = state == WebDeckState.Playing && levels.Rms > 0.01;
            Say($"without autoplay flag: {state}, autoplay {page?["autoplay"]}, context {Text(status, "sound", "context")}");
        }
        finally
        {
            deck.Invalidate();
        }
        return result;
    }

    // Solo a mano: il sito vero

    static async Task<JsonObject> YouTubePhaseAsync(WebDispatcher dispatcher, Options options, string folder)
    {
        var result = new JsonObject();
        var env = await WebEnvironment.CreateAsync(dispatcher, new WebEnvironmentOptions { UserDataFolder = folder });
        var deck = await WebDeck.CreateAsync(env, "youtube", WebStore.Persistent("probe"),
            new WebDeck.Configuration { Silent = true, Host = options.Host });
        try
        {
            var warm = Stopwatch.StartNew();
            result["siteReady"] = await deck.WarmUpAsync();
            result["warmUpSeconds"] = Round(warm.Elapsed.TotalSeconds);
            result["signedIn"] = deck.IsSignedIn;
            result["stateAfterWarmUp"] = deck.State.ToString();
            if (options.Video is { } video)
            {
                var state = await deck.LoadAsync(video, 0, autoplay: true);
                await Task.Delay(2000);
                var levels = await BestLevelsAsync(deck);
                var status = await deck.DiagnosticsAsync();
                result["video"] = video;
                result["state"] = state.ToString();
                result["blockReason"] = state.Reason?.Kind.ToString();
                result["rms"] = Round(levels.Rms, 5);
                result["context"] = Text(status, "sound", "context");
                result["adsAnnounced"] = deck.AdsAnnounced;
                result["loudnessLufs"] = Round(deck.LoudnessLufs);
            }
            result["memoryBytes"] = env.WorkingSetBytes();
        }
        finally
        {
            deck.Invalidate();
        }
        return result;
    }

    // Aiuti

    static async Task<WebLevels> BestLevelsAsync(WebDeck deck)
    {
        // l'analizzatore guarda una finestra sola: si legge qualche volta e si tiene la più forte
        var best = WebLevels.None;
        for (var i = 0; i < 5; i++)
        {
            var l = await deck.RefreshLevelsAsync();
            if (l.Rms >= best.Rms) best = l;
            await Task.Delay(150);
        }
        return best;
    }

    static async Task<JsonNode?> PageReportAsync(WebDeck deck)
    {
        var raw = await deck.EvaluateAsync("return JSON.stringify(window.__probe || null);");
        var text = WebDeck.DecodeString(raw);
        return text is null ? null : JsonNode.Parse(text);
    }

    static async Task<bool> WaitAsync(double seconds, Func<bool> done)
    {
        var end = Stopwatch.StartNew();
        while (end.Elapsed.TotalSeconds < seconds)
        {
            if (done()) return true;
            await Task.Delay(50);
        }
        return done();
    }

    static string? Text(JsonElement? element, params string[] path)
    {
        if (element is not { } e) return null;
        foreach (var key in path)
        {
            if (e.ValueKind != JsonValueKind.Object || !e.TryGetProperty(key, out e)) return null;
        }
        return e.ValueKind == JsonValueKind.String ? e.GetString() : e.ToString();
    }

    [DllImport("winmm.dll")]
    static extern uint waveOutGetNumDevs();

    static double? Round(double? value, int digits = 3) => value is double v && double.IsFinite(v) ? Math.Round(v, digits) : null;

    // Per controllare la pagina finta e gli script fuori da Windows (in un Chromium qualunque)

    static int DumpSite(string folder)
    {
        Directory.CreateDirectory(Path.Combine(folder, "media"));
        var site = new FakeSite([(TrackA, 440, 30), (TrackB, 660, 30)]);
        foreach (var path in site.Paths)
        {
            var file = site.File(path)!.Value;
            File.WriteAllBytes(Path.Combine(folder, path == "/" ? "index.html" : path.TrimStart('/')), file.Body);
        }
        File.WriteAllText(Path.Combine(folder, "document-start.js"), WebScripts.DocumentStart(true, WebSoundPath.Graph, silent: true));
        File.WriteAllText(Path.Combine(folder, "page-scripts.json"), JsonSerializer.Serialize(new Dictionary<string, string>
        {
            ["info"] = WebScripts.Call(WebPageScripts.Info),
            ["load"] = WebScripts.Call(WebPageScripts.Load, [new("id", TrackA), new("start", 0.0), new("cue", false)]),
            ["want"] = WebScripts.Call("return window.__deck ? window.__deck.want(token, playing, loading) : false",
                [new("token", 1), new("playing", true), new("loading", true)]),
            ["levels"] = WebScripts.Call("return window.__sound ? JSON.stringify(window.__sound.levels()) : '{}'"),
            ["status"] = WebScripts.Call("return window.__deck ? JSON.stringify(window.__deck.status()) : '{}'"),
            ["searchWithReply"] = WebScripts.CallWithReply(WebPageScripts.Search, 5, [new("query", "probe"), new("params", "")]),
        }));
        Console.WriteLine("site written to " + Path.GetFullPath(folder));
        return 0;
    }
}
