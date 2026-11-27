// Traduzione di Packages/PlayerCloud/Tests/PlayerCloudTests/JamProtocolTests.swift.
// Il protocollo delle stanze: quello che parte deve essere quello che room.js legge, e quello che arriva (qui i messaggi
// veri di una stanza locale) deve leggersi tutto.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;
using static PlayerCloud.Tests.RoomMessages;
using static PlayerCloud.Tests.TestSupport;

namespace PlayerCloud.Tests;

public sealed class JamProtocolTests
{
    static JsonValue Json(JamCommand command) => Parse(command.Text());

    [Fact]
    public void MessaggiDalClient()
    {
        Assert.Equal(O(("t", S("ping")), ("c", N(7))), Json(new JamCommand.Ping(7)));
        Assert.Equal(O(("t", S("pause"))), Json(new JamCommand.Pause()));
        Assert.Equal(O(("t", S("end"))), Json(new JamCommand.End()));
        Assert.Equal(O(("t", S("play"))), Json(new JamCommand.Play(null)));
        Assert.Equal(O(("t", S("play")), ("position_ms", N(1500))), Json(new JamCommand.Play(1500)));
        Assert.Equal(O(("t", S("seek")), ("position_ms", N(60_000))), Json(new JamCommand.Seek(60_000)));
        Assert.Equal(O(("t", S("skip")), ("to", S("next"))), Json(new JamCommand.Skip(new JamSkipTarget.Next())));
        Assert.Equal(O(("t", S("skip")), ("to", S("prev"))), Json(new JamCommand.Skip(new JamSkipTarget.Previous())));
        Assert.Equal(O(("t", S("skip")), ("to", S("abc"))), Json(new JamCommand.Skip(new JamSkipTarget.Item("abc"))));
        Assert.Equal(O(("t", S("queue.remove")), ("id", S("abc"))), Json(new JamCommand.QueueRemove("abc")));
        // Senza `after` va in cima: il campo non parte.
        Assert.Equal(O(("t", S("queue.move")), ("id", S("abc"))), Json(new JamCommand.QueueMove("abc", null)));
        Assert.Equal(O(("t", S("queue.move")), ("id", S("abc")), ("after", S("def"))), Json(new JamCommand.QueueMove("abc", "def")));
        Assert.Equal(O(("t", S("settings")), ("guests_can_add", B(false))), Json(new JamCommand.Settings(false, null)));
        Assert.Equal(O(("t", S("settings")), ("guests_can_control", B(true))), Json(new JamCommand.Settings(null, true)));
        Assert.Equal(O(("t", S("kick")), ("user_id", S("u1"))), Json(new JamCommand.Kick("u1")));
        Assert.Equal(O(("t", S("host")), ("user_id", S("u1"))), Json(new JamCommand.Host("u1")));
        Assert.Equal(O(("t", S("react")), ("emoji", S("🔥"))), Json(new JamCommand.React("🔥")));
    }

    [Fact]
    public void AggiuntaInCoda()
    {
        var end = Json(new JamCommand.QueueAdd([MakeTrack(1), MakeTrack(2)], false));
        Assert.Equal(S("queue.add"), end["t"]);
        Assert.Equal(2, end["tracks"]?.ArrayValue?.Count);
        Assert.Equal(S("isrc:TEST00000001"), end["tracks"]?.ArrayValue?[0]["key"]);
        Assert.Equal(N(180_000), end["tracks"]?.ArrayValue?[0]["duration_ms"]);
        Assert.Null(end["next"]);
        Assert.Equal(B(true), Json(new JamCommand.QueueAdd([MakeTrack(1)], true))["next"]);
        Assert.Equal(50, JamCommand.MaxTracksPerAdd);
    }

    sealed record Logged
    {
        [JsonPropertyName("msg")] public JsonValue? Msg { get; init => field = value is { IsNull: true } ? null : value; }
        [JsonPropertyName("closed")] public int? Closed { get; init; }
    }

    /// <summary>I messaggi arrivati a un ospite in una stanza vera, in ordine.</summary>
    static List<JamMessage> Log() =>
        DecodeFixture<List<Logged>>("jam_socket_log").Select(l => l.Msg).OfType<JsonValue>().Select(message => JamMessage.Parse(message.ToJson())).ToList();

    [Fact]
    public void MessaggiVeriDelServer()
    {
        var kinds = Log().Select(message => message switch
        {
            JamMessage.Pong => "pong",
            JamMessage.State state => $"state{state.Value.Rev}",
            JamMessage.Reaction => "reaction",
            JamMessage.Error error => $"error:{error.Code}",
            JamMessage.Ended => "ended",
            JamMessage.Unknown unknown => $"?{unknown.Type}",
            _ => "",
        });
        Assert.Equal(["state2", "pong", "state3", "state4", "state5", "state6", "error:forbidden", "reaction", "error:unknown_type", "state7", "ended"], kinds);
        // Il socket dopo `ended` si chiude col codice 4000.
        Assert.Equal(JamCloseCode.Ended, DecodeFixture<List<Logged>>("jam_socket_log")[^1].Closed);
    }

