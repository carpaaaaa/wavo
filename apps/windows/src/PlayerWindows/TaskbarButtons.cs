using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using Microsoft.Win32;

namespace PlayerWindows;

/// <summary>I tre tasti sotto l'anteprima della finestra nella barra delle applicazioni.</summary>
public enum TaskbarButton { Previous, PlayPause, Next }

/// <summary>I testi dei suggerimenti dei tasti: visibili, in inglese, iniziale maiuscola solo alla prima parola.</summary>
public sealed record TaskbarButtonTexts
{
    public string Previous { get; init; } = "Previous";
    public string Play { get; init; } = "Play";
    public string Pause { get; init; } = "Pause";
    public string Next { get; init; } = "Next";
}

/// <summary>
/// Indietro, play/pausa e avanti sotto l'anteprima nella barra delle applicazioni (ITaskbarList3).
///
/// Come si usa: lo si crea per la finestra principale (l'HWND che Avalonia dà con <c>TryGetPlatformHandle()</c>),
/// e si passano a <see cref="ProcessMessage"/> i messaggi della finestra (con
/// <c>Win32Properties.AddWndProcHookCallback</c> di Avalonia). I tasti si aggiungono una volta quando Windows manda
/// «TaskbarButtonCreated» (di nuovo se Esplora risorse riparte); dopo cambiano solo con <see cref="Update"/>.
/// Tutto va chiamato dal filo della finestra. I tasti premuti arrivano con <see cref="Pressed"/>.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed unsafe partial class TaskbarButtons : IDisposable
{
    const uint WM_COMMAND = 0x0111;
    const int THBN_CLICKED = 0x1800;
    const uint THB_ICON = 0x2, THB_TOOLTIP = 0x4, THB_FLAGS = 0x8;
    const uint THBF_ENABLED = 0, THBF_DISABLED = 0x1;
    const uint MSGFLT_ALLOW = 1;
    const uint FirstId = 0x5100;
    static readonly Guid ClsidTaskbarList = new("56FDF344-FD6D-11d0-958A-006097C9A090");
    static readonly Guid IidTaskbarList3 = new("EA1AFB91-9E28-4B86-90E9-9E9F8A5EEFAF");

    /// <summary>Il messaggio che Windows manda quando il tasto della finestra nella barra c'è (e ogni volta che rinasce).</summary>
    public static uint TaskbarButtonCreatedMessage { get; } = RegisterWindowMessageW("TaskbarButtonCreated");

    readonly IntPtr _hwnd;
    readonly TaskbarButtonTexts _texts;
    IntPtr _list;
    bool _added;
    bool _playing;
    bool _canPrevious = true, _canNext = true;
    int _iconSize;
    readonly Dictionary<ThumbGlyph, IntPtr> _icons = new();

    public event Action<TaskbarButton>? Pressed;

    public TaskbarButtons(IntPtr hwnd, TaskbarButtonTexts? texts = null)
    {
        _hwnd = hwnd;
        _texts = texts ?? new TaskbarButtonTexts();
        // se l'app gira con i privilegi alti, questi messaggi da Esplora risorse altrimenti non arriverebbero
        ChangeWindowMessageFilterEx(hwnd, TaskbarButtonCreatedMessage, MSGFLT_ALLOW, IntPtr.Zero);
        ChangeWindowMessageFilterEx(hwnd, WM_COMMAND, MSGFLT_ALLOW, IntPtr.Zero);
        // la finestra può essere già sulla barra: si prova subito, e se non c'è ancora si aspetta il messaggio
        TryAdd();
    }

    /// <summary>
    /// Da chiamare con ogni messaggio della finestra. Vero se il messaggio era per i tasti (e allora non va passato oltre).
    /// </summary>
    public bool ProcessMessage(uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg == TaskbarButtonCreatedMessage)
        {
            // un tasto nuovo nella barra: quelli di prima non ci sono più
            Release();
            _added = false;
            TryAdd();
            return false;
        }
        if (msg != WM_COMMAND || HiWord(wParam) != THBN_CLICKED) return false;
        var id = (uint)LoWord(wParam);
        TaskbarButton? button = id switch
        {
            FirstId => TaskbarButton.Previous,
            FirstId + 1 => TaskbarButton.PlayPause,
            FirstId + 2 => TaskbarButton.Next,
            _ => null,
        };
        if (button is not { } b) return false;
        Pressed?.Invoke(b);
        return true;
    }

    /// <summary>Lo stato dei tasti: play o pausa, e se indietro e avanti si possono premere.</summary>
    public void Update(bool playing, bool canPrevious = true, bool canNext = true)
    {
        _playing = playing; _canPrevious = canPrevious; _canNext = canNext;
        if (!_added || _list == IntPtr.Zero) return;
        var buttons = stackalloc THUMBBUTTON[3];
        Fill(buttons);
        Call(16, buttons); // ThumbBarUpdateButtons
    }

    void TryAdd()
    {
        if (_added) return;
        if (_list == IntPtr.Zero)
        {
            if (CoCreateInstance(ClsidTaskbarList, IntPtr.Zero, 1, IidTaskbarList3, out var list) < 0 || list == IntPtr.Zero) return;
            _list = list;
            var vtbl = *(IntPtr**)_list;
            var hrInit = ((delegate* unmanaged[Stdcall]<IntPtr, int>)vtbl[3])(_list);
            if (hrInit < 0) { Release(); return; }
        }
        var buttons = stackalloc THUMBBUTTON[3];
        Fill(buttons);
        // ThumbBarAddButtons fallisce finché il tasto della finestra non è sulla barra, e se i tasti ci sono già:
        // in quel caso basta aggiornarli (ThumbBarUpdateButtons)
        if (Call(15, buttons) >= 0 || Call(16, buttons) >= 0) _added = true;
    }

    int Call(int slot, THUMBBUTTON* buttons)
    {
        var vtbl = *(IntPtr**)_list;
        return ((delegate* unmanaged[Stdcall]<IntPtr, IntPtr, uint, THUMBBUTTON*, int>)vtbl[slot])(_list, _hwnd, 3, buttons);
    }

    void Fill(THUMBBUTTON* buttons)
    {
        Set(ref buttons[0], FirstId, ThumbGlyph.Previous, _texts.Previous, _canPrevious);
        Set(ref buttons[1], FirstId + 1, _playing ? ThumbGlyph.Pause : ThumbGlyph.Play, _playing ? _texts.Pause : _texts.Play, true);
        Set(ref buttons[2], FirstId + 2, ThumbGlyph.Next, _texts.Next, _canNext);
    }

    void Set(ref THUMBBUTTON button, uint id, ThumbGlyph glyph, string tip, bool enabled)
    {
        button.dwMask = THB_ICON | THB_TOOLTIP | THB_FLAGS;
        button.iId = id;
        button.hIcon = Icon(glyph);
        button.dwFlags = enabled ? THBF_ENABLED : THBF_DISABLED;
        fixed (char* destination = button.szTip)
        {
            var text = tip.Length > 259 ? tip[..259] : tip;
            for (var i = 0; i < text.Length; i++) destination[i] = text[i];
            destination[text.Length] = '\0';
        }
    }

    IntPtr Icon(ThumbGlyph glyph)
    {
        // la misura delle icone piccole alla scala della finestra
        var dpi = GetDpiForWindow(_hwnd);
        var size = GetSystemMetricsForDpi(49 /* SM_CXSMICON */, dpi == 0 ? 96 : dpi);
        if (size <= 0) size = 16;
        if (size != _iconSize)
        {
            foreach (var icon in _icons.Values) ThumbIcons.DestroyIcon(icon);
            _icons.Clear();
            _iconSize = size;
        }
        if (_icons.TryGetValue(glyph, out var existing)) return existing;
        var created = ThumbIcons.ToIcon(ThumbIcons.Draw(glyph, size, GlyphColor()), size);
        _icons[glyph] = created;
        return created;
    }

    /// <summary>Simboli chiari col tema scuro di Windows, scuri con quello chiaro.</summary>
    static uint GlyphColor()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            if (key?.GetValue("SystemUsesLightTheme") is int light && light == 1) return 0x202020;
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { }
        return 0xFFFFFF;
    }

    void Release()
    {
        if (_list == IntPtr.Zero) return;
        var vtbl = *(IntPtr**)_list;
        ((delegate* unmanaged[Stdcall]<IntPtr, uint>)vtbl[2])(_list);
        _list = IntPtr.Zero;
    }

    public void Dispose()
    {
        Release();
        foreach (var icon in _icons.Values) ThumbIcons.DestroyIcon(icon);
        _icons.Clear();
    }

    static int LoWord(IntPtr value) => (int)((long)value & 0xFFFF);
    static int HiWord(IntPtr value) => (int)(((long)value >> 16) & 0xFFFF);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct THUMBBUTTON
    {
        public uint dwMask;
        public uint iId;
        public uint iBitmap;
        public IntPtr hIcon;
        public fixed char szTip[260];
        public uint dwFlags;
    }

    [LibraryImport("user32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial uint RegisterWindowMessageW(string name);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool ChangeWindowMessageFilterEx(IntPtr hwnd, uint message, uint action, IntPtr changeInfo);

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(IntPtr hwnd);

    [LibraryImport("user32.dll")]
    private static partial int GetSystemMetricsForDpi(int index, uint dpi);

    [LibraryImport("ole32.dll")]
    private static partial int CoCreateInstance(in Guid clsid, IntPtr outer, uint context, in Guid iid, out IntPtr instance);
}
