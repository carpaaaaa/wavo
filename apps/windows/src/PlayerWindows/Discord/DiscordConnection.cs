// Traduzione di FiloDiscord in apps/mac/Sources/App/Stato/PresenzaDiscord.swift, su uno Stream qualunque.
using System.Text.Json;

namespace PlayerWindows.Discord;

/// <summary>
/// Il filo con Discord sopra un flusso già aperto (la named pipe su Windows, un flusso finto nelle prove): il saluto,
/// i comandi, e un giro di lettura sullo sfondo che risponde ai ping e si accorge se Discord chiude.
/// </summary>
public sealed class DiscordConnection : IAsyncDisposable
{
    public enum Greeting
    {
        /// <summary>Discord ha risposto «READY»: si possono mandare comandi.</summary>
        Ready,
        /// <summary>Discord ha chiuso al saluto: l'applicazione non è riconosciuta.</summary>
        Refused,
        /// <summary>Nessuna risposta utile (o il flusso è caduto).</summary>
        Silent,
    }

    readonly Stream _stream;
    readonly SemaphoreSlim _writing = new(1, 1);
    readonly DiscordFrameBuffer _buffer = new();
    readonly CancellationTokenSource _stop = new();
    Task? _reader;
    volatile bool _connected;

    /// <summary>Chiamato quando il filo cade (Discord chiude, errore, fine del flusso).</summary>
    public event Action? Disconnected;

    DiscordConnection(Stream stream) { _stream = stream; }

    public bool IsConnected => _connected;

    /// <summary>
    /// Si presenta a Discord e aspetta la risposta al più <paramref name="timeout"/>. Con <see cref="Greeting.Ready"/> torna
    /// il filo pronto; negli altri casi il flusso è chiuso e il filo è <c>null</c>.
    /// </summary>
    public static async Task<(Greeting Greeting, DiscordConnection? Connection)> ConnectAsync(
        Stream stream, string clientId, TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        var connection = new DiscordConnection(stream);
        try
        {
            await stream.WriteAsync(DiscordFrames.Encode(DiscordFrames.Handshake, DiscordFrames.HandshakeBody(clientId)), cancellationToken);
            await stream.FlushAsync(cancellationToken);
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            limit.CancelAfter(timeout);
            var answer = await connection.ReadFrameAsync(limit.Token);
            if (answer is { } frame)
            {
                if (frame.Opcode == DiscordFrames.Frame && IsReady(frame.Body))
                {
                    connection._connected = true;
                    connection._reader = connection.ReadLoopAsync();
                    return (Greeting.Ready, connection);
                }
                // una chiusura al saluto vuol dire che l'applicazione non è riconosciuta
                if (frame.Opcode == DiscordFrames.Close)
                {
                    await connection.DisposeAsync();
                    return (Greeting.Refused, null);
                }
            }
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested) { }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
        await connection.DisposeAsync();
        return (Greeting.Silent, null);
    }

    static bool IsReady(byte[] body)
    {
        try
        {
            using var doc = JsonDocument.Parse(body);
            return doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("evt", out var evt) &&
                   evt.ValueKind == JsonValueKind.String && evt.GetString() == "READY";
        }
        catch (JsonException) { return false; }
    }

    /// <summary>Manda un comando (una cornice di tipo messaggio). Falso se il filo è caduto.</summary>
    public async Task<bool> SendAsync(byte[] body, CancellationToken cancellationToken = default)
    {
        if (!_connected) return false;
        return await WriteAsync(DiscordFrames.Encode(DiscordFrames.Frame, body), cancellationToken);
    }

    async Task<bool> WriteAsync(byte[] frame, CancellationToken cancellationToken)
    {
        await _writing.WaitAsync(cancellationToken);
        try
        {
            await _stream.WriteAsync(frame, cancellationToken);
            await _stream.FlushAsync(cancellationToken);
            return true;
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or InvalidOperationException)
        {
            Drop();
            return false;
        }
        finally { _writing.Release(); }
    }

    async Task<(uint Opcode, byte[] Body)?> ReadFrameAsync(CancellationToken cancellationToken)
    {
        var chunk = new byte[4096];
        while (true)
        {
            if (_buffer.TryTake(out var opcode, out var body)) return (opcode, body);
            var read = await _stream.ReadAsync(chunk, cancellationToken);
            if (read <= 0) return null;
            _buffer.Append(chunk.AsSpan(0, read));
        }
    }

    /// <summary>Legge sullo sfondo: risponde ai ping, si accorge se Discord ha chiuso.</summary>
    async Task ReadLoopAsync()
    {
        try
        {
            while (_connected && !_stop.IsCancellationRequested)
            {
                var frame = await ReadFrameAsync(_stop.Token);
                if (frame is not { } f) break;
                if (f.Opcode == DiscordFrames.Ping) await WriteAsync(DiscordFrames.Encode(DiscordFrames.Pong, f.Body), _stop.Token);
                else if (f.Opcode == DiscordFrames.Close) break;
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or OperationCanceledException) { }
        Drop();
    }

    void Drop()
    {
        if (!_connected) return;
        _connected = false;
        Disconnected?.Invoke();
    }

    public async ValueTask DisposeAsync()
    {
        _connected = false;
        _stop.Cancel();
        try { await _stream.DisposeAsync(); } catch (Exception) { }
        if (_reader is { } reader)
        {
            try { await reader; } catch (Exception) { }
        }
        _stop.Dispose();
    }
}
