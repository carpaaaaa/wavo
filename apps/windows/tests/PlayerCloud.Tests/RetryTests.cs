// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/RetryTests.swift. Al posto delle attese brevissime del
// Swift c'è un orologio che non aspetta e ricorda quanto gli è stato chiesto: così si prova la politica vera
// (11 secondi dopo il limite, 1, 2, 4 dopo un 5xx) senza aspettare niente.
using System.Net.Http;
using System.Text;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

/// <summary>Un orologio che torna subito da ogni attesa e tiene i secondi chiesti, in ordine.</summary>
sealed class OrologioSubito : ICloudClock
{
    readonly Lock gate = new();
    readonly List<double> attese = [];

    public List<double> Attese
    {
        get { lock (gate) return [.. attese]; }
    }

    public DateTimeOffset Now() => DateTimeOffset.UnixEpoch.AddSeconds(1_800_000_000);

    public Task SleepAsync(double seconds, CancellationToken cancellationToken = default)
    {
        lock (gate) attese.Add(seconds);
        return cancellationToken.IsCancellationRequested ? Task.FromCanceled(cancellationToken) : Task.CompletedTask;
    }
}

public sealed class RetryTests
{
    /// <summary>La pagina che il limite della zona manda al posto del JSON del server (con un indirizzo qualunque).</summary>
    static readonly byte[] PaginaLimite = Encoding.UTF8.GetBytes("<html><title>Access denied | server.test used Cloudflare to restrict access</title></html>");
    const string PlaylistId = "11111111-1111-4111-8111-111111111111";
    const string PlaylistsPath = "/v1/playlists";
    const string Vuote = """{"playlists":[],"next_cursor":null}""";

    static ApiClient Client(FakeTransport http, OrologioSubito orologio, RetryPolicy? retry = null) =>
        new(TestBase, TestIdentity, new HttpClient(http, disposeHandler: false), new InMemorySessionStore(TestToken), retry ?? RetryPolicy.Standard, orologio);

    [Fact]
    public void IlLimiteDavantiAlServerETroppeRichieste()
    {
        // la pagina del limite della zona non è il JSON del server, ma resta un 429: troppe richieste, da riprovare
        var errore = ApiError.From(PaginaLimite, 429, null);
        Assert.Equal(ApiErrorKind.RateLimited, errore.Kind);
        Assert.Null(errore.RetryAfter);
        Assert.Equal("rate_limited", errore.Code);
        Assert.True(errore.IsTransient);
        // un'altra pagina non JSON resta illeggibile
        Assert.Equal(ApiErrorKind.InvalidResponse, ApiError.From(PaginaLimite, 502, null).Kind);
    }

    [Fact]
    public async Task DopoIlLimiteSiRiprovaAncheUnaPost()
    {
        var http = new FakeTransport();
        var path = $"/v1/playlists/{PlaylistId}/items";
        http.OnData("POST", path, PaginaLimite, "text/html", status: 429);
        http.OnData("POST", path, PaginaLimite, "text/html", status: 429);
        http.On("POST", path, status: 201, json: """{"items":[]}""");
        var orologio = new OrologioSubito();
        var aggiunti = await Client(http, orologio).AddPlaylistItemsAsync(PlaylistId, []);
        Assert.Empty(aggiunti);
        Assert.Equal(3, http.Count("POST", path));
        // senza Retry-After si aspettano gli 11 secondi che bastano a uscire dal limite
        Assert.Equal([11.0, 11.0], orologio.Attese);
    }

