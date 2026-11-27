// Le prove di CorniceDiscord.provaDiSe (apps/mac/Sources/App/Stato/PresenzaDiscord.swift), più il filo e la presenza
// contro un Discord finto in memoria. Codice senza piattaforma: girano anche sul Mac.
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using PlayerModels;
using PlayerWindows.Discord;

namespace PlayerWindows.Tests;

public class DiscordFramesTests
{
    [Fact]
    public void IlSalutoComeNellaDocumentazione()
    {
        // l'esempio della documentazione: codice 0, poi la lunghezza, poi il corpo
        var body = DiscordFrames.HandshakeBody("123456789012345678");
        Assert.Equal("""{"client_id":"123456789012345678","v":1}""", Encoding.UTF8.GetString(body));
        var first = DiscordFrames.Encode(DiscordFrames.Handshake, body);
        Assert.Equal(new byte[] { 0, 0, 0, 0, (byte)body.Length, 0, 0, 0 }, first.Take(8));
        Assert.Equal(8 + body.Length, first.Length);
        Assert.Equal(new byte[] { 1, 0, 0, 0, 0x2C, 0x01, 0, 0 }, DiscordFrames.Encode(DiscordFrames.Frame, new byte[300]).Take(8));
    }

    [Fact]
    public void LeCorniciSiStaccanoUnaAllaVolta()
    {
        // due cornici attaccate e una a metà: si staccano una alla volta
        var buffer = new DiscordFrameBuffer();
        buffer.Append(DiscordFrames.Encode(DiscordFrames.Ping, "a"u8));
        buffer.Append(DiscordFrames.Encode(DiscordFrames.Frame, "{}"u8));
        buffer.Append(DiscordFrames.Encode(DiscordFrames.Close, "xyz"u8).AsSpan(0, 9));
        Assert.True(buffer.TryTake(out var op1, out var body1));
        Assert.Equal(DiscordFrames.Ping, op1);
        Assert.Equal("a"u8.ToArray(), body1);
        Assert.True(buffer.TryTake(out var op2, out var body2));
        Assert.Equal(DiscordFrames.Frame, op2);
        Assert.Equal("{}"u8.ToArray(), body2);
        Assert.False(buffer.TryTake(out _, out _));
        Assert.Equal(9, buffer.Count);
        // il resto arriva dopo
        buffer.Append(DiscordFrames.Encode(DiscordFrames.Close, "xyz"u8).AsSpan(9));
        Assert.True(buffer.TryTake(out var op3, out var body3));
        Assert.Equal(DiscordFrames.Close, op3);
        Assert.Equal("xyz"u8.ToArray(), body3);
    }

    [Fact]
    public void IPostiDelCanale()
    {
        Assert.Equal(10, DiscordFrames.PipeNames.Count);
        Assert.Equal("discord-ipc-0", DiscordFrames.PipeNames[0]);
        Assert.Equal("discord-ipc-9", DiscordFrames.PipeNames[9]);
        var paths = DiscordFrames.SocketPaths(new Dictionary<string, string> { ["TMPDIR"] = "/var/folders/x/T/", ["TEMP"] = "/altro" });
        Assert.Equal("/var/folders/x/T/discord-ipc-0", paths[0]);
        Assert.Equal(30, paths.Count);
        Assert.Equal("/tmp/discord-ipc-9", paths[^1]);
        Assert.Equal("/run/user/1/discord-ipc-0",
            DiscordFrames.SocketPaths(new Dictionary<string, string> { ["XDG_RUNTIME_DIR"] = "/run/user/1", ["TMPDIR"] = "/t" })[0]);
    }

    [Fact]
    public void IlComandoConLAttivitàÈQuelloDelMac()
    {
        var start = DateTimeOffset.FromUnixTimeSeconds(1_700_000_000);
        var shown = DiscordFrames.Activity("Luce bassa", "X", "Stanze", new Uri("https://example.com/c.jpg"), start, 200);
        var command = DiscordFrames.CommandBody(42, shown, "n1");
        const string expected = """{"args":{"activity":{"assets":{"large_image":"https://example.com/c.jpg","large_text":"Stanze"},"details":"Luce bassa","state":"X ","timestamps":{"end":1700000200000,"start":1700000000000},"type":2},"pid":42},"cmd":"SET_ACTIVITY","nonce":"n1"}""";
        Assert.Equal(expected, Encoding.UTF8.GetString(command));
        Assert.Equal("""{"args":{"pid":42},"cmd":"SET_ACTIVITY","nonce":"n2"}""", Encoding.UTF8.GetString(DiscordFrames.CommandBody(42, null, "n2")));
    }

