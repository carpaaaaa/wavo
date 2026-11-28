// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/TransitionTests.swift. Sul Mac si potevano guardare solo
// le uscite dei due tap e gli orologi dei lettori; qui esce la somma vera, e la si confronta al campione con la resa
// fuori linea degli stessi brani.
using PlayerDSP;
using static PlayerAudio.Tests.Aiuti;

namespace PlayerAudio.Tests;

public class TransitionTests
{
    const double Rate = Rig.Rate;

    [Fact]
    public async Task DueBraniAttaccatiSiDannoIlCambioAlCampione()
    {
        // Un seno solo, tagliato in due file: se il passaggio è giusto, in uscita torna il seno intero.
        using var rig = new Rig();
        var whole = Sine(440, 0.25, Rate, 88_200 * 2);
        float[] first = whole[..88_200], second = whole[88_200..];
        rig.Scratch.WriteWav("a.wav", [first, first], Rate);
        rig.Scratch.WriteWav("b.wav", [second, second], Rate);
        EngineItem a = rig.Item("a.wav", album: "album"), b = rig.Item("b.wav", album: "album");

        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b && rig.Engine.Position > 0.5, 6));
        Assert.Equal(EngineState.Playing, rig.Engine.State);
        rig.Engine.Pause();
        rig.Render(0.3);
        Assert.Equal([new AudioEngineEvent.Transition(a, b)], rig.Transitions);
        Assert.Equal([new AudioEngineEvent.ItemEnded(a)], rig.Endings);

        // Il primo è partito dal suo primo campione, il secondo sul campione dopo l'ultimo del primo: niente perso,
        // niente rampa, niente buco.
        Assert.Equal(0, rig.StartIndex(0));
        Assert.Equal(88_200, rig.StartIndex(1));
        var output = rig.LeftArray;
        Assert.Equal(whole[..(88_200 + 20_000)], output[..(88_200 + 20_000)]);
        Assert.Equal(rig.Left, rig.Right);
    }

    [Fact]
    public async Task AttaccatiConLEqualizzatoreAcceso()
    {
        // Con una curva accesa i filtri hanno memoria. Sul Mac passava di mano solo se i due tap cadevano bene; qui i due
        // deck sono nella stessa chiamata e passa sempre: l'uscita è quella di un flusso solo.
        var settings = new AudioSettings(new EQSettings(true, [9, 6, 3, 0, 0, 0, 0, 0, 0, 0], -9, false), NormalizationTarget.Off);
        using var rig = new Rig(settings);
        var whole = Sine(55, 0.25, Rate, 66_150 * 2);
        float[] first = whole[..66_150], second = whole[66_150..];
        rig.Scratch.WriteWav("a.wav", [first, first], Rate);
        rig.Scratch.WriteWav("b.wav", [second, second], Rate);
        await rig.Engine.Load(rig.Item("a.wav"));
        await rig.Engine.PrepareNext(rig.Item("b.wav"));
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem?.Id == "b.wav" && rig.Engine.Position > 0.6, 6));
        rig.Engine.Pause();
        rig.Render(0.3);

        // Riferimento: lo stesso seno intero dentro una catena sola.
        var reference = OfflineRenderer.Render(new DecodedAudio(Rate, [whole, (float[])whole.Clone()]), settings);
        var output = rig.LeftArray;
        var length = 66_150 + 20_000;
        var worst = 0f;
        for (var i = 0; i < length; i++) worst = MathF.Max(worst, MathF.Abs(output[i] - reference.Channels[0][i]));
        Assert.True(worst < 1e-6, $"uscita diversa dal flusso solo di {worst}");
        // E senza passare la memoria si vedrebbe: la prova non passa per caso.
        var cold = OfflineRenderer.Render(new DecodedAudio(Rate, [second]), settings);
        var coldWorst = 0f;
        for (var i = 0; i < 8000; i++) coldWorst = MathF.Max(coldWorst, MathF.Abs(cold.Channels[0][i] - reference.Channels[0][66_150 + i]));
        Assert.True(coldWorst > 1e-4);
    }

    [Fact]
    public async Task LaDissolvenzaSovrapponeIDueBraniComeChiesto()
    {
        // Due toni di 4 secondi, dissolvenza di 2: il secondo parte quando al primo mancano 2 secondi.
        var settings = new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 2);
        using var rig = new Rig(settings);
        var full = Math.Pow(10, -12.0 / 20);
        var toneA = Sine(440, full, Rate, (int)(4 * Rate));
        var toneB = Sine(880, full, Rate, (int)(4 * Rate));
        rig.Scratch.WriteWav("a.wav", [toneA, toneA], Rate);
        rig.Scratch.WriteWav("b.wav", [toneB, toneB], Rate);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        // Il motore passa al secondo brano all'inizio della sovrapposizione, non alla fine.
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b, 5));
        Assert.Equal(2, rig.Engine.DeckStates().Count(d => d.Started));
        Assert.True(rig.RenderUntil(() => rig.Endings.Count == 1 && rig.Engine.Position > 2.6, 5));
        rig.Engine.Pause();
        rig.Render(0.3);
        Assert.Equal([new AudioEngineEvent.Transition(a, b)], rig.Transitions);
        Assert.Equal([new AudioEngineEvent.ItemEnded(a)], rig.Endings);
        // Il secondo è partito esattamente a 2 secondi del primo.
        Assert.Equal((int)(2 * Rate), rig.StartIndex(1));

        // Al campione: è la resa fuori linea degli stessi due brani col piano del motore.
        var plan = TransitionPlanner.Plan(settings, a, new TrackTiming(4), b, new TrackTiming(4));
        var offline = OfflineRenderer.RenderTransition(new DecodedAudio(Rate, [toneA, toneA]), new DecodedAudio(Rate, [toneB, toneB]), plan, settings);
        var output = rig.LeftArray;
        var length = (int)(4.5 * Rate);
        var worst = 0f;
        for (var i = 0; i < length; i++) worst = MathF.Max(worst, MathF.Abs(output[i] - offline.Channels[0][i]));
        Assert.True(worst < 1e-6, $"differenza dalla resa fuori linea {worst}");

        // E le curve sono quelle chieste: il primo pieno fino a 2 s, poi giù col coseno; il secondo su col seno.
        Assert.True(Math.Abs(rig.Level(1.0, 440, full) - 1) < 0.01);
        Assert.True(Math.Abs(rig.Level(1.9, 440, full) - 1) < 0.01);
        Assert.True(Math.Abs(rig.Level(2.5, 440, full) - Math.Cos(0.25 * Math.PI / 2)) < 0.03);
        Assert.True(Math.Abs(rig.Level(3.0, 440, full) - Math.Cos(0.5 * Math.PI / 2)) < 0.03);
        Assert.True(Math.Abs(rig.Level(3.5, 440, full) - Math.Cos(0.75 * Math.PI / 2)) < 0.03);
        Assert.True(rig.Level(3.9, 440, full) < 0.12);
        Assert.True(Math.Abs(rig.Level(2.5, 880, full) - Math.Sin(0.25 * Math.PI / 2)) < 0.03);
        Assert.True(Math.Abs(rig.Level(3.0, 880, full) - Math.Sin(0.5 * Math.PI / 2)) < 0.03);
        Assert.True(Math.Abs(rig.Level(3.5, 880, full) - Math.Sin(0.75 * Math.PI / 2)) < 0.03);
        Assert.True(Math.Abs(rig.Level(4.4, 880, full) - 1) < 0.01);
        // A metà i due livelli, sommati in potenza, fanno uno.
        double la = rig.Level(3.0, 440, full), lb = rig.Level(3.0, 880, full);
        Assert.True(Math.Abs(la * la + lb * lb - 1) < 0.05);
    }

    [Fact]
    public async Task NelloStessoAlbumNienteDissolvenza()
    {
        // Dissolvenza accesa, ma i due brani sono dello stesso album: si attaccano e basta.
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 1.5, smartCrossfade: true));
        rig.Scratch.WriteTone("a.wav", 440, -12, 2);
        rig.Scratch.WriteTone("b.wav", 880, -12, 2);
        EngineItem a = rig.Item("a.wav", album: "x"), b = rig.Item("b.wav", album: "x");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b && rig.Engine.Position > 0.4, 5));
        rig.Engine.Pause();
        rig.Render(0.3);
        Assert.Equal(88_200, rig.StartIndex(1));
        var output = rig.LeftArray;
        var full = Math.Pow(10, -12.0 / 20);
        // Nessuna discesa: il primo esce pieno fino in fondo, il secondo entra pieno.
        Assert.True(Math.Abs(Amplitude(output.AsSpan(88_200 - 2205, 2205), 440, Rate) / full - 1) < 0.01);
        Assert.True(Math.Abs(Amplitude(output.AsSpan(88_200, 2205), 880, Rate) / full - 1) < 0.01);
    }

    [Fact]
    public async Task UnSaltoAManoPassaSubitoAlBranoPronto()
    {
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 6));
        rig.Scratch.WriteTone("a.wav", 440, -12, 20);
        rig.Scratch.WriteTone("b.wav", 880, -12, 20);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        Assert.False(rig.Engine.SkipToPrepared());
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 0.5, 5));
        Assert.True(rig.Engine.DeckStates()[1].Ready);
        var before = rig.Elapsed;
        Assert.True(rig.Engine.SkipToPrepared());
        Assert.Equal(b, rig.Engine.CurrentItem);
        Assert.Null(rig.Engine.PreparedItem);
        Assert.True(rig.RenderUntil(() => rig.Engine.Position > 0.2 && rig.Engine.DeckStates()[1].Started, 3));
        // Non ha aspettato i 6 secondi di dissolvenza: il brano nuovo suona dopo i 150 ms della discesa del vecchio.
        Assert.True(rig.Elapsed - before < 1.0);
        // Il vecchio è stato sfumato e scaricato.
        Assert.True(rig.RenderUntil(() => rig.Engine.DeckStates()[0].Item is null, 2));
        Assert.Equal([new AudioEngineEvent.Transition(a, b)], rig.Transitions);
        // Un salto non è una fine naturale.
        Assert.Empty(rig.Endings);
    }

    [Fact]
    public async Task ABranoFinitoSenzaSeguitoSiFermaEAvvisa()
    {
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 1.2);
        var a = rig.Item("a.wav");
        await rig.Engine.Load(a);
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Ended, 6));
        Assert.Equal([new AudioEngineEvent.ItemEnded(a)], rig.Endings);
        // Brano più corto di 30 secondi: il seguito viene chiesto subito, una volta sola.
        Assert.Single(rig.Events, e => e == new AudioEngineEvent.NeedsNext(a));
        Assert.True(Math.Abs(rig.Engine.Position - rig.Engine.Duration) < 0.01);
        // Si può riascoltare.
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Playing && rig.Engine.Position > 0.2 && rig.Engine.Position < 1.0, 3));
        rig.Engine.Stop();
        Assert.Equal(EngineState.Idle, rig.Engine.State);
        Assert.Null(rig.Engine.CurrentItem);
    }

    [Fact]
    public async Task SeIlSeguitoArrivaTardiParteLoStesso()
    {
        // Il brano successivo viene dato solo a brano finito: non può essere attaccato, ma deve partire.
        using var rig = new Rig();
        rig.Scratch.WriteTone("a.wav", 440, -12, 1.0);
        rig.Scratch.WriteTone("b.wav", 880, -12, 3.0);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        rig.Engine.OnNeedsNext = null;
        await rig.Engine.Load(a);
        Assert.True(rig.RenderUntil(() => rig.Engine.State == EngineState.Ended, 5));
        await rig.Engine.PrepareNext(b);
        Assert.Contains(rig.Engine.DeckStates(), d => d.Item == b && d.Ready);
        Assert.True(rig.Engine.SkipToPrepared());
        // Era fermo a fine brano: il salto lascia il brano nuovo pronto, e Play lo fa partire.
        rig.Engine.Play();
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b && rig.Engine.State == EngineState.Playing && rig.Engine.Position > 0.3, 3));
    }
    /// <summary>
    /// Una dissolvenza di 4 secondi presa a un decimo: l'uscente quasi muto, l'entrante (880 Hz per 4 secondi, poi
    /// silenzio) sale e si sente a circa 0,16. Torna l'indice della registrazione a quel punto e il picco dei 50 ms prima.
    /// </summary>
    static async Task<(int At, float Before)> InMezzoAllaDissolvenza(Rig rig)
    {
        var full = (float)Math.Pow(10, -12.0 / 20);
        var quiet = Sine(440, 0.001, Rate, (int)(8 * Rate));
        var toneB = Sine(880, full, Rate, (int)(8 * Rate));
        Array.Clear(toneB, (int)(4 * Rate), toneB.Length - (int)(4 * Rate));
        var silence = new float[(int)(2 * Rate)];
        rig.Scratch.WriteWav("a.wav", [quiet, quiet], Rate);
        rig.Scratch.WriteWav("b.wav", [toneB, toneB], Rate);
        rig.Scratch.WriteWav("c.wav", [silence, silence], Rate);
        EngineItem a = rig.Item("a.wav"), b = rig.Item("b.wav");
        await rig.Engine.Load(a);
        await rig.Engine.PrepareNext(b);
        Assert.True(rig.RenderUntil(() => rig.Engine.CurrentItem == b, 8));
        rig.Render(0.4);
        Assert.Equal(2, rig.Engine.DeckStates().Count(d => d.Started));
        var at = rig.Left.Count;
        var before = Peak(rig.LeftArray.AsSpan(at - 2205, 2205));
        Assert.True(before > 0.1 * full && before < 0.3 * full, $"l'entrante non è a metà salita: {before / full}");
        return (at, before);
    }

    [Fact]
    public async Task UnBranoNuovoInMezzoAllaDissolvenzaNonAlzaIlVolume()
    {
        // Scegliendo un brano durante una dissolvenza i due vecchi sfumano: l'entrante dal livello a cui era arrivato,
        // non dal pieno (prima la sua entrata si toglieva e per 150 ms suonava a tutto volume).
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 4));
        var (at, before) = await InMezzoAllaDissolvenza(rig);
        await rig.Run(rig.Engine.Load(rig.Item("c.wav")));
        rig.Render(0.3);
        var after = Peak(rig.LeftArray.AsSpan(at, (int)(0.3 * Rate)));
        Assert.True(after <= before * 1.1f, $"picco dopo il cambio {after}, prima {before}");
    }

    [Fact]
    public async Task UnSaltoInMezzoAllaDissolvenzaNonAlzaIlVolume()
    {
        // Il salto scende in 10 ms prima di andare al punto nuovo (qui muto): la discesa parte da quello che si sente.
        using var rig = new Rig(new AudioSettings(normalization: NormalizationTarget.Off, crossfadeSeconds: 4));
        var (at, before) = await InMezzoAllaDissolvenza(rig);
        rig.Engine.Seek(5);
        rig.Render(0.3);
        var after = Peak(rig.LeftArray.AsSpan(at, (int)(0.3 * Rate)));
        Assert.True(after <= before * 1.1f, $"picco dopo il salto {after}, prima {before}");
        Assert.True(rig.Engine.Position > 5);
    }
}
