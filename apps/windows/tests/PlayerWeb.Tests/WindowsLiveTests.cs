// Le prove che aprono WebView2 davvero: solo su Windows col runtime installato (le macchine di GitHub ce l'hanno e
// hanno una sessione col desktop). Il sito è quello finto della prova della Fase 0, servito dal codice: nessuna
// richiesta esce. Le finestre stanno fuori schermo e l'uscita è a -100 dB: niente si vede, niente si sente.
using System.Runtime.Versioning;
using PlayerWeb;
using Probe.Sito;

namespace PlayerWeb.Tests;

public class WindowsLiveTests
{
    static void RequireWindows()
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "WebView2 runs only on Windows");
        if (OperatingSystem.IsWindows())
            Assert.SkipWhen(WebEnvironment.RuntimeVersion() is null, "the WebView2 runtime is not installed");
    }

    [SupportedOSPlatform("windows")]
    static async Task<T> WithDeckAsync<T>(Func<WebDeck, Task<T>> work)
    {
        var site = new FakeSite([("probeaaaaaa", 440, 12), (FakeSite.BlockedId, 220, 2)]);
        var folder = Path.Combine(Path.GetTempPath(), "playerweb-live-" + Guid.NewGuid().ToString("N"));
        using var dispatcher = WebDispatcher.StartThread("playerweb-tests");
        try
        {
            return await dispatcher.InvokeAsync(async () =>
            {
                WebEnvironment? env = null;
                env = await WebEnvironment.CreateAsync(dispatcher, new WebEnvironmentOptions
                {
                    UserDataFolder = folder,
                    ExtraArguments = FakeSite.NoNetworkArgument,
                    ConfigureView = view => FakeSiteHost.Install(view, env!.Core, site),
                });
                var deck = await WebDeck.CreateAsync(env, "test", WebStore.NonPersistent,
                    new WebDeck.Configuration { Silent = true, LoadTimeout = 20 });
                try { return await work(deck); }
                finally { deck.Invalidate(); }
            });
        }
        finally
        {
            try { Directory.Delete(folder, recursive: true); } catch (Exception) { }
        }
    }

    [Fact(Timeout = 120_000)]
    public async Task UnaPiastraSuonaEIlGrafoSenteIlSuono()
    {
        RequireWindows();
        if (!OperatingSystem.IsWindows()) return;
        var (state, rms, mode) = await WithDeckAsync(async deck =>
        {
            Assert.True(await deck.WarmUpAsync());
            var s = await deck.LoadAsync("probeaaaaaa", 0, autoplay: true);
            await Task.Delay(1500);
            var best = 0.0;
            for (var i = 0; i < 5; i++) { best = Math.Max(best, (await deck.RefreshLevelsAsync()).Rms); await Task.Delay(150); }
            var status = await deck.DiagnosticsAsync();
            var m = status is { } st && st.TryGetProperty("sound", out var sound) && sound.TryGetProperty("mode", out var mm) ? mm.GetString() : null;
            return (s, best, m);
        });
        // una macchina senza nessuna uscita audio (certi server) non dice niente sul motore: lo si dice e si salta
        if ((state != WebDeckState.Playing || rms <= 0.01) && AudioDevices() == 0)
            Assert.Skip($"no audio output device on this machine (state {state}, rms {rms})");
        // i messaggi della pagina arrivano (lo stato lo portano loro) e Web Audio riceve i campioni di MediaSource
        Assert.Equal(WebDeckState.Playing, state);
        Assert.Equal("graph", mode);
        Assert.True(rms > 0.01, $"rms {rms}");
    }

    [SupportedOSPlatform("windows")]
    static uint AudioDevices() => waveOutGetNumDevs();

    [System.Runtime.InteropServices.DllImport("winmm.dll")]
    static extern uint waveOutGetNumDevs();

    [Fact(Timeout = 120_000)]
    public async Task UnRifiutoDelSitoFermaLaPiastra()
    {
        RequireWindows();
        if (!OperatingSystem.IsWindows()) return;
        var state = await WithDeckAsync(deck => deck.LoadAsync(FakeSite.BlockedId, 0, autoplay: true));
        Assert.Equal(WebDeckStateKind.Blocked, state.Kind);
        Assert.Equal(WebBlockKind.Unavailable, state.Reason?.Kind);
    }

    [Fact(Timeout = 60_000)]
    public async Task IlFiloDelLettoreFaGirareILavori()
    {
        RequireWindows();
        if (!OperatingSystem.IsWindows()) return;
        using var dispatcher = WebDispatcher.StartThread("playerweb-tests");
        var onThread = await dispatcher.InvokeAsync(async () =>
        {
            await Task.Delay(20);
            // dopo un await si torna sul filo del lettore
            return dispatcher.CheckAccess();
        });
        Assert.True(onThread);
        Assert.False(dispatcher.CheckAccess());
        Assert.Throws<InvalidOperationException>(dispatcher.VerifyAccess);
    }
}
