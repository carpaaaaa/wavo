// Traduzione di Packages/PlayerCore/Tests/PlayerCoreTests/NetTests.swift (con MD5Tests).
using System.Diagnostics;
using System.Text;

namespace PlayerCore.Tests;

public class NetTests
{
    [Fact]
    public void TheIdentityBecomesAUserAgent()
    {
        Assert.Equal("ProvaLettore/1.0 (https://example.org/lettore)", Support.TestIdentity.UserAgent);
        Assert.Equal("Prova/2.1", new ClientIdentity("Prova", "2.1").UserAgent);
        // niente a capo dentro un'intestazione
        Assert.Equal("Prova/1", new ClientIdentity("Pro\r\nva", "1\n").UserAgent);
    }

    [Fact]
    public async Task RequestsCarryTheIdentity()
    {
        var http = new MockHTTP();
        http.On("example.org", body: """{"ok":true}""");
        var response = await http.Client.GetAsync(new Uri("https://example.org/x"), Support.TestIdentity,
            new Dictionary<string, string> { ["X-Prova"] = "1" });
        Assert.True(response.StatusCode == 200 && response.Data.Length > 0);
        var request = http.Requests.FirstOrDefault();
        Assert.NotNull(request);
        Assert.Equal(Support.TestIdentity.UserAgent, request.Header("User-Agent"));
        Assert.Equal("1", request.Header("X-Prova"));
        Assert.Equal("GET", request.Method);
    }

    [Fact]
    public void AddressesEncodeWhatServersMisread()
    {
        // il «+» diventerebbe uno spazio, la «&» chiuderebbe il valore
        var url = Web.Url("https://example.org/cerca", ("q", "A + B & C"), ("vuoto", null), ("n", "2"));
        Assert.Equal("https://example.org/cerca?q=A%20%2B%20B%20%26%20C&n=2", url?.AbsoluteUri);
        Assert.Equal("https://example.org/cerca", Web.Url("https://example.org/cerca")?.AbsoluteUri);
        // nei percorsi le barre restano e tutto il resto si codifica, anche un «%» che c'era già
        Assert.Equal("cartella/01%20Luce%253A%20bianca%20%231%3F.mp3", Web.Path("cartella/01 Luce%3A bianca #1?.mp3"));
        Assert.Equal("a%2Fb", Web.Segment("a/b"));
    }

    [Fact]
    public async Task TheLimiterLetsABurstThroughThenSpacesTheRest()
    {
        var clock = new FakeClock();
        var limiter = new HostRateLimiter(now: clock.Reader, sleep: clock.Sleeper);
        var start = clock.Now;
        var times = new List<double>();
        for (var i = 0; i < 20; i++)
        {
            await limiter.AcquireAsync("api.example.org", RateLimit.PerSecond(8));
            times.Add(clock.Now - start);
        }
        // le prime otto subito, le otto dopo un secondo dopo, le ultime quattro due secondi dopo
        Assert.All(times.Take(8), t => Assert.Equal(0.0, t));
        Assert.All(times.Skip(8).Take(8), t => Assert.True(Math.Abs(t - 1) < 1e-9));
        Assert.All(times.Skip(16).Take(4), t => Assert.True(Math.Abs(t - 2) < 1e-9));
        // in nessuna finestra di un secondo ne partono più di otto
        foreach (var t in times) Assert.True(times.Count(x => x > t - 1 && x <= t) <= 8);
    }

    [Fact]
    public async Task EachHostHasItsOwnLimit()
    {
        var clock = new FakeClock();
        var limiter = new HostRateLimiter(new Dictionary<string, RateLimit> { ["lento.example.org"] = RateLimit.PerMinute(2) },
            now: clock.Reader, sleep: clock.Sleeper);
        for (var i = 0; i < 3; i++) await limiter.AcquireAsync("lento.example.org");
        Assert.True(Math.Abs(clock.Slept.Sum() - 60) < 1e-9);
        // un altro servizio non aspetta: non ha un limite, e non paga quello degli altri
        var before = clock.Now;
        for (var i = 0; i < 50; i++) await limiter.AcquireAsync("altro.example.org");
        Assert.Equal(before, clock.Now);
        // il tempo che passa libera i posti
        clock.Advance(120);
        var later = clock.Now;
        await limiter.AcquireAsync("lento.example.org");
        Assert.Equal(later, clock.Now);
    }

