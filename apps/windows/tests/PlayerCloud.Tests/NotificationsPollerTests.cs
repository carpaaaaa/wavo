// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/NotificationsPollerTests.swift.
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class NotificationsPollerTests
{
    readonly ManualClock clock = new();
    readonly FakeTransport http = new();
    const string NotificationsPath = "/v1/notifications";

    NotificationsPoller Poller(NotificationsPollerConfiguration? configuration = null) =>
        new(MakeClient(http, TestToken), clock, configuration ?? new NotificationsPollerConfiguration());

    static string Item(string id, long at, string kind = "friend_accepted") =>
        $$"""{"id":"{{id}}","kind":"{{kind}}","from":null,"data":{},"created_at":{{at}},"read":false}""";

    void Page(string[] items, int unread, string? next = null) =>
        http.On("GET", NotificationsPath, json: $$"""{"items":[{{string.Join(",", items)}}],"next_cursor":{{(next is null ? "null" : $"\"{next}\"")}},"unread":{{unread}}}""");

    List<Dictionary<string, string>> Queries() => http.RequestsTo("GET", NotificationsPath).Select(FakeTransport.QueryOf).ToList();

    static Dictionary<string, string> Q(params (string, string)[] pairs) => pairs.ToDictionary(p => p.Item1, p => p.Item2);

    static List<double> L(params double[] values) => [.. values];

    /// <summary>Raccoglie quello che esce dal flusso.</summary>
    sealed class Inbox
    {
        readonly Lock gate = new();
        readonly List<string> items = [];
        public void Add(string id) { lock (gate) items.Add(id); }
        public List<string> Ids { get { lock (gate) return [.. items]; } }
    }

    static Inbox Listen(NotificationsPoller poller)
    {
        var inbox = new Inbox();
        var stream = poller.Notifications();
        _ = Task.Run(async () =>
        {
            await foreach (var notification in stream) inbox.Add(notification.Id);
        });
        return inbox;
    }

    [Fact]
    public async Task IlPrimoGiroSegnaDoveSiE()
    {
        // Due notifiche c'erano già: non sono «nuove».
        Page([Item("n2", 2000), Item("n1", 1000)], 2);
        var poller = Poller();
        var inbox = Listen(poller);
        poller.Start();
        await Until("primo giro", () => poller.Since?.Milliseconds == 2000);
        Assert.Equal(2, poller.Unread);
        Assert.True(poller.IsRunning);
        Assert.Equal([Q(("limit", "50"))], Queries());
        await Until("attesa di un minuto", () => clock.Alarms.SequenceEqual(L(60)));
        Assert.Empty(inbox.Ids);

        // Un minuto dopo ne sono arrivate due: escono dalla più vecchia, e si chiede da un millisecondo prima
        // dell'ultima vista (che torna, e si scarta).
        Page([Item("n4", 4000, "badge"), Item("n3", 3000), Item("n2", 2000)], 4);
        clock.Advance(60);
        await Until("nuove notifiche", () => inbox.Ids.SequenceEqual(["n3", "n4"]));
        Assert.Equal(Q(("since", "1999"), ("limit", "100")), Queries()[^1]);
        Assert.Equal(4000, poller.Since?.Milliseconds);
        Assert.Equal(4, poller.Unread);

        // Niente di nuovo: non esce niente, e il punto resta quello.
        Page([Item("n4", 4000, "badge")], 0);
        await Until(() => clock.Alarms.SequenceEqual(L(60)));
        clock.Advance(60);
        await Until("terzo giro", () => Queries().Count == 3);
        await Until(() => poller.Unread == 0);
        Assert.Equal(Q(("since", "3999"), ("limit", "100")), Queries()[^1]);
        Assert.Equal(["n3", "n4"], inbox.Ids);
        poller.Stop();
        await Until(() => clock.Alarms.Count == 0);
        Assert.False(poller.IsRunning);
    }

    [Fact]
    public async Task SenzaNotifichePrimaTuttoQuelloCheArrivaENuovo()
    {
        Page([], 0);
        Page([Item("n1", 1_795_769_564_192)], 1);
        var poller = Poller();
        var inbox = Listen(poller);
        poller.Start();
        await Until(() => poller.Since?.Milliseconds == 0);
        await Until(() => clock.Alarms.SequenceEqual(L(60)));
        clock.Advance(60);
        await Until(() => inbox.Ids.SequenceEqual(["n1"]));
        Assert.Equal("0", Queries()[^1]["since"]);
        poller.Stop();
    }

    [Fact]
    public async Task DueNotificheNelloStessoMillisecondoNonSiPerdono()
    {
        Page([Item("a", 5000)], 1);
        // La seconda è nata nello stesso millisecondo, ma il server l'ha scritta un attimo dopo la prima lettura.
        Page([Item("b", 5000), Item("a", 5000)], 2);
        Page([Item("b", 5000), Item("a", 5000)], 2);
        var poller = Poller();
        var inbox = Listen(poller);
        poller.Start();
        await Until(() => clock.Alarms.SequenceEqual(L(60)));
        clock.Advance(60);
        await Until(() => inbox.Ids.SequenceEqual(["b"]));
        await Until(() => clock.Alarms.SequenceEqual(L(60)));
        clock.Advance(60);
        await Until(() => Queries().Count == 3);
        await Settle();
        // Rilette tutte e due: nessuna esce una seconda volta.
        Assert.Equal(["b"], inbox.Ids);
        poller.Stop();
    }

    [Fact]
    public async Task PartireDaUnPuntoPreciso()
    {
        // L'app sa qual è l'ultima che ha visto: tutto quello che c'è dopo esce subito, anche a pagine.
        Page([Item("n5", 5000), Item("n4", 4000)], 3, "c1");
        Page([Item("n3", 3000)], 3);
        var poller = Poller();
        var inbox = Listen(poller);
        poller.Start(new ServerTime(2000));
        await Until(() => inbox.Ids.SequenceEqual(["n3", "n4", "n5"]));
        Assert.Equal([Q(("since", "1999"), ("limit", "100")), Q(("since", "1999"), ("limit", "100"), ("cursor", "c1"))], Queries());
        Assert.Equal(5000, poller.Since?.Milliseconds);
        poller.Stop();
    }

    [Fact]
    public async Task GliErroriAllunganoLAttesa()
    {
        http.Fail("GET", NotificationsPath);
        http.Fail("GET", NotificationsPath, NetworkFailure.TimedOut);
        http.On("GET", NotificationsPath, status: 500, json: """{"error":"server_error","message":"x"}""");
        Page([], 0);
        Page([], 0);
        var poller = Poller(new NotificationsPollerConfiguration(interval: 60, maximumInterval: 300));
        poller.Start();
        // 120, 240, poi il tetto: 300.
        foreach (var wait in new[] { 120.0, 240.0, 300.0 })
        {
            await Until($"attesa di {wait}", () => clock.Alarms.SequenceEqual(L(wait)));
            Assert.NotNull(poller.LastError);
            clock.Advance(wait);
        }
        // Andata: si torna al minuto.
        await Until("ritmo normale", () => clock.Alarms.SequenceEqual(L(60)));
        Assert.Null(poller.LastError);
        Assert.Equal(4, Queries().Count);
        poller.Stop();
    }

    [Fact]
    public async Task TroppeRichiesteAspettaQuantoDiceIlServer()
    {
        http.On("GET", NotificationsPath, status: 429, json: """{"error":"rate_limited","message":"x"}""", headers: new() { ["Retry-After"] = "600" });
        Page([], 0);
        var poller = Poller();
        poller.Start();
        await Until(() => clock.Alarms.SequenceEqual(L(600)));
        poller.Stop();
    }

    [Fact]
    public async Task SessioneScadutaSiFerma()
    {
        http.On("GET", NotificationsPath, status: 401, fixture: "unauthorized");
        var poller = Poller();
        poller.Start();
        await Until(() => !poller.IsRunning);
        Assert.Equal("unauthorized", poller.LastError?.Code);
        Assert.Empty(clock.Alarms);
        Assert.Single(Queries());
    }

    [Fact]
    public async Task UnGiroSubitoFuoriDalRitmo()
    {
        Page([Item("n1", 1000)], 1);
        Page([Item("n2", 2000), Item("n1", 1000)], 2);
        var poller = Poller();
        var inbox = Listen(poller);
        await poller.PollNowAsync();
        Assert.Equal(1000, poller.Since?.Milliseconds);
        await poller.PollNowAsync();
        await Until(() => inbox.Ids.SequenceEqual(["n2"]));
        Assert.Equal(2, poller.Unread);
        Assert.Empty(clock.Alarms);
    }

    [Fact]
    public async Task IlNumeroDaLeggereArrivaSulFlusso()
    {
        Page([Item("n1", 1000)], 3);
        Page([Item("n1", 1000)], 0);
        var poller = Poller();
        await using var counts = poller.UnreadCounts().GetAsyncEnumerator();
        Assert.True(await counts.MoveNextAsync());
        Assert.Equal(0, counts.Current);
        await poller.PollNowAsync();
        Assert.True(await counts.MoveNextAsync());
        Assert.Equal(3, counts.Current);
        await poller.PollNowAsync();
        Assert.True(await counts.MoveNextAsync());
        Assert.Equal(0, counts.Current);
        poller.Reset();
        Assert.Null(poller.Since);
    }

    [Fact]
    public async Task ArretratoLungoSiTaglia()
    {
        Page([Item("n9", 9000), Item("n8", 8000)], 9, "c1");
        Page([Item("n7", 7000), Item("n6", 6000)], 9, "c2");
        Page([Item("n5", 5000)], 9);
        var poller = Poller(new NotificationsPollerConfiguration(maximumPerPoll: 3));
        var inbox = Listen(poller);
        poller.Start(new ServerTime(1));
        // Lette due pagine (quattro notifiche, oltre il massimo di tre) ci si ferma: la terza pagina non si chiede.
        await Until(() => inbox.Ids.SequenceEqual(["n6", "n7", "n8", "n9"]));
        Assert.Equal(2, Queries().Count);
        Assert.Equal(9000, poller.Since?.Milliseconds);
        poller.Stop();
    }
}
