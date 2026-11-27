using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using PlayerWindows.Discord;

namespace PlayerWindows.Tests;

/// <summary>La memoria dei ritardi delle uscite: codice puro.</summary>
public class OutputLatencyStoreTests
{
    static string TempFolder() => Path.Combine(Path.GetTempPath(), "playerwindows-tests-" + Guid.NewGuid().ToString("N"));

    [Fact]
    public void RicordaPerUscitaEFraUnAvvioELAltro()
    {
        var folder = TempFolder();
        try
        {
            var store = new OutputLatencyStore(folder);
            const string headphones = "{0.0.0.00000000}.{8e1f2c4a-0000-4000-8000-000000000001}";
            Assert.Equal(0, store.Milliseconds(headphones));
            Assert.Equal(0, store.Milliseconds(null));
            store.Set(headphones, 220.4);
            Assert.Equal(220, store.Milliseconds(headphones));
            Assert.Equal(0.22, store.Seconds(headphones), 6);
            // un'altra memoria sullo stesso file vede lo stesso
            var again = new OutputLatencyStore(folder);
            Assert.Equal(220, again.Milliseconds(headphones));
            // fuori scala si tiene dentro, zero lo toglie
            again.Set(headphones, 5000);
            Assert.Equal(OutputLatencyStore.MaxMilliseconds, again.Milliseconds(headphones));
            again.Set(headphones, -3);
            Assert.Empty(again.All);
        }
        finally { try { Directory.Delete(folder, true); } catch (IOException) { } }
    }

    [Fact]
    public void UnFileRovinatoRiparteDaVuoto()
    {
        var folder = TempFolder();
        try
        {
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, OutputLatencyStore.FileName), "{ rotto");
            var store = new OutputLatencyStore(folder);
            Assert.Equal(0, store.Milliseconds("x"));
            store.Set("x", 150);
            Assert.Equal(150, new OutputLatencyStore(folder).Milliseconds("x"));
        }
        finally { try { Directory.Delete(folder, true); } catch (IOException) { } }
    }
}

/// <summary>I simboli dei tasti nella barra: disegnati in pixel, codice puro.</summary>
public class ThumbIconsTests
{
    static byte Alpha(uint[] pixels, int size, double u, double v) =>
        (byte)(pixels[(int)(v * size) * size + (int)(u * size)] >> 24);

    [Fact]
    public void ISimboliHannoLaLoroForma()
    {
        const int size = 32;
        var play = ThumbIcons.Draw(ThumbGlyph.Play, size, 0xFFFFFF);
        Assert.Equal(255, Alpha(play, size, 0.45, 0.5));
        Assert.Equal(0, Alpha(play, size, 0.05, 0.05));
        Assert.Equal(0, Alpha(play, size, 0.9, 0.5));
        var pause = ThumbIcons.Draw(ThumbGlyph.Pause, size, 0xFFFFFF);
        Assert.Equal(255, Alpha(pause, size, 0.35, 0.5));
        // fra le due barre c'è aria
        Assert.Equal(0, Alpha(pause, size, 0.5, 0.5));
        var next = ThumbIcons.Draw(ThumbGlyph.Next, size, 0x202020);
        var previous = ThumbIcons.Draw(ThumbGlyph.Previous, size, 0x202020);
        Assert.Equal(255, Alpha(next, size, 0.72, 0.5));
        Assert.Equal(255, Alpha(previous, size, 0.28, 0.5));
        // il colore è quello chiesto, i bordi sono morbidi
        Assert.Equal(0x202020u, next.First(p => p != 0) & 0xFFFFFF);
        Assert.Contains(play, p => (p >> 24) is > 0 and < 255);
    }
}

/// <summary>Le prove che chiedono Windows: si saltano altrove.</summary>
public class WindowsOnlyTests
{
    [Fact]
    public void LIdentitàDellApp()
    {
        Assert.True(AppIdentity.IsValid("com.carpa.player"));
        Assert.False(AppIdentity.IsValid("con uno spazio"));
        Assert.False(AppIdentity.IsValid(new string('a', 129)));
        Assert.SkipUnless(OperatingSystem.IsWindows(), "Windows only");
        if (!OperatingSystem.IsWindows()) return;
        AppIdentity.SetAppUserModelId("PlayerWindows.Tests");
        Assert.Equal("PlayerWindows.Tests", AppIdentity.AppUserModelId());
    }

