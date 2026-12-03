// Ascoltare con qualcuno (server: src/session.js): le scelte di privacy, il profilo che dice se si può, chi mi ascolta
// nel pulse, le rotte della sessione e «solo gli amici aggiungono» nelle stanze. Un server di prima non manda i campi
// nuovi: devono valere come le impostazioni di base.
using PlayerModels;
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class AscoltoInsiemeApiTests
{
    const string Ada = """{"id":"u1","handle":"ada","display_name":"Ada"}""";
    const string Ben = """{"id":"u2","handle":"ben","display_name":"Ben"}""";

    [Fact]
    public void PrivacySenzaICampiNuoviValeAmici()
    {
        var privacy = Decode<PrivacySettings>("{}");
        Assert.Equal(ListenAlongPolicy.Friends, privacy.ListenAlong);
        Assert.Equal(TasteAudience.Friends, privacy.TasteAudience);
        Assert.False(privacy.ShareTaste);
    }

    [Fact]
    public void PrivacyLeggeLeScelteNuove()
    {
        var privacy = Decode<PrivacySettings>("""{"listen_along":"friends_followers","taste_audience":"everyone","share_taste":true}""");
        Assert.Equal(ListenAlongPolicy.FriendsFollowers, privacy.ListenAlong);
        Assert.Equal(TasteAudience.Everyone, privacy.TasteAudience);
        Assert.True(privacy.ShareTaste);
        Assert.Equal(ListenAlongPolicy.Off, Decode<PrivacySettings>("""{"listen_along":"off"}""").ListenAlong);
        Assert.Equal(ListenAlongPolicy.Everyone, Decode<PrivacySettings>("""{"listen_along":"everyone"}""").ListenAlong);
    }

    [Fact]
    public void PatchDellaPrivacyScriveIDueCampi()
    {
        Assert.Equal("""{"listen_along":"off"}""", Encode(new PrivacyPatch { ListenAlong = ListenAlongPolicy.Off }));
        Assert.Equal("""{"taste_audience":"everyone"}""", Encode(new PrivacyPatch { TasteAudience = TasteAudience.Everyone }));
        // quello che non si tocca non parte
        Assert.Equal("{}", Encode(new PrivacyPatch()));
    }

    [Fact]
    public void ProfiloDiceSeSiPuoAscoltare()
    {
        Assert.True(Decode<PublicUser>("""{"id":"u1","handle":"ada","display_name":"Ada","can_listen_along":true,"created_at":1}""").CanListenAlong);
        Assert.False(Decode<PublicUser>("""{"id":"u1","handle":"ada","display_name":"Ada","created_at":1}""").CanListenAlong);
    }

    [Fact]
    public async Task IlPulseDiceChiMiAscolta()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/me/pulse", json: $$$"""{"notifications":{"items":[]},"activity":{"items":[]},"listeners":{"count":3,"people":[{"user":{{{Ada}}},"since":1795769579265},{"user":{{{Ben}}},"since":1795769580000}]}}""");
        var pulse = await MakeClient(http, TestToken).PulseAsync();
        Assert.Equal(3, pulse.Listeners.Count);
        Assert.Equal(["ada", "ben"], pulse.Listeners.People.Select(p => p.User.Handle));
        Assert.Equal(1_795_769_579_265, pulse.Listeners.People[0].Since.Milliseconds);
    }

    [Fact]
    public async Task UnPulseDiPrimaNonHaNessunoInAscolto()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/me/pulse", json: """{"notifications":{"items":[]},"activity":{"items":[]}}""");
        var pulse = await MakeClient(http, TestToken).PulseAsync();
        Assert.Equal(0, pulse.Listeners.Count);
        Assert.Empty(pulse.Listeners.People);
    }

    [Fact]
    public async Task LeRotteDellaSessione()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/users/ada/session", json: $$$"""
            {"host":{{{Ada}}},"track":{"key":"isrc:TEST00000001","title":"Uno","duration_ms":200000},"playing":true,
             "position_ms":61500,"context":null,"updated_at":1795769579265,"listeners":2}
            """);
        http.On("DELETE", "/v1/users/ada/session", status: 204, json: "");
        http.On("GET", "/v1/me/listeners", json: $$$"""{"count":1,"items":[{"user":{{{Ben}}},"since":1795769579265}]}""");
        var client = MakeClient(http, TestToken);

        var sessione = await client.ListeningSessionAsync("ada");
        Assert.Equal("ada", sessione.Host.Handle);
        Assert.Equal("isrc:TEST00000001", sessione.Track.Key);
        Assert.True(sessione.Playing);
        Assert.Equal(61_500, sessione.PositionMs);
        Assert.Equal(2, sessione.Listeners);

        await client.LeaveListeningSessionAsync("ada");
        Assert.Equal(1, http.Count("DELETE", "/v1/users/ada/session"));

        var chi = await client.ListenersAsync();
        Assert.Equal(1, chi.Count);
        Assert.Equal("ben", Assert.Single(chi.People).User.Handle);
    }

    [Fact]
    public async Task SessioneCheNonSiPuoSeguireE404()
    {
        var http = new FakeTransport();
        http.On("GET", "/v1/users/ada/session", status: 404, json: """{"error":"not_found","message":"Not found"}""");
        var errore = await Assert.ThrowsAsync<ApiError>(() => MakeClient(http, TestToken).ListeningSessionAsync("ada"));
        Assert.Equal(ApiErrorKind.NotFound, errore.Kind);
    }

    // Stanze: solo gli amici di chi ospita aggiungono

    [Fact]
    public void SoloAmiciNelleImpostazioniDellaStanza()
    {
        Assert.False(Decode<JamSettings>("""{"guests_can_add":true}""").OnlyFriendsAdd);
        Assert.True(Decode<JamSettings>("""{"guests_can_add":true,"only_friends_add":true}""").OnlyFriendsAdd);
    }

    [Fact]
    public void IlComandoDelleImpostazioniScriveSoloAmici()
    {
        Assert.Equal("""{"t":"settings","only_friends_add":true}""", new JamCommand.Settings(null, null, true).Text());
        Assert.DoesNotContain("only_friends_add", new JamCommand.Settings(true, null).Text());
    }

    [Fact]
    public async Task AprireUnaStanzaSoloPerAmici()
    {
        var http = new FakeTransport();
        http.On("POST", "/v1/jams", status: 201, fixture: "jam_create");
        await MakeClient(http, TestToken).CreateJamAsync(guestsCanAdd: true, onlyFriendsAdd: true);
        var corpo = Assert.Single(http.RequestsTo("POST", "/v1/jams")).Json();
        Assert.Equal(B(true), corpo["only_friends_add"]);
    }

    [Fact]
    public void ChiPuoAggiungereConSoloAmici()
    {
        var stanza = Decode<JamState>("""{"rev":1,"server_time":1,"host_id":"h","settings":{"guests_can_add":true,"only_friends_add":true}}""");
        Assert.True(stanza.CanAdd("h", friendOfHost: false));
        Assert.True(stanza.CanAdd("g", friendOfHost: true));
        Assert.False(stanza.CanAdd("g", friendOfHost: false));
        var aperta = stanza with { Settings = new JamSettings(GuestsCanAdd: true) };
        Assert.True(aperta.CanAdd("g", friendOfHost: false));
        var chiusa = stanza with { Settings = new JamSettings(GuestsCanAdd: false, OnlyFriendsAdd: true) };
        Assert.False(chiusa.CanAdd("g", friendOfHost: true));
    }
}