    [Fact]
    public void ITestiStannoFraDueECentoventotto()
    {
        Assert.Equal(128, DiscordFrames.Measured(new string('a', 200)).Length);
        Assert.Equal("a ", DiscordFrames.Measured("a"));
        Assert.Equal("  ", DiscordFrames.Measured(""));
        // senza indirizzo sicuro niente immagine, e senza immagine niente nome dell'album
        var plain = DiscordFrames.Activity("Titolo", "", "Album", new Uri("http://example.com/c.jpg"), DateTimeOffset.UnixEpoch, 0);
        Assert.False(plain.ContainsKey("assets"));
        Assert.False(plain.ContainsKey("state"));
        Assert.False(((SortedDictionary<string, object?>)plain["timestamps"]!).ContainsKey("end"));
    }
}

public class DiscordConnectionTests
{
    [Fact]
    public async Task ProntoRispondeAiPingESiAccorgeDellaChiusura()
    {
        var (client, server) = MemoryPipe.Create();
        var discord = new FakeDiscord(server);
        var (greeting, connection) = await DiscordConnection.ConnectAsync(client, "app", TimeSpan.FromSeconds(5));
        Assert.Equal(DiscordConnection.Greeting.Ready, greeting);
        Assert.NotNull(connection);
        Assert.Equal("app", JsonDocument.Parse(discord.Received[0].Body).RootElement.GetProperty("client_id").GetString());

        // un ping da Discord: torna un pong con lo stesso corpo
        await discord.SendAsync(DiscordFrames.Ping, "x"u8.ToArray());
        var pong = await discord.NextAsync();
        Assert.Equal(DiscordFrames.Pong, pong.Opcode);
        Assert.Equal("x"u8.ToArray(), pong.Body);

        Assert.True(await connection.SendAsync("{}"u8.ToArray()));
        Assert.Equal(DiscordFrames.Frame, (await discord.NextAsync()).Opcode);

        // Discord chiude: il filo se ne accorge
        var dropped = new TaskCompletionSource();
        connection.Disconnected += () => dropped.TrySetResult();
        await discord.SendAsync(DiscordFrames.Close, "{}"u8.ToArray());
        await dropped.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.False(connection.IsConnected);
        Assert.False(await connection.SendAsync("{}"u8.ToArray()));
        await connection.DisposeAsync();
    }

    [Fact]
    public async Task UnaChiusuraAlSalutoÈUnRifiuto()
    {
        var (client, server) = MemoryPipe.Create();
        _ = new FakeDiscord(server, refuse: true);
        var (greeting, connection) = await DiscordConnection.ConnectAsync(client, "app", TimeSpan.FromSeconds(5));
        Assert.Equal(DiscordConnection.Greeting.Refused, greeting);
        Assert.Null(connection);
    }

    [Fact]
    public async Task SenzaRispostaÈMuto()
    {
        var (client, _) = MemoryPipe.Create();
        var (greeting, connection) = await DiscordConnection.ConnectAsync(client, "app", TimeSpan.FromMilliseconds(200));
        Assert.Equal(DiscordConnection.Greeting.Silent, greeting);
        Assert.Null(connection);
    }
}

public class DiscordPresenceTests
{
    static readonly Track Song = new()
    {
        Key = "prova:1", Title = "Brano di prova", Artists = [new ArtistRef("Orchestra di prova")], Album = new AlbumRef("Prove"),
        DurationMs = 200_000, Artwork = new Uri("https://example.com/copertina.jpg"),
    };