    [Fact]
    public async Task LeAtteseLungheNonSiAspettano()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/me", status: 429, json: """{"error":"too_many_attempts","message":"Too many attempts."}""",
                headers: new() { ["Retry-After"] = "900" });
        var orologio = new OrologioSubito();
        var errore = await Assert.ThrowsAsync<ApiError>(() => Client(http, orologio).MeAsync());
        Assert.Equal("too_many_attempts", errore.Code);
        Assert.Equal(1, http.Count("GET", "/v1/me"));
        Assert.Empty(orologio.Attese);
    }

    [Fact]
    public async Task UnServerInDifficoltaSiRiprovaSoloSeSiPuoRipetere()
    {
        const string rotto = """{"error":"server_error","message":"Internal server error: try again later."}""";
        // una POST no: potrebbe aver già fatto metà del lavoro
        var post = new FakeTransport();
        post.On("POST", PlaylistsPath, status: 500, json: rotto);
        post.On("POST", PlaylistsPath, status: 201, json: """{"playlist":{"id":"11111111-1111-4111-8111-111111111111","name":"x"}}""");
        var orologioPost = new OrologioSubito();
        await Assert.ThrowsAsync<ApiError>(() => Client(post, orologioPost).CreatePlaylistAsync("x"));
        Assert.Equal(1, post.Count("POST", PlaylistsPath));
        Assert.Empty(orologioPost.Attese);
        // una GET sì
        var get = new FakeTransport();
        get.On("GET", PlaylistsPath, status: 500, json: rotto);
        get.On("GET", PlaylistsPath, json: Vuote);
        var orologioGet = new OrologioSubito();
        await Client(get, orologioGet).PlaylistsAsync();
        Assert.Equal(2, get.Count("GET", PlaylistsPath));
        Assert.Equal([1.0], orologioGet.Attese);
    }

    [Fact]
    public async Task DiBaseNonSiRiprova()
    {
        var http = new FakeTransport();
        http.OnData("GET", PlaylistsPath, PaginaLimite, "text/html", status: 429);
        http.On("GET", PlaylistsPath, json: Vuote);
        // il client senza politica, come lo costruiscono le altre prove
        var errore = await Assert.ThrowsAsync<ApiError>(() => Clients.MakeClient(http, TestToken).PlaylistsAsync());
        Assert.Equal(ApiErrorKind.RateLimited, errore.Kind);
        Assert.Equal("rate_limited", errore.Code);
        Assert.Equal(1, http.Count("GET", PlaylistsPath));
    }

    [Fact]
    public async Task DopoTroppiTentativiArrivaLErrore()
    {
        var http = new FakeTransport();
        http.OnData("GET", PlaylistsPath, PaginaLimite, "text/html", status: 429);
        var orologio = new OrologioSubito();
        await Assert.ThrowsAsync<ApiError>(() => Client(http, orologio).PlaylistsAsync());
        Assert.Equal(4, http.Count("GET", PlaylistsPath));
        Assert.Equal([11.0, 11.0, 11.0], orologio.Attese);
    }

    [Fact]
    public void LeAtteseDellaPoliticaDellApp()
    {
        // non nel Swift: le attese una per una, senza rete
        var standard = RetryPolicy.Standard;
        var limite = ApiError.RateLimited(null, new ApiFailure("rate_limited", 429, ""));
        Assert.Equal(11, standard.Wait(limite, "POST", 0));
        Assert.Null(standard.Wait(limite, "POST", 3));
        // Retry-After vale se non è troppo lungo, e mai meno di un secondo
        Assert.Equal(1, standard.Wait(ApiError.RateLimited(0, new ApiFailure("rate_limited", 429, "", 0)), "GET", 0));
        Assert.Equal(30, standard.Wait(ApiError.RateLimited(30, new ApiFailure("rate_limited", 429, "", 30)), "GET", 0));
        Assert.Null(standard.Wait(ApiError.RateLimited(31, new ApiFailure("rate_limited", 429, "", 31)), "GET", 0));
        Assert.Null(standard.Wait(ApiError.RateLimited(5, new ApiFailure("handle_change_limit", 429, "", 5)), "PATCH", 0));
        // un 5xx raddoppia: 1, 2, 4; un 4xx non si riprova
        var rotto = ApiError.Server(new ApiFailure("server_error", 503, ""));
        Assert.Equal([1.0, 2.0, 4.0], Enumerable.Range(0, 3).Select(t => standard.Wait(rotto, "delete", t) ?? -1).ToList());
        Assert.Equal(2, standard.Wait(ApiError.InvalidResponse(502, "<html>"), "PUT", 1));
        Assert.Null(standard.Wait(ApiError.Server(new ApiFailure("bad_request", 400, "")), "GET", 0));
        Assert.Null(standard.Wait(ApiError.NetworkDown(NetworkFailure.TimedOut), "GET", 0));
        Assert.Null(RetryPolicy.None.Wait(limite, "GET", 0));
    }
}
