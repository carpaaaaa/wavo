// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/LoopbackReceiverTests.swift.
// Il ricevitore del ritorno dal browser su 127.0.0.1 (le richieste vanno solo lì).
using System.Net.Http;
using static PlayerCloud.Tests.Clients;

namespace PlayerCloud.Tests;

public sealed class LoopbackReceiverTests
{
    static async Task<(int Status, string Body)> Get(int port, string path)
    {
        using var http = new HttpClient(new SocketsHttpHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(10) };
        using var response = await http.GetAsync($"http://127.0.0.1:{port}{path}");
        return ((int)response.StatusCode, await response.Content.ReadAsStringAsync());
    }

    static string? QueryValue(Uri url, string name) => DiscordCallback.QueryValue(url.Query.Length > 1 ? url.Query[1..] : null, name);

    [Fact]
    public async Task RiceveIlBigliettoEMostraLaPaginetta()
    {
        using var receiver = new LoopbackReceiver("Prova");
        var port = await receiver.StartAsync();
        Assert.True(port > 0);
        var outcome = receiver.WaitAsync(10);
        // la favicon che il browser chiede da sola non chiude niente
        Assert.Equal(404, (await Get(port, "/favicon.ico")).Status);
        var (status, html) = await Get(port, "/callback?ticket=atk_abcdefghijklmnopqrstuvwxyz234567");
        Assert.Equal(200, status);
        Assert.Contains("Go back to Prova", html);
        Assert.Equal(new LoopbackReceiver.Outcome("atk_abcdefghijklmnopqrstuvwxyz234567", null), await outcome);
    }

    [Fact]
    public async Task RiceveIlMotivoSeNonEAndata()
    {
        using var receiver = new LoopbackReceiver("Prova");
        var port = await receiver.StartAsync();
        var outcome = receiver.WaitAsync(10);
        Assert.Equal(200, (await Get(port, "/callback?error=google_denied")).Status);
        Assert.Equal(new LoopbackReceiver.Outcome(null, "google_denied"), await outcome);
    }

    [Fact]
    public void LeRichiesteStraneNonContano()
    {
        Assert.Null(LoopbackReceiver.OutcomeOf("GET /callback?ticket=atk_corto HTTP/1.1\r\n\r\n"));
        Assert.Null(LoopbackReceiver.OutcomeOf("POST /callback?ticket=atk_abcdefghijklmnopqrstuvwxyz234567 HTTP/1.1\r\n\r\n"));
        Assert.Null(LoopbackReceiver.OutcomeOf("GET /altro?ticket=atk_abcdefghijklmnopqrstuvwxyz234567 HTTP/1.1\r\n\r\n"));
        Assert.Null(LoopbackReceiver.OutcomeOf("GET /callback?error=<script> HTTP/1.1\r\n\r\n"));
        // Un a capo in fondo al biglietto non lo rende buono.
        Assert.Null(LoopbackReceiver.OutcomeOf("GET /callback?ticket=atk_abcdefghijklmnopqrstuvwxyz234567%0A HTTP/1.1\r\n\r\n"));
    }

    [Fact]
    public async Task ScadeESiPuoAnnullare()
    {
        using var receiver = new LoopbackReceiver("Prova");
        await receiver.StartAsync();
        var timedOut = await Assert.ThrowsAsync<LoopbackReceiver.Failure>(() => receiver.WaitAsync(0.2));
        Assert.Equal(LoopbackReceiver.FailureKind.TimedOut, timedOut.Kind);

        using var other = new LoopbackReceiver("Prova");
        await other.StartAsync();
        using var cancel = new CancellationTokenSource();
        var task = other.WaitAsync(30, cancel.Token);
        await Task.Delay(100);
        cancel.Cancel();
        var cancelled = await Assert.ThrowsAsync<LoopbackReceiver.Failure>(() => task);
        Assert.Equal(LoopbackReceiver.FailureKind.Cancelled, cancelled.Kind);
    }

    [Fact]
    public void LaPortaVaNellIndirizzoDiPartenza()
    {
        var client = MakeClient(new FakeTransport());
        var google = client.StartGoogleSignIn(returnPort: 53111);
        Assert.Equal("53111", QueryValue(google.Url, "return_port"));
        var discord = client.StartDiscordSignIn(returnPort: 53112);
        Assert.Equal("53112", QueryValue(discord.Url, "return_port"));
        Assert.DoesNotContain("return_port", client.StartGoogleSignIn().Url.Query);
    }
}
