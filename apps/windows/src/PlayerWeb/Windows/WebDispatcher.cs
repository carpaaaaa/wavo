using System.Collections.Concurrent;
using System.Runtime.Versioning;
using PlayerWeb.Windows;

namespace PlayerWeb;

/// <summary>
/// Il filo su cui vive tutto il lettore web: WebView2 vuole che controller, viste e finestre si tocchino sempre dal
/// filo che li ha creati, e che quel filo faccia girare i messaggi di Windows. È il <c>@MainActor</c> del Mac.
///
/// Due modi:
/// <list type="bullet">
/// <item><see cref="StartThread"/>: un filo STA tutto nostro, con il suo giro dei messaggi (le prove e lo strumento
/// della Fase 0 usano questo, e va bene anche per l'app);</item>
/// <item><see cref="FromCurrent"/>: il filo da cui lo si chiama, che deve già far girare i messaggi di Windows (il filo
/// dell'interfaccia di Avalonia). Così l'app tocca il motore senza saltare da un filo all'altro.</item>
/// </list>
/// I metodi pubblici di <see cref="WebDeck"/>, <see cref="WebEngine"/> e <see cref="WebAccount"/> vanno chiamati da
/// questo filo (lo controllano); gli eventi arrivano su questo filo.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WebDispatcher : IDisposable
{
    readonly SynchronizationContext _context;
    readonly Thread _thread;
    readonly bool _owned;
    MessageWindow? _window;
    readonly ConcurrentQueue<Action> _queue = new();
    const uint WorkMessage = Win32.WM_APP + 1;

    WebDispatcher(SynchronizationContext context, Thread thread, bool owned)
    {
        _context = context; _thread = thread; _owned = owned;
    }

    /// <summary>Il contesto da usare per <c>await</c> dentro il lettore: le continuazioni tornano su questo filo.</summary>
    public SynchronizationContext Context => _context;

    public bool CheckAccess() => Thread.CurrentThread == _thread;

    public void VerifyAccess()
    {
        if (!CheckAccess()) throw new InvalidOperationException("The web player must be used from its own thread (WebDispatcher).");
    }

    /// <summary>Un filo nuovo, STA, che fa girare i messaggi finché non si chiama <see cref="Dispose"/>.</summary>
    public static WebDispatcher StartThread(string name = "player-web")
    {
        var ready = new TaskCompletionSource<WebDispatcher>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            WebDispatcher? dispatcher = null;
            try
            {
                var context = new LoopContext();
                dispatcher = new WebDispatcher(context, Thread.CurrentThread, owned: true);
                context.Owner = dispatcher;
                dispatcher._window = new MessageWindow(dispatcher.OnMessage);
                SynchronizationContext.SetSynchronizationContext(context);
                ready.SetResult(dispatcher);
            }
            catch (Exception e)
            {
                ready.TrySetException(e);
                return;
            }
            dispatcher.RunLoop();
        })
        {
            Name = name,
            IsBackground = true,
        };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return ready.Task.GetAwaiter().GetResult();
    }

    /// <summary>Il filo di adesso, col suo contesto (quello dell'interfaccia di Avalonia, per esempio).</summary>
    public static WebDispatcher FromCurrent()
    {
        var context = SynchronizationContext.Current
            ?? throw new InvalidOperationException("FromCurrent needs a thread with a SynchronizationContext and a Windows message loop.");
        return new WebDispatcher(context, Thread.CurrentThread, owned: false);
    }

    /// <summary>Mette un lavoro in coda sul filo, senza aspettare.</summary>
    public void Post(Action action) => _context.Post(_ => action(), null);

    /// <summary>Fa un lavoro sul filo e ne aspetta la fine. Dal filo stesso lo fa subito.</summary>
    public Task InvokeAsync(Func<Task> work) => InvokeAsync(async () => { await work(); return true; });

    public Task<T> InvokeAsync<T>(Func<Task<T>> work)
    {
        if (CheckAccess()) return work();
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        Post(async () =>
        {
            try { done.SetResult(await work()); }
            catch (Exception e) { done.SetException(e); }
        });
        return done.Task;
    }

    public Task<T> InvokeAsync<T>(Func<T> work) => InvokeAsync(() => Task.FromResult(work()));

    public Task InvokeAsync(Action work) => InvokeAsync(() => { work(); return true; });

    // Il giro dei messaggi del filo nostro

    unsafe void RunLoop()
    {
        Win32.MSG msg;
        while (Win32.GetMessageW(&msg, IntPtr.Zero, 0, 0) > 0)
        {
            Win32.TranslateMessage(&msg);
            Win32.DispatchMessageW(&msg);
        }
        Drain();
    }

    IntPtr? OnMessage(uint msg, IntPtr wParam, IntPtr lParam)
    {
        if (msg != WorkMessage) return null;
        Drain();
        return IntPtr.Zero;
    }

    void Drain()
    {
        while (_queue.TryDequeue(out var action))
        {
            try { action(); }
            catch (Exception e) { System.Diagnostics.Debug.WriteLine($"PlayerWeb: errore in un lavoro del filo: {e}"); }
        }
    }

    void Enqueue(Action action)
    {
        _queue.Enqueue(action);
        if (_window is { Handle: var h } && h != IntPtr.Zero) Win32.PostMessageW(h, WorkMessage, IntPtr.Zero, IntPtr.Zero);
    }

    public void Dispose()
    {
        if (!_owned) return;
        Enqueue(() =>
        {
            _window?.Dispose();
            _window = null;
            Win32.PostQuitMessage(0);
        });
    }

    /// <summary>Il contesto del filo nostro: ogni continuazione diventa un messaggio alla finestra di soli messaggi.</summary>
    sealed class LoopContext : SynchronizationContext
    {
        public WebDispatcher? Owner;

        public override void Post(SendOrPostCallback d, object? state) => Owner!.Enqueue(() => d(state));

        public override void Send(SendOrPostCallback d, object? state)
        {
            if (Owner!.CheckAccess()) { d(state); return; }
            using var done = new ManualResetEventSlim();
            Exception? error = null;
            Owner.Enqueue(() =>
            {
                try { d(state); }
                catch (Exception e) { error = e; }
                finally { done.Set(); }
            });
            done.Wait();
            if (error is not null) throw error;
        }

        public override SynchronizationContext CreateCopy() => this;
    }
}
