// Traduzione di Packages/PlayerImport/Tests/PlayerImportTests/SpotifyAuthTests.swift. Il SHA-256 scritto a mano del Swift
// qui non c'è (si usa quello di sistema): i vettori noti si provano su quello.
using System.Text;
using static PlayerImport.Tests.Shared;

namespace PlayerImport.Tests;

public class SpotifyAuthTests
{
    readonly SpotifyAuth auth = new("my-own-client-id", "player-test://callback/spotify");

    static string Hex(byte[] bytes) => Convert.ToHexStringLower(bytes);

    // MARK: PKCE

    [Fact]
    public void SfidaS256ConIlVettoreDellaRfc() =>
        // RFC 7636, appendice B
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", Pkce.Challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"));

    [Fact]
    public void VerificatoreCasualeEAmmesso()
    {
        string first = Pkce.MakeVerifier(), second = Pkce.MakeVerifier();
        Assert.True(first != second && first.Length == 64);
        const string allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~";
        Assert.All(first, c => Assert.Contains(c, allowed));
        Assert.NotEqual(Pkce.MakeState(), Pkce.MakeState());
        Assert.Equal("-__-", Pkce.Base64Url([0xfb, 0xff, 0xfe]));
    }

    [Fact]
    public void Sha256ConIVettoriNoti()
    {
        Assert.Equal("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", Hex(ImportDigest.Sha256([])));
        Assert.Equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Hex(ImportDigest.Sha256(Utf8("abc"))));
        Assert.Equal("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
            Hex(ImportDigest.Sha256(Utf8("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))));
        // un milione di «a»
        Assert.Equal("cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", Hex(ImportDigest.Sha256(Enumerable.Repeat((byte)0x61, 1_000_000).ToArray())));
        var digest = ImportDigest.Sha256(Utf8("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"));
        Assert.Equal("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", Pkce.Base64Url(digest));
    }

    // MARK: Il giro di autorizzazione

    [Fact]
    public void IndirizzoDiConsenso()
    {
        var request = auth.MakeRequest("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", "state-123");
        Assert.NotNull(request);
        Assert.True(request.Url.Scheme == "https" && request.Url.Host == "accounts.spotify.com" && request.Url.AbsolutePath == "/authorize");
        var items = Urls.QueryItems(request.Url.OriginalString).ToDictionary(i => i.Name, i => i.Value ?? "");
        Assert.Equal(new Dictionary<string, string>
        {
            ["client_id"] = "my-own-client-id", ["response_type"] = "code", ["redirect_uri"] = "player-test://callback/spotify",
            ["code_challenge_method"] = "S256", ["code_challenge"] = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            ["scope"] = "playlist-read-private playlist-read-collaborative user-library-read user-follow-read", ["state"] = "state-123",
        }, items);
        // l'indirizzo di ritorno viaggia codificato per intero
        Assert.Contains("redirect_uri=player-test%3A%2F%2Fcallback%2Fspotify", request.Url.OriginalString);
        Assert.Contains("scope=playlist-read-private%20playlist-read-collaborative", request.Url.OriginalString);
        Assert.True(request.Verifier == "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk" && request.State == "state-123");
        // solo permessi di lettura
        Assert.All(SpotifyAuth.ReadScopes, s => Assert.Contains("read", s));
    }

    [Fact]
    public void CodiceDalRitorno()
    {
        var good = new Uri("player-test://callback/spotify?code=AQD-abc_123&state=state-123");
        Assert.Equal("AQD-abc_123", auth.Code(good, "state-123"));
        Assert.Equal(new ImportError.OAuth("the answer does not belong to this request"), ThrowsImport(() => auth.Code(good, "another")));
        var denied = new Uri("player-test://callback/spotify?error=access_denied&state=state-123");
        Assert.Equal(new ImportError.OAuth("access was not granted"), ThrowsImport(() => auth.Code(denied, "state-123")));
        var empty = new Uri("player-test://callback/spotify?state=state-123");
        Assert.Equal(new ImportError.OAuth("the answer carries no code"), ThrowsImport(() => auth.Code(empty, "state-123")));
    }

    [Fact]
    public async Task ScambioDelCodice()
    {
        var http = new FakeHttp();
        http.On("https://accounts.spotify.com/api/token", FakeHttp.Reply.Json(
            "{\"access_token\":\"access-1\",\"token_type\":\"Bearer\",\"scope\":\"playlist-read-private user-library-read\",\"expires_in\":3600,\"refresh_token\":\"refresh-1\"}"));
        var now = ImportDates.FromUnix(1_700_000_000L)!.Value;
        var token = await auth.ExchangeAsync("AQD abc/+", "the-verifier", http.Client, TestIdentity, now);
        Assert.Equal(new SpotifyToken("access-1", "refresh-1", now.AddSeconds(3600), "playlist-read-private user-library-read"), token);
        Assert.True(!token.IsExpired(now) && token.IsExpired(now.AddSeconds(3550)));

        var request = http.Requests.First();
        Assert.Equal("POST", request.Method);
        Assert.Equal("application/x-www-form-urlencoded", request.Header("Content-Type"));
        // nessun segreto: nella richiesta ci sono solo l'identificativo dell'app e il verificatore
        Assert.Null(request.Header("Authorization"));
        Assert.Equal("grant_type=authorization_code&code=AQD%20abc%2F%2B&redirect_uri=player-test%3A%2F%2Fcallback%2Fspotify"
            + "&client_id=my-own-client-id&code_verifier=the-verifier", request.BodyText);
    }

    [Fact]
    public async Task Rinnovo()
    {
        var http = new FakeHttp();
        // la risposta non porta un nuovo codice di rinnovo: resta quello vecchio
        http.On("https://accounts.spotify.com/api/token", FakeHttp.Reply.Json("{\"access_token\":\"access-2\",\"token_type\":\"Bearer\",\"expires_in\":1800}"));
        var now = ImportDates.FromUnix(1_700_000_000L)!.Value;
        var old = new SpotifyToken("access-1", "refresh-1", now);
        var fresh = await auth.RefreshAsync(old, http.Client, TestIdentity, now);
        Assert.True(fresh.AccessToken == "access-2" && fresh.RefreshToken == "refresh-1" && fresh.ExpiresAt == now.AddSeconds(1800));
        Assert.Equal("grant_type=refresh_token&refresh_token=refresh-1&client_id=my-own-client-id", http.Requests[0].BodyText);

        Assert.Equal(ImportError.Unauthorized, await ThrowsImport(() => auth.RefreshAsync(new SpotifyToken("x", null, now), http.Client, TestIdentity)));
    }

    [Fact]
    public async Task ErroreDelServizioDiAccesso()
    {
        var http = new FakeHttp();
        http.On("https://accounts.spotify.com/api/token",
            FakeHttp.Reply.Json("{\"error\":\"invalid_grant\",\"error_description\":\"Invalid authorization code\"}", 400));
        Assert.Equal(new ImportError.OAuth("invalid_grant: Invalid authorization code"),
            await ThrowsImport(() => auth.ExchangeAsync("bad", "v", http.Client, TestIdentity)));
    }

    [Fact]
    public async Task SessioneRinnovaAllaScadenza()
    {
        var http = new FakeHttp();
        http.On("https://accounts.spotify.com/api/token", FakeHttp.Reply.Json("{\"access_token\":\"access-2\",\"expires_in\":3600}"));
        SpotifyToken? saved = null;
        var expired = new SpotifyToken("access-1", "refresh-1", DateTimeOffset.UtcNow.AddSeconds(-10));
        var session = new SpotifySession(auth, expired, http.Client, TestIdentity, token => { saved = token; return Task.CompletedTask; });
        Assert.Equal("access-2", await session.AccessTokenAsync(false));
        // ancora buono: nessuna nuova richiesta
        Assert.Equal("access-2", await session.AccessTokenAsync(false));
        Assert.Single(http.Requests);
        Assert.Equal("access-2", saved?.AccessToken);
        Assert.Equal("refresh-1", session.Token.RefreshToken);
    }
}