    [Fact]
    public async Task MostraQuelloCheSuonaELoTogliePerLaPausa()
    {
        var connector = new FakeConnector();
        await using var presence = new DiscordPresence("app", connector, pid: 42, pace: TimeSpan.Zero, firstRetry: TimeSpan.FromMilliseconds(50));
        Assert.Equal(DiscordPresence.PresenceState.Off, presence.State);
        presence.Update(Song, 12, 200, playing: true);
        presence.Active = true;
        var discord = await connector.Server.Task.WaitAsync(TimeSpan.FromSeconds(5));
        var shown = await discord.NextCommandAsync();
        var activity = shown.GetProperty("args").GetProperty("activity");
        Assert.Equal("Brano di prova", activity.GetProperty("details").GetString());
        Assert.Equal("Orchestra di prova", activity.GetProperty("state").GetString());
        Assert.Equal("Prove", activity.GetProperty("assets").GetProperty("large_text").GetString());
        Assert.Equal(42, shown.GetProperty("args").GetProperty("pid").GetInt32());
        var times = activity.GetProperty("timestamps");
        Assert.Equal(200_000, times.GetProperty("end").GetInt64() - times.GetProperty("start").GetInt64());
        Assert.Equal(DiscordPresence.PresenceState.Connected, presence.State);

        // in pausa su Discord non resta niente
        presence.Update(Song, 13.5, 200, playing: false);
        var cleared = await discord.NextCommandAsync();
        Assert.False(cleared.GetProperty("args").TryGetProperty("activity", out _));
    }

    [Fact]
    public async Task LoStessoBranoCheVaAvantiNonÈUnaNovità()
    {
        var connector = new FakeConnector();
        await using var presence = new DiscordPresence("app", connector, pace: TimeSpan.Zero);
        presence.Update(Song, 10, 200, playing: true);
        presence.Active = true;
        var discord = await connector.Server.Task.WaitAsync(TimeSpan.FromSeconds(5));
        await discord.NextCommandAsync();
        // un secondo dopo, un secondo più avanti: è lo stesso ascolto
        presence.Update(Song, 11, 200, playing: true);
        // uno spostamento vero invece si manda
        presence.Update(Song, 90, 200, playing: true);
        var moved = await discord.NextCommandAsync();
        Assert.True(moved.GetProperty("args").TryGetProperty("activity", out _));
        Assert.Equal(0, discord.Pending);
    }

    [Fact]
    public async Task SenzaApplicazioneNonSiCollega()
    {
        var connector = new FakeConnector();
        await using var presence = new DiscordPresence("", connector);
        presence.Active = true;
        await Task.Delay(100);
        Assert.Equal(DiscordPresence.PresenceState.NotConfigured, presence.State);
        Assert.Equal(0, connector.Opened);
    }

    [Fact]
    public async Task UnApplicazioneRifiutataResta()
    {
        var connector = new FakeConnector(refuse: true);
        await using var presence = new DiscordPresence("app", connector, firstRetry: TimeSpan.FromMilliseconds(20));
        var states = Channel.CreateUnbounded<DiscordPresence.PresenceState>();
        presence.StateChanged += s => states.Writer.TryWrite(s);
        presence.Active = true;
        while (await states.Reader.ReadAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(5)) != DiscordPresence.PresenceState.NotConfigured) { }
        await Task.Delay(150);
        // non riprova da sola: si è aperto un canale solo
        Assert.Equal(1, connector.Opened);
    }

    [Fact]
    public async Task DiscordChiusoSiRiprova()
    {
        var connector = new FakeConnector(available: false);
        await using var presence = new DiscordPresence("app", connector, firstRetry: TimeSpan.FromMilliseconds(20));
        presence.Active = true;
        await Task.Delay(300);
        Assert.Equal(DiscordPresence.PresenceState.DiscordClosed, presence.State);
        Assert.True(connector.Attempts >= 2);
        presence.Active = false;
        await Task.Delay(100);
        Assert.Equal(DiscordPresence.PresenceState.Off, presence.State);
    }
}

/// <summary>Un canale finto: al primo tentativo dà un flusso in memoria con un Discord finto dall'altra parte.</summary>
sealed class FakeConnector(bool refuse = false, bool available = true) : IDiscordConnector
{
    public IReadOnlyList<string> Candidates { get; } = ["finto-0"];
    public TaskCompletionSource<FakeDiscord> Server { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public int Opened;
    public int Attempts;

    public Task<Stream?> OpenAsync(string candidate, CancellationToken cancellationToken)
    {
        Interlocked.Increment(ref Attempts);
        if (!available) return Task.FromResult<Stream?>(null);
        Interlocked.Increment(ref Opened);
        var (client, server) = MemoryPipe.Create();
        Server.TrySetResult(new FakeDiscord(server, refuse));
        return Task.FromResult<Stream?>(client);
    }
}

/// <summary>Un Discord finto: risponde al saluto e mette da parte quello che riceve.</summary>
sealed class FakeDiscord
{
    readonly Stream _stream;
    readonly Channel<(uint Opcode, byte[] Body)> _frames = Channel.CreateUnbounded<(uint, byte[])>();
    public List<(uint Opcode, byte[] Body)> Received { get; } = [];
    public int Pending => _frames.Reader.Count;

