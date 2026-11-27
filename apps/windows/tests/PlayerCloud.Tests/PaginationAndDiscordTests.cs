// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/PaginationAndDiscordTests.swift.
using System.Text;
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class PaginationTests
{
    static string PlaylistPage(string[] names, string? next)
    {
        var items = string.Join(",", names.Select(name =>
            $$"""{"id":"{{name}}","name":"{{name}}","description":"","visibility":"private","collaborative":false,"accent":null,"cover":null,"owner":{"id":"u","handle":"ada","display_name":"Ada","avatar":null,"accent":null},"item_count":0,"followers":0,"role":"owner","pinned":false,"created_at":1,"updated_at":2}"""));
        return $$"""{"items":[{{items}}],"next_cursor":{{(next is null ? "null" : $"\"{next}\"")}}}""";
    }

    [Fact]
    public async Task TutteLePagineInFila()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/playlists", json: PlaylistPage(["a", "b"], "c1"));
        http.On("GET", "/v1/playlists", json: PlaylistPage(["c", "d"], "c2"));
        http.On("GET", "/v1/playlists", json: PlaylistPage(["e"], null));
        var client = MakeClient(http, TestToken);
        var all = await Pagination.CollectAsync(cursor => client.PlaylistsAsync(cursor, 2));
        Assert.Equal(["a", "b", "c", "d", "e"], all.Select(p => p.Id));
        // La prima senza cursore, poi quello ricevuto, così com'è.
        Assert.Equal([null, "c1", "c2"], http.Requests.Select(r => FakeTransport.QueryOf(r).GetValueOrDefault("cursor")));
        Assert.All(http.Requests, r => Assert.Equal("2", FakeTransport.QueryOf(r)["limit"]));
    }

    [Fact]
    public async Task SiFermaAlMassimoChiesto()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/playlists", json: PlaylistPage(["a", "b"], "c1"));
        http.On("GET", "/v1/playlists", json: PlaylistPage(["c", "d"], "c2"));
        var client = MakeClient(http, TestToken);
        var some = await Pagination.CollectAsync(cursor => client.PlaylistsAsync(cursor), maxItems: 3);
        Assert.Equal(["a", "b", "c"], some.Select(p => p.Id));
        Assert.Equal(2, http.Requests.Count);
    }

    [Fact]
    public async Task UnCursoreCheNonAvanzaNonGiraPerSempre()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/playlists", json: PlaylistPage(["a"], "fermo"));
        var client = MakeClient(http, TestToken);
        var all = await Pagination.CollectAsync(cursor => client.PlaylistsAsync(cursor));
        Assert.Equal(["a", "a"], all.Select(p => p.Id));
        Assert.Equal(2, http.Requests.Count);
    }

    [Fact]
    public async Task PagineUnaAllaVolta()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/playlists", json: PlaylistPage(["a"], "c1"));
        http.On("GET", "/v1/playlists", json: PlaylistPage(["b"], null));
        var client = MakeClient(http, TestToken);
        var sizes = new List<int>();
        await foreach (var page in Pagination.PagesAsync(cursor => client.PlaylistsAsync(cursor)))
            sizes.Add(page.Items.Count);
        Assert.Equal([1, 1], sizes);
    }

    [Fact]
    public async Task UnErroreAMetaArrivaAChiLegge()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/playlists", json: PlaylistPage(["a"], "c1"));
        http.Fail("GET", "/v1/playlists");
        var client = MakeClient(http, TestToken);
        var error = await Assert.ThrowsAsync<ApiError>(() => Pagination.CollectAsync(cursor => client.PlaylistsAsync(cursor)));
        Assert.Equal(ApiError.NetworkDown(NetworkFailure.NotConnectedToInternet), error);
    }

    [Fact]
    public async Task PlaylistInteraECambiDellaLibreria()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/playlists/p1", fixture: "playlist_get_page");
        http.On("GET", "/v1/playlists/p1", fixture: "playlist_get");
        var client = MakeClient(http, TestToken);
        var whole = await client.FullPlaylistAsync("p1");
        // Due brani dalla prima pagina e tre dalla seconda (le risposte salvate sono due letture della stessa playlist).
        Assert.Equal(5, whole.Items.Count);
        Assert.Null(whole.NextCursor);
        Assert.Equal("WzEwMjQsInJvdHhiZGkyY2g2Y2F0cG1xZGNlIl0", FakeTransport.QueryOf(http.Requests[1])["cursor"]);

        http.On("GET", "/v1/library", fixture: "library_page");
        http.On("GET", "/v1/library", fixture: "library_since");
        var changes = await client.LibraryChangesAsync(since: new ServerTime(5));
        Assert.Equal(3, changes.Entries.Count);
        // Il prossimo `since` è l'ultimo `updated_at` ricevuto.
        Assert.Equal(1_795_769_582_234, changes.Since?.Milliseconds);
        Assert.Equal("5", FakeTransport.QueryOf(http.Requests[2])["since"]);

        // Niente di cambiato: si riparte da dove si era.
        var quiet = new FakeTransport();
        quiet.On("GET", "/v1/library", json: """{"items":[],"next_cursor":null}""");
        var none = await MakeClient(quiet, TestToken).LibraryChangesAsync(since: new ServerTime(9));
        Assert.Empty(none.Entries);
        Assert.Equal(9, none.Since?.Milliseconds);
    }
}

