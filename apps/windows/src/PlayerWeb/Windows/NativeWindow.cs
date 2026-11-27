using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace PlayerWeb.Windows;

/// <summary>
/// Una finestra di Windows fatta a mano, con la sua procedura in C#. Una sola classe di finestra per tutto il processo;
/// ogni finestra si ritrova dal suo handle. Va creata e distrutta sul filo che fa girare i suoi messaggi.
/// </summary>
[SupportedOSPlatform("windows")]
internal abstract unsafe class NativeWindow : IDisposable
{
    const string ClassName = "PlayerWebHost";
    static readonly object Lock = new();
    static readonly Dictionary<IntPtr, NativeWindow> Windows = new();
    static bool _registered;
    [ThreadStatic] static NativeWindow? _creating;

    public IntPtr Handle { get; private set; }
    public bool IsAlive => Handle != IntPtr.Zero;

    protected void Create(uint exStyle, uint style, int x, int y, int width, int height, IntPtr parent, string? title)
    {
        Register();
        _creating = this;
        try
        {
            var hwnd = Win32.CreateWindowExW(exStyle, ClassName, title, style, x, y, width, height, parent, IntPtr.Zero,
                Win32.GetModuleHandleW(null), IntPtr.Zero);
            if (hwnd == IntPtr.Zero) throw new InvalidOperationException($"CreateWindowEx failed ({Marshal.GetLastPInvokeError()})");
            Handle = hwnd;
            lock (Lock) Windows[hwnd] = this;
        }
        finally { _creating = null; }
    }

    static void Register()
    {
        lock (Lock)
        {
            if (_registered) return;
            fixed (char* name = ClassName)
            {
                var wc = new Win32.WNDCLASSEXW
                {
                    cbSize = (uint)sizeof(Win32.WNDCLASSEXW),
                    lpfnWndProc = &WndProc,
                    hInstance = Win32.GetModuleHandleW(null),
                    hCursor = Win32.LoadCursorW(IntPtr.Zero, Win32.IDC_ARROW),
                    lpszClassName = name,
                };
                // una classe già registrata da un'altra parte del processo va bene lo stesso
                Win32.RegisterClassExW(&wc);
            }
            _registered = true;
        }
    }

    /// <summary>I messaggi della finestra. Torna <c>null</c> per lasciarli a Windows.</summary>
    protected abstract IntPtr? OnMessage(uint msg, IntPtr wParam, IntPtr lParam);

    /// <summary>Chiamato quando Windows ha distrutto la finestra (anche se non l'abbiamo chiesto noi).</summary>
    protected virtual void OnDestroyed() { }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    static IntPtr WndProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam)
    {
        try
        {
            NativeWindow? window;
            lock (Lock) Windows.TryGetValue(hwnd, out window);
            if (window is null && _creating is { } creating)
            {
                // i primi messaggi arrivano dentro CreateWindowEx, prima che l'handle sia conosciuto
                creating.Handle = hwnd;
                lock (Lock) Windows[hwnd] = creating;
                window = creating;
            }
            if (window is not null)
            {
                if (msg == Win32.WM_NCDESTROY)
                {
                    lock (Lock) Windows.Remove(hwnd);
                    window.Handle = IntPtr.Zero;
                    window.OnDestroyed();
                }
                else if (window.OnMessage(msg, wParam, lParam) is { } handled)
                {
                    return handled;
                }
            }
        }
        catch (Exception e)
        {
            // un'eccezione qui chiuderebbe il processo: la si scrive e si va avanti
            System.Diagnostics.Debug.WriteLine($"PlayerWeb: errore nella procedura della finestra: {e}");
        }
        return Win32.DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    public virtual void Dispose()
    {
        if (Handle != IntPtr.Zero) Win32.DestroyWindow(Handle);
        Handle = IntPtr.Zero;
        GC.SuppressFinalize(this);
    }
}

/// <summary>Una finestra di soli messaggi: non si vede mai, serve per ricevere lavoro da altri fili.</summary>
[SupportedOSPlatform("windows")]
internal sealed class MessageWindow : NativeWindow
{
    readonly Func<uint, IntPtr, IntPtr, IntPtr?> _handler;

    public MessageWindow(Func<uint, IntPtr, IntPtr, IntPtr?> handler)
    {
        _handler = handler;
        Create(0, 0, 0, 0, 0, 0, Win32.HWND_MESSAGE, null);
    }

    protected override IntPtr? OnMessage(uint msg, IntPtr wParam, IntPtr lParam) => _handler(msg, wParam, lParam);
}
