using System.Runtime.Versioning;
using PlayerWeb.Windows;

namespace PlayerWeb;

/// <summary>Dove sta la vista di una piastra. Nessuno dei tre si vede; cambia quanto Chromium la crede visibile.</summary>
public enum WebHostKind
{
    /// <summary>
    /// Una finestra vera, mostrata, ma fuori da ogni schermo, senza bordo, fuori dalla barra delle applicazioni, mai
    /// attivata e sorda al mouse: come la finestra trasparente del Mac. Di serie.
    /// </summary>
    Offscreen,
    /// <summary>Una finestra vera mai mostrata: per Chromium la pagina è nascosta.</summary>
    Hidden,
    /// <summary>Figlia di una finestra di soli messaggi (<c>HWND_MESSAGE</c>): niente schermo, niente disegno.</summary>
    MessageOnly,
}

/// <summary>
/// La finestra che ospita una vista WebView2. Per le piastre non si vede mai (<see cref="WebHostKind"/>); per l'accesso
/// e per le finestre dell'import è una finestra normale, mostrata, con bordo e titolo.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class WebHostWindow : NativeWindow
{
    MessageWindow? _messageParent;

    /// <summary>La misura del suo interno è cambiata: il controller va ridimensionato.</summary>
    public Action? Resized;
    /// <summary>La persona ha chiuso la finestra (solo per quelle visibili).</summary>
    public Action? CloseRequested;
    /// <summary>La finestra non c'è più.</summary>
    public Action? Destroyed;

    WebHostWindow() { }

    public static WebHostWindow CreateHidden(WebHostKind kind, int width, int height)
    {
        var window = new WebHostWindow();
        switch (kind)
        {
            case WebHostKind.MessageOnly:
                window._messageParent = new MessageWindow((_, _, _) => null);
                window.Create(0, Win32.WS_CLIPCHILDREN, 0, 0, width, height, window._messageParent.Handle, null);
                break;
            case WebHostKind.Hidden:
                window.Create(Win32.WS_EX_TOOLWINDOW | Win32.WS_EX_NOACTIVATE, Win32.WS_POPUP | Win32.WS_CLIPCHILDREN,
                    -32000, -32000, width, height, IntPtr.Zero, null);
                break;
            default:
                window.Create(Win32.WS_EX_TOOLWINDOW | Win32.WS_EX_NOACTIVATE | Win32.WS_EX_TRANSPARENT, Win32.WS_POPUP | Win32.WS_CLIPCHILDREN,
                    -32000, -32000, width, height, IntPtr.Zero, null);
                // mostrata senza prendere il fuoco, e in fondo alla pila: non ruba né la tastiera né lo sguardo
                Win32.ShowWindow(window.Handle, Win32.SW_SHOWNOACTIVATE);
                Win32.SetWindowPos(window.Handle, Win32.HWND_BOTTOM, 0, 0, 0, 0, Win32.SWP_NOMOVE | Win32.SWP_NOSIZE | Win32.SWP_NOACTIVATE);
                break;
        }
        return window;
    }

    /// <summary>Una finestra normale, centrata sulla sua proprietaria (o sullo schermo), misurata in punti logici.</summary>
    public static WebHostWindow CreateVisible(string title, int widthDip, int heightDip, IntPtr owner)
    {
        var window = new WebHostWindow();
        window.Create(owner == IntPtr.Zero ? Win32.WS_EX_APPWINDOW : 0, Win32.WS_OVERLAPPEDWINDOW | Win32.WS_CLIPCHILDREN,
            Win32.CW_USEDEFAULT, Win32.CW_USEDEFAULT, widthDip, heightDip, owner, title);
        window.PlaceCentered(widthDip, heightDip, owner);
        return window;
    }

    unsafe void PlaceCentered(int widthDip, int heightDip, IntPtr owner)
    {
        var dpi = Win32.GetDpiForWindow(Handle);
        var scale = dpi == 0 ? 1.0 : dpi / 96.0;
        var width = (int)Math.Round(widthDip * scale);
        var height = (int)Math.Round(heightDip * scale);
        Win32.RECT area;
        if (owner != IntPtr.Zero && Win32.GetWindowRect(owner, out var ownerRect)) area = ownerRect;
        else
        {
            var info = new Win32.MONITORINFO { cbSize = (uint)sizeof(Win32.MONITORINFO) };
            var monitor = Win32.MonitorFromWindow(Handle, Win32.MONITOR_DEFAULTTONEAREST);
            area = Win32.GetMonitorInfoW(monitor, &info) ? info.rcWork : new Win32.RECT { Right = width, Bottom = height };
        }
        var x = area.Left + (area.Width - width) / 2;
        var y = area.Top + (area.Height - height) / 2;
        Win32.SetWindowPos(Handle, IntPtr.Zero, x, y, width, height, Win32.SWP_NOZORDER | Win32.SWP_NOACTIVATE);
    }

    public void Show()
    {
        Win32.ShowWindow(Handle, Win32.SW_SHOWNORMAL);
        Win32.SetForegroundWindow(Handle);
    }

    public void Hide() => Win32.ShowWindow(Handle, Win32.SW_HIDE);

    public void SetTitle(string title) => Win32.SetWindowTextW(Handle, title);

    public (int Width, int Height) ClientSize =>
        Win32.GetClientRect(Handle, out var r) ? (r.Width, r.Height) : (0, 0);

    protected override IntPtr? OnMessage(uint msg, IntPtr wParam, IntPtr lParam)
    {
        switch (msg)
        {
            case Win32.WM_SIZE:
                Resized?.Invoke();
                return IntPtr.Zero;
            case Win32.WM_DPICHANGED:
                unsafe
                {
                    // Windows propone già la misura giusta per il nuovo schermo
                    var suggested = (Win32.RECT*)lParam;
                    Win32.SetWindowPos(Handle, IntPtr.Zero, suggested->Left, suggested->Top, suggested->Width, suggested->Height,
                        Win32.SWP_NOZORDER | Win32.SWP_NOACTIVATE);
                }
                return IntPtr.Zero;
            case Win32.WM_CLOSE:
                // si chiude da chi la possiede, così la vista se ne va prima della finestra
                if (CloseRequested is { } close) { close(); return IntPtr.Zero; }
                return null;
            default:
                return null;
        }
    }

    protected override void OnDestroyed() => Destroyed?.Invoke();

    public override void Dispose()
    {
        base.Dispose();
        _messageParent?.Dispose();
        _messageParent = null;
    }
}