    [Fact]
    public void StatoDiUnaStanzaVera()
    {
        var states = Log().OfType<JamMessage.State>().Select(s => s.Value).ToList();
        // Rev 2: entra il secondo. Coda vuota, niente in corso.
        var joined = states[0];
        Assert.Equal(2, joined.Rev);
        Assert.Equal(AdaId, joined.HostId);
        Assert.Equal(["ada19629", "ben19629"], joined.People.Select(p => p.Handle));
        Assert.Equal("image/png", joined.People[0].Avatar?.Type);
        Assert.True(joined.People[0].JoinedAt < joined.People[1].JoinedAt);
        Assert.Equal(new JamSettings(true, false), joined.Settings);
        Assert.Empty(joined.Queue);
        Assert.Null(joined.Current);
        Assert.Null(joined.CurrentItem);
        Assert.True(joined.IsHost(AdaId));
        Assert.False(joined.CanControl(BenId));
        Assert.True(joined.CanAdd(BenId));

        // Rev 3: l'ospite aggiunge un brano. Rev 4: parte.
        Assert.Single(states[1].Queue);
        Assert.Equal(BenId, states[1].Queue[0].AddedBy);
        Assert.Null(states[1].Current);
        var playing = states[2];
        Assert.Equal(new JamCurrent("2z62zehqbpr52tp7rok4", 0, new ServerTime(1_795_769_597_373), true), playing.Current);
        Assert.Equal(1_795_769_597_373, playing.ServerTime.Milliseconds);
        Assert.Equal("A track", playing.CurrentItem?.Track.Title);
        Assert.Equal(180_000, playing.CurrentItem?.Track.DurationMs);

        // Rev 5: pausa dopo 301 ms. Rev 6: salto a un minuto, da fermi.
        Assert.False(states[3].Current?.Playing);
        Assert.Equal(301, states[3].Current?.PositionMs);
        Assert.Equal(60_000, states[4].Current?.PositionMs);
        Assert.False(states[4].Current?.Playing);

        // Rev 7: chi ospitava è uscito, la stanza è passata all'altro.
        Assert.Equal(BenId, states[5].HostId);
        Assert.Equal([BenId], states[5].People.Select(p => p.UserId));
        Assert.True(states[5].IsHost(BenId));
    }

    [Fact]
    public void AltriMessaggiDelServer()
    {
        Assert.Equal(new JamMessage.Pong(1, new ServerTime(1_795_769_597_122)), JamMessage.Parse("""{"t":"pong","c":1,"s":1795769597122}"""));
        // Il server rimanda `c` com'è arrivato: se non era un numero, qui non serve a niente ma non rompe.
        Assert.Equal(new JamMessage.Pong(null, new ServerTime(5)), JamMessage.Parse("""{"t":"pong","c":"abc","s":5}"""));
        Assert.Equal(new JamMessage.Pong(null, new ServerTime(5)), JamMessage.Parse("""{"t":"pong","c":null,"s":5}"""));
        Assert.Equal(new JamMessage.Reaction("u1", "🔥"), JamMessage.Parse("""{"t":"reaction","user_id":"u1","emoji":"🔥"}"""));
        Assert.Equal(new JamMessage.Error(JamErrorCode.EndOfQueue), JamMessage.Parse("""{"t":"error","code":"end_of_queue"}"""));
        Assert.Equal(new JamMessage.Error(JamErrorCode.Kicked), JamMessage.Parse("""{"t":"error","code":"kicked"}"""));
        Assert.Equal(new JamMessage.Error(JamErrorCode.Create("qualcosa_di_nuovo")), JamMessage.Parse("""{"t":"error","code":"qualcosa_di_nuovo"}"""));
        Assert.Equal(new JamMessage.Ended(), JamMessage.Parse("""{"t":"ended"}"""));
        // Un tipo che non si conosce ancora si ignora, non fa cadere niente.
        Assert.Equal(new JamMessage.Unknown("typing"), JamMessage.Parse("""{"t":"typing","user_id":"u1"}"""));
        Assert.ThrowsAny<JsonException>(() => JamMessage.Parse("non è json"));
        Assert.ThrowsAny<JsonException>(() => JamMessage.Parse("""{"senza":"tipo"}"""));
    }

