// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/JamClientTests.swift.
// Una stanza con il socket finto e l'orologio finto: la prova fa la parte del server.
using System.Net.Http;
using System.Net.WebSockets;
using static PlayerCloud.Tests.Clients;
using static PlayerCloud.Tests.RoomMessages;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class JamClientTests
{
    readonly ManualClock clock = new();
    readonly FakeTransport http = new();
    readonly FakeSocketTransport sockets = new();
    const string TicketPath = "/v1/jams/T9UKK8/ticket";

    /// <summary>L'ora del server quando qui è l'ora di partenza dell'orologio finto: il server è avanti di 2 secondi.</summary>
    const long ServerStart = 1_800_000_002_000;

    void Ticket(string name = "tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa") =>
        http.On("POST", TicketPath, json: $$"""{"ticket":"{{name}}","expires_at":1800000030000}""");

    JamClient MakeJam(JamClientConfiguration? configuration = null) =>
        new(MakeClient(http, TestToken), sockets, clock, configuration ?? new JamClientConfiguration());

    static List<double> L(params double[] values) => [.. values];

    /// <summary>Entra e riceve il primo stato; restituisce il socket aperto.</summary>
    async Task<FakeSocket> Joined(JamClient jam, string? state = null)
    {
        var joining = jam.JoinAsync("t9ukk8");
        await Until("socket aperto", () => sockets.Sockets.Count == 1);
        var socket = sockets.Sockets[0];
        socket.Push(state ?? StateMessage(1, ServerStart));
        await joining;
        return socket;
    }

    static async Task<List<T>> Take<T>(AsyncStream<T> stream, int count)
    {
        var seen = new List<T>();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        await foreach (var item in stream.WithCancellation(timeout.Token))
        {
            seen.Add(item);
            if (seen.Count == count) break;
        }
        return seen;
    }

    // Entrare

    [Fact]
    public async Task EntraConUnBigliettoERiceveLoStato()
    {
        Ticket();
        var jam = MakeJam();
        var statuses = jam.Events();
        await Joined(jam);

        // Il codice parte maiuscolo; il biglietto sta nell'indirizzo del socket, il token no.
        Assert.Equal(1, http.Count("POST", TicketPath));
        Assert.Equal($"Bearer {TestToken}", http.RequestsTo("POST", TicketPath)[0].Header("Authorization"));
        Assert.Equal(["wss://server.test/v1/jams/T9UKK8/ws?ticket=tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"], sockets.Urls.Select(u => u.AbsoluteUri));
        Assert.Equal(new JamStatus.Connected(), jam.Status);
        Assert.Equal("T9UKK8", jam.Code);
        Assert.Equal(1, jam.State?.Rev);
        Assert.Equal(AdaId, jam.State?.HostId);

        var seen = await Take(statuses, 3);
        Assert.Equal(new JamEvent.Status(new JamStatus.Connecting()), seen[0]);
        Assert.Equal(1, Assert.IsType<JamEvent.State>(seen[1]).Value.Rev);
        Assert.Equal(new JamEvent.Status(new JamStatus.Connected()), seen[2]);
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task ApreUnaStanzaNuova()
    {
        http.On("POST", "/v1/jams", status: 201, fixture: "jam_create");
        Ticket();
        var jam = MakeJam();
        var opening = jam.OpenAsync(true, false);
        await Until(() => sockets.Sockets.Count == 1);
        sockets.Sockets[0].Push(StateMessage(1, ServerStart));
        var created = await opening;
        Assert.Equal("T9UKK8", created.Code);
        Assert.Equal(O(("guests_can_add", B(true)), ("guests_can_control", B(false))), http.RequestsTo("POST", "/v1/jams")[0].Json());
        Assert.Equal("T9UKK8", jam.Code);
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task GliStatiArrivanoSulFlusso()
    {
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        // Chi comincia a guardare dopo riceve subito l'ultimo stato, poi i nuovi.
        await using var iterator = jam.States().GetAsyncEnumerator();
        Assert.True(await iterator.MoveNextAsync());
        Assert.Equal(1, iterator.Current.Rev);
        socket.Push(StateMessage(2, ServerStart + 100, queue: [("a", 180_000)]));
        Assert.True(await iterator.MoveNextAsync());
        Assert.Equal(2, iterator.Current.Rev);
        Assert.Equal(["a"], iterator.Current.Queue.Select(i => i.Id));

        // Uno stato arrivato tardi, con una revisione più bassa, non sostituisce quello nuovo.
        socket.Push(StateMessage(5, ServerStart + 300));
        Assert.True(await iterator.MoveNextAsync());
        Assert.Equal(5, iterator.Current.Rev);
        socket.Push(StateMessage(4, ServerStart + 200));
        socket.Push("""{"t":"reaction","user_id":"u1","emoji":"🔥"}""");
        await Settle();
        Assert.Equal(5, jam.State?.Rev);

        // Quando la stanza finisce il flusso finisce.
        socket.Push("""{"t":"ended"}""");
        Assert.False(await iterator.MoveNextAsync());
        Assert.Equal(new JamStatus.Closed(new JamClosure.Ended()), jam.Status);
    }

    [Fact]
    public async Task ReazioniERifiutiArrivanoFraGliEventi()
    {
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        var events = jam.Events();
        socket.Push($$"""{"t":"reaction","user_id":"{{BenId}}","emoji":"🔥"}""");
        socket.Push("""{"t":"error","code":"forbidden"}""");
        socket.Push("""{"t":"novità","x":1}""");
        socket.Push("non è json");
        socket.Push("""{"t":"error","code":"end_of_queue"}""");
        var seen = await Take(events, 3);
        Assert.Equal([new JamEvent.Reaction(BenId, "🔥"), new JamEvent.Error(JamErrorCode.Forbidden), new JamEvent.Error(JamErrorCode.EndOfQueue)], seen);
        Assert.Equal(new JamStatus.Connected(), jam.Status);
        await jam.LeaveAsync();
    }

    // Comandi

    [Fact]
    public async Task Comandi()
    {
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        await jam.AddAsync([MakeTrack(1)]);
        await jam.AddAsync([MakeTrack(2)], next: true);
        await jam.RemoveAsync("i1");
        await jam.MoveAsync("i2");
        await jam.MoveAsync("i2", "i3");
        await jam.PlayAsync();
        await jam.PlayAsync(12.5);
        await jam.PauseAsync();
        await jam.SeekAsync(61.2504);
        await jam.SkipAsync(new JamSkipTarget.Next());
        await jam.SkipAsync(new JamSkipTarget.Previous());
        await jam.SkipAsync(new JamSkipTarget.Item("i9"));
        await jam.SettingsAsync(guestsCanControl: true);
        await jam.KickAsync(BenId);
        await jam.TransferHostAsync(BenId);
        await jam.ReactAsync("🔥");
        await jam.EndAsync();

        var sent = socket.Commands;
        Assert.Equal(["queue.add", "queue.add", "queue.remove", "queue.move", "queue.move", "play", "play", "pause", "seek",
                      "skip", "skip", "skip", "settings", "kick", "host", "react", "end"], sent.Select(c => c["t"]?.StringValue));
        Assert.Equal(S("isrc:TEST00000001"), sent[0]["tracks"]?.ArrayValue?[0]["key"]);
        Assert.Null(sent[0]["next"]);
        Assert.Equal(B(true), sent[1]["next"]);
        Assert.Equal(S("i1"), sent[2]["id"]);
        Assert.Equal(O(("t", S("queue.move")), ("id", S("i2"))), sent[3]);
        Assert.Equal(S("i3"), sent[4]["after"]);
        Assert.Equal(O(("t", S("play"))), sent[5]);
        Assert.Equal(N(12_500), sent[6]["position_ms"]);
        Assert.Equal(N(61_250), sent[8]["position_ms"]);
        Assert.Equal(S("next"), sent[9]["to"]);
        Assert.Equal(S("prev"), sent[10]["to"]);
        Assert.Equal(S("i9"), sent[11]["to"]);
        Assert.Equal(O(("t", S("settings")), ("guests_can_control", B(true))), sent[12]);
        Assert.Equal(S(BenId), sent[13]["user_id"]);
        Assert.Equal(S(BenId), sent[14]["user_id"]);
        Assert.Equal(S("🔥"), sent[15]["emoji"]);
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task TantiBraniPartonoAPezziDaCinquanta()
    {
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        await jam.AddAsync(Enumerable.Range(0, 120).Select(n => MakeTrack(n)).ToList());
        var end = socket.Commands;
        Assert.Equal([50, 50, 20], end.Select(c => c["tracks"]?.ArrayValue?.Count));
        Assert.Equal(S("isrc:TEST00000000"), end[0]["tracks"]?.ArrayValue?[0]["key"]);

        // Subito dopo il brano in corso: i pezzi partono al contrario, così in coda restano nell'ordine dato.
        await jam.AddAsync(Enumerable.Range(0, 70).Select(n => MakeTrack(n)).ToList(), next: true);
        var next = socket.Commands.Skip(3).ToList();
        Assert.Equal([20, 50], next.Select(c => c["tracks"]?.ArrayValue?.Count));
        Assert.Equal(S("isrc:TEST00000050"), next[0]["tracks"]?.ArrayValue?[0]["key"]);
        Assert.Equal(S("isrc:TEST00000000"), next[1]["tracks"]?.ArrayValue?[0]["key"]);
        Assert.All(next, c => Assert.Equal(B(true), c["next"]));
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task SenzaSocketIComandiNonPartono()
    {
        var jam = MakeJam();
        Assert.Equal(JamError.NotConnected, await Assert.ThrowsAsync<JamError>(() => jam.PauseAsync()));
        Assert.Null(jam.ExpectedPosition());
        Assert.Null(jam.Advice(3));
    }

    // Orologio

    [Fact]
    public async Task PingAllIngressoPoiOgniTanto()
    {
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        // Il primo subito, poi altri quattro a un quarto di secondo, poi uno ogni 45 secondi (ogni ping sveglia la
        // stanza sul server, e si paga).
        await Until("primo ping", () => socket.Pings.SequenceEqual([1]));
        for (var expected = 2; expected <= 5; expected++)
        {
            await Until("attesa breve", () => clock.Alarms.SequenceEqual(L(0.25)));
            clock.Advance(0.25);
            await Until($"ping {expected}", () => socket.Pings.Count == expected);
        }
        await Until("attesa lunga", () => clock.Alarms.SequenceEqual(L(45)));
        clock.Advance(45);
        await Until("ping 6", () => socket.Pings.SequenceEqual([1, 2, 3, 4, 5, 6]));
        await Until(() => clock.Alarms.SequenceEqual(L(45)));
        await jam.LeaveAsync();
        await Until("ping fermati", () => clock.Alarms.Count == 0);
    }

    [Fact]
    public async Task LoScartoVieneDaiGiriDiPing()
    {
        Ticket();
        var jam = MakeJam(new JamClientConfiguration(initialPings: 1, pingInterval: 10));
        var socket = await Joined(jam);
        // Prima di un giro finito vale lo scarto a occhio dal primo stato: 2 secondi.
        Assert.True(Math.Abs((jam.ClockOffset ?? 0) - 2) < 0.001);

        await Until(() => socket.Pings.SequenceEqual([1]) && clock.Alarms.SequenceEqual(L(10)));
        // Il pong torna dopo 250 ms; il server ha letto la sua ora a metà viaggio.
        clock.Advance(0.25);
        socket.Push($$"""{"t":"pong","c":1,"s":{{ServerStart + 125}}}""");
        await Until("primo giro", () => jam.ClockSync.Samples.Count == 1);
        var first = jam.ClockSync.Best!.Value;
        Assert.True(Math.Abs(first.RoundTrip - 0.25) < 0.001);
        Assert.True(Math.Abs(first.Offset - 2) < 0.001);

        // Un secondo giro più lento e sbilanciato (darebbe 2,2) non sposta lo scarto: vale il viaggio più corto.
        clock.Advance(9.75);
        await Until(() => socket.Pings.SequenceEqual([1, 2]));
        clock.Advance(0.5);
        socket.Push($$"""{"t":"pong","c":2,"s":{{ServerStart + 10_000 + 450}}}""");
        await Until("secondo giro", () => jam.ClockSync.Samples.Count == 2);
        Assert.True(Math.Abs(jam.ClockSync.Samples[^1].Offset - 2.2) < 0.001);
        Assert.True(Math.Abs((jam.ClockOffset ?? 0) - 2) < 0.001);

        // Un pong con un numero mai mandato non conta.
        socket.Push("""{"t":"pong","c":99,"s":5}""");
        await Settle();
        Assert.Equal(2, jam.ClockSync.Samples.Count);
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task PosizioneAttesaSegueIlServer()
    {
        Ticket();
        var jam = MakeJam(new JamClientConfiguration(initialPings: 1, pingInterval: 1000));
        var socket = await Joined(jam);
        // Un giro di ping istantaneo fissa lo scarto: il server è avanti di 2 secondi esatti.
        await Until(() => socket.Pings.SequenceEqual([1]));
        socket.Push($$"""{"t":"pong","c":1,"s":{{ServerStart}}}""");
        await Until(() => jam.ClockSync.Samples.Count == 1);
        var start = clock.Now();

        // Il brano è partito da 10 secondi, 5 secondi fa (per il server).
        socket.Push(StateMessage(2, ServerStart, queue: [("a", 180_000)], current: ("a", 10_000, ServerStart - 5000, true)));
        await Until(() => jam.State?.Rev == 2);
        Assert.Equal(new JamPlayhead("a", 15_000, true), jam.ExpectedPosition());
        Assert.Equal(new JamPlayhead("a", 18_000, true), jam.ExpectedPosition(start.AddSeconds(3)));
        // L'orologio di qui va avanti: la posizione attesa va avanti con lui.
        clock.Advance(0.125);
        Assert.Equal(15_125, jam.ExpectedPosition()?.PositionMs);
        // Mai oltre la fine del brano.
        Assert.Equal(180_000, jam.ExpectedPosition(start.AddSeconds(3600))?.PositionMs);

        // Dove deve andare il lettore di qui.
        Assert.Equal(new SyncAdvice.InSync(), jam.Advice(15.125));
        Assert.Equal(new SyncAdvice.Nudge(1.04), jam.Advice(15.0));
        Assert.Equal(new SyncAdvice.Seek(15.125), jam.Advice(30));

        // Pausa: la posizione resta ferma dov'era, anche se il tempo passa.
        socket.Push(StateMessage(3, ServerStart + 200, queue: [("a", 180_000)], current: ("a", 15_200, ServerStart + 200, false)));
        await Until(() => jam.State?.Rev == 3);
        clock.Advance(50);
        Assert.Equal(new JamPlayhead("a", 15_200, false), jam.ExpectedPosition());
        Assert.Equal(new SyncAdvice.Seek(15.2), jam.Advice(15.6));

        // Salto a un minuto e mezzo e ripresa, adesso (qui sono passati 50,125 secondi): da lì si riparte.
        var at = ServerStart + 50_125;
        socket.Push(StateMessage(4, at, queue: [("a", 180_000)], current: ("a", 90_000, at, true)));
        await Until(() => jam.State?.Rev == 4);
        Assert.Equal(90_000, jam.ExpectedPosition()?.PositionMs);
        clock.Advance(0.125);
        Assert.Equal(90_125, jam.ExpectedPosition()?.PositionMs);
        clock.Advance(10);
        Assert.Equal(100_125, jam.ExpectedPosition()?.PositionMs);

        // Niente in corso: niente posizione.
        socket.Push(StateMessage(5, at + 11_000));
        await Until(() => jam.State?.Rev == 5);
        Assert.Null(jam.ExpectedPosition());
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task BranoSenzaDurataVaAvantiSenzaTetto()
    {
        Ticket();
        var jam = MakeJam();
        await Joined(jam, StateMessage(1, ServerStart, queue: [("a", null)], current: ("a", 0, ServerStart, true)));
        Assert.Equal(7_200_000, jam.ExpectedPosition(clock.Now().AddSeconds(7200))?.PositionMs);
        await jam.LeaveAsync();
    }

    // Cadute e riconnessioni

    [Fact]
    public async Task SeIlSocketCadeSiRiconnetteConUnBigliettoNuovo()
    {
        Ticket("tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
        Ticket("tkt_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb");
        var jam = MakeJam();
        var socket = await Joined(jam);
        socket.Push(StateMessage(7, ServerStart + 500));
        await Until(() => jam.State?.Rev == 7);

        socket.Drop(new SocketClose(1006));
        await Until("in riconnessione", () => jam.Status == new JamStatus.Reconnecting(1));
        // Da disconnessi i comandi non partono, ma l'ultimo stato resta.
        Assert.Equal(JamError.NotConnected, await Assert.ThrowsAsync<JamError>(() => jam.PauseAsync()));
        Assert.Equal(7, jam.State?.Rev);

        // Primo tentativo dopo un secondo.
        await Until("attesa di 1 secondo", () => clock.Alarms.SequenceEqual(L(1)));
        clock.Advance(1);
        await Until("secondo socket", () => sockets.Sockets.Count == 2);
        Assert.Equal(2, http.Count("POST", TicketPath));
        Assert.EndsWith("ticket=tkt_bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", sockets.Urls[^1].AbsoluteUri);
        // Finché non arriva lo stato non si è ancora dentro.
        Assert.Equal(new JamStatus.Reconnecting(1), jam.Status);

        // Dopo una riapertura il primo stato vale sempre, anche con una revisione più bassa (una stanza ricreata).
        sockets.Sockets[1].Push(StateMessage(3, ServerStart + 2000));
        await Until("di nuovo dentro", () => jam.Status == new JamStatus.Connected());
        Assert.Equal(3, jam.State?.Rev);
        await jam.PauseAsync();
        Assert.Single(sockets.Sockets[1].Commands);
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task UnMessaggioStortoSiScartaSenzaRiaprire()
    {
        // Come nel Swift (try? sul messaggio): un messaggio che non si legge, anche per un numero troppo grande, si butta.
        // Prima un OverflowException usciva dalla lettura: il client si riconnetteva all'infinito, il socket vecchio aperto.
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        var state = StateMessage(5, ServerStart + 500, queue: [("a", 200_000)], current: ("a", 1000, ServerStart, true));
        foreach (var huge in new[] { "2147483648", "9223372036854775808", "1e400" })
            socket.Push(state.Replace("\"position_ms\":1000", "\"position_ms\":" + huge));
        socket.Push("""{"t":"pong","c":1,"s":"domani"}""");
        socket.Push(StateMessage(6, ServerStart + 600));
        await Until("lo stato dopo arriva", () => jam.State?.Rev == 6);
        Assert.Equal(new JamStatus.Connected(), jam.Status);
        Assert.Single(sockets.Sockets);
        Assert.Null(socket.ClosedWith);
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task ITentativiSiDiradano()
    {
        Ticket();
        var jam = MakeJam(new JamClientConfiguration(backoff: new Backoff(1, 5)));
        var socket = await Joined(jam);
        // Quattro tentativi vanno male: tre volte la rete, una il server.
        sockets.RefuseNext(new HttpRequestException("offline"), new SocketRefused(502), new TimeoutException(), new SocketRefused(401));
        socket.Drop(new WebSocketException(WebSocketError.ConnectionClosedPrematurely));
        foreach (var (attempt, wait) in new[] { (1, 1.0), (2, 2.0), (3, 4.0), (4, 5.0), (5, 5.0) })
        {
            await Until($"tentativo {attempt}", () => jam.Status == new JamStatus.Reconnecting(attempt));
            await Until($"attesa di {wait}", () => clock.Alarms.SequenceEqual(L(wait)));
            clock.Advance(wait);
        }
        await Until("socket nuovo", () => sockets.Sockets.Count == 2);
        // Un biglietto nuovo a ogni tentativo: quello di prima è già speso o scaduto.
        Assert.Equal(6, http.Count("POST", TicketPath));
        sockets.Sockets[1].Push(StateMessage(9, ServerStart + 20_000));
        await Until(() => jam.Status == new JamStatus.Connected());

        // Dopo essere rientrati il conto riparte da capo.
        sockets.Sockets[1].Drop();
        await Until(() => jam.Status == new JamStatus.Reconnecting(1));
        await Until(() => clock.Alarms.SequenceEqual(L(1)));
        await jam.LeaveAsync();
        await Until(() => clock.Alarms.Count == 0);
    }

    [Fact]
    public async Task SocketMutoSiRiapre()
    {
        Ticket();
        var jam = MakeJam(new JamClientConfiguration(initialPings: 1, pingInterval: 10, staleAfter: 35));
        var socket = await Joined(jam);
        // Nessun messaggio per più di 35 secondi, nemmeno i pong: al ping dopo il socket si chiude da qui.
        for (var i = 0; i < 4; i++)
        {
            await Until(() => clock.Alarms.SequenceEqual(L(10)));
            clock.Advance(10);
        }
        await Until("chiuso da qui", () => socket.ClosedWith?.Code == 1001);
        await Until("in riconnessione", () => jam.Status == new JamStatus.Reconnecting(1));
        Assert.Equal(4, socket.Pings.Count);
        await jam.LeaveAsync();
    }

    [Fact]
    public async Task CoiPongIlSocketRestaVivo()
    {
        Ticket();
        var jam = MakeJam(new JamClientConfiguration(initialPings: 1, pingInterval: 10, staleAfter: 35));
        var socket = await Joined(jam);
        for (var round = 1; round <= 6; round++)
        {
            await Until(() => clock.Alarms.SequenceEqual(L(10)));
            socket.Push($$"""{"t":"pong","c":{{round}},"s":{{ServerStart + round * 10_000L}}}""");
            var expected = Math.Min(round, 8);
            await Until(() => jam.ClockSync.Samples.Count == expected);
            clock.Advance(10);
        }
        await Until(() => socket.Pings.Count == 7);
        Assert.Null(socket.ClosedWith);
        Assert.Equal(new JamStatus.Connected(), jam.Status);
        await jam.LeaveAsync();
    }

    // Chiusure

    [Fact]
    public async Task Uscire()
    {
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        await jam.LeaveAsync();
        Assert.Equal(new SocketClose(1000, "leave"), socket.ClosedWith);
        Assert.Equal(new JamStatus.Closed(new JamClosure.Left()), jam.Status);
        Assert.Null(jam.Code);
        Assert.Null(jam.State);
        // Nessun tentativo di rientrare.
        await Settle();
        Assert.Equal(1, http.Count("POST", TicketPath));
        Assert.Single(sockets.Sockets);
    }

    [Fact]
    public async Task ToltiDallaStanza()
    {
        Ticket();
        var jam = MakeJam();
        var socket = await Joined(jam);
        // Il server manda il congedo e poi chiude col codice 4003.
        socket.Push("""{"t":"error","code":"kicked"}""");
        socket.Drop(new SocketClose(JamCloseCode.Kicked, "kicked"));
        await Until(() => jam.Status == new JamStatus.Closed(new JamClosure.Kicked()));
        await Settle();
        Assert.Equal(1, http.Count("POST", TicketPath));
    }

    [Fact]
    public async Task ChiusureDalCodiceDelSocket()
    {
        foreach (var (closeCode, closure) in new (int, JamClosure)[]
                 {
                     (JamCloseCode.Ended, new JamClosure.Ended()), (JamCloseCode.Kicked, new JamClosure.Kicked()),
                     (JamCloseCode.Removed, new JamClosure.AccountRemoved()),
                 })
        {
            var transport = new FakeTransport();
            transport.On("POST", TicketPath, json: """{"ticket":"tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expires_at":1}""");
            var fakeSockets = new FakeSocketTransport();
            var jam = new JamClient(MakeClient(transport, TestToken), fakeSockets, clock);
            var joining = jam.JoinAsync("T9UKK8");
            await Until(() => fakeSockets.Sockets.Count == 1);
            fakeSockets.Sockets[0].Push(StateMessage(1, ServerStart));
            await joining;
            fakeSockets.Sockets[0].Drop(new SocketClose(closeCode));
            await Until($"chiusura {closeCode}", () => jam.Status == new JamStatus.Closed(closure));
            Assert.Equal(1, transport.Count("POST", TicketPath));
        }
    }

    [Fact]
    public async Task StanzaSparitaDuranteUnaCaduta()
    {
        Ticket();
        http.On("POST", TicketPath, status: 404, json: """{"error":"not_found","message":"Room not found."}""");
        var jam = MakeJam();
        var socket = await Joined(jam);
        socket.Drop();
        await Until(() => clock.Alarms.SequenceEqual(L(1)));
        clock.Advance(1);
        // Si era dentro e ora la stanza non c'è più: è finita.
        await Until(() => jam.Status == new JamStatus.Closed(new JamClosure.Ended()));
    }

    [Fact]
    public async Task SessioneScadutaDuranteUnaCaduta()
    {
        Ticket();
        http.On("POST", TicketPath, status: 401, fixture: "unauthorized");
        var jam = MakeJam();
        var socket = await Joined(jam);
        socket.Drop();
        await Until(() => clock.Alarms.SequenceEqual(L(1)));
        clock.Advance(1);
        await Until(() => jam.Status == new JamStatus.Closed(new JamClosure.SessionExpired()));
    }

    [Fact]
    public async Task PrimoIngressoRifiutatoNonRiprova()
    {
        // La stanza non c'è.
        http.On("POST", TicketPath, status: 404, json: """{"error":"not_found","message":"Room not found."}""");
        var missing = MakeJam();
        var error = await Assert.ThrowsAsync<ApiError>(() => missing.JoinAsync("T9UKK8"));
        Assert.Equal(ApiErrorKind.NotFound, error.Kind);
        Assert.Equal(new JamStatus.Closed(new JamClosure.NotFound()), missing.Status);
        Assert.Equal(1, http.Count("POST", TicketPath));
        Assert.Empty(clock.Alarms);
    }

    [Fact]
    public async Task PrimoIngressoConStanzaPienaOTolti()
    {
        Ticket();
        sockets.RefuseNext(new SocketRefused(409));
        var full = MakeJam();
        Assert.Equal(JamError.Closed(new JamClosure.RoomFull()), await Assert.ThrowsAsync<JamError>(() => full.JoinAsync("T9UKK8")));
        Assert.Equal(new JamStatus.Closed(new JamClosure.RoomFull()), full.Status);

        sockets.RefuseNext(new SocketRefused(403));
        var kicked = MakeJam();
        Assert.Equal(JamError.Closed(new JamClosure.Kicked()), await Assert.ThrowsAsync<JamError>(() => kicked.JoinAsync("T9UKK8")));

        sockets.RefuseNext(new SocketRefused(404));
        var hidden = MakeJam();
        Assert.Equal(JamError.Closed(new JamClosure.NotFound()), await Assert.ThrowsAsync<JamError>(() => hidden.JoinAsync("T9UKK8")));
    }

    [Fact]
    public async Task PrimoIngressoSenzaReteLoDiceAChiHaChiamato()
    {
        http.Fail("POST", TicketPath);
        var jam = MakeJam();
        Assert.Equal(ApiError.NetworkDown(NetworkFailure.NotConnectedToInternet), await Assert.ThrowsAsync<ApiError>(() => jam.JoinAsync("T9UKK8")));
        Assert.IsType<JamClosure.Failed>(Assert.IsType<JamStatus.Closed>(jam.Status).Closure);
        Assert.Empty(clock.Alarms);

        // Biglietto rifiutato all'apertura del socket, al primo colpo: non si insiste.
        var other = new FakeTransport();
        other.On("POST", TicketPath, json: """{"ticket":"tkt_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","expires_at":1}""");
        sockets.RefuseNext(new SocketRefused(401));
        var refused = new JamClient(MakeClient(other, TestToken), sockets, clock);
        Assert.Equal(new SocketRefused(401), await Assert.ThrowsAsync<SocketRefused>(() => refused.JoinAsync("T9UKK8")));
    }

    [Fact]
    public async Task RientrareDopoEssereUsciti()
    {
        Ticket();
        var jam = MakeJam();
        await Joined(jam);
        await jam.LeaveAsync();
        var again = jam.JoinAsync("T9UKK8");
        await Until(() => sockets.Sockets.Count == 2);
        sockets.Sockets[1].Push(StateMessage(1, ServerStart));
        await again;
        Assert.Equal(new JamStatus.Connected(), jam.Status);
        await jam.LeaveAsync();
    }

    [Fact]
    public void ComeSiChiudeDaOgniErrore()
    {
        Assert.Equal(new JamClosure.Ended(), JamClient.Closure(new SocketClose(4000), true));
        Assert.Equal(new JamClosure.Kicked(), JamClient.Closure(new SocketClose(4003), true));
        Assert.Equal(new JamClosure.AccountRemoved(), JamClient.Closure(new SocketClose(4004), true));
        // Una chiusura qualunque (rete, server che si riavvia) non è una fine: si riprova.
        foreach (var closeCode in new[] { 1000, 1001, 1006, 1011, 1012 })
            Assert.Null(JamClient.Closure(new SocketClose(closeCode), true));
        Assert.Null(JamClient.Closure(new SocketRefused(401), true));
        Assert.Null(JamClient.Closure(new SocketRefused(500), true));
        Assert.Equal(new JamClosure.Ended(), JamClient.Closure(new SocketRefused(404), true));
        Assert.Equal(new JamClosure.NotFound(), JamClient.Closure(new SocketRefused(404), false));
        Assert.Null(JamClient.Closure(ApiError.NetworkDown(NetworkFailure.TimedOut), true));
        Assert.Equal(new JamClosure.SessionExpired(), JamClient.Closure(ApiError.NotSignedIn, true));
        Assert.Null(JamClient.Closure(new WebSocketException(WebSocketError.ConnectionClosedPrematurely), true));
        var limited = ApiError.RateLimited(60, new ApiFailure("rate_limited", 429, ""));
        Assert.Null(JamClient.Closure(limited, true));
        var broken = ApiError.Server(new ApiFailure("server_error", 500, ""));
        Assert.Null(JamClient.Closure(broken, true));
        var refused = ApiError.Forbidden(new ApiFailure("forbidden", 403, ""));
        Assert.Equal(new JamClosure.Failed("forbidden"), JamClient.Closure(refused, true));
    }
}
