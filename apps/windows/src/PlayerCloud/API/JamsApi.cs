// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/API/JamsAPI.swift.
// Ascoltare insieme: la parte HTTP. Lo stato vivo passa dal WebSocket (JamClient).
using System.Text.Json.Serialization;

namespace PlayerCloud;

public sealed partial class ApiClient
{
    sealed record InviteBody([property: JsonPropertyName("user_ids")] ValueList<string> UserIds);

    /// <summary>
    /// <c>POST /v1/jams</c>: apre una stanza. Se ne ospiti già una il server risponde <c>already_hosting</c> col suo codice:
    /// lo si legge con <see cref="ApiError.HostedJamCode"/>. <paramref name="listing"/> (titolo, riga, pubblica) è di chi
    /// ha sostenuto il progetto: senza il diritto il server risponde <c>supporters_only</c>.
    /// </summary>
    public Task<JamCreated> CreateJamAsync(bool? guestsCanAdd = null, bool? guestsCanControl = null, JamListing? listing = null,
                                           CancellationToken cancellationToken = default, bool? onlyFriendsAdd = null)
    {
        var body = new System.Text.Json.Nodes.JsonObject();
        if (guestsCanAdd is bool add) body["guests_can_add"] = add;
        if (guestsCanControl is bool control) body["guests_can_control"] = control;
        if (onlyFriendsAdd is bool friends) body["only_friends_add"] = friends;
        // una stanza senza niente da dire si apre come prima: nessun campo riservato
        if (listing is { IsEmpty: false } l)
        {
            if (l.Title is { } title) body["title"] = title;
            if (l.Description.Length > 0) body["description"] = l.Description;
            if (l.Public) body["public"] = true;
        }
        return JsonAsync<JamCreated>("POST", ["jams"], body: body, cancellationToken: cancellationToken);
    }

    /// <summary>
    /// <c>PATCH /v1/jams/:code</c> con solo i campi dati (solo chi ospita). Quelli lasciati com'erano non partono e il server
    /// non li tocca: così chi non ha (più) il diritto può togliere la stanza dai consigliati o togliere il titolo, che rimandato
    /// uguale verrebbe rifiutato (<c>supporters_only</c>). Un titolo vuoto (dopo gli spazi) vale «togli».
    /// </summary>
    public Task<JamInfo> UpdateJamAsync(string code, Field<string> title = default, string? description = null, bool? isPublic = null,
                                        CancellationToken cancellationToken = default)
    {
        var body = new System.Text.Json.Nodes.JsonObject();
        if (title.IsClear || (title.IsSet && string.IsNullOrWhiteSpace(title.Value))) body["title"] = null;
        else if (title.IsSet) body["title"] = title.Value!.Trim();
        if (description is not null) body["description"] = description;
        if (isPublic is bool pubblica) body["public"] = pubblica;
        return JsonAsync<JamInfo>("PATCH", ["jams", JamCode(code)], body: body, cancellationToken: cancellationToken);
    }

    /// <summary><c>GET /v1/jams</c>: le stanze pubbliche aperte da altri (al massimo 20), le più piene prima.</summary>
    public async Task<ValueList<PublicRoom>> PublicRoomsAsync(CancellationToken cancellationToken = default) =>
        (await JsonAsync<PublicRoomList>("GET", ["jams"], cancellationToken: cancellationToken).ConfigureAwait(false)).Rooms;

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
