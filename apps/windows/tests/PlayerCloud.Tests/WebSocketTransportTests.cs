// Il WebSocket vero (ClientWebSocket) contro un server minuscolo scritto qui, su 127.0.0.1: messaggi spezzati in più
// pezzi, codici di chiusura, rifiuti del server e chiusura da qui mentre si aspetta. In Swift non c'è una prova così
// (URLSession non si prova senza rete); qui serve a vedere che il trasporto fa quello che JamClient si aspetta.
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;

namespace PlayerCloud.Tests;

/// <summary>Un server WebSocket ridotto all'osso: una connessione, l'apertura e qualche pezzo scritto a mano.</summary>
sealed class TinySocketServer : IDisposable
{
    readonly TcpListener listener = new(IPAddress.Loopback, 0);
    TcpClient? client;
    NetworkStream? stream;

    public TinySocketServer()
    {
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
    }

    public int Port { get; }
    /// <summary>L'indirizzo come lo fa il client vero, da una base http locale.</summary>
    public Uri Url => new ApiClient(new Uri($"http://127.0.0.1:{Port}"), TestSupport.TestIdentity).JamSocketUrl("t9ukk8", "tkt_x");
    public string Request { get; private set; } = "";

    /// <summary>Aspetta il client e legge la sua richiesta di apertura.</summary>
    public async Task<string> AcceptAsync()
    {
        client = await listener.AcceptTcpClientAsync();
        stream = client.GetStream();
        var buffer = new byte[8192];
        var read = 0;
        while (Encoding.ASCII.GetString(buffer, 0, read).IndexOf("\r\n\r\n", StringComparison.Ordinal) < 0)
            read += await stream.ReadAsync(buffer.AsMemory(read));
        return Request = Encoding.ASCII.GetString(buffer, 0, read);
    }

