// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Auth/LoopbackReceiver.swift. In Swift ascolta con Network di
// Apple; qui con un TcpListener su 127.0.0.1 e quel poco di HTTP/1.1 che serve per leggere una riga.
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;

namespace PlayerCloud;

/// <summary>
/// Riceve il ritorno di un accesso fatto nel browser (Google, Discord) su 127.0.0.1, sul computer stesso.
///
/// L'app apre l'accesso nel browser predefinito passando la porta (<c>return_port</c>); alla fine il server riporta il
/// browser su <c>http://127.0.0.1:&lt;porta&gt;/callback?ticket=…</c> (o <c>?error=…</c>). Così nessun browser chiede di aprire
/// l'app, e funziona con qualunque browser. Si ascolta solo su 127.0.0.1: niente arriva da fuori. Il biglietto da solo
/// non serve a nessuno: vale solo con il segreto dell'app (PKCE).
/// </summary>
public sealed partial class LoopbackReceiver : IDisposable
{
    /// <summary>Quello che il browser ha riportato: un biglietto, o il codice del motivo per cui non è andata.</summary>
    public sealed record Outcome(string? Ticket, string? Error);

    public enum FailureKind { TimedOut, Cancelled, ListenerFailed }

    /// <summary>Perché non è arrivato niente.</summary>
    public sealed class Failure(FailureKind kind, string? detail = null) : Exception(detail ?? kind.ToString())
    {
        public FailureKind Kind { get; } = kind;
    }

    readonly TcpListener listener = new(IPAddress.Loopback, 0);
    readonly string pageTitle;
    readonly TaskCompletionSource<Outcome> result = new(TaskCreationOptions.RunContinuationsAsynchronously);
    readonly CancellationTokenSource stopping = new();
    int stopped;

    /// <param name="appName">Va nella paginetta che il browser mostra alla fine («Go back to …»).</param>
    public LoopbackReceiver(string appName) => pageTitle = appName;

    public void Dispose()
    {
        Cancel();
        Stop();
    }

    /// <summary>Comincia ad ascoltare e restituisce la porta scelta dal sistema.</summary>
    public Task<int> StartAsync()
    {
        try
        {
            listener.Start();
        }
        catch (SocketException error)
        {
            var failure = new Failure(FailureKind.ListenerFailed, error.Message);
            Finish(failure);
            return Task.FromException<int>(failure);
        }
        _ = AcceptAsync();
        return Task.FromResult(((IPEndPoint)listener.LocalEndpoint).Port);
    }

    /// <summary>
    /// Aspetta il ritorno dal browser, al massimo <paramref name="timeout"/> secondi. Annullare <paramref name="cancellationToken"/>
    /// chiude tutto, come <see cref="Cancel"/>.
    /// </summary>
    public async Task<Outcome> WaitAsync(double timeout, CancellationToken cancellationToken = default)
    {
        if (result.Task.IsCompleted) return await result.Task.ConfigureAwait(false);
        using var timer = new Timer(_ => Finish(new Failure(FailureKind.TimedOut)), null, TimeSpan.FromSeconds(timeout), Timeout.InfiniteTimeSpan);
        using var registration = cancellationToken.Register(() => Finish(new Failure(FailureKind.Cancelled)));
        return await result.Task.ConfigureAwait(false);
    }

    /// <summary>Smette di ascoltare. Chi aspetta riceve <see cref="FailureKind.Cancelled"/>.</summary>
    public void Cancel() => Finish(new Failure(FailureKind.Cancelled));

    // Dentro

