// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/AuthAPI.swift.
// Account: registrazione col codice per email, accesso, sessioni, password dimenticata, eliminazione.
using System.Text.Json.Serialization;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record SignupBody(
        [property: JsonPropertyName("email")] string Email,
        [property: JsonPropertyName("password")] string Password,
        [property: JsonPropertyName("handle")] string Handle,
        [property: JsonPropertyName("display_name")] string? DisplayName,
        [property: JsonPropertyName("language")] AccountLanguage? Language);

    sealed record VerifyBody(
        [property: JsonPropertyName("email")] string Email,
        [property: JsonPropertyName("code")] string Code,
        [property: JsonPropertyName("device")] string Device);

    sealed record LoginBody(
        [property: JsonPropertyName("login")] string Login,
        [property: JsonPropertyName("password")] string Password,
        [property: JsonPropertyName("device")] string Device);

    sealed record EmailBody([property: JsonPropertyName("email")] string Email);

    sealed record ResetBody(
        [property: JsonPropertyName("email")] string Email,
        [property: JsonPropertyName("code")] string Code,
        [property: JsonPropertyName("password")] string Password);

    sealed record DeleteBody(
        [property: JsonPropertyName("password")] string? Password,
        [property: JsonPropertyName("handle")] string? Handle);

    /// <summary>
    /// <c>POST /v1/auth/signup</c>: crea l'account in attesa e fa partire il codice per email. Non apre una sessione:
    /// quella arriva da <see cref="VerifyAsync"/>.
    /// </summary>
    public Task<PendingSignup> SignUpAsync(string email, string password, string handle, string? displayName = null,
                                           AccountLanguage? language = null, CancellationToken cancellationToken = default) =>
        JsonAsync<PendingSignup>("POST", ["auth", "signup"], body: new SignupBody(email, password, handle, displayName, language),
                                 authenticated: false, cancellationToken: cancellationToken);

    /// <summary><c>POST /v1/auth/verify</c>: il codice di 6 cifre conferma l'email e apre la sessione.</summary>
    public async Task<PrivateUser> VerifyAsync(string email, string code, CancellationToken cancellationToken = default)
    {
        var opened = await JsonAsync<OpenedSession>("POST", ["auth", "verify"], body: new VerifyBody(email, code, Identity.Device),
                                                    authenticated: false, cancellationToken: cancellationToken).ConfigureAwait(false);
        Adopt(opened.SessionToken, opened.User);
        return opened.User;
    }

    /// <summary>
    /// <c>POST /v1/auth/resend</c>: un altro codice, al massimo uno al minuto. La risposta è sempre la stessa, che
    /// l'indirizzo abbia un account in attesa o no. Restituisce il codice solo su un server di sviluppo.
    /// </summary>
    public async Task<string?> ResendCodeAsync(string email, CancellationToken cancellationToken = default) =>
        (await JsonAsync<DevCode>("POST", ["auth", "resend"], body: new EmailBody(email), authenticated: false,
                                  cancellationToken: cancellationToken).ConfigureAwait(false)).Code;

    /// <summary>
    /// <c>POST /v1/auth/login</c>: con l'email o con l'handle. Lancia <see cref="ApiErrorKind.EmailNotVerified"/> se l'indirizzo
    /// non è mai stato confermato (un codice nuovo è già partito), <see cref="ApiErrorKind.InvalidCredentials"/> se qualcosa non torna.
    /// </summary>
    public async Task<PrivateUser> LoginAsync(string login, string password, CancellationToken cancellationToken = default)
    {
        var opened = await JsonAsync<OpenedSession>("POST", ["auth", "login"], body: new LoginBody(login, password, Identity.Device),
                                                    authenticated: false, cancellationToken: cancellationToken).ConfigureAwait(false);
        Adopt(opened.SessionToken, opened.User);
        return opened.User;
    }

    /// <summary>
    /// <c>POST /v1/auth/logout</c>: chiude questa sessione. Qui si esce comunque, anche se il server non risponde
    /// (in quel caso la sessione sul server scade da sola).
    /// </summary>
    public async Task LogoutAsync(CancellationToken cancellationToken = default)
    {
        if (SessionToken() is not null)
        {
            // Se il server dice che il token non vale già più, resta un'uscita voluta e non una sessione scaduta.
            try { await PerformAsync("POST", ["auth", "logout"], expiresSession: false, cancellationToken: cancellationToken).ConfigureAwait(false); }
            catch { }
        }
        DropSession(new SessionEvent.SignedOut());
    }

    /// <summary>
    /// <c>POST /v1/auth/password/forgot</c>: un codice per scegliere una password nuova. La risposta è sempre la
    /// stessa. Restituisce il codice solo su un server di sviluppo.
    /// </summary>
    public async Task<string?> ForgotPasswordAsync(string email, CancellationToken cancellationToken = default) =>
        (await JsonAsync<DevCode>("POST", ["auth", "password", "forgot"], body: new EmailBody(email), authenticated: false,
                                  cancellationToken: cancellationToken).ConfigureAwait(false)).Code;

    /// <summary>
    /// <c>POST /v1/auth/password/reset</c>: password nuova col codice. Il server chiude tutte le sessioni: se qui ce
    /// n'era una, si esce. Si rientra con <see cref="LoginAsync"/>.
    /// </summary>
    public async Task ResetPasswordAsync(string email, string code, string newPassword, CancellationToken cancellationToken = default)
    {
        await SendAsync("POST", ["auth", "password", "reset"], body: new ResetBody(email, code, newPassword), authenticated: false,
                        cancellationToken: cancellationToken).ConfigureAwait(false);
        DropSession(new SessionEvent.SignedOut());
    }

    /// <summary><c>GET /v1/auth/sessions</c>: i dispositivi entrati.</summary>
    public async Task<ValueList<DeviceSession>> SessionsAsync(CancellationToken cancellationToken = default) =>
        (await JsonAsync<DeviceSessionList>("GET", ["auth", "sessions"], cancellationToken: cancellationToken).ConfigureAwait(false)).Sessions;

    /// <summary><c>DELETE /v1/auth/sessions/:id</c>: chiude un'altra sessione (o questa: allora la prossima richiesta la trova scaduta).</summary>
    public Task RevokeSessionAsync(string id, CancellationToken cancellationToken = default) =>
        SendAsync("DELETE", ["auth", "sessions", id], cancellationToken: cancellationToken);

    /// <summary><c>DELETE /v1/me</c>: elimina l'account e tutti i suoi dati. Serve la password.</summary>
    public async Task DeleteAccountAsync(string password, CancellationToken cancellationToken = default)
    {
        await SendAsync("DELETE", ["me"], body: new DeleteBody(password, null), cancellationToken: cancellationToken).ConfigureAwait(false);
        DropSession(new SessionEvent.SignedOut());
    }

    /// <summary><c>DELETE /v1/me</c> per un account senza password (nato da Discord): si conferma scrivendo il proprio handle.</summary>
    public async Task DeleteAccountConfirmingHandleAsync(string handle, CancellationToken cancellationToken = default)
    {
        await SendAsync("DELETE", ["me"], body: new DeleteBody(null, handle), cancellationToken: cancellationToken).ConfigureAwait(false);
        DropSession(new SessionEvent.SignedOut());
    }

    /// <summary>
    /// All'avvio: se nel deposito c'è un token, chiede il profilo e riapre la sessione. Restituisce nullo se non
    /// c'era niente o se il token non vale più; lancia se la rete non c'è (il token resta dov'è).
    /// </summary>
    public async Task<PrivateUser?> RestoreSessionAsync(CancellationToken cancellationToken = default)
    {
        if (SessionToken() is null) return null;
        try
        {
            var me = await JsonAsync<Me>("GET", ["me"], cancellationToken: cancellationToken).ConfigureAwait(false);
            Remember(me.User);
            Emit(new SessionEvent.SignedIn(me.User));
            return me.User;
        }
        catch (ApiError error) when (error.Kind == ApiErrorKind.Unauthorized)
        {
            return null;
        }
    }

    /// <summary><c>GET /v1/handles/check</c>: se un handle è libero, e se no perché. Non serve una sessione.</summary>
    public Task<HandleAvailability> CheckHandleAsync(string handle, CancellationToken cancellationToken = default) =>
        JsonAsync<HandleAvailability>("GET", ["handles", "check"], query: Query(("handle", handle)), authenticated: false,
                                      cancellationToken: cancellationToken);
}
