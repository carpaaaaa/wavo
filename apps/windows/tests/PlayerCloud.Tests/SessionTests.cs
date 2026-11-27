// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/SessionTests.swift.
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

/// <summary>Raccoglie gli eventi di sessione di un client, da un delegato o da un flusso.</summary>
sealed class SessionLog : IApiClientDelegate
{
    readonly Lock gate = new();
    readonly List<SessionEvent> log = [];

    public void SessionDidChange(ApiClient client, SessionEvent sessionEvent) => Add(sessionEvent);

    public void Add(SessionEvent sessionEvent)
    {
        lock (gate) log.Add(sessionEvent);
    }

    public List<SessionEvent> Events
    {
        get { lock (gate) return [.. log]; }
    }

    /// <summary>Solo il tipo dell'evento, per confronti corti.</summary>
    public List<string> Kinds => Events.Select(e => e switch
    {
        SessionEvent.SignedIn signedIn => $"in:{signedIn.User.Handle}",
        SessionEvent.SignedOut => "out",
        _ => "expired",
    }).ToList();
}

public sealed class SessionStoreTests
{
    [Fact]
    public void InMemoria()
    {
        var store = new InMemorySessionStore();
        Assert.Null(store.Load());
        store.Save(TestToken);
        Assert.Equal(TestToken, store.Load());
        store.Clear();
        Assert.Null(store.Load());
        Assert.Equal("x", new InMemorySessionStore("x").Load());
    }

    static UnixFileMode Mode(string path) => File.GetUnixFileMode(path) & (UnixFileMode)0x1FF;

    [Fact]
    public void SuFileConPermessiStretti()
    {
        var directory = TemporaryDirectory();
        try
        {
            var store = new FileSessionStore(directory);
            // La cartella non esiste ancora: leggere non la crea e non fallisce.
            Assert.Null(store.Load());
            Assert.False(Directory.Exists(directory));

            store.Save(TestToken);
            Assert.Equal(TestToken, store.Load());
            if (!OperatingSystem.IsWindows())
            {
                Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, Mode(store.FilePath));
                Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute, Mode(directory));
            }

            // Un'altra istanza sulla stessa cartella trova lo stesso token: è questo che sopravvive al riavvio.
            Assert.Equal(TestToken, new FileSessionStore(directory).Load());

