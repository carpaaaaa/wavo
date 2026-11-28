// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/FixTests.swift: le correzioni del Mac, come contratto di
// comportamento. Non portate, perché riguardano solo AVPlayer e il suo tap: il lettore rifatto dopo un errore, il tap che
// non nasce, l'uscente fermo senza avvisi (qui la resa vede da sola quando una sorgente resta a secco) e le due prove a
// sei canali con le dissolvenze fatte dal volume del lettore (qui sei canali diventano due e passano dalla catena).
using System.Collections.Concurrent;
using PlayerDSP;
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class FixTests
{
    const double Rate = Rig.Rate;

    // 1. Un salto dentro la dissolvenza armata

    [Fact]
    public async Task UnSaltoDentroLaFinestraRifàIlPassaggio()
    {
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 3));
        rig.Scratch.WriteTone("a.wav", 440, -12, 10);
        rig.Scratch.WriteTone("b.wav", 880, -12, 6);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        double? switchedAt = null;
        var record = rig.Engine.OnTransition;
        rig.Engine.OnTransition = (from, to) =>
        {
            switchedAt = rig.Deck(0).Position / Rate;
            record?.Invoke(from, to);
        };
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        // Il passaggio è armato appena il seguito è pronto.
        Assert.True(rig.RenderUntil(() => rig.Engine.RendererForTests.Armed is not null, 2));
        rig.Engine.Seek(8.0);
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b && rig.Endings.Count > 0, 8));
        // Una dissolvenza accorciata (comincia dove si è saltato), non una fine naturale seguita da una partenza.
        Assert.Equal([new AudioEngineEvent.Transition(a, b), new AudioEngineEvent.ItemEnded(a)], rig.Ordered);
        Assert.NotNull(switchedAt);
        Assert.True(switchedAt >= 8.0 && switchedAt < 9.5, $"passaggio a {switchedAt} s del primo brano");
    }

    [Fact]
    public async Task CambiareLaDissolvenzaDentroLaFinestraLaRifàSubito()
    {
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 2));
        rig.Scratch.WriteTone("a.wav", 440, -12, 12);
        rig.Scratch.WriteTone("b.wav", 880, -12, 8);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        double? switchedAt = null;
        var record = rig.Engine.OnTransition;
        rig.Engine.OnTransition = (from, to) =>
        {
            switchedAt = rig.Deck(0).Position / Rate;
            record?.Invoke(from, to);
        };
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        // Armato per 10 s; a 7 la dissolvenza diventa di 5.
        Assert.True(rig.RenderUntil(() => rig.Deck(0).Position > 7 * Rate, 10));
        Assert.NotNull(rig.Engine.RendererForTests.Armed);
        rig.Engine.Settings = rig.Engine.Settings with { CrossfadeSeconds = 5 };
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b, 8));
        // Rifatto subito con le regole nuove: parte appena si può, non alle 10 di prima.
        Assert.True(switchedAt < 9, $"passaggio a {switchedAt} s del primo brano");
        Assert.Equal(new AudioEngineEvent.Transition(a, b), rig.Ordered[0]);
    }

    // 2. Annullare un passaggio armato

    [Fact]
    public async Task AnnullareMentreSiArmaToglieLeDissolvenze()
    {
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 4));
        rig.Scratch.WriteTone("a.wav", 440, -12, 9);
        rig.Scratch.WriteTone("b.wav", 880, -12, 6);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => rig.Engine.RendererForTests.Armed is not null, 2));
        Assert.True(rig.Deck(0).Chain.Fade.FadeOut.Length > 0);
        await rig.Engine.PrepareNext(null);
        Assert.Equal(0, rig.Deck(0).Chain.Fade.FadeOut.Length);
        Assert.Equal(-1, rig.Deck(0).EndFrame);
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Ended, 12));
        rig.Render(0.3);
        Assert.Equal([new AudioEngineEvent.ItemEnded(a)], rig.Ordered);
        // A resta pieno dove sarebbe cominciata la dissolvenza (5 s) e oltre.
        var full = Math.Pow(10, -12.0 / 20);
        foreach (var t in new[] { 6.0, 7.0, 8.5 })
        {
            var level = rig.Level(t, 440, full);
            Assert.True(Math.Abs(level - 1) < 0.01, $"livello di A a {t} s: {level}");
        }
    }

    // 3. Gli errori arrivano a chi usa le chiamate

    [Fact]
    public async Task GliErroriArrivanoAncheAllaChiamata()
    {
        using var rig = new Rig();
        var failures = new ConcurrentQueue<(EngineItem? Item, string Message)>();
        rig.Engine.OnFailed = (item, message) => failures.Enqueue((item, message));
        var missing = rig.Item("missing.wav");
        await rig.Engine.Load(missing);
        Assert.True(failures.TryPeek(out var first));
        Assert.Equal(missing, first.Item);
        Assert.False(string.IsNullOrEmpty(first.Message));
    }

    [Fact]
    public async Task GliAvvisiDelleUsciteTornanoSubito()
    {
        // Dentro l'avviso di Windows (IMMNotificationClient) non si aspetta niente: il segnale gira su un altro thread,
        // anche se chi lo riceve resta fermo, e i segnali arrivati intanto ne fanno uno solo in più.
        using var release = new ManualResetEventSlim();
        var runs = 0;
        var threads = new ConcurrentQueue<int>();
        var relay = new SignalRelay(() =>
        {
            threads.Enqueue(Environment.CurrentManagedThreadId);
            release.Wait(TimeSpan.FromSeconds(5));
            Interlocked.Increment(ref runs);
        });
        var watch = System.Diagnostics.Stopwatch.StartNew();
        relay.Post();
        Assert.True(await Rig.Eventually(() => !threads.IsEmpty));
        for (var i = 0; i < 5; i++) relay.Post();
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(2), "Post ha aspettato chi riceve");
        Assert.DoesNotContain(Environment.CurrentManagedThreadId, threads);
        release.Set();
        Assert.True(await Rig.Eventually(() => Volatile.Read(ref runs) == 2));
        await Task.Delay(100);
        Assert.Equal(2, Volatile.Read(ref runs));
    }

    [Fact]
    public async Task UnFileSuUnAltraMacchinaNonSiApre()
    {
        // file://host/... su Windows è una cartella condivisa di rete: il motore lo rifiuta senza provarci.
        using var rig = new Rig();
        var failures = new ConcurrentQueue<(EngineItem? Item, string Message)>();
        rig.Engine.OnFailed = (item, message) => failures.Enqueue((item, message));
        var remote = new EngineItem("unc", new Uri("file://attacker.example/s/a.wav"));
        await rig.Engine.Load(remote);
        Assert.True(failures.TryPeek(out var first));
        Assert.Equal(remote, first.Item);
        Assert.Contains("network paths", first.Message);
    }

    [Fact]
    public async Task DopoUnSeguitoRottoIlSeguitoVieneChiestoDiNuovo()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 3);
        rig.Scratch.WriteTone("b.wav", 880, -12, 3);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav"), missing = rig.Item("missing.wav");
        var failed = new ConcurrentQueue<EngineItem?>();
        var asks = 0;
        rig.Engine.OnFailed = (item, _) => failed.Enqueue(item);
        rig.Engine.OnNeedsNext = after =>
        {
            if (after != a) return;
            // La prima volta l'app dà un brano che non si apre, la seconda uno buono.
            var n = Interlocked.Increment(ref asks);
            rig.Engine.PrepareNext(n == 1 ? missing : b);
        };
        await rig.Engine.Load(a);
        Assert.True(await rig.Until(() => rig.Engine.CurrentItem == b && rig.Engine.Position > 0.3, 8));
        Assert.Equal(2, asks);
        Assert.Equal([missing], failed);
        Assert.Equal([new AudioEngineEvent.Transition(a, b)], rig.Transitions);
    }

    // 7. Salto verso un seguito che poi non si apre

    [Fact]
    public async Task UnSaltoVersoUnSeguitoRottoNonFermaIlBrano()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 10);
        var missing = rig.Item("missing.wav");
        var failed = new ConcurrentQueue<EngineItem?>();
        rig.Engine.OnFailed = (item, _) => failed.Enqueue(item);
        await rig.Engine.Load(rig.Item("a.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 1.0, 5));
        var preparing = rig.Engine.PrepareNext(missing);
        Assert.True(rig.Engine.SkipToPrepared());
        await preparing;
        Assert.False(failed.IsEmpty);
        var before = rig.Engine.Position;
        rig.Render(0.6);
        // Il brano di prima suona ancora, e lo stato lo dice.
        Assert.Equal(EngineState.Playing, rig.Engine.State);
        Assert.True(rig.Engine.DeckStates()[0].Started);
        Assert.True(rig.Engine.Position > before + 0.3);
        Assert.Equal([missing], failed);
    }

    [Fact]
    public async Task UnSaltoVersoUnSeguitoRottoMentreCaricaNonFermaNiente()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 6);
        var missing = rig.Item("missing.wav");
        var failed = new ConcurrentQueue<EngineItem?>();
        var states = new ConcurrentQueue<EngineState>();
        rig.Engine.OnFailed = (item, _) =>
        {
            failed.Enqueue(item);
            states.Enqueue(rig.Engine.State);
        };
        var loading = rig.Engine.Load(rig.Item("a.wav"));
        var preparing = rig.Engine.PrepareNext(missing);
        Assert.True(rig.Engine.SkipToPrepared());
        await loading;
        await preparing;
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 0.5, 5));
        Assert.Equal([missing], failed);
        Assert.DoesNotContain(EngineState.Ended, states);
    }

    // 8. Salto durante la dissolvenza

    [Fact]
    public async Task UnSaltoDuranteLaDissolvenzaPortaSuIlNuovoBranoConUnaRampa()
    {
        // Toni a 500 e 1000 Hz: in dieci millisecondi stanno cicli interi di tutti e due, e si misurano separati.
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 4));
        rig.Scratch.WriteTone("a.wav", 500, -12, 8);
        rig.Scratch.WriteTone("b.wav", 1000, -12, 8);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b, 8));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.0, 3));
        Assert.True(rig.Engine.SkipToPrepared());
        rig.Render(1.5);
        rig.Engine.Pause();
        rig.Render(0.3);
        var output = rig.LeftArray;
        var full = Math.Pow(10, -12.0 / 20);
        var start = rig.StartIndex(1);
        var end = rig.LastSound() - 1000;
        var levels = new List<double>();
        for (var i = start; i + 441 <= end; i += 441) levels.Add(Amplitude(output.AsSpan(i, 441), 1000, Rate) / full);
        var worst = 0.0;
        for (var k = 1; k < levels.Count; k++) worst = Math.Max(worst, Math.Abs(levels[k] - levels[k - 1]));
        // Una rampa di 150 ms: al più un decimo del pieno ogni 10 ms, mai un gradino.
        Assert.True(worst < 0.15, $"gradino più grande in 10 ms: {worst}");
        // E arriva davvero al pieno, mentre il vecchio è sparito.
        Assert.True(Math.Abs(levels[^1] - 1) < 0.01, $"livello finale {levels[^1]}");
        Assert.True(Amplitude(output.AsSpan(end - 2205, 2205), 500, Rate) / full < 0.01);
    }

    // 5. L'uscente si ferma o si rompe durante la dissolvenza

    private static (FakeServer Server, HttpClient Client) RemoteTone(Scratch scratch, string name, double frequency, double seconds,
                                                                     double? cutAtSeconds, Cut style)
    {
        var tone = Sine(frequency, Math.Pow(10, -12.0 / 20), Rate, (int)(seconds * Rate));
        var bytes = Scratch.WavBytes([tone, tone], Rate);
        var server = new FakeServer();
        server.Serve("/" + name, bytes, "audio/wav", cutAtSeconds is { } cut ? 44 + (int)(cut * Rate) * 8 : null, style);
        return (server, server.Client());
    }

    [Fact]
    public async Task SeLUscenteSiFermaLaDissolvenzaFinisceELaCodaRiparte()
    {
        // A da 8 s servito solo fino a 5,5 s, poi la risposta resta appesa: A resta a secco in mezzo alla dissolvenza
        // (da 4 a 8 s). Qui l'uscita fa come una vera: non aspetta la rete.
        using var scratch = new Scratch();
        var (server, client) = RemoteTone(scratch, "a.wav", 440, 8, 5.5, Cut.Stall);
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 4), client, waitForSources: false);
        rig.Scratch.WriteTone("b.wav", 880, -12, 8);
        rig.Scratch.WriteTone("c.wav", 660, -12, 8);
        var a = new EngineItem("a", FakeServer.Address("/a.wav"));
        EngineItem b = rig.Item("b.wav"), c = rig.Item("c.wav");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(await rig.Until(() => rig.Engine.CurrentItem == b, 10));
        // Durante la dissolvenza la coda aspetta che i deck si liberino.
        await rig.Engine.PrepareNext(c);
        Assert.Null(rig.Engine.PreparedItem);
        // Prima della fine naturale di A (4 s dopo il passaggio): ha chiuso la fermata, non la fine del brano.
        var since = rig.Elapsed;
        Assert.True(await rig.Until(() => rig.Engine.PreparedItem == c && rig.Engine.DeckStates().Any(d => d.Item == c && d.Ready), 3.5));
        Assert.True(rig.Elapsed - since < 3.5);
        Assert.Equal([new AudioEngineEvent.ItemEnded(a)], rig.Endings);
        Assert.Equal(EngineState.Playing, rig.Engine.State);
        Assert.Equal(b, rig.Engine.CurrentItem);
    }

    [Fact]
    public async Task SeLUscenteSiRompeLaDissolvenzaFinisceEAvvisa()
    {
        // La connessione di A si chiude con un errore a 5,5 s, in mezzo alla dissolvenza.
        using var scratch = new Scratch();
        var (server, client) = RemoteTone(scratch, "a.wav", 440, 9, 5.5, Cut.Error);
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 4), client);
        rig.Scratch.WriteTone("b.wav", 880, -12, 9);
        rig.Scratch.WriteTone("c.wav", 660, -12, 9);
        var a = new EngineItem("a", FakeServer.Address("/a.wav"));
        EngineItem b = rig.Item("b.wav"), c = rig.Item("c.wav");
        var failed = new ConcurrentQueue<EngineItem?>();
        rig.Engine.OnFailed = (item, _) => failed.Enqueue(item);
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(await rig.Until(() => rig.Engine.CurrentItem == b, 10));
        await rig.Engine.PrepareNext(c);
        Assert.True(await rig.Until(() => rig.Engine.PreparedItem == c && rig.Engine.DeckStates().Any(d => d.Item == c && d.Ready), 3));
        Assert.Equal([a], failed);
        Assert.Equal([new AudioEngineEvent.ItemEnded(a)], rig.Endings);
        Assert.Equal(EngineState.Playing, rig.Engine.State);
        Assert.Equal(b, rig.Engine.CurrentItem);
    }

    [Fact]
    public async Task UnSeguitoChiestoAlPassaggioAspettaLaFineDellaDissolvenza()
    {
        // L'app prepara il brano dopo appena sente il passaggio: la dissolvenza in corso non va interrotta.
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 2));
        rig.Scratch.WriteTone("a.wav", 440, -12, 5);
        rig.Scratch.WriteTone("b.wav", 880, -12, 8);
        rig.Scratch.WriteTone("c.wav", 660, -12, 8);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav"), c = rig.Item("c.wav");
        var record = rig.Engine.OnTransition;
        rig.Engine.OnTransition = (from, to) =>
        {
            record?.Invoke(from, to);
            if (to == b) rig.Engine.PrepareNext(c);
        };
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b, 8));
        rig.Render(0.5);
        // A sfuma ancora: suona e ha il suo brano.
        Assert.Equal(a, rig.Engine.DeckStates()[0].Item);
        Assert.True(rig.Engine.DeckStates()[0].Started);
        Assert.True(await rig.Until(() => rig.Engine.PreparedItem == c && rig.Engine.DeckStates()[0].Item == c && rig.Engine.DeckStates()[0].Ready, 4));
        Assert.Equal([new AudioEngineEvent.Transition(a, b), new AudioEngineEvent.ItemEnded(a)], rig.Ordered);
    }

    // 4. La rete che si rompe o non torna

    [Fact]
    public async Task SeIlBranoCorrenteSiRompeArrivaLErrore()
    {
        using var scratch = new Scratch();
        var (server, client) = RemoteTone(scratch, "a.wav", 440, 6, 2, Cut.Error);
        using var rig = new Rig(http: client);
        var a = new EngineItem("a", FakeServer.Address("/a.wav"));
        var failures = new ConcurrentQueue<(EngineItem? Item, string Message)>();
        rig.Engine.OnFailed = (item, message) => failures.Enqueue((item, message));
        await rig.Engine.Load(a);
        Assert.True(await rig.Until(() => rig.Engine.State.IsFailed, 6));
        Assert.Single(failures);
        Assert.True(failures.TryPeek(out var failure));
        Assert.Equal(a, failure.Item);
        Assert.StartsWith("network error", failure.Message);
        Assert.False(rig.Engine.DeckStates()[0].Started);
        // Si è sentito tutto quello che era arrivato, poi più niente.
        Assert.True(rig.LastSound() > (int)(1.9 * Rate));
    }

    [Fact]
    public async Task UnRifiutoAMetàBranoDiventaUnErroreDopoLAttesa()
    {
        // Circa i primi 3 secondi, poi la risposta resta appesa: dopo l'attesa (mezzo secondo vero) è un errore.
        using var scratch = new Scratch();
        var (server, client) = RemoteTone(scratch, "tone.wav", 1000, 40, 3, Cut.Stall);
        using var rig = new Rig(http: client, waitForSources: false);
        rig.Engine.BufferingTimeout = 0.5;
        var item = new EngineItem("remote", FakeServer.Address("/tone.wav"));
        var failures = new ConcurrentQueue<(EngineItem? Item, string Message)>();
        rig.Engine.OnFailed = (i, message) => failures.Enqueue((i, message));
        await rig.Engine.Load(item);
        var deadline = DateTime.UtcNow.AddSeconds(15);
        while (!rig.Engine.State.IsFailed && DateTime.UtcNow < deadline)
        {
            rig.Pull();
            await Task.Delay(5, TestContext.Current.CancellationToken);
        }
        Assert.True(rig.Engine.State.IsFailed);
        Assert.Single(failures);
        Assert.True(failures.TryPeek(out var failure));
        Assert.Equal(item, failure.Item);
        Assert.StartsWith("stopped waiting for the network", failure.Message);
    }

    [Fact]
    public async Task UnIndirizzoCheNonCÈDiceIlSuoStatoHTTP()
    {
        var server = new FakeServer();
        using var rig = new Rig(http: server.Client());
        var messages = new ConcurrentQueue<string>();
        rig.Engine.OnFailed = (_, message) => messages.Enqueue(message);
        await rig.Engine.Load(new EngineItem("missing", FakeServer.Address("/nothing.wav")));
        Assert.True(messages.TryPeek(out var message));
        Assert.Contains("HTTP 404", message);
    }

    // Guadagno d'album

    private static double AlbumGain((double Lufs, double Duration)[] tracks, double peak) =>
        NormalizationGain.GainDB(NormalizationGain.AlbumLUFS(tracks)!.Value, peak, NormalizationTarget.Normal, limiterAvailable: true);

    private static TrackAnalysis Measure(double lufs, string album) => new(lufs, -8, -8, 0, 0, 3, album);

    [Fact]
    public async Task AccendereIlModoAlbumUsaLeMisureGiàFatte()
    {
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Normal));
        rig.Scratch.WriteTone("a.wav", 440, -12, 3);
        await rig.Engine.Analyzer.Store(Measure(-8, "X"), "a.wav");
        await rig.Engine.Analyzer.Store(Measure(-20, "X"), "b.wav");
        await rig.Engine.Load(rig.Item("a.wav", album: "X"), autoplay: false);
        Assert.True(await Rig.Eventually(() => rig.Engine.CurrentNormalizationGainDB == -6));
        rig.Engine.Settings = rig.Engine.Settings with { AlbumMode = true };
        var expected = AlbumGain([(-8, 3), (-20, 3)], -8);
        Assert.True(await Rig.Eventually(() => Math.Abs(rig.Engine.CurrentNormalizationGainDB - expected) < 0.001),
                    $"guadagno {rig.Engine.CurrentNormalizationGainDB}, atteso {expected}");
    }

    [Fact]
    public async Task LaStimaDAlbumSiAggiornaConIBraniNuovi()
    {
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Normal, albumMode: true));
        rig.Scratch.WriteTone("a.wav", 440, -12, 3);
        rig.Scratch.WriteTone("b.wav", 440, -12, 3);
        await rig.Engine.Analyzer.Store(Measure(-8, "X"), "a.wav");
        await rig.Engine.Load(rig.Item("a.wav", album: "X"), autoplay: false);
        // Un brano solo: l'album vale quanto lui.
        Assert.True(await Rig.Eventually(() => rig.Engine.CurrentNormalizationGainDB == -6));
        // Si misura un altro brano dello stesso album: la stima cambia, e il guadagno del corrente con lei.
        await rig.Engine.Analyzer.Store(Measure(-20, "X"), "b.wav");
        await rig.Engine.PrepareNext(rig.Item("b.wav", album: "X"));
        var expected = AlbumGain([(-8, 3), (-20, 3)], -8);
        Assert.True(await Rig.Eventually(() => Math.Abs(rig.Engine.CurrentNormalizationGainDB - expected) < 0.001),
                    $"guadagno {rig.Engine.CurrentNormalizationGainDB}, atteso {expected}");
        // Un volume d'album dato a mano vince sulla stima.
        rig.Engine.SetAlbumLoudness(-10, -8, "X");
        Assert.Equal(-4, rig.Engine.CurrentNormalizationGainDB);
        await rig.Engine.PrepareNext(null);
        await rig.Engine.PrepareNext(rig.Item("b.wav", album: "X"));
        await Task.Delay(300, TestContext.Current.CancellationToken);
        Assert.Equal(-4, rig.Engine.CurrentNormalizationGainDB);
    }

    // 9. La posizione subito dopo un passaggio

    [Fact]
    public async Task SubitoDopoIlPassaggioPosizioneEDurataSonoDelNuovoBrano()
    {
        // Con una dissolvenza il brano uscente suona ancora dopo il passaggio: è lì che si leggeva il deck vecchio.
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 1));
        rig.Scratch.WriteTone("a.wav", 440, -12, 5);
        rig.Scratch.WriteTone("b.wav", 880, -12, 3);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        (double Position, double Duration)? seen = null;
        rig.Engine.OnTransition = (_, _) => seen = (rig.Engine.Position, rig.Engine.Duration);
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => seen is not null, 8));
        Assert.True(seen!.Value.Position < 0.2, $"posizione {seen.Value.Position}");
        Assert.True(Math.Abs(seen.Value.Duration - 3) < 0.01, $"durata {seen.Value.Duration}");
    }

    // Formato che sul Mac il tap non trattava

    [Fact]
    public async Task UnBranoASeiCanaliSiRiduceAStereoEPassaDallaCatena()
    {
        // Sul Mac sei canali arrivavano al tap così come sono e la catena non poteva lavorare. Qui il decodificatore li
        // mescola in due (lo stesso tono su tutti esce allo stesso livello), e equalizzatore, dissolvenze e limitatore
        // valgono come per gli altri.
        using var rig = new Rig(new AudioSettings(new EQSettings(true, [0, 0, 0, 0, 0, 6, 0, 0, 0, 0], 0, false), NormalizationTarget.Off));
        rig.Scratch.WriteTone("six.wav", 1000, -20, 3, channels: 6);
        await rig.Engine.Load(rig.Item("six.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 1.5, 5));
        var level = Amplitude(rig.LeftArray.AsSpan(rig.StartIndex(0) + 22_050, 22_050), 1000, Rate);
        Assert.True(Math.Abs(ToDecibels(level / Math.Pow(10, -20.0 / 20)) - 6) < 0.3);
    }
}