public sealed class PkceTests
{
    static string Hex(string text) => Sha256.Hex(Encoding.UTF8.GetBytes(text));

    [Fact]
    public void Sha256SuVettoriNoti()
    {
        // FIPS 180-4, esempi ufficiali.
        Assert.Equal("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", Hex(""));
        Assert.Equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Hex("abc"));
        Assert.Equal("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1", Hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"));
        // Un milione di «a»: tanti blocchi di fila.
        Assert.Equal("cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", Sha256.Hex(Enumerable.Repeat((byte)0x61, 1_000_000).ToArray()));
        // Le lunghezze attorno al bordo del riempimento (55, 56 e 64 byte).
        Assert.Equal("9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318", Hex(new string('a', 55)));
        Assert.Equal("b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a", Hex(new string('a', 56)));
        Assert.Equal("ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb", Hex(new string('a', 64)));
    }

    [Fact]
    public void ChallengeDelVettoreDiPkce()
    {
        // RFC 7636, appendice B.
        var pkce = new Pkce("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk");
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", pkce.Challenge);
        Assert.Equal("-__-", Base64Url.Encode([0xfb, 0xff, 0xfe]));
        Assert.Equal("AA", Base64Url.Encode([0x00]));
    }

    [Fact]
    public void SegretoNuovoHaLaFormaCheVuoleIlServer()
    {
        var allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".ToHashSet();
        var all = new HashSet<string>();
        for (var i = 0; i < 50; i++)
        {
            var pkce = new Pkce();
            Assert.Equal(43, pkce.Verifier.Length);
            Assert.All(pkce.Verifier, c => Assert.Contains(c, allowed));
            Assert.Equal(43, pkce.Challenge.Length);
            Assert.All(pkce.Challenge, c => Assert.Contains(c, allowed));
            all.Add(pkce.Verifier);
        }
        Assert.Equal(50, all.Count);
    }
}

public sealed class DiscordTests
{
    readonly FakeTransport http = new();
    readonly Pkce pkce = new("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk");
    const string Ticket = "atk_abcdefghijklmnopqrstuvwxyz234567";

    static string? QueryValue(Uri url, string name) => DiscordCallback.QueryValue(url.Query.Length > 1 ? url.Query[1..] : null, name);

    static void ParseFails(DiscordCallback.ParseErrorKind kind, string url, string? scheme = null) =>
        Assert.Equal(kind, Assert.Throws<DiscordCallback.ParseError>(() => DiscordCallback.Parse(new Uri(url), scheme)).Kind);

    [Fact]
    public void IndirizzoDiPartenza()
    {
        var attempt = MakeClient(http).StartDiscordSignIn(pkce);
        Assert.Equal(DiscordAttemptKind.SignIn, attempt.Kind);
        Assert.Equal(pkce.Verifier, attempt.Verifier);
        Assert.Equal("https", attempt.Url.Scheme);
        Assert.Equal("server.test", attempt.Url.Host);
        Assert.Equal("/v1/auth/discord/start", attempt.Url.AbsolutePath);
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", QueryValue(attempt.Url, "challenge"));
        Assert.Equal(TestIdentity.Device, QueryValue(attempt.Url, "device"));
        // Nessuna richiesta parte: l'indirizzo lo apre il browser.
        Assert.Empty(http.Requests);
        // Il segreto non sta mai nell'indirizzo.
        Assert.DoesNotContain(pkce.Verifier, attempt.Url.AbsoluteUri);
    }