    [Fact]
    public void IlSegretoNellaGestioneCredenziali()
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "Windows only");
        if (!OperatingSystem.IsWindows()) return;
        // un conto a parte, mai la sessione vera
        var store = new CredentialStore("player-windows-tests", "prova-" + Guid.NewGuid().ToString("N"), "Player tests");
        try
        {
            Assert.Null(store.Load());
            store.Save("token-è-ü-1");
            Assert.Equal("token-è-ü-1", store.Load());
            store.Save("secondo");
            Assert.Equal("secondo", store.Load());
        }
        finally
        {
            store.Clear();
        }
        Assert.Null(store.Load());
        // togliere quello che non c'è va bene
        store.Clear();
        Assert.Throws<ArgumentException>(() => store.Save(new string('x', CredentialStore.MaxSecretBytes + 1)));
    }

    [Fact]
    public void ITastiNellaBarra()
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "Windows only");
        if (!OperatingSystem.IsWindows()) return;
        Assert.NotEqual(0u, TaskbarButtons.TaskbarButtonCreatedMessage);
        var icon = ThumbIcons.ToIcon(ThumbIcons.Draw(ThumbGlyph.Play, 24, 0xFFFFFF), 24);
        Assert.NotEqual(IntPtr.Zero, icon);
        ThumbIcons.DestroyIcon(icon);
        // senza finestra i tasti non si aggiungono, ma i clic si riconoscono lo stesso
        using var buttons = new TaskbarButtons(IntPtr.Zero);
        var pressed = new List<TaskbarButton>();
        buttons.Pressed += pressed.Add;
        const uint WM_COMMAND = 0x0111;
        Assert.True(buttons.ProcessMessage(WM_COMMAND, (IntPtr)((0x1800 << 16) | 0x5101), IntPtr.Zero));
        Assert.True(buttons.ProcessMessage(WM_COMMAND, (IntPtr)((0x1800 << 16) | 0x5102), IntPtr.Zero));
        Assert.False(buttons.ProcessMessage(WM_COMMAND, (IntPtr)0x5100, IntPtr.Zero));
        Assert.Equal([TaskbarButton.PlayPause, TaskbarButton.Next], pressed);
        buttons.Update(playing: true, canPrevious: false);
    }

    [Fact]
    public async Task IControlliMultimedialiDiWindows()
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "Windows only");
        if (!OperatingSystem.IsWindows()) return;
        var hwnd = HiddenWindow.Create();
        try
        {
            MediaControls controls;
            try { controls = new MediaControls(hwnd); }
            catch (COMException e)
            {
                // alcune edizioni server di Windows non hanno il servizio dei controlli multimediali
                Assert.Skip($"system media controls are not available here (0x{e.HResult:X8})");
                return;
            }
            using (controls)
            {
                await controls.SetNowPlayingAsync(new NowPlaying { Title = "Probe", Artist = "Tone", Album = "Tests", Duration = 30, ArtworkBytes = TinyPng });
                controls.SetPlaying(true);
                controls.SetAvailable(canPrevious: false, canNext: true);
                controls.SetTimeline(12, 30);
                await controls.SetNowPlayingAsync(null);
            }
        }
        finally { HiddenWindow.Destroy(hwnd); }
    }

    [Fact]
    public async Task DiscordSuUnaNamedPipe()
    {
        Assert.SkipUnless(OperatingSystem.IsWindows(), "Windows only");
        if (!OperatingSystem.IsWindows()) return;
        var name = "player-tests-ipc-" + Guid.NewGuid().ToString("N");
        await using var server = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        var waiting = server.WaitForConnectionAsync();
        var connector = new NamedPipeDiscordConnector(["player-tests-missing", name], TimeSpan.FromMilliseconds(300));
        Assert.Null(await connector.OpenAsync("player-tests-missing", CancellationToken.None));
        var client = await connector.OpenAsync(name, CancellationToken.None);
        Assert.NotNull(client);
        await waiting;
        var discord = new FakeDiscord(server);
        var (greeting, connection) = await DiscordConnection.ConnectAsync(client, "app", TimeSpan.FromSeconds(5));
        Assert.Equal(DiscordConnection.Greeting.Ready, greeting);
        Assert.True(await connection!.SendAsync(DiscordFrames.CommandBody(1, null, "n")));
        Assert.Equal(DiscordFrames.Frame, (await discord.NextAsync()).Opcode);
        await connection.DisposeAsync();
    }

    // un PNG di un pixel, per la copertina
    static readonly byte[] TinyPng = Convert.FromBase64String(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==");
}

/// <summary>Una finestra vera ma mai mostrata, per le API che vogliono un HWND.</summary>
[SupportedOSPlatform("windows")]
static partial class HiddenWindow
{
    public static IntPtr Create() => CreateWindowExW(0, "STATIC", "player-tests", 0x80000000 /* WS_POPUP */, -32000, -32000, 10, 10,
        IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);

    public static void Destroy(IntPtr hwnd) { if (hwnd != IntPtr.Zero) DestroyWindow(hwnd); }

    [LibraryImport("user32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial IntPtr CreateWindowExW(uint exStyle, string className, string name, uint style, int x, int y, int width, int height,
        IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool DestroyWindow(IntPtr hwnd);
}