    public FakeDiscord(Stream stream, bool refuse = false)
    {
        _stream = stream;
        _ = RunAsync(refuse);
    }

    async Task RunAsync(bool refuse)
    {
        var buffer = new DiscordFrameBuffer();
        var chunk = new byte[4096];
        var greeted = false;
        try
        {
            while (true)
            {
                var read = await _stream.ReadAsync(chunk);
                if (read <= 0) return;
                buffer.Append(chunk.AsSpan(0, read));
                while (buffer.TryTake(out var op, out var body))
                {
                    if (!greeted && op == DiscordFrames.Handshake)
                    {
                        greeted = true;
                        lock (Received) Received.Add((op, body));
                        if (refuse) await SendAsync(DiscordFrames.Close, """{"code":4000,"message":"Invalid Client ID"}"""u8.ToArray());
                        else await SendAsync(DiscordFrames.Frame, """{"cmd":"DISPATCH","evt":"READY","data":{"v":1}}"""u8.ToArray());
                        continue;
                    }
                    _frames.Writer.TryWrite((op, body));
                }
            }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException) { }
    }

    public async Task SendAsync(uint opcode, byte[] body)
    {
        await _stream.WriteAsync(DiscordFrames.Encode(opcode, body));
        await _stream.FlushAsync();
    }

    public Task<(uint Opcode, byte[] Body)> NextAsync() => _frames.Reader.ReadAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(5));

    public async Task<JsonElement> NextCommandAsync()
    {
        var frame = await NextAsync();
        Assert.Equal(DiscordFrames.Frame, frame.Opcode);
        using var doc = JsonDocument.Parse(frame.Body);
        Assert.Equal("SET_ACTIVITY", doc.RootElement.GetProperty("cmd").GetString());
        return doc.RootElement.Clone();
    }
}

/// <summary>Due flussi in memoria collegati fra loro: quello che uno scrive, l'altro legge.</summary>
sealed class MemoryPipe : Stream
{
    readonly Channel<byte[]> _incoming, _outgoing;
    byte[] _left = [];
    int _at;

    MemoryPipe(Channel<byte[]> incoming, Channel<byte[]> outgoing) { _incoming = incoming; _outgoing = outgoing; }

    public static (Stream A, Stream B) Create()
    {
        var ab = Channel.CreateUnbounded<byte[]>();
        var ba = Channel.CreateUnbounded<byte[]>();
        return (new MemoryPipe(ba, ab), new MemoryPipe(ab, ba));
    }

    public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
    {
        if (_at >= _left.Length)
        {
            if (!await _incoming.Reader.WaitToReadAsync(cancellationToken) || !_incoming.Reader.TryRead(out var next)) return 0;
            _left = next; _at = 0;
        }
        var n = Math.Min(buffer.Length, _left.Length - _at);
        _left.AsSpan(_at, n).CopyTo(buffer.Span);
        _at += n;
        return n;
    }

    public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
    {
        if (!_outgoing.Writer.TryWrite(buffer.ToArray())) throw new IOException("the other end is closed");
        return ValueTask.CompletedTask;
    }

    public override int Read(byte[] buffer, int offset, int count) => ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();
    public override void Write(byte[] buffer, int offset, int count) => WriteAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();
    public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) => ReadAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();
    public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) => WriteAsync(buffer.AsMemory(offset, count), cancellationToken).AsTask();
    public override void Flush() { }
    public override bool CanRead => true;
    public override bool CanWrite => true;
    public override bool CanSeek => false;
    public override long Length => throw new NotSupportedException();
    public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
    public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
    public override void SetLength(long value) => throw new NotSupportedException();

    protected override void Dispose(bool disposing)
    {
        _outgoing.Writer.TryComplete();
        _incoming.Writer.TryComplete();
        base.Dispose(disposing);
    }
}