    [Fact]
    public void FineDiUnBranoConNumeriConLaVirgola()
    {
        // Finita la coda la stanza si ferma in fondo all'ultimo: posizione e istante possono non essere interi.
        var state = Decode<JamState>(StateMessage(9, 5000).Replace("\"current\":null",
            "\"current\":{\"item_id\":\"x\",\"position_ms\":215000.5,\"at\":4999.5,\"playing\":false}"));
        Assert.Equal(215_001, state.Current?.PositionMs);
        Assert.Equal(5000, state.Current?.At.Milliseconds);
    }
}

public sealed class ClockSyncTests
{
    readonly DateTimeOffset start = At(1_800_000_000);

    static ServerTime Server(DateTimeOffset local, double offset) => new(local.AddSeconds(offset));

    static void Near(double expected, double? actual) => Assert.True(actual is double value && Math.Abs(value - expected) < 0.000_001, $"{actual} invece di {expected}");

    [Fact]
    public void UnGiro()
    {
        var sync = new ClockSync();
        Assert.Null(sync.Offset);
        Assert.Null(sync.ServerTime(start));
        // Mandato a 0, tornato a 100 ms; il server (avanti di 2 secondi) ha letto la sua ora a metà viaggio.
        sync.Record(start, start.AddSeconds(0.1), Server(start.AddSeconds(0.05), 2));
        Assert.Single(sync.Samples);
        Near(0.1, sync.Samples[0].RoundTrip);
        Near(2, sync.Offset);
        Near(2, (sync.ServerTime(start)!.Value - start).TotalSeconds);
    }

    [Fact]
    public void OrologioDiQuiAvanti()
    {
        var sync = new ClockSync();
        sync.Record(start, start.AddSeconds(0.04), Server(start.AddSeconds(0.02), -3.5));
        Near(-3.5, sync.Offset);
    }

    [Fact]
    public void ValeIlGiroColViaggioPiuCorto()
    {
        var sync = new ClockSync();
        // Un giro lento e sbilanciato (andata lunga): dà uno scarto sbagliato di 150 ms.
        sync.Record(start, start.AddSeconds(0.4), Server(start.AddSeconds(0.35), 1));
        Near(1.15, sync.Offset);
        // Uno veloce: sbaglia al massimo di metà del suo viaggio, e vince.
        var later = start.AddSeconds(1);
        sync.Record(later, later.AddSeconds(0.02), Server(later.AddSeconds(0.01), 1));
        Near(1, sync.Offset);
        // Un altro lento dopo non lo scalza.
        var last = start.AddSeconds(2);
        sync.Record(last, last.AddSeconds(0.3), Server(last.AddSeconds(0.05), 1));
        Near(1, sync.Offset);
        Near(0.02, sync.Best?.RoundTrip);
    }

    [Fact]
    public void SiTengonoSoloGliUltimiOtto()
    {
        var sync = new ClockSync();
        // Il primo è il più veloce di tutti, ma dopo altri otto giri è uscito dalla finestra.
        sync.Record(start, start.AddSeconds(0.01), Server(start.AddSeconds(0.005), 9));
        for (var i = 1; i <= 8; i++)
        {
            var at = start.AddSeconds(i);
            var trip = 0.05 + i * 0.01;
            sync.Record(at, at.AddSeconds(trip), Server(at.AddSeconds(trip / 2), 1 + i / 100.0));
        }
        Assert.Equal(ClockSync.Window, sync.Samples.Count);
        Assert.Equal(8, ClockSync.Window);
        // Fra gli otto rimasti il più veloce è il primo di loro (60 ms), col suo scarto.
        Near(0.06, sync.Best?.RoundTrip);
        Near(1.01, sync.Offset);
    }

    [Fact]
    public void AParitaValeIlPiuRecente()
    {
        var sync = new ClockSync();
        sync.Record(start, start.AddSeconds(0.5), Server(start.AddSeconds(0.25), 1));
        var later = start.AddSeconds(10);
        sync.Record(later, later.AddSeconds(0.5), Server(later.AddSeconds(0.25), 1.5));
        Near(1.5, sync.Offset);
    }

    [Fact]
    public void UnViaggioNegativoSiScarta()
    {
        var sync = new ClockSync();
        sync.Record(start, start.AddSeconds(-1), new ServerTime(start));
        Assert.Empty(sync.Samples);
    }

