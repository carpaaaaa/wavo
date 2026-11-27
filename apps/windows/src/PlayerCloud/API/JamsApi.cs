// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/JamsAPI.swift.
// Ascoltare insieme: la parte HTTP. Lo stato vivo passa dal WebSocket (JamClient).
using System.Text.Json.Serialization;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record CreateJamBody(
        [property: JsonPropertyName("guests_can_add")] bool? GuestsCanAdd,
        [property: JsonPropertyName("guests_can_control")] bool? GuestsCanControl);

    sealed record InviteBody([property: JsonPropertyName("user_ids")] ValueList<string> UserIds);

    /// <summary>
    /// <c>POST /v1/jams</c>: apre una stanza. Se ne ospiti già una il server risponde <c>already_hosting</c> col suo codice:
    /// lo si legge con <see cref="ApiError.HostedJamCode"/>.
    /// </summary>
    public Task<JamCreated> CreateJamAsync(bool? guestsCanAdd = null, bool? guestsCanControl = null, CancellationToken cancellationToken = default) =>
        JsonAsync<JamCreated>("POST", ["jams"], body: new CreateJamBody(guestsCanAdd, guestsCanControl), cancellationToken: cancellationToken);

    /// <summary><c>GET /v1/jams/:code</c>: chi ospita, chi c'è e cosa suona.</summary>
    public Task<JamInfo> JamAsync(string code, CancellationToken cancellationToken = default) =>
        JsonAsync<JamInfo>("GET", ["jams", JamCode(code)], cancellationToken: cancellationToken);

    /// <summary>
    /// <c>POST /v1/jams/:code/invite</c>: invita degli amici (chi non è amico si salta in silenzio). Restituisce chi è
    /// stato invitato davvero. <see cref="ApiErrorKind.Forbidden"/> con codice <c>not_in_room</c> se chi invita non è nella stanza.
    /// </summary>
    public async Task<ValueList<string>> InviteToJamAsync(string code, IEnumerable<string> userIds, CancellationToken cancellationToken = default) =>
        (await JsonAsync<JamInvited>("POST", ["jams", JamCode(code), "invite"], body: new InviteBody(userIds.ToValueList()),
                                     cancellationToken: cancellationToken).ConfigureAwait(false)).Invited;

    /// <summary><c>POST /v1/jams/:code/ticket</c>: un biglietto monouso, valido 30 secondi, per aprire il WebSocket.</summary>
    public Task<JamTicket> JamTicketAsync(string code, CancellationToken cancellationToken = default) =>
        JsonAsync<JamTicket>("POST", ["jams", JamCode(code), "ticket"], cancellationToken: cancellationToken);

    /// <summary>
    /// L'indirizzo del WebSocket di una stanza (<c>GET /v1/jams/:code/ws?ticket=</c>): <c>ws</c> o <c>wss</c> secondo il server.
    /// Senza token: la credenziale è il biglietto.
    /// </summary>
    public Uri JamSocketUrl(string code, string ticket)
    {
        var url = Url(BaseUrl, ["jams", JamCode(code), "ws"], Query(("ticket", ticket))).AbsoluteUri;
        var colon = url.IndexOf(':');
        var scheme = url[..colon] == "http" ? "ws" : "wss";
        return Exact(scheme + url[colon..]);
    }

    /// <summary>Il codice come lo vuole il server: maiuscolo, senza spazi.</summary>
    internal static string JamCode(string raw) => raw.Trim().ToUpperInvariant();
}