            // Sovrascrivere resta atomico e stretto, e non lascia file di passaggio.
            store.Save("ses_secondo");
            Assert.Equal("ses_secondo", store.Load());
            if (!OperatingSystem.IsWindows()) Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, Mode(store.FilePath));
            Assert.Equal(["session"], Directory.GetFiles(directory).Select(Path.GetFileName));

            store.Clear();
            Assert.Null(store.Load());
            Assert.False(File.Exists(store.FilePath));
            // Togliere due volte non è un errore.
            store.Clear();
        }
        finally
        {
            if (Directory.Exists(directory)) Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public void PermessiAllargatiTornanoStretti()
    {
        if (OperatingSystem.IsWindows()) return; // su Windows i permessi Unix non ci sono
        var directory = TemporaryDirectory();
        try
        {
            var store = new FileSessionStore(directory, "token");
            store.Save(TestToken);
            File.SetUnixFileMode(store.FilePath, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.GroupRead | UnixFileMode.OtherRead);
            Assert.Equal(TestToken, store.Load());
            Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, Mode(store.FilePath));
        }
        finally
        {
            if (Directory.Exists(directory)) Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public void FileVuotoValeComeNiente()
    {
        var directory = TemporaryDirectory();
        try
        {
            Directory.CreateDirectory(directory);
            var store = new FileSessionStore(directory);
            File.WriteAllText(store.FilePath, " \n");
            Assert.Null(store.Load());
            File.WriteAllText(store.FilePath, $"  {TestToken}\n");
            Assert.Equal(TestToken, store.Load());
        }
        finally
        {
            if (Directory.Exists(directory)) Directory.Delete(directory, recursive: true);
        }
    }
}

public sealed class SessionTests
{
    readonly FakeTransport http = new();

    static async Task<List<SessionEvent>> Take(AsyncStream<SessionEvent> stream, int count)
    {
        var seen = new List<SessionEvent>();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        await foreach (var sessionEvent in stream.WithCancellation(timeout.Token))
        {
            seen.Add(sessionEvent);
            if (seen.Count == count) break;
        }
        return seen;
    }

    [Fact]
    public async Task RegistrazioneVerificaESessioneSalvata()
    {
        http.On("POST", "/v1/auth/signup", status: 202, fixture: "signup_ada");
        http.On("POST", "/v1/auth/verify", fixture: "verify_ada");
        var store = new InMemorySessionStore();
        var client = MakeClient(http, store: store);
        var log = new SessionLog();
        client.SetDelegate(log);

        var pending = await client.SignUpAsync("ada19629@example.com", "password-lunga-1", "ada19629");
        // La registrazione da sola non apre niente.
        Assert.False(client.IsSignedIn);
        Assert.Null(store.Load());

        var code = Assert.IsType<string>(pending.DevCode);
        var user = await client.VerifyAsync(pending.Email, code);
        Assert.Equal("ada19629", user.Handle);
        Assert.Equal(O(("email", S("ada19629@example.com")), ("code", S(code)), ("device", S(TestIdentity.Device))), http.Last!.Json());
        Assert.StartsWith("ses_", store.Load());
        Assert.True(client.IsSignedIn);
        Assert.Equal(user.Id, client.CurrentUser?.Id);
        Assert.Equal(["in:ada19629"], log.Kinds);

        // Da qui le richieste portano il token appena ricevuto.
        http.On("GET", "/v1/me", fixture: "me");
        await client.MeAsync();
        Assert.Equal($"Bearer {store.Load()}", http.Last?.Header("Authorization"));
    }

    [Fact]
    public async Task AccessoConHandleEUscita()
    {
        http.On("POST", "/v1/auth/login", fixture: "login_handle");
        http.On("POST", "/v1/auth/logout", status: 204, json: "");
        var store = new InMemorySessionStore();
        var client = MakeClient(http, store: store);
        var events = client.SessionEvents();

        await client.LoginAsync("@ada19629", "password-lunga-1");
        Assert.Equal(O(("login", S("@ada19629")), ("password", S("password-lunga-1")), ("device", S(TestIdentity.Device))), http.Last!.Json());
        var token = Assert.IsType<string>(store.Load());

        await client.LogoutAsync();
        var logout = http.Last!;
        Assert.Equal("/v1/auth/logout", logout.Path);
        Assert.Equal($"Bearer {token}", logout.Header("Authorization"));
        Assert.Null(store.Load());
        Assert.Null(client.CurrentUser);

        var seen = await Take(events, 2);
        var signedIn = Assert.IsType<SessionEvent.SignedIn>(seen[0]);
        Assert.Equal("ada19629", signedIn.User.Handle);
        Assert.Equal(new SessionEvent.SignedOut(), seen[1]);
    }

    [Fact]
    public async Task UscitaAncheSenzaRete()
    {
        http.Fail("POST", "/v1/auth/logout");
        var store = new InMemorySessionStore(TestToken);
        var client = MakeClient(http, store: store);
        var log = new SessionLog();
        client.SetDelegate(log);
        await client.LogoutAsync();
        Assert.Null(store.Load());
        Assert.Equal(["out"], log.Kinds);
        // Uscire quando si è già fuori non manda niente e non avvisa nessuno.
        await client.LogoutAsync();
        Assert.Equal(1, http.Count("POST", "/v1/auth/logout"));
        Assert.Equal(["out"], log.Kinds);
    }

    [Fact]
    public async Task UscitaConTokenGiaScadutoRestaUnUscita()
    {
        http.On("POST", "/v1/auth/logout", status: 401, fixture: "unauthorized");
        var client = MakeClient(http, TestToken);
        var log = new SessionLog();
        client.SetDelegate(log);
        await client.LogoutAsync();
        Assert.Equal(["out"], log.Kinds);
    }

    [Fact]
    public async Task SessioneScadutaSiToglieEAvvisa()
    {
        http.On("GET", "/v1/friends", status: 401, fixture: "unauthorized");
        var store = new InMemorySessionStore(TestToken);
        var client = MakeClient(http, store: store);
        var log = new SessionLog();
        client.SetDelegate(log);
        var events = client.SessionEvents();

        var error = await Assert.ThrowsAsync<ApiError>(() => client.FriendsAsync());
        Assert.Equal(ApiErrorKind.Unauthorized, error.Kind);
        Assert.Equal(401, error.Failure?.Status);
        Assert.Null(store.Load());
        Assert.False(client.IsSignedIn);
        Assert.Equal(["expired"], log.Kinds);
        Assert.Equal(new SessionEvent.Expired(), (await Take(events, 1))[0]);
        // Dopo, senza sessione, non parte più niente.
        Assert.Equal(ApiError.NotSignedIn, await Assert.ThrowsAsync<ApiError>(() => client.FriendsAsync()));
        Assert.Equal(1, http.Count("GET", "/v1/friends"));
    }

    [Fact]
    public async Task CredenzialiSbagliateNonToccanoLaSessione()
    {
        http.On("POST", "/v1/auth/login", status: 401, fixture: "login_wrong");
        var store = new InMemorySessionStore(TestToken);
        var client = MakeClient(http, store: store);
        var log = new SessionLog();
        client.SetDelegate(log);
        await Assert.ThrowsAsync<ApiError>(() => client.LoginAsync("ada", "sbagliata"));
        Assert.Equal(TestToken, store.Load());
        Assert.Empty(log.Events);
    }

    [Fact]
    public async Task SessioneRitrovataAllAvvio()
    {
        var directory = TemporaryDirectory();
        try
        {
            new FileSessionStore(directory).Save(TestToken);
            http.On("GET", "/v1/me", fixture: "me");

            // Un client nuovo, come dopo un riavvio dell'app.
            var client = MakeClient(http, store: new FileSessionStore(directory));
            var log = new SessionLog();
            client.SetDelegate(log);
            Assert.Null(client.CurrentUser);
            var user = await client.RestoreSessionAsync();
            Assert.Equal("ada19629", user?.Handle);
            Assert.Equal($"Bearer {TestToken}", http.Last?.Header("Authorization"));
            Assert.Equal("ada19629", client.CurrentUser?.Handle);
            Assert.Equal(["in:ada19629"], log.Kinds);
        }
        finally
        {
            if (Directory.Exists(directory)) Directory.Delete(directory, recursive: true);
        }
    }

    [Fact]
    public async Task AvvioSenzaSessioneOConSessioneScaduta()
    {
        var empty = MakeClient(http);
        Assert.Null(await empty.RestoreSessionAsync());
        Assert.Empty(http.Requests);

        http.On("GET", "/v1/me", status: 401, fixture: "unauthorized");
        var store = new InMemorySessionStore(TestToken);
        var expired = MakeClient(http, store: store);
        var log = new SessionLog();
        expired.SetDelegate(log);
        Assert.Null(await expired.RestoreSessionAsync());
        Assert.Null(store.Load());
        Assert.Equal(["expired"], log.Kinds);
    }

    [Fact]
    public async Task AvvioSenzaReteTieneIlToken()
    {
        http.Fail("GET", "/v1/me", NetworkFailure.TimedOut);
        var store = new InMemorySessionStore(TestToken);
        var client = MakeClient(http, store: store);
        Assert.Equal(ApiError.NetworkDown(NetworkFailure.TimedOut), await Assert.ThrowsAsync<ApiError>(() => client.RestoreSessionAsync()));
        Assert.Equal(TestToken, store.Load());
        Assert.True(client.IsSignedIn);
    }

    [Fact]
    public async Task PiuOsservatoriRicevonoGliStessiEventi()
    {
        http.On("POST", "/v1/auth/login", fixture: "login_handle");
        var client = MakeClient(http);
        var first = client.SessionEvents();
        var second = client.SessionEvents();
        await client.LoginAsync("ada19629", "password-lunga-1");
        foreach (var stream in new[] { first, second })
            Assert.IsType<SessionEvent.SignedIn>((await Take(stream, 1))[0]);
    }
}