    [Fact]
    public void PosizioneComeLaCalcolaIlServer()
    {
        var playing = new JamCurrent("a", 10_000, new ServerTime(1_000_000), true);
        Assert.Equal(10_000, JamTimeline.PositionMs(playing, 180_000, 1_000_000));
        Assert.Equal(14_500, JamTimeline.PositionMs(playing, 180_000, 1_004_500));
        // Mai oltre la fine del brano, se la durata si sa; senza durata va avanti.
        Assert.Equal(180_000, JamTimeline.PositionMs(playing, 180_000, 2_000_000));
        Assert.Equal(1_010_000, JamTimeline.PositionMs(playing, null, 2_000_000));
        // Un orologio stimato male, un attimo indietro: mai sotto zero.
        var fresh = new JamCurrent("a", 0, new ServerTime(1_000_000), true);
        Assert.Equal(0, JamTimeline.PositionMs(fresh, null, 999_900));
        // Da fermi la posizione non si muove.
        var paused = new JamCurrent("a", 10_000, new ServerTime(1_000_000), false);
        Assert.Equal(10_000, JamTimeline.PositionMs(paused, 180_000, 5_000_000));

        var item = new PlaylistItem("a", MakeTrack(1, 0), null, new ServerTime(1));
        Assert.Null(JamTimeline.Duration(item));
        Assert.Equal(180_000, JamTimeline.Duration(new PlaylistItem("a", MakeTrack(1), null, new ServerTime(1))));
        Assert.Null(JamTimeline.Duration(null));
        Assert.Equal(14.5, new JamPlayhead("a", 14_500, true).Position);
    }
}

public sealed class SyncAdviceTests
{
    static double? Rate(SyncAdvice advice) => advice is SyncAdvice.Nudge nudge ? nudge.Rate : null;

    [Fact]
    public void SottoIQuarantaMillisecondiSiEATempo()
    {
        Assert.Equal(new SyncAdvice.InSync(), SyncAdvice.Advise(10, 10));
        Assert.Equal(new SyncAdvice.InSync(), SyncAdvice.Advise(10, 10.039));
        Assert.Equal(new SyncAdvice.InSync(), SyncAdvice.Advise(10.039, 10));
        Assert.Equal(new SyncAdvice.InSync(), SyncAdvice.Advise(100, 100.0399));
    }

    [Fact]
    public void DaQuarantaMillisecondiAUnSecondoEMezzoSiRincorre()
    {
        // Proprio 40 ms è già fuori tempo; proprio 1,5 s è ancora un ritocco.
        Assert.NotNull(Rate(SyncAdvice.Advise(10, 10.040)));
        Assert.NotNull(Rate(SyncAdvice.Advise(10.040, 10)));
        Assert.NotNull(Rate(SyncAdvice.Advise(10, 11.5)));
        Assert.NotNull(Rate(SyncAdvice.Advise(11.5, 10)));

        // Indietro: più veloce. Avanti: più lento.
        var behind = Rate(SyncAdvice.Advise(10, 10.5))!.Value;
        var ahead = Rate(SyncAdvice.Advise(10.5, 10))!.Value;
        Assert.True(behind > 1);
        Assert.True(ahead < 1);
        Assert.True(Math.Abs(behind - 1.04) < 1e-9);
        Assert.True(Math.Abs(ahead - 0.96) < 1e-9);

        // Uno scarto piccolo si recupera piano: 40 ms in due secondi vuol dire il 2 %.
        Assert.True(Math.Abs(Rate(SyncAdvice.Advise(10, 10.040))!.Value - 1.02) < 1e-9);
        Assert.True(Math.Abs(Rate(SyncAdvice.Advise(10, 10.060))!.Value - 1.03) < 1e-9);
    }

    [Fact]
    public void LaVelocitaNonCambiaMaiPiuDelQuattroPerCento()
    {
        for (var step = 0; step <= 1460; step++)
        {
            var drift = 0.040 + step / 1000.0;
            foreach (var sign in new[] { 1.0, -1.0 })
            {
                var value = Rate(SyncAdvice.Advise(50, 50 + sign * drift));
                Assert.True(value is not null, $"scarto {sign * drift}");
                Assert.True(value >= 0.96 - 1e-12 && value <= 1.04 + 1e-12);
                Assert.True(sign > 0 ? value > 1 : value < 1);
            }
        }
    }

    [Fact]
    public void OltreUnSecondoEMezzoSiSalta()
    {
        Assert.Equal(new SyncAdvice.Seek(11.501), SyncAdvice.Advise(10, 11.501));
        Assert.Equal(new SyncAdvice.Seek(10), SyncAdvice.Advise(11.501, 10));
        Assert.Equal(new SyncAdvice.Seek(125.25), SyncAdvice.Advise(0, 125.25));
    }

    [Fact]
    public void DaFermiNonSiRincorre()
    {
        Assert.Equal(new SyncAdvice.InSync(), SyncAdvice.Advise(10, 10.01, false));
        Assert.Equal(new SyncAdvice.Seek(10.5), SyncAdvice.Advise(10, 10.5, false));
        Assert.Equal(new SyncAdvice.Seek(60), SyncAdvice.Advise(10, 60, false));
    }

    [Fact]
    public void LeSoglieSonoQuelleDelContratto()
    {
        Assert.Equal(0.040, SyncAdvice.Tolerance);
        Assert.Equal(1.5, SyncAdvice.SeekThreshold);
        Assert.Equal(0.04, SyncAdvice.MaxRateChange);
    }
}
