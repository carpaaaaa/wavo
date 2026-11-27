// Il client col suo HttpClient vero, contro un server minuscolo su 127.0.0.1: quello che parte davvero sul filo (la riga
// della richiesta, le intestazioni, i percorsi con i punti codificati), che il gestore finto delle altre prove non vede.
using System.Net;
using System.Net.Sockets;
using System.Text;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class RealHttpTests
{
    /// <summary>Risponde a <paramref name="replies"/> richieste in fila, una per connessione, e tiene le richieste come sono arrivate.</summary>
    static async Task<List<string>> ServeAsync(TcpListener listener, params string[] replies)
    {
        var seen = new List<string>();
        foreach (var reply in replies)
        {
            using var client = await listener.AcceptTcpClientAsync();
            var stream = client.GetStream();
            var buffer = new byte[16 * 1024];
            var read = 0;
            string text;
            while (true)
            {
                read += await stream.ReadAsync(buffer.AsMemory(read));
                text = Encoding.UTF8.GetString(buffer, 0, read);
                var end = text.IndexOf("\r\n\r\n", StringComparison.Ordinal);
                if (end < 0) continue;
                var length = text.Split("\r\n").FirstOrDefault(l => l.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase))?.Split(':')[1].Trim();
                if (read >= end + 4 + (length is null ? 0 : int.Parse(length))) break;
            }
            seen.Add(text);
            var body = Encoding.UTF8.GetBytes(reply);
            var status = reply.Length == 0 ? "204 No Content" : "200 OK";
            await stream.WriteAsync(Encoding.ASCII.GetBytes(
                $"HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n"));
            await stream.WriteAsync(body);
            await stream.FlushAsync();
        }
        return seen;
    }

    [Fact]
    public async Task QuelloCheParteDavveroSulFilo()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        try
        {
            var port = ((IPEndPoint)listener.LocalEndpoint).Port;
            var serving = ServeAsync(listener, """{"ok":true}""", "", """{"added":1}""");
            using var client = new ApiClient(new Uri($"http://127.0.0.1:{port}/base/"), TestIdentity, store: new InMemorySessionStore(TestToken));

            Assert.True(await client.HealthAsync());
            // Una chiave fatta di punti resta un pezzo solo: non risale il percorso.
            await client.RemoveFromLibraryAsync(LibraryKind.Track, "..");
            Assert.Equal(1, await client.ImportLibraryAsync(tracks: [MakeTrack(1)]));

            var requests = await serving.WaitAsync(TimeSpan.FromSeconds(10));
            Assert.StartsWith("GET /base/v1/health HTTP/1.1\r\n", requests[0]);
            Assert.DoesNotContain("Authorization:", requests[0]);
            Assert.Contains($"User-Agent: ProvaLettore/1.2 ({ClientIdentity.Platform})\r\n", requests[0]);
            Assert.Contains("Accept: application/json\r\n", requests[0]);

            Assert.StartsWith("DELETE /base/v1/library/track/%2E%2E HTTP/1.1\r\n", requests[1]);
            Assert.Contains($"Authorization: Bearer {TestToken}\r\n", requests[1]);

            Assert.StartsWith("POST /base/v1/library/import HTTP/1.1\r\n", requests[2]);
            Assert.Contains("Content-Type: application/json\r\n", requests[2]);
            var json = requests[2][(requests[2].IndexOf("\r\n\r\n", StringComparison.Ordinal) + 4)..];
            Assert.Equal(S("isrc:TEST00000001"), Parse(json)["tracks"]?.ArrayValue?[0]["key"]);
        }
        finally
        {
            listener.Stop();
        }
    }
}