    [Fact]
    public async Task CallersArrivingTogetherQueueUp()
    {
        // l'orologio resta fermo: è come se arrivassero tutti nello stesso istante
        var clock = new FakeClock(frozen: true);
        var limiter = new HostRateLimiter(now: clock.Reader, sleep: clock.Sleeper);
        // sei insieme con due al secondo: i posti si prenotano prima di dormire, quindi 0, 0, 1, 1, 2, 2
        await Task.WhenAll(Enumerable.Range(0, 6).Select(_ => Task.Run(() => limiter.AcquireAsync("api.example.org", RateLimit.PerSecond(2)))));
        Assert.Equal(new double[] { 1, 1, 2, 2 }, clock.Slept.Order().ToArray());
    }

    [Fact]
    public async Task ACallerWhoGivesUpFreesItsPlace()
    {
        // uno al secondo; il secondo che arriva rinuncia mentre aspetta (la sua attesa viene annullata)
        var clock = new FakeClock(frozen: true);
        var naps = new Counter();
        var limiter = new HostRateLimiter(now: clock.Reader, sleep: async (seconds, ct) =>
        {
            if (naps.Hit() == 1) throw new OperationCanceledException();
            await clock.Sleeper(seconds, ct);
        });
        await limiter.AcquireAsync("api.example.org", RateLimit.PerSecond(1));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => limiter.AcquireAsync("api.example.org", RateLimit.PerSecond(1)));
        // il terzo prende il posto lasciato libero: aspetta un secondo, non due
        await limiter.AcquireAsync("api.example.org", RateLimit.PerSecond(1));
        Assert.Equal(new double[] { 1 }, clock.Slept);
    }

    [Fact]
    public async Task ATooManyRequestsAnswerWaitsWhatTheServerAsksPlusJitter()
    {
        var http = new MockHTTP();
        http.On("example.org", status: 429, body: "piano", headers: new Dictionary<string, string> { ["Retry-After"] = "2" });
        http.On("example.org", status: 200, body: "ecco");
        var clock = new FakeClock();
        var polite = new PoliteHttpClient(http.Client, sleep: clock.Sleeper, jitter: () => 0.5);
        var response = await polite.SendAsync(new HttpRequest(new Uri("https://example.org/x")));
        Assert.Equal(200, response.StatusCode);
        Assert.Equal("ecco", Encoding.UTF8.GetString(response.Data));
        Assert.Equal(2, http.Requests.Count);
        // quanto chiesto più metà del margine (il 20% dell'attesa): mai meno di quanto chiesto
        Assert.Equal(new[] { 2 + 0.5 * 0.4 }, clock.Slept);
    }

    [Fact]
    public async Task TheJitterNeverShortensTheWait()
    {
        foreach (var jitter in new[] { 0.0, 0.3, 1.0 })
        {
            var http = new MockHTTP();
            http.On("example.org", status: 429, headers: new Dictionary<string, string> { ["Retry-After"] = "3" });
            http.On("example.org", status: 200);
            var clock = new FakeClock();
            _ = await new PoliteHttpClient(http.Client, sleep: clock.Sleeper, jitter: () => jitter).SendAsync(new HttpRequest(new Uri("https://example.org/x")));
            Assert.Single(clock.Slept);
            Assert.InRange(clock.Slept[0], 3, 3.6 + 1e-9);
        }
    }

    [Fact]
    public async Task ItGivesUpPolitely()
    {
        // riprova una volta sola: se il servizio insiste, la risposta 429 torna a chi ha chiesto
        var http = new MockHTTP();
        http.On("example.org", status: 429, headers: new Dictionary<string, string> { ["Retry-After"] = "1" });
        var clock = new FakeClock();
        var response = await new PoliteHttpClient(http.Client, sleep: clock.Sleeper, jitter: () => 0).SendAsync(new HttpRequest(new Uri("https://example.org/x")));
        Assert.Equal(429, response.StatusCode);
        Assert.Equal(2, http.Requests.Count);

        // un'attesa troppo lunga non si fa nemmeno
        var slow = new MockHTTP();
        slow.On("example.org", status: 429, headers: new Dictionary<string, string> { ["Retry-After"] = "3600" });
        var other = new FakeClock();
        var late = await new PoliteHttpClient(slow.Client, sleep: other.Sleeper).SendAsync(new HttpRequest(new Uri("https://example.org/x")));
        Assert.Equal(429, late.StatusCode);
        Assert.Single(slow.Requests);
        Assert.Empty(other.Slept);

        // senza `Retry-After` si aspetta un secondo
        var bare = new MockHTTP();
        bare.On("example.org", status: 429);
        bare.On("example.org", status: 200);
        var third = new FakeClock();
        _ = await new PoliteHttpClient(bare.Client, sleep: third.Sleeper, jitter: () => 0).SendAsync(new HttpRequest(new Uri("https://example.org/x")));
        Assert.Equal(new double[] { 1 }, third.Slept);
    }

    [Fact]
    public void RetryAfterCanBeADate()
    {
        var url = new Uri("https://example.org/x");
        var now = DateTimeOffset.UnixEpoch.AddSeconds(1_800_000_000);
        HttpResponse Response(string value) => new(url, 429, [], new Dictionary<string, string> { ["Retry-After"] = value });
        Assert.Equal<double?>(7, PoliteHttpClient.RetryAfter(Response("7"), now));
        // 1 800 000 000 è il 15 gennaio 2027, 08:00:00 GMT
        Assert.Equal<double?>(30, PoliteHttpClient.RetryAfter(Response("Fri, 15 Jan 2027 08:00:30 GMT"), now));
        // una data già passata: si riprova subito
        Assert.Equal<double?>(0, PoliteHttpClient.RetryAfter(Response("Fri, 15 Jan 2027 07:00:00 GMT"), now));
        Assert.Null(PoliteHttpClient.RetryAfter(Response("presto"), now));
        Assert.Null(PoliteHttpClient.RetryAfter(new HttpResponse(url, 429, []), now));
    }

    [Fact]
    public async Task ThePoliteClientUsesTheLimiter()
    {
        var http = new MockHTTP();
        http.On("example.org");
        var clock = new FakeClock();
        var limiter = new HostRateLimiter(now: clock.Reader, sleep: clock.Sleeper);
        var polite = new PoliteHttpClient(http.Client, limiter: limiter, limit: RateLimit.PerSecond(2), sleep: clock.Sleeper);
        for (var i = 0; i < 5; i++) _ = await polite.SendAsync(new HttpRequest(new Uri("https://example.org/x")));
        // due subito, due un secondo dopo, la quinta dopo due: due attese in tutto
        Assert.Equal(new double[] { 1, 1 }, clock.Slept);
        Assert.Equal(5, http.Requests.Count);
    }

    [Fact]
    public async Task ADeadlineCutsSlowWork()
    {
        // il lavoro lento non finisce in tempo
        await Assert.ThrowsAnyAsync<TimeoutError>(() => Deadline.RunAsync(0.05, async ct =>
        {
            await Task.Delay(TimeSpan.FromSeconds(5), ct);
            return 1;
        }));
        // quello svelto sì, e i suoi errori passano come sono
        Assert.Equal(7, await Deadline.RunAsync(5, _ => Task.FromResult(7)));
        var error = await Assert.ThrowsAnyAsync<HttpError>(() => Deadline.RunAsync<int>(5, _ => throw HttpError.Status(500)));
        Assert.Equal(HttpError.Status(500), error);
        // anche un lavoro che non si lascia annullare non tiene fermo chi aspetta
        var began = Stopwatch.StartNew();
        await Assert.ThrowsAnyAsync<TimeoutError>(() => Deadline.RunAsync(0.05, async ct =>
        {
            var continuation = new TaskCompletionSource();
            _ = Task.Delay(TimeSpan.FromSeconds(1.2)).ContinueWith(t => continuation.SetResult(), TaskScheduler.Default);
            await continuation.Task;
            return 1;
        }));
        Assert.True(began.Elapsed.TotalSeconds < 0.8);
    }

    sealed record Note(string Text, DateTimeOffset When);

    [Fact]
    public void DiskJSONWritesAndReads()
    {
        var file = Path.Combine(Support.TemporaryDirectory(), "a", "b", "nota.json");
        Assert.Null(DiskJson.Read<Note>(file));
        var note = new Note("luce", DateTimeOffset.UnixEpoch.AddSeconds(1_800_000_000));
        Assert.True(DiskJson.Write(note, file));
        Assert.Equal(note, DiskJson.Read<Note>(file));
        DiskJson.Remove(file);
        Assert.Null(DiskJson.Read<Note>(file));
        // i nomi dei file vengono da un'impronta che non cambia
        Assert.Equal("cbf29ce484222325", StableHash.Fnv1a(""));
        Assert.Equal("af63dc4c8601ec8c", StableHash.Fnv1a("a"));
        Assert.Equal(16, StableHash.Fnv1a("leonde|lucebianca|125").Length);
    }
}