    async Task AcceptAsync()
    {
        while (!stopping.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(stopping.Token).ConfigureAwait(false); }
            catch (SocketException error) when (error.SocketErrorCode == SocketError.ConnectionReset && !stopping.IsCancellationRequested)
            {
                // Su Windows una connessione chiusa dal browser mentre era ancora in coda (una delle due che Chrome e Edge
                // aprono in anticipo) fa fallire l'attesa con ConnectionReset: è solo quella, si continua ad ascoltare.
                continue;
            }
            catch (Exception) { return; }
            _ = ServeAsync(client);
        }
    }

    async Task ServeAsync(TcpClient client)
    {
        using (client)
        {
            var stream = client.GetStream();
            var buffer = new byte[16 * 1024];
            var read = 0;
            try
            {
                using var patience = new CancellationTokenSource(TimeSpan.FromSeconds(5));
                // Si legge fino alla fine delle intestazioni (o 16 kB): chiudere con dati non letti farebbe vedere un errore al browser.
                while (read < buffer.Length)
                {
                    var count = await stream.ReadAsync(buffer.AsMemory(read), patience.Token).ConfigureAwait(false);
                    if (count == 0) break;
                    read += count;
                    if (buffer.AsSpan(0, read).IndexOf("\r\n\r\n"u8) >= 0) break;
                }
            }
            catch (Exception)
            {
                if (read == 0) return;
            }

            var outcome = OutcomeOf(Encoding.UTF8.GetString(buffer, 0, read));
            var body = Encoding.UTF8.GetBytes(outcome is null ? "Not found" : Page(outcome));
            var head = $"HTTP/1.1 {(outcome is null ? "404 Not Found" : "200 OK")}\r\nContent-Type: text/html; charset=utf-8\r\n" +
                       $"Content-Length: {body.Length}\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n";
            try
            {
                await stream.WriteAsync(Encoding.ASCII.GetBytes(head)).ConfigureAwait(false);
                await stream.WriteAsync(body).ConfigureAwait(false);
                await stream.FlushAsync().ConfigureAwait(false);
                client.Client.Shutdown(SocketShutdown.Send);
            }
            catch (Exception) { }
            if (outcome is not null) Finish(outcome);
        }
    }

    [GeneratedRegex(@"\Aatk_[a-z2-7]{32}\z", RegexOptions.CultureInvariant)]
    private static partial Regex TicketPattern();

    [GeneratedRegex(@"\A[a-z_]{1,40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ErrorPattern();

    /// <summary>
    /// Dalla prima riga della richiesta (<c>GET /callback?ticket=… HTTP/1.1</c>) il biglietto o l'errore; nullo per tutto il
    /// resto (per esempio la favicon che il browser chiede da solo).
    /// </summary>
    internal static Outcome? OutcomeOf(string request)
    {
        var end = request.IndexOf("\r\n", StringComparison.Ordinal);
        var firstLine = end >= 0 ? request[..end] : request;
        var parts = firstLine.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length < 2 || parts[0] != "GET") return null;
        var target = parts[1];
        var question = target.IndexOf('?');
        var path = question >= 0 ? target[..question] : target;
        var query = question >= 0 ? target[(question + 1)..] : null;
        string decodedPath;
        try { decodedPath = Uri.UnescapeDataString(path); }
        catch (UriFormatException) { return null; }
        if (decodedPath != "/callback") return null;
        var ticket = DiscordCallback.QueryValue(query, "ticket") is { } t && TicketPattern().IsMatch(t) ? t : null;
        var error = DiscordCallback.QueryValue(query, "error") is { } e && ErrorPattern().IsMatch(e) ? e : null;
        if (ticket is null && error is null) return null;
        return new Outcome(ticket, error);
    }

    string Page(Outcome outcome)
    {
        var name = pageTitle.Replace("<", "").Replace("&", "");
        var (title, line) = outcome.Ticket is not null
            ? ("You're in", $"Go back to {name}. You can close this tab.")
            : ("Sign-in was not completed", $"Go back to {name} to try again. You can close this tab.");
        return "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"color-scheme\" content=\"light dark\">" +
               $"<title>{title}</title><style>body{{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;" +
               "font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif}main{max-width:360px;" +
               "padding:32px 24px;text-align:center}h1{font-size:22px;margin:0 0 8px}p{font-size:15px;margin:0;opacity:.75}</style>" +
               $"</head><body><main><h1>{title}</h1><p>{line}</p></main></body></html>";
    }

    void Finish(Outcome outcome)
    {
        if (result.TrySetResult(outcome)) StopSoon();
    }

    void Finish(Failure failure)
    {
        if (result.TrySetException(failure)) StopSoon();
    }

    /// <summary>Un attimo, per lasciar partire la risposta al browser, poi si smette di ascoltare.</summary>
    void StopSoon() => _ = Task.Delay(500).ContinueWith(_ => Stop(), TaskScheduler.Default);

    void Stop()
    {
        if (Interlocked.Exchange(ref stopped, 1) != 0) return;
        stopping.Cancel();
        try { listener.Stop(); } catch (SocketException) { }
    }
}