    public async Task OpenAsync()
    {
        var key = Request.Split("\r\n").First(line => line.StartsWith("Sec-WebSocket-Key:", StringComparison.OrdinalIgnoreCase)).Split(':', 2)[1].Trim();
        var accept = Convert.ToBase64String(SHA1.HashData(Encoding.ASCII.GetBytes(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
        await WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n"));
    }

    public Task RefuseAsync(int status, string reason) =>
        WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 {status} {reason}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"));

    /// <summary>Un pezzo dal server (mai mascherato). <paramref name="opcode"/>: 1 testo, 0 continuazione, 8 chiusura.</summary>
    public Task FrameAsync(int opcode, byte[] payload, bool final)
    {
        var header = new List<byte> { (byte)((final ? 0x80 : 0) | opcode) };
        if (payload.Length < 126) header.Add((byte)payload.Length);
        else { header.Add(126); header.Add((byte)(payload.Length >> 8)); header.Add((byte)payload.Length); }
        return WriteAsync([.. header, .. payload]);
    }

    public Task CloseAsync(int code) => FrameAsync(8, [(byte)(code >> 8), (byte)code], final: true);

    /// <summary>Un pezzo dal client (mascherato), già smascherato.</summary>
    public async Task<(int Opcode, byte[] Payload)> ReadFrameAsync()
    {
        var head = await ReadExactlyAsync(2);
        var length = head[1] & 0x7F;
        if (length == 126) { var ext = await ReadExactlyAsync(2); length = ext[0] << 8 | ext[1]; }
        var mask = (head[1] & 0x80) != 0 ? await ReadExactlyAsync(4) : [0, 0, 0, 0];
        var payload = await ReadExactlyAsync(length);
        for (var i = 0; i < payload.Length; i++) payload[i] ^= mask[i % 4];
        return (head[0] & 0x0F, payload);
    }

    async Task<byte[]> ReadExactlyAsync(int count)
    {
        var buffer = new byte[count];
        await stream!.ReadExactlyAsync(buffer);
        return buffer;
    }

    async Task WriteAsync(byte[] bytes)
    {
        await stream!.WriteAsync(bytes);
        await stream.FlushAsync();
    }

    public void Dispose()
    {
        client?.Dispose();
        listener.Stop();
    }
}

public sealed class WebSocketTransportTests
{
    static async Task<T> Within<T>(Task<T> task) => await task.WaitAsync(TimeSpan.FromSeconds(10));

    [Fact]
    public async Task MessaggiSpezzatiEChiusuraColCodice()
    {
        using var server = new TinySocketServer();
        var connecting = new WebSocketTransport().ConnectAsync(server.Url, "Prova/1.0 (Windows)");
        var request = await Within(server.AcceptAsync());
        Assert.StartsWith("GET /v1/jams/T9UKK8/ws?ticket=tkt_x HTTP/1.1", request);
        Assert.Contains("User-Agent: Prova/1.0 (Windows)", request);
        await server.OpenAsync();
        var socket = await Within(connecting);

        // Un messaggio in due pezzi, tagliato a metà di un'emoji: si legge intero solo all'ultimo pezzo.
        var text = """{"t":"reaction","user_id":"u1","emoji":"🔥"}""";
        var bytes = Encoding.UTF8.GetBytes(text);
        var cut = bytes.Length - 3;
        await server.FrameAsync(1, bytes[..cut], final: false);
        await server.FrameAsync(0, bytes[cut..], final: true);
        Assert.Equal(text, await Within(socket.ReceiveAsync()));

        // Uno lungo (oltre i 125 byte di un pezzo corto) in tre pezzi.
        var longText = new string('x', 300);
        await server.FrameAsync(1, Encoding.UTF8.GetBytes(longText[..100]), final: false);
        await server.FrameAsync(0, Encoding.UTF8.GetBytes(longText[100..250]), final: false);
        await server.FrameAsync(0, Encoding.UTF8.GetBytes(longText[250..]), final: true);
        Assert.Equal(longText, await Within(socket.ReceiveAsync()));

        await socket.SendAsync("""{"t":"ping","c":1}""");
        var (opcode, payload) = await Within(server.ReadFrameAsync());
        Assert.Equal(1, opcode);
        Assert.Equal("""{"t":"ping","c":1}""", Encoding.UTF8.GetString(payload));

        // Il server chiude la stanza: il codice arriva a chi legge.
        await server.CloseAsync(JamCloseCode.Ended);
        var closed = await Assert.ThrowsAsync<SocketClose>(() => Within(socket.ReceiveAsync()));
        Assert.Equal(JamCloseCode.Ended, closed.Code);
    }

    [Fact]
    public async Task IlServerRifiuta()
    {
        using var server = new TinySocketServer();
        var connecting = new WebSocketTransport().ConnectAsync(server.Url, "Prova/1.0 (Windows)");
        await Within(server.AcceptAsync());
        await server.RefuseAsync(409, "Conflict");
        Assert.Equal(new SocketRefused(409), await Assert.ThrowsAsync<SocketRefused>(() => Within(connecting)));
    }

    [Fact]
    public async Task ChiudereDaQuiSvegliaChiAspetta()
    {
        using var server = new TinySocketServer();
        var connecting = new WebSocketTransport().ConnectAsync(server.Url, "Prova/1.0 (Windows)");
        await Within(server.AcceptAsync());
        await server.OpenAsync();
        var socket = await Within(connecting);

        // Il socket è muto: chi legge aspetta, finché il ping lo chiude da qui.
        var receiving = socket.ReceiveAsync();
        await Task.Delay(50);
        Assert.False(receiving.IsCompleted);
        await socket.CloseAsync(1001, "stale");
        Assert.Equal(new SocketClose(1001, "stale"), await Assert.ThrowsAsync<SocketClose>(() => Within(receiving)));
        // Il server ha ricevuto il saluto con lo stesso codice.
        var (opcode, payload) = await Within(server.ReadFrameAsync());
        Assert.Equal(8, opcode);
        Assert.Equal(1001, payload[0] << 8 | payload[1]);
        // Dopo, mandare non si può più.
        Assert.Equal(new SocketClose(1001, "stale"), await Assert.ThrowsAsync<SocketClose>(() => socket.SendAsync("x")));
    }
}