    [Fact]
    public void IndirizzoDiPartenzaGoogle()
    {
        var attempt = MakeClient(http).StartGoogleSignIn(pkce);
        Assert.Equal(DiscordAttemptKind.SignIn, attempt.Kind);
        Assert.Equal("/v1/auth/google/start", attempt.Url.AbsolutePath);
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", QueryValue(attempt.Url, "challenge"));
        Assert.Equal(TestIdentity.Device, QueryValue(attempt.Url, "device"));
        Assert.Empty(http.Requests);
        Assert.DoesNotContain(pkce.Verifier, attempt.Url.AbsoluteUri);
    }

    [Fact]
    public void IndirizzoDiRitorno()
    {
        Assert.Equal(DiscordCallback.SignIn(Ticket), DiscordCallback.Parse(new Uri($"lettore://accesso?ticket={Ticket}")));
        Assert.Equal(DiscordCallback.Link(Ticket), DiscordCallback.Parse(new Uri($"lettore://discord?ticket={Ticket}")));
        Assert.Equal(DiscordCallback.SignIn(Ticket), DiscordCallback.Parse(new Uri($"LETTORE://accesso?ticket={Ticket}&altro=1"), "lettore"));
        Assert.Equal(DiscordCallback.SignIn(Ticket), DiscordCallback.Parse(new Uri($"lettore:///accesso?ticket={Ticket}")));
        Assert.Equal(DiscordCallback.Link(Ticket), DiscordCallback.Parse(new Uri($"lettore:discord?ticket={Ticket}")));

        ParseFails(DiscordCallback.ParseErrorKind.NotACallback, $"altro://accesso?ticket={Ticket}", "lettore");
        ParseFails(DiscordCallback.ParseErrorKind.NotACallback, "lettore://playlist/abc");
        ParseFails(DiscordCallback.ParseErrorKind.MissingTicket, "lettore://accesso");
        ParseFails(DiscordCallback.ParseErrorKind.MissingTicket, "lettore://accesso?ticket=tkt_abc");
        ParseFails(DiscordCallback.ParseErrorKind.MissingTicket, "lettore://accesso?ticket=atk_TROPPOCORTO");
        // La vecchia forma senza biglietto non collega più niente.
        ParseFails(DiscordCallback.ParseErrorKind.MissingTicket, "lettore://accesso?discord=linked");
    }

    [Fact]
    public async Task ScambioDelBiglietto()
    {
        // La risposta di un accesso, più il campo che solo lo scambio aggiunge.
        var opened = FixtureText("login_handle").Trim();
        http.On("POST", "/v1/auth/exchange", json: opened[..^1] + ""","needs_handle_review":true}""");
        var store = new InMemorySessionStore();
        var client = MakeClient(http, store: store);
        var log = new SessionLog();
        client.SetDelegate(log);
        var attempt = client.StartDiscordSignIn(pkce);

        var result = await client.FinishDiscordSignInAsync(new Uri($"lettore://accesso?ticket={Ticket}"), attempt, "lettore");
        Assert.Equal("ada19629", result.User.Handle);
        Assert.True(result.NeedsHandleReview);
        var request = Assert.IsType<RecordedRequest>(http.Last);
        Assert.Equal("POST", request.Method);
        Assert.Null(request.Header("Authorization"));
        Assert.Equal(O(("ticket", S(Ticket)), ("verifier", S(pkce.Verifier)), ("device", S(TestIdentity.Device))), request.Json());
        Assert.StartsWith("ses_", store.Load());
        Assert.Equal(["in:ada19629"], log.Kinds);
    }

    [Fact]
    public async Task BigliettoScadutoNonToccaLaSessione()
    {
        http.On("POST", "/v1/auth/exchange", status: 401, fixture: "exchange");
        var store = new InMemorySessionStore(TestToken);
        var client = MakeClient(http, store: store);
        var error = await Assert.ThrowsAsync<ApiError>(() => client.ExchangeDiscordTicketAsync(Ticket, pkce.Verifier));
        Assert.Equal(ApiErrorKind.InvalidTicket, error.Kind);
        Assert.Equal(401, error.Failure?.Status);
        Assert.Equal(TestToken, store.Load());
    }