public class MD5Tests
{
    [Fact]
    public void KnownVectors()
    {
        // RFC 1321
        Assert.Equal("d41d8cd98f00b204e9800998ecf8427e", Md5.Hex(""));
        Assert.Equal("0cc175b9c0f1b6a831c399e269772661", Md5.Hex("a"));
        Assert.Equal("900150983cd24fb0d6963f7d28e17f72", Md5.Hex("abc"));
        Assert.Equal("f96b697d7cb7938d525a2f31aaf161d0", Md5.Hex("message digest"));
        Assert.Equal("c3fcd3d76192e4007dfb496cca67e13b", Md5.Hex("abcdefghijklmnopqrstuvwxyz"));
        Assert.Equal("d174ab98d277d9f5a5611c2c9f419d9f", Md5.Hex("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"));
        Assert.Equal("57edf4a22be3c955ac49da2e2107b67a", Md5.Hex("12345678901234567890123456789012345678901234567890123456789012345678901234567890"));
        Assert.Equal("9e107d9d372bb6826bd81d3542a419d6", Md5.Hex("The quick brown fox jumps over the lazy dog"));
    }

    [Fact]
    public void TheServerHandshakeExample()
    {
        // l'esempio della documentazione del protocollo: password «sesame», sale «c19b2d»
        Assert.Equal("26719a1196d2a940705a59634eb18eab", Md5.Hex("sesame" + "c19b2d"));
    }

    [Fact]
    public void LengthsAroundTheBlockEdge()
    {
        // 55, 56 e 64 byte: i punti in cui il riempimento cambia forma
        Assert.Equal("ef1772b6dff9a122358552954ad0df65", Md5.Hex(new string('a', 55)));
        Assert.Equal("3b0c8ac703f828b04c6c197006d17218", Md5.Hex(new string('a', 56)));
        Assert.Equal("014842d480b571495a4a0363793f7367", Md5.Hex(new string('a', 64)));
        // lettere accentate: contano i byte, non i caratteri
        Assert.Equal(Md5.Hex(Encoding.UTF8.GetBytes("città")), Md5.Hex("città"));
    }
}
