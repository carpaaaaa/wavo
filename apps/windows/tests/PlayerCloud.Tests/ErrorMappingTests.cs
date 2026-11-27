// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/ErrorMappingTests.swift.
// Dal corpo e dallo stato di un rifiuto all'errore col suo caso. I corpi sono quelli veri del server.
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class ErrorMappingTests
{
    static ApiError Error(string fixture, int status, string? retryAfter = null) => ApiError.From(Fixture(fixture), status, retryAfter);

    static ApiError ErrorJson(string json, int status, string? retryAfter = null) => ApiError.From(Encoding.UTF8.GetBytes(json), status, retryAfter);

    [Fact]
    public void EmailNonVerificataPortaLEmail()
    {
        var error = Error("login_unverified", 403);
        Assert.Equal(ApiErrorKind.EmailNotVerified, error.Kind);
        var failure = error.Failure!;
        Assert.Equal("dora19629@example.com", error.Email);
        Assert.Equal("email_not_verified", failure.Code);
        Assert.Equal(403, failure.Status);
        Assert.Equal("Confirm your email address first: we sent you a code.", failure.Message);
        Assert.Equal("email_not_verified", error.Code);
        Assert.Equal(403, error.Status);
        Assert.Equal(failure.Message, error.Message);
    }

    [Fact]
    public void CodiciECredenziali()
    {
        Assert.Equal(ApiErrorKind.InvalidCode, Error("verify_wrong", 400).Kind);
        var credentials = Error("login_wrong", 401);
        Assert.Equal(ApiErrorKind.InvalidCredentials, credentials.Kind);
        // Un 401 che non è `unauthorized` non è una sessione scaduta.
        Assert.Equal(401, credentials.Failure?.Status);
        Assert.Equal(ApiErrorKind.InvalidTicket, Error("exchange", 401).Kind);
        var link = ErrorJson("""{"error":"invalid_ticket","message":"Missing, used or expired ticket."}""", 400);
        Assert.Equal(ApiErrorKind.InvalidTicket, link.Kind);
        Assert.Equal(400, link.Failure?.Status);
    }

    [Fact]
    public void Handle()
    {
        var taken = Error("signup_taken", 409);
        Assert.Equal(ApiErrorKind.HandleTaken, taken.Kind);
        Assert.Equal(409, taken.Failure?.Status);
        Assert.Equal(ApiErrorKind.HandleReserved, Error("signup_reserved", 400).Kind);
        Assert.Equal(ApiErrorKind.HandleInvalid, Error("signup_invalid", 400).Kind);
        Assert.Equal(ApiErrorKind.EmailTaken, ErrorJson("""{"error":"email_taken","message":"x"}""", 409).Kind);
    }

    [Fact]
    public void TroppeRichieste()
    {
        var limited = ErrorJson("""{"error":"rate_limited","message":"Too many requests: try again shortly."}""", 429, "60");
        Assert.Equal(ApiErrorKind.RateLimited, limited.Kind);
        Assert.Equal(60, limited.RetryAfter);
        Assert.Equal(60, limited.Failure?.RetryAfter);
        Assert.True(limited.IsTransient);

        // I blocchi dopo troppi tentativi e il limite dei cambi di handle non dicono quando riprovare.
        var attempts = ErrorJson("""{"error":"too_many_attempts","message":"x"}""", 429);
        Assert.Equal(ApiErrorKind.RateLimited, attempts.Kind);
        Assert.Null(attempts.RetryAfter);
        Assert.Equal("too_many_attempts", attempts.Code);
        var handle = ErrorJson("""{"error":"handle_change_limit","message":"x"}""", 429);
        Assert.Equal(ApiErrorKind.RateLimited, handle.Kind);
        Assert.Equal("handle_change_limit", handle.Code);
    }

    [Fact]
    public void SessioneNonTrovataVietatoENonAcceso()
    {
        Assert.Equal(ApiErrorKind.Unauthorized, Error("unauthorized", 401).Kind);
        var missing = Error("user_404", 404);
        Assert.Equal(ApiErrorKind.NotFound, missing.Kind);
        Assert.Equal("No one has this handle.", missing.Failure?.Message);
        var item = ErrorJson("""{"error":"item_not_found","message":"x"}""", 404);
        Assert.Equal(ApiErrorKind.NotFound, item.Kind);
        Assert.Equal("item_not_found", item.Code);
        var owner = Error("playlist_forbidden", 403);
        Assert.Equal(ApiErrorKind.Forbidden, owner.Kind);
        Assert.Equal("forbidden", owner.Code);
        var admin = Error("admin_badge", 403);
        Assert.Equal(ApiErrorKind.Forbidden, admin.Kind);
        Assert.Equal("Only administrators can do this.", admin.Failure?.Message);
        var closed = ErrorJson("""{"error":"requests_closed","message":"x"}""", 403);
        Assert.Equal(ApiErrorKind.Forbidden, closed.Kind);
        Assert.Equal("requests_closed", closed.Code);
        Assert.Equal(ApiErrorKind.NotConfigured, Error("discord_link", 404).Kind);
    }

    [Fact]
    public void TroppoGrande()
    {
        var body = ErrorJson("""{"error":"too_large","message":"The request body is too large."}""", 413);
        Assert.Equal(ApiErrorKind.PayloadTooLarge, body.Kind);
        Assert.Equal(413, body.Failure?.Status);
        var snapshot = ErrorJson("""{"error":"snapshot_too_large","message":"x"}""", 400);
        Assert.Equal(ApiErrorKind.PayloadTooLarge, snapshot.Kind);
        Assert.Equal("snapshot_too_large", snapshot.Code);
    }

    [Fact]
    public void TuttoIlRestoTieneIlCodice()
    {
        var theme = Error("patch_bad", 400);
        Assert.Equal(ApiErrorKind.Server, theme.Kind);
        Assert.Equal("invalid_theme", theme.Failure?.Code);
        Assert.Equal("theme.colors must be a list of 1 to 3 colors.", theme.Failure?.Message);
        Assert.False(theme.IsTransient);
        var image = Error("image_invalid", 400);
        Assert.Equal(ApiErrorKind.Server, image.Kind);
        Assert.Equal("invalid_image", image.Code);

        // I campi in più restano nei dettagli: qui il codice della stanza già aperta.
        var hosting = Error("jam_again", 409);
        Assert.Equal("already_hosting", hosting.Code);
        Assert.Equal("T9UKK8", hosting.HostedJamCode);
        Assert.Equal(ValueMap.Of(("code", S("T9UKK8"))), hosting.Failure?.Details);
        Assert.Null(theme.HostedJamCode);

        var broken = ErrorJson("""{"error":"server_error","message":"Internal server error: try again later."}""", 500);
        Assert.True(broken.IsTransient);
    }

    [Fact]
    public void RispostaCheNonEDelServer()
    {
        var html = ErrorJson("<html>502 Bad Gateway</html>", 502);
        Assert.Equal(ApiErrorKind.InvalidResponse, html.Kind);
        Assert.Equal(502, html.Status);
        Assert.Contains("Bad Gateway", html.Reason);
        Assert.True(html.IsTransient);
        Assert.Null(html.Code);
        Assert.Equal(ApiError.InvalidResponse(404, "empty body"), ErrorJson("", 404));
    }

    [Fact]
    public void ReteGiu()
    {
        var offline = new HttpRequestException(HttpRequestError.ConnectionError, "x", new SocketException((int)SocketError.NetworkUnreachable));
        Assert.Equal(ApiError.NetworkDown(NetworkFailure.NotConnectedToInternet), ApiError.FromTransport(offline));
        var timeout = new TaskCanceledException("x", new TimeoutException());
        Assert.Equal(ApiError.NetworkDown(NetworkFailure.TimedOut), ApiError.FromTransport(timeout));
        Assert.True((ApiError.FromTransport(timeout) as ApiError)?.IsTransient);
        // Un lavoro annullato non è un errore di rete.
        using var canceled = new CancellationTokenSource();
        canceled.Cancel();
        Assert.IsAssignableFrom<OperationCanceledException>(ApiError.FromTransport(new TaskCanceledException(), canceled.Token));
        Assert.IsAssignableFrom<OperationCanceledException>(ApiError.FromTransport(new OperationCanceledException()));
        Assert.Null(ApiError.NetworkDown(NetworkFailure.TimedOut).Code);
        Assert.Null(ApiError.NotSignedIn.Status);
    }

    [Fact]
    public async Task GliErroriArrivanoDalleChiamate()
    {
        var http = new FakeTransport();
        http.On("POST", "/v1/auth/login", status: 403, fixture: "login_unverified");
        http.Fail("GET", "/v1/handles/check");
        http.On("GET", "/v1/users/ada", status: 200, json: """{"user":"non è un utente"}""");
        http.On("PUT", "/v1/me/avatar", status: 413, json: """{"error":"too_large","message":"The request body is too large."}""");
        var client = MakeClient(http, TestToken);

        var unverified = await Assert.ThrowsAsync<ApiError>(() => client.LoginAsync("dora", "password-lunga"));
        Assert.Equal(ApiErrorKind.EmailNotVerified, unverified.Kind);
        Assert.Equal("dora19629@example.com", unverified.Email);
        Assert.Equal(ApiError.NetworkDown(NetworkFailure.NotConnectedToInternet), await Assert.ThrowsAsync<ApiError>(() => client.CheckHandleAsync("ada")));
        var unreadable = await Assert.ThrowsAsync<ApiError>(() => client.UserAsync("ada"));
        Assert.Equal(ApiErrorKind.InvalidResponse, unreadable.Kind);
        Assert.Equal(200, unreadable.Status);
        var large = await Assert.ThrowsAsync<ApiError>(() => client.UploadProfileImageAsync(ProfileImageSlot.Avatar, new byte[10], "image/png"));
        Assert.Equal(ApiErrorKind.PayloadTooLarge, large.Kind);
        Assert.Equal(413, large.Failure?.Status);
        // Nessuno di questi rifiuti tocca la sessione.
        Assert.True(client.IsSignedIn);
    }

    [Fact]
    public void IlLimiteAiCambiDiNomeNonPassaDaSolo()
    {
        var limite = ApiError.RateLimited(null, new ApiFailure("handle_change_limit", 429, "x"));
        var troppe = ApiError.RateLimited(3, new ApiFailure("rate_limited", 429, "x"));
        Assert.False(limite.IsTransient);
        Assert.True(troppe.IsTransient);
    }
}
