// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Jam/SocketTransport.swift. Al posto di URLSessionWebSocketTask
// c'è ClientWebSocket di .NET.
using System.Net;
using System.Net.WebSockets;
using System.Text;

namespace PlayerCloud;

/// <summary>L'altra parte ha chiuso il socket (o lo abbiamo chiuso noi) con questo codice.</summary>
public sealed class SocketClose(int code, string? reason = null) : Exception($"The socket closed ({code}).")
{
    public int Code { get; } = code;
    public string? Reason { get; } = reason;

    public override bool Equals(object? obj) => obj is SocketClose other && other.Code == Code && other.Reason == Reason;
    public override int GetHashCode() => HashCode.Combine(Code, Reason);
}

/// <summary>
/// Il server non ha aperto il socket: ha risposto con uno stato HTTP (401 biglietto non valido, 403 tolto dalla
/// stanza, 404 stanza che non c'è, 409 stanza piena).
/// </summary>
public sealed class SocketRefused(int status) : Exception($"The server refused the socket ({status}).")
{
    public int Status { get; } = status;

    public override bool Equals(object? obj) => obj is SocketRefused other && other.Status == Status;
    public override int GetHashCode() => Status;
}

/// <summary>Un WebSocket aperto, visto da chi lo usa: testo che va, testo che viene.</summary>
public interface ISocketConnection
{
    Task SendAsync(string text, CancellationToken cancellationToken = default);

    /// <summary>Il prossimo messaggio. Lancia <see cref="SocketClose"/> quando il socket si chiude, o l'errore della rete se cade.</summary>
    Task<string> ReceiveAsync(CancellationToken cancellationToken = default);

    /// <summary>Chiude il socket da qui. Chi sta aspettando un messaggio riceve <see cref="SocketClose"/> con questo codice.</summary>
    Task CloseAsync(int code, string? reason);
}

/// <summary>Chi apre i WebSocket. Le prove ne mettono uno finto.</summary>
public interface ISocketTransport
{
    /// <summary>Restituisce il socket solo dopo che il server l'ha aperto; lancia <see cref="SocketRefused"/> se ha risposto altro.</summary>
    Task<ISocketConnection> ConnectAsync(Uri url, string userAgent, CancellationToken cancellationToken = default);
}

/// <summary>I WebSocket veri, con <see cref="ClientWebSocket"/>.</summary>
public sealed class WebSocketTransport : ISocketTransport
{
    /// <summary>Quanto si aspetta che il server apra il socket.</summary>
    static readonly TimeSpan OpenTimeout = TimeSpan.FromSeconds(20);

    public async Task<ISocketConnection> ConnectAsync(Uri url, string userAgent, CancellationToken cancellationToken = default)
    {
        var socket = new ClientWebSocket();
        socket.Options.SetRequestHeader("User-Agent", userAgent);
        // Il solo ping è quello della stanza (ogni 45 secondi): ogni messaggio sveglia la stanza sul server, e si paga.
        socket.Options.KeepAliveInterval = TimeSpan.Zero;
        socket.Options.CollectHttpResponseDetails = true;
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(OpenTimeout);
        try
        {
            await socket.ConnectAsync(url, timeout.Token).ConfigureAwait(false);
        }
        catch (Exception error)
        {
            var status = socket.HttpStatusCode;
            socket.Dispose();
            // Se non si è aperto e il server ha risposto, conta lo stato della sua risposta.
            if (status != 0 && status != HttpStatusCode.SwitchingProtocols) throw new SocketRefused((int)status);
            if (error is OperationCanceledException && !cancellationToken.IsCancellationRequested) throw new TimeoutException("The socket did not open in time.", error);
            throw;
        }
        return new WebSocketConnection(socket);
    }
}

/// <summary>Un ClientWebSocket aperto. Manda un messaggio alla volta (il socket non ne regge due insieme).</summary>
sealed class WebSocketConnection(ClientWebSocket socket) : ISocketConnection
{
    readonly SemaphoreSlim sending = new(1, 1);
    readonly Lock gate = new();
    SocketClose? closedHere;

    public async Task SendAsync(string text, CancellationToken cancellationToken = default)
    {
        if (ClosedHere is { } already) throw already;
        await sending.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            await socket.SendAsync(Encoding.UTF8.GetBytes(text), WebSocketMessageType.Text, endOfMessage: true, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception) when (Closure() is { } closed)
        {
            throw closed;
        }
        finally
        {
            sending.Release();
        }
    }

    public async Task<string> ReceiveAsync(CancellationToken cancellationToken = default)
    {
        var buffer = new byte[16 * 1024];
        using var message = new MemoryStream();
        try
        {
            while (true)
            {
                // Un messaggio può arrivare in più pezzi: si legge fino all'ultimo.
                var result = await socket.ReceiveAsync(buffer, cancellationToken).ConfigureAwait(false);
                if (result.MessageType == WebSocketMessageType.Close)
                {
                    // Si risponde al saluto del server, come fa da solo il socket di Apple; se non riesce, pazienza.
                    _ = socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, null, CancellationToken.None)
                        .ContinueWith(task => _ = task.Exception, TaskContinuationOptions.OnlyOnFaulted);
                    throw new SocketClose((int)(result.CloseStatus ?? WebSocketCloseStatus.Empty), result.CloseStatusDescription);
                }
                message.Write(buffer, 0, result.Count);
                if (result.EndOfMessage) return Encoding.UTF8.GetString(message.GetBuffer(), 0, (int)message.Length);
            }
        }
        catch (Exception error) when (error is not SocketClose && Closure() is { } closed)
        {
            throw closed;
        }
    }

    public async Task CloseAsync(int code, string? reason)
    {
        lock (gate)
        {
            if (closedHere is not null) return;
            closedHere = new SocketClose(code, reason);
        }
        // Prima si prova a salutare il server, poi si chiude comunque: chi aspetta un messaggio deve svegliarsi anche se
        // il socket è morto senza dirlo.
        try
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(1));
            if (socket.State is WebSocketState.Open or WebSocketState.CloseReceived)
                await socket.CloseOutputAsync((WebSocketCloseStatus)code, reason, timeout.Token).ConfigureAwait(false);
        }
        catch (Exception) { }
        socket.Abort();
        socket.Dispose();
    }

    SocketClose? ClosedHere
    {
        get { lock (gate) return closedHere; }
    }

    /// <summary>Con quale codice si è chiuso, se si è chiuso: da qui o dall'altra parte.</summary>
    SocketClose? Closure()
    {
        if (ClosedHere is { } here) return here;
        if (socket.CloseStatus is { } status) return new SocketClose((int)status, socket.CloseStatusDescription);
        return null;
    }
}
