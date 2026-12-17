// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/PresenceReporterTests.swift.
// L'orologio è finto: va avanti solo quando la prova lo sposta, e le attese di chi manda l'ascolto si leggono come
// sveglie (clock.Alarms).
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class PresenceReporterTests
{
    readonly ManualClock clock = new();
    readonly FakeTransport http;
    const string PresencePath = "/v1/me/presence";

    public PresenceReporterTests() => http = new FakeTransport(clock);

    PresenceReporter Reporter() => new(MakeClient(http, TestToken), clock);

    void Shared(bool value = true) => http.On("PUT", PresencePath, json: $$"""{"shared":{{(value ? "true" : "false")}}}""");

    List<RecordedRequest> Puts() => http.RequestsTo("PUT", PresencePath);

    JsonValue Sent(int index) => Puts()[index].Json();

    static List<double> L(params double[] values) => [.. values];

    [Fact]
    public async Task SubitoAlCambioPoiOgniTrentaSecondi()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 10_000, true, new PresenceContext(ContextKind.Album, "a1"));
        await Until("prima chiamata", () => Puts().Count == 1);
        Assert.Equal(S("isrc:TEST00000001"), Sent(0)["track"]?["key"]);
        Assert.Equal(N(10_000), Sent(0)["position_ms"]);
        Assert.Equal(B(true), Sent(0)["playing"]);
        Assert.Equal(O(("kind", S("album")), ("id", S("a1"))), Sent(0)["context"]);

        // Poi la sveglia è a trenta secondi, e la posizione va avanti da sola.
        await Until("sveglia a 30", () => clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(29);
        await Settle();
        Assert.Single(Puts());
        clock.Advance(1);
        await Until("seconda chiamata", () => Puts().Count == 2);
        Assert.Equal(N(40_000), Sent(1)["position_ms"]);
        Assert.Equal(B(true), Sent(1)["playing"]);

        await Until("sveglia a 30", () => clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(30);
        await Until("terza chiamata", () => Puts().Count == 3);
        Assert.Equal(N(70_000), Sent(2)["position_ms"]);
        Assert.True(reporter.IsShared);
        Assert.Equal(3, reporter.CallCount);
        var times = http.Times;
        Assert.Equal([0, 30, 60], times.Select(t => (t - times[0]).TotalSeconds));
    }

    [Fact]
    public async Task LaPosizioneNonEsceDalBrano()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1, 25_000), 10_000, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(30);
        await Until(() => Puts().Count == 2);
        Assert.Equal(N(25_000), Sent(1)["position_ms"]);
    }

    [Fact]
    public async Task MaiDueChiamateInMenoDiCinqueSecondi()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));

        // Un secondo dopo cambia brano: non parte subito, aspetta che passino i cinque secondi.
        clock.Advance(1);
        reporter.Update(MakeTrack(2), 0, true);
        await Until("sveglia a 4", () => clock.Alarms.SequenceEqual(L(4)));
        // Un altro cambio nel frattempo: resta una sveglia sola, e partirà solo l'ultimo stato.
        clock.Advance(1);
        reporter.Update(MakeTrack(3), 500, true);
        await Until("sveglia a 3", () => clock.Alarms.SequenceEqual(L(3)));
        // Mezzi secondi: numeri che l'orologio finto somma senza resti.
        clock.Advance(2.5);
        await Settle();
        Assert.Single(Puts());
        clock.Advance(0.5);
        await Until("seconda chiamata", () => Puts().Count == 2);
        Assert.Equal(S("isrc:TEST00000003"), Sent(1)["track"]?["key"]);
        Assert.Equal(N(3500), Sent(1)["position_ms"]);
        Assert.Equal(5, (http.Times[1] - http.Times[0]).TotalSeconds);
        // Il brano 2 non è mai partito verso il server.
        Assert.All(Puts(), put => Assert.NotEqual(S("isrc:TEST00000002"), put.Json()["track"]?["key"]));
    }

    /// <summary>
    /// Aspetta che chi manda l'ascolto sia fermo: ogni chiamata partita è arrivata al finto server e c'è una sveglia
    /// sola, la sua. Solo allora la prova può spostare l'orologio senza cambiare l'ora che il server segna.
    /// </summary>
    Task Fermo(PresenceReporter reporter) =>
        Until("fermo sulla sveglia", () => clock.SleeperCount == 1 && http.Times.Count == reporter.CallCount);

    [Fact]
    public async Task RafficaDiCambiRestaSottoIlLimite()
    {
        Shared();
        var reporter = Reporter();
        // Un cambio di brano al secondo per un minuto. Il finto server segna l'ora dell'orologio finto quando la
        // richiesta arriva, quindi l'orologio si sposta solo quando chi manda l'ascolto è fermo. Prima si aspettavano
        // 30 ms fissi (4 ms nel Swift): se la prima chiamata ci metteva di più, arrivava dopo lo spostamento,
        // risultava al secondo 1 invece che allo 0 e lo scarto con la seconda (al 5) sembrava di 4 s.
        for (var second = 0; second < 60; second++)
        {
            reporter.Update(MakeTrack(second), 0, true);
            await Fermo(reporter);
            clock.Advance(1);
            await Fermo(reporter);
        }
        var times = http.Times;
        var tempi = $"tempi: {string.Join(", ", times.Select(t => (t - times[0]).TotalSeconds))}";
        Assert.True(times.Count >= 3, tempi);
        Assert.True(times.Count <= 13, tempi);
        foreach (var (earlier, later) in times.Zip(times.Skip(1)))
            Assert.True((later - earlier).TotalSeconds >= 5, tempi);
        // A passi fermi il conto è sempre lo stesso: una chiamata subito, poi una ogni 5 secondi con l'ultimo brano.
        Assert.Equal(Enumerable.Range(0, 13).Select(n => n * 5.0), times.Select(t => (t - times[0]).TotalSeconds));
    }

    [Fact]
    public async Task AggiornamentiSenzaCambiNonChiamano()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));
        // L'app dice la posizione a ogni secondo: è solo il brano che va avanti.
        for (var second = 1; second <= 20; second++)
        {
            clock.Advance(1);
            reporter.Update(MakeTrack(1), second * 1000, true);
        }
        await Until("sveglia ancora quella dei 30", () => clock.Alarms.SequenceEqual(L(10)));
        Assert.Single(Puts());
    }

    [Fact]
    public async Task UnSaltoParteSubito()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(10);
        // Dovrebbe essere a 10 secondi: 12 è ancora lui, 90 è un salto.
        reporter.Update(MakeTrack(1), 12_000, true);
        await Until(() => clock.Alarms.SequenceEqual(L(20)));
        Assert.Single(Puts());
        reporter.Update(MakeTrack(1), 90_000, true);
        await Until("chiamata del salto", () => Puts().Count == 2);
        Assert.Equal(N(90_000), Sent(1)["position_ms"]);
    }

    [Fact]
    public async Task InPausaUnaChiamataEPoiSilenzio()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(12);
        reporter.Update(MakeTrack(1), 12_000, false);
        await Until("chiamata della pausa", () => Puts().Count == 2);
        Assert.Equal(B(false), Sent(1)["playing"]);
        Assert.Equal(N(12_000), Sent(1)["position_ms"]);

        // Da fermi non c'è più nessuna sveglia: l'orologio del server è fermo, non serve altro.
        await Until("nessuna sveglia", () => clock.Alarms.Count == 0);
        clock.Advance(600);
        await Settle();
        Assert.Equal(2, Puts().Count);
        Assert.Empty(clock.Alarms);

        // Si riprende: di nuovo subito, e ripartono i trenta secondi.
        reporter.Update(MakeTrack(1), 12_000, true);
        await Until("chiamata della ripresa", () => Puts().Count == 3);
        Assert.Equal(B(true), Sent(2)["playing"]);
        await Until(() => clock.Alarms.SequenceEqual(L(30)));
    }

    [Fact]
    public async Task PausaBreveDentroICinqueSecondiNonArrivaAlServer()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(1);
        reporter.Update(MakeTrack(1), 1000, false);
        await Until(() => clock.Alarms.SequenceEqual(L(4)));
        clock.Advance(1);
        reporter.Update(MakeTrack(1), 1000, true);
        await Until(() => clock.Alarms.SequenceEqual(L(3)));
        clock.Advance(3);
        await Until(() => Puts().Count == 2);
        Assert.Equal(B(true), Sent(1)["playing"]);
        Assert.All(Puts(), put => Assert.Equal(B(true), put.Json()["playing"]));
    }

    [Fact]
    public async Task NienteInRiproduzioneFermaLOrologioColBranoDiPrima()
    {
        Shared();
        var reporter = Reporter();
        // Senza un brano di prima non c'è niente da dire.
        reporter.Update(null, 0, false);
        await Settle();
        Assert.Empty(Puts());

        reporter.Update(MakeTrack(4), 1000, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(8);
        reporter.Update(null, 0, false);
        await Until(() => Puts().Count == 2);
        Assert.Equal(S("isrc:TEST00000004"), Sent(1)["track"]?["key"]);
        Assert.Equal(B(false), Sent(1)["playing"]);
        Assert.Equal(N(9000), Sent(1)["position_ms"]);
        await Until(() => clock.Alarms.Count == 0);
    }

    [Fact]
    public async Task GliErroriDiReteSiRiprovanoConAtteseCheRaddoppiano()
    {
        http.Fail("PUT", PresencePath);
        http.Fail("PUT", PresencePath, NetworkFailure.TimedOut);
        http.On("PUT", PresencePath, status: 500, json: """{"error":"server_error","message":"x"}""");
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1);
        await Until("riprova fra 5", () => clock.Alarms.SequenceEqual(L(5)));
        Assert.Equal(ApiError.NetworkDown(NetworkFailure.NotConnectedToInternet), reporter.LastError);
        clock.Advance(5);
        await Until(() => Puts().Count == 2);
        await Until("riprova fra 10", () => clock.Alarms.SequenceEqual(L(10)));
        clock.Advance(10);
        await Until(() => Puts().Count == 3);
        await Until("riprova fra 20", () => clock.Alarms.SequenceEqual(L(20)));
        clock.Advance(20);
        await Until(() => Puts().Count == 4);
        // Andata: si torna al ritmo normale, e la posizione è quella di adesso.
        await Until("ritmo normale", () => clock.Alarms.SequenceEqual(L(30)));
        Assert.Equal(N(35_000), Sent(3)["position_ms"]);
        Assert.Null(reporter.LastError);
        Assert.True(reporter.IsShared);
    }

    [Fact]
    public void LAttesaDopoGliErroriHaUnTetto()
    {
        var backoff = new PresenceReporterConfiguration().Backoff;
        Assert.Equal([5, 10, 20, 40, 60, 60, 60, 60], Enumerable.Range(1, 8).Select(backoff.Delay));
        Assert.Equal(0, backoff.Delay(0));
        Assert.Equal(60, backoff.Delay(500));
        // Il battito non può essere più fitto del limite fra due chiamate.
        Assert.Equal(5, new PresenceReporterConfiguration(heartbeat: 1, minimumGap: 5).Heartbeat);
    }

    [Fact]
    public async Task TroppeRichiesteAspettaQuantoDiceIlServer()
    {
        http.On("PUT", PresencePath, status: 429, json: """{"error":"rate_limited","message":"x"}""", headers: new() { ["Retry-After"] = "90" });
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until("prima chiamata", () => Puts().Count == 1);
        await Until("riprova fra 90", () => clock.Alarms.SequenceEqual(L(90)));
        clock.Advance(90);
        await Until("seconda chiamata", () => Puts().Count == 2);
    }

    [Fact]
    public async Task SessioneScadutaSiFerma()
    {
        http.On("PUT", PresencePath, status: 401, fixture: "unauthorized");
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1);
        await Until("errore visto", () => reporter.LastError?.Code == "unauthorized");
        Assert.Empty(clock.Alarms);
        clock.Advance(120);
        await Settle();
        Assert.Single(Puts());
    }

    [Fact]
    public async Task StatoRifiutatoNonSiRipeteFinchéNonCambia()
    {
        http.On("PUT", PresencePath, status: 400, json: """{"error":"invalid_track","message":"x"}""");
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1);
        await Until(() => reporter.LastError?.Code == "invalid_track");
        // Lo stesso brano, ripetuto: niente.
        clock.Advance(40);
        reporter.Update(MakeTrack(1), 40_000, true);
        await Settle();
        Assert.Single(Puts());
        Assert.Empty(clock.Alarms);
        // Un altro brano: si riparte.
        reporter.Update(MakeTrack(2), 0, true);
        await Until(() => Puts().Count == 2);
        await Until(() => clock.Alarms.SequenceEqual(L(30)));
    }

    [Fact]
    public async Task CondivisioneSpentaSiContaLoStesso()
    {
        Shared(false);
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1);
        await Until(() => reporter.IsShared == false);
        // Il tempo di ascolto lo conta comunque il server: il battito continua.
        await Until(() => clock.Alarms.SequenceEqual(L(30)));
    }

    [Fact]
    public async Task SmettereDiCondividere()
    {
        Shared();
        http.On("DELETE", PresencePath, status: 204, json: "");
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), 0, true);
        await Until(() => Puts().Count == 1 && clock.Alarms.SequenceEqual(L(30)));
        clock.Advance(2);
        await reporter.ClearAsync();
        // Parte subito, senza aspettare i cinque secondi, e poi non c'è più nessuna sveglia.
        Assert.Equal(1, http.Count("DELETE", PresencePath));
        await Until(() => clock.Alarms.Count == 0);
        clock.Advance(100);
        await Settle();
        Assert.Single(Puts());
        Assert.Null(reporter.IsShared);
    }

    [Fact]
    public async Task PosizioneInSecondi()
    {
        Shared();
        var reporter = Reporter();
        reporter.Update(MakeTrack(1), position: 12.3456, playing: true);
        await Until(() => Puts().Count == 1);
        Assert.Equal(N(12_346), Sent(0)["position_ms"]);
    }
}