    [Fact]
    public async Task RitornoDelGiroSbagliato()
    {
        var client = MakeClient(http, TestToken);
        var attempt = client.StartDiscordSignIn(pkce);
        var first = await Assert.ThrowsAsync<DiscordCallback.ParseError>(() => client.FinishDiscordSignInAsync(new Uri($"lettore://discord?ticket={Ticket}"), attempt));
        Assert.Equal(DiscordCallback.ParseErrorKind.UnexpectedKind, first.Kind);
        var second = await Assert.ThrowsAsync<DiscordCallback.ParseError>(() => client.FinishDiscordLinkAsync(new Uri($"lettore://discord?ticket={Ticket}"), attempt));
        Assert.Equal(DiscordCallback.ParseErrorKind.UnexpectedKind, second.Kind);
        Assert.Empty(http.Requests);
    }

    [Fact]
    public async Task CollegamentoAUnAccountAperto()
    {
        http.On("GET", "/v1/me", fixture: "me");
        http.On("POST", "/v1/me/discord/link/start", json: """{"url":"https://discord.com/oauth2/authorize?response_type=code&client_id=1&scope=identify+email&state=abc.def"}""");
        http.On("POST", "/v1/me/discord/link/finish", json: """{"discord":{"username":"ada_d"}}""");
        http.On("DELETE", "/v1/me/discord", status: 204, json: "");
        var client = MakeClient(http, TestToken);
        await client.MeAsync();

        var attempt = await client.StartDiscordLinkAsync(pkce);
        Assert.Equal(DiscordAttemptKind.Link, attempt.Kind);
        Assert.Equal("discord.com", attempt.Url.Host);
        Assert.Equal(pkce.Verifier, attempt.Verifier);
        var start = Assert.IsType<RecordedRequest>(http.Last);
        Assert.Equal($"Bearer {TestToken}", start.Header("Authorization"));
        Assert.Equal(O(("challenge", S("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"))), start.Json());

        var account = await client.FinishDiscordLinkAsync(new Uri($"lettore://discord?ticket={Ticket}"), attempt);
        Assert.Equal("ada_d", account.Username);
        var finish = Assert.IsType<RecordedRequest>(http.Last);
        Assert.Equal("/v1/me/discord/link/finish", finish.Path);
        Assert.Equal($"Bearer {TestToken}", finish.Header("Authorization"));
        Assert.Equal(O(("ticket", S(Ticket)), ("verifier", S(pkce.Verifier))), finish.Json());
        Assert.Equal("ada_d", client.CurrentUser?.Discord?.Username);

        await client.UnlinkDiscordAsync();
        Assert.Equal("DELETE", http.Last?.Method);
        Assert.Null(client.CurrentUser?.Discord);
    }

    [Fact]
    public async Task CollegamentoRifiutato()
    {
        http.On("POST", "/v1/me/discord/link/finish", status: 400, json: """{"error":"invalid_ticket","message":"Missing, used or expired ticket."}""");
        http.On("POST", "/v1/me/discord/link/finish", status: 409, json: """{"error":"discord_taken","message":"This Discord account is connected to another account."}""");
        http.On("POST", "/v1/me/discord/link/start", status: 404, fixture: "discord_link");
        http.On("DELETE", "/v1/me/discord", status: 409, json: """{"error":"last_sign_in_method","message":"x"}""");
        var client = MakeClient(http, TestToken);
        var invalid = await Assert.ThrowsAsync<ApiError>(() => client.FinishDiscordLinkAsync(Ticket, pkce.Verifier));
        Assert.Equal(ApiErrorKind.InvalidTicket, invalid.Kind);
        // 400 e non 401: la sessione è buona, è il biglietto che non vale.
        Assert.Equal(400, invalid.Failure?.Status);
        var taken = await Assert.ThrowsAsync<ApiError>(() => client.FinishDiscordLinkAsync(Ticket, pkce.Verifier));
        Assert.Equal("discord_taken", taken.Code);
        Assert.Equal(409, taken.Status);
        Assert.Equal(ApiErrorKind.NotConfigured, (await Assert.ThrowsAsync<ApiError>(() => client.StartDiscordLinkAsync())).Kind);
        Assert.Equal("last_sign_in_method", (await Assert.ThrowsAsync<ApiError>(() => client.UnlinkDiscordAsync())).Code);
        Assert.True(client.IsSignedIn);
    }
}
