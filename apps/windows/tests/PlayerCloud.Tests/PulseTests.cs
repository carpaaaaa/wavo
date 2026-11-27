// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/PulseTests.swift.
// Il controllo periodico (GET /v1/me/pulse): una risposta sola con notifiche, amici in ascolto e tempi.
using System.Text.Json.Serialization;
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class PulseTests
{
    [Fact]
    public async Task LeggeNotificheAmiciETempi()
    {
        var http = new FakeTransport();
        var notifiche = FixtureText("notifications_jam");
        var amici = FixtureText("activity");
        http.On("GET", "/v1/me/pulse", json: $$"""{"notifications":{{notifiche}},"activity":{{amici}},"pulse_seconds":120,"presence_seconds":300}""");
        var pulse = await MakeClient(http, TestToken).PulseAsync();
        Assert.Equal(120, pulse.PulseSeconds);
        Assert.Equal(300, pulse.PresenceSeconds);
        Assert.NotEmpty(pulse.Notifications.Items);
        Assert.NotEmpty(pulse.Activity);
        var richiesta = Assert.IsType<RecordedRequest>(http.RequestsTo("GET", "/v1/me/pulse").FirstOrDefault());
        Assert.Contains("limit=20", richiesta.Query);
    }

    [Fact]
    public async Task SenzaTempiValgonoQuelliDiBase()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/me/pulse", json: """{"notifications":{"items":[],"next_cursor":null,"unread":0},"activity":{"items":[]}}""");
        var pulse = await MakeClient(http, TestToken).PulseAsync();
        Assert.Equal(120, pulse.PulseSeconds);
        Assert.Equal(300, pulse.PresenceSeconds);
    }

    [Fact]
    public void IlReporterPrendeIlTempoDelServer()
    {
        var reporter = new PresenceReporter(MakeClient(new FakeTransport(), TestToken));
        Assert.Equal(30, reporter.Heartbeat);
        reporter.SetHeartbeat(300);
        Assert.Equal(300, reporter.Heartbeat);
        reporter.SetHeartbeat(1);
        // mai sotto la distanza minima fra due chiamate
        Assert.Equal(5, reporter.Heartbeat);
    }
}

/// <summary>Collegare e scollegare Google all'account aperto.</summary>
public sealed class GoogleLinkTests
{
    sealed record MeWrapper
    {
        [JsonPropertyName("user")] public required PrivateUser User { get; init; }
    }

    [Fact]
    public async Task CollegaEScollega()
    {
        var http = new FakeTransport();
        http.On("POST", "/v1/me/google/link/start", json: """{"url":"https://accounts.google.com/o/oauth2/v2/auth?state=x"}""");
        http.On("POST", "/v1/me/google/link/finish", json: """{"google":true}""");
        http.On("DELETE", "/v1/me/google", status: 204);
        var client = MakeClient(http, TestToken);
        var attempt = await client.StartGoogleLinkAsync(returnPort: 53130);
        Assert.Equal(DiscordAttemptKind.Link, attempt.Kind);
        var start = Assert.IsType<RecordedRequest>(http.RequestsTo("POST", "/v1/me/google/link/start").FirstOrDefault()).Json();
        Assert.Equal(N(53130), start["return_port"]);
        await client.FinishGoogleLinkAsync("atk_abcdefghijklmnopqrstuvwxyz234567", attempt.Verifier);
        await client.UnlinkGoogleAsync();
        Assert.Single(http.RequestsTo("DELETE", "/v1/me/google"));
    }

    [Fact]
    public void IlProfiloDiceSeGoogleECollegato()
    {
        var baseJson = FixtureText("me");
        var con = baseJson.Replace("\"has_password\":", "\"google\":true,\"has_password\":");
        Assert.True(Decode<MeWrapper>(con).User.GoogleConnected);
        Assert.False(Decode<MeWrapper>(baseJson).User.GoogleConnected);
    }
}
