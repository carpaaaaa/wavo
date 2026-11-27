// La resa: i due deck decodificati in virgola mobile e sommati in una sola chiamata, verso una sola uscita.
//
// Sul Mac ogni deck è un AVPlayer col suo tap e a sommarli è il sistema; per questo là servono partenze a un'ora fissata,
// margini e la memoria dei filtri passata fra due thread. Qui c'è un orologio solo, in campioni: il passaggio al brano
// dopo cade sul campione giusto, la memoria di equalizzatore e limitatore passa di mano nello stesso thread, e la somma
// dei due deck si vede.
using System.Collections.Concurrent;
using NAudio.Wave;
using PlayerDSP;

namespace PlayerAudio;

/// <summary>Cosa fare quando la rampa d'uscita di un deck arriva in fondo.</summary>
internal enum RampAction { None, Pause, Retire, Seek }

/// <summary>Un deck: un brano, la sua sorgente, la sua catena.</summary>
internal sealed class Deck(string name, ProcessingChain chain)
{
    public string Name { get; } = name;
    /// <summary>Guadagno, dissolvenza, equalizzatore, limitatore: alla frequenza del motore, due canali, senza ritardo.</summary>
    public ProcessingChain Chain { get; } = chain;

    // Lato di controllo: sotto il lucchetto del motore.
    public EngineItem? Item;
    public bool IsReady;
    public double Duration;
    /// <summary>Cambia a ogni carico e scarico (anche sotto il lucchetto della resa): gli avvisi vecchi si riconoscono.</summary>
    public int Generation;
    public bool IsRetiring;
    public TaskCompletionSource? RetirementSource;
    public CancellationTokenSource? LoadCancel;
    /// <summary>Il deck sta sfumando per farsi da parte: chi vuole riusarlo aspetta questo.</summary>
    public Task Retirement => RetirementSource?.Task ?? Task.CompletedTask;

    // Lato di resa: sotto il lucchetto della resa.
    public ITrackSource? Source;
    /// <summary>Dato il via: consuma la sorgente e suona (da <see cref="StartClock"/>).</summary>
    public bool Running;
    /// <summary>Il campione dell'orologio da cui comincia a suonare.</summary>
    public long StartClock;
    /// <summary>La posizione nel brano del prossimo campione, alla frequenza del motore.</summary>
    public long Position;
    /// <summary>Dove smettere (escluso); -1: alla fine della sorgente.</summary>
    public long EndFrame = -1;
    public bool HasEnded;
    /// <summary>La rete non tiene il passo: si aspetta in silenzio, senza andare avanti.</summary>
    public bool Starved;
    public string? FailureMessage;
    /// <summary>Da dove è ripartito l'ultima volta: la posizione udibile non scende sotto.</summary>
    public long SegmentStart;
    public float Ramp = 1;
    public float RampTarget = 1;
    public float RampStep;
    public RampAction RampAction;
    public long PendingSeekFrame;

    /// <summary>Vero se suona o sta per suonare.</summary>
    public bool IsStarted => Running;
}

/// <summary>Il passaggio armato: dove l'uscente lascia il posto all'entrante, in campioni dei due brani.</summary>
internal sealed class ArmedTransition
{
    public required Deck Out { get; init; }
    public required Deck In { get; init; }
    public required EngineItem OutItem { get; init; }
    public required EngineItem InItem { get; init; }
    public required TransitionPlan Plan { get; init; }
    /// <summary>Il campione dell'uscente in cui parte l'entrante; <see cref="long.MaxValue"/>: alla fine vera della sorgente.</summary>
    public long OutStartFrame { get; init; }
    public long InStartFrame { get; init; }
    public bool Gapless { get; init; }
    public bool Started;
    public long StartedClock;
}

internal enum RenderEventKind { TransitionBegan, Ended, Retired, Starved, Resumed, Failed }

/// <summary>Quello che la resa racconta al motore. Si raccoglie in una coda e lo legge il battito.</summary>
internal readonly record struct RenderEvent(RenderEventKind Kind, Deck Deck, int Generation, long Clock, ArmedTransition? Transition = null);

/// <summary>Il mixer: un <see cref="ISampleProvider"/> stereo in virgola mobile alla frequenza del motore.</summary>
internal sealed class EngineRenderer : ISampleProvider
{
    /// <summary>
    /// La resa lavora a blocchi di questa misura, qualunque cosa chieda l'uscita: il limitatore senza ritardo guarda avanti
    /// solo dentro il blocco, e blocchi da una decina di millisecondi gli darebbero discese troppo corte.
    /// </summary>
    public const int BlockFrames = 2048;

    /// <summary>Il lucchetto della resa: lo tiene la resa per tutto un blocco, il controllo per pochi istanti.</summary>
    public readonly Lock Sync = new();
    public WaveFormat WaveFormat { get; }
    public int SampleRate { get; }
    public Deck[] Decks { get; }
    /// <summary>Campioni resi in tutto.</summary>
    public long Clock;
    public ArmedTransition? Armed;
    public float Volume = 1;
    public bool Muted;
    public bool Metering;
    public TapeRing MeterRing { get; }
    /// <summary>Fuori linea: una sorgente che scarica viene aspettata invece di andare avanti col silenzio.</summary>
    public bool WaitForSources;
    public ConcurrentQueue<RenderEvent> Events { get; } = new();
    /// <summary>Sveglia il battito quando c'è un avviso nuovo.</summary>
    public Action? Signal;

    private readonly float[] block = new float[BlockFrames * 2];
    private readonly float[] scratch = new float[BlockFrames * 2];
    private int blockStart;
    private int blockLeft;
    private float appliedVolume = 1;
    private bool signal;

    public EngineRenderer(int sampleRate)
    {
        SampleRate = sampleRate;
        WaveFormat = WaveFormat.CreateIeeeFloatWaveFormat(sampleRate, 2);
        Decks = [MakeDeck("A"), MakeDeck("B")];
        MeterRing = new TapeRing(sampleRate * 3 / 2, 2);
    }

    private Deck MakeDeck(string name) =>
        new(name, new ProcessingChain(SampleRate, 2, BlockFrames, ProcessingChain.LimiterMode.BlockBounded));

    /// <summary>Campioni già resi che l'uscita non ha ancora preso. Sotto <see cref="Sync"/>.</summary>
    public int PendingFrames => blockLeft;

    public int Read(Span<float> buffer)
    {
        var frames = buffer.Length / 2;
        lock (Sync)
        {
            var done = 0;
            while (done < frames)
            {
                if (blockLeft == 0)
                {
                    RenderBlock();
                    blockStart = 0;
                    blockLeft = BlockFrames;
                }
                var n = Math.Min(blockLeft, frames - done);
                block.AsSpan(blockStart * 2, n * 2).CopyTo(buffer[(done * 2)..]);
                blockStart += n;
                blockLeft -= n;
                done += n;
            }
        }
        if (signal)
        {
            signal = false;
            Signal?.Invoke();
        }
        return frames * 2;
    }

    private void RenderBlock()
    {
        Array.Clear(block);
        // Con un passaggio armato l'uscente va per primo: è lui a dire su quale campione parte l'entrante.
        var first = Armed is { Started: false } armed ? armed.Out : Decks[0];
        var second = ReferenceEquals(first, Decks[0]) ? Decks[1] : Decks[0];
        RenderDeck(first);
        RenderDeck(second);
        if (Metering) MeterRing.Write(block, block.AsSpan(1), BlockFrames, Clock + BlockFrames, 2);
        // Il volume generale scivola lungo il blocco: niente gradini quando lo si cambia.
        var target = Muted ? 0f : Math.Clamp(Volume, 0f, 1f);
        if (target != 1 || appliedVolume != 1)
        {
            var step = (target - appliedVolume) / BlockFrames;
            var g = appliedVolume;
            for (var i = 0; i < BlockFrames; i++)
            {
                g += step;
                block[2 * i] *= g;
                block[2 * i + 1] *= g;
            }
            appliedVolume = target;
        }
        Clock += BlockFrames;
    }

    private void RenderDeck(Deck d)
    {
        if (!d.Running || d.Source is null) return;
        var offset = 0;
        if (d.StartClock > Clock)
        {
            if (d.StartClock - Clock >= BlockFrames) return;
            offset = (int)(d.StartClock - Clock);
        }
        if (d.Starved)
        {
            // A secco il deck tace già: una rampa chiesta intanto (pausa, uscita di scena, salto) si chiude subito.
            if (d.RampAction != RampAction.None)
            {
                CompleteRampSilently(d);
                if (!d.Running || d.Source is null) return;
            }
        }
        if (d.Starved)
        {
            // A secco: si riparte solo quando c'è abbastanza da non fermarsi subito, e con la rampa contro i clic.
            if (!d.Source.IsLikelyToKeepUp && d.Source.Status == SourceStatus.Starved) return;
            d.Starved = false;
            d.Chain.BeginAntiClickFadeIn();
            Post(RenderEventKind.Resumed, d);
        }
        while (offset < BlockFrames)
        {
            var want = BlockFrames - offset;
            if (d.EndFrame >= 0)
            {
                var left = d.EndFrame - d.Position;
                if (left <= 0)
                {
                    Finish(d, Clock + offset);
                    return;
                }
                want = (int)Math.Min(want, left);
            }
            var armed = Armed;
            if (armed is { Started: false } && ReferenceEquals(armed.Out, d))
            {
                var toCross = armed.OutStartFrame - d.Position;
                if (toCross <= 0) StartIncoming(armed, Clock + offset);
                else want = (int)Math.Min(want, toCross);
            }
            if (d.RampAction != RampAction.None)
            {
                var rampLeft = RampFramesLeft(d);
                if (rampLeft > 0) want = Math.Min(want, rampLeft);
            }

            var got = ReadSource(d, want);
            if (got > 0)
            {
                var piece = scratch.AsSpan(0, got * 2);
                d.Chain.Process(piece, piece[1..], got, d.Position, 2);
                if (got < want && d.Source.Status == SourceStatus.Starved) d.Chain.FadeOutTail(piece, piece[1..], got, 2);
                ApplyRamp(d, piece, got);
                var target = block.AsSpan(offset * 2, got * 2);
                for (var i = 0; i < piece.Length; i++) target[i] += piece[i];
                d.Position += got;
                offset += got;
            }

            if (d.RampAction != RampAction.None && d.Ramp == d.RampTarget)
            {
                var action = d.RampAction;
                d.RampAction = RampAction.None;
                if (action == RampAction.Pause)
                {
                    d.Running = false;
                    d.Ramp = d.RampTarget = 1;
                    return;
                }
                if (action == RampAction.Retire)
                {
                    d.Running = false;
                    Post(RenderEventKind.Retired, d);
                    return;
                }
                // Salto: dopo la discesa si va al punto nuovo e si risale con la rampa contro i clic.
                SeekNow(d, d.PendingSeekFrame);
                d.Chain.BeginAntiClickFadeIn();
                d.Ramp = d.RampTarget = 1;
                continue;
            }

            armed = Armed;
            if (armed is { Started: false } && ReferenceEquals(armed.Out, d) && d.Position >= armed.OutStartFrame)
                StartIncoming(armed, Clock + offset);

            if (got < want)
            {
                switch (d.Source.Status)
                {
                    case SourceStatus.Ended:
                        Finish(d, Clock + offset);
                        return;
                    case SourceStatus.Failed:
                        d.FailureMessage = d.Source.Failure ?? "playback failed";
                        d.Running = false;
                        Post(RenderEventKind.Failed, d);
                        return;
                    case SourceStatus.Starved:
                        if (!d.Starved)
                        {
                            d.Starved = true;
                            Post(RenderEventKind.Starved, d);
                        }
                        return;
                    default:
                        return;
                }
            }
        }
    }

    private void CompleteRampSilently(Deck d)
    {
        var action = d.RampAction;
        d.RampAction = RampAction.None;
        d.Ramp = d.RampTarget = 1;
        switch (action)
        {
            case RampAction.Pause:
                d.Running = false;
                break;
            case RampAction.Retire:
                d.Running = false;
                Post(RenderEventKind.Retired, d);
                break;
            case RampAction.Seek:
                SeekNow(d, d.PendingSeekFrame);
                d.Chain.BeginAntiClickFadeIn();
                break;
        }
    }

    private int ReadSource(Deck d, int want)
    {
        var source = d.Source!;
        var got = source.Read(scratch.AsSpan(0, want * 2), want);
        if (got < want && WaitForSources)
        {
            // Fuori linea si aspetta la rete: l'uscita non ha un orologio da rispettare.
            while (got < want && source.Status == SourceStatus.Starved)
            {
                if (!source.WaitForData(TimeSpan.FromSeconds(10))) break;
                got += source.Read(scratch.AsSpan(got * 2, (want - got) * 2), want - got);
            }
        }
        return got;
    }

    /// <summary>Il brano di un deck è arrivato dove doveva finire.</summary>
    private void Finish(Deck d, long clock)
    {
        d.Running = false;
        d.HasEnded = true;
        // Attaccati alla fine vera: l'entrante parte sul campione dopo l'ultimo dell'uscente.
        if (Armed is { Started: false } armed && ReferenceEquals(armed.Out, d)) StartIncoming(armed, clock);
        Post(RenderEventKind.Ended, d);
    }

    private void StartIncoming(ArmedTransition armed, long clock)
    {
        var incoming = armed.In;
        if (armed.Gapless)
        {
            // Stesso thread, stesso istante: la memoria dei filtri passa sempre (sul Mac solo se i tap cadono bene).
            Span<double> state = stackalloc double[GraphicEQ.StateCount];
            armed.Out.Chain.Equalizer.CopyState(state);
            incoming.Chain.Equalizer.LoadState(state);
            incoming.Chain.Limiter.HeldGain = armed.Out.Chain.Limiter.HeldGain;
        }
        incoming.Running = true;
        incoming.StartClock = clock;
        incoming.SegmentStart = incoming.Position;
        incoming.HasEnded = false;
        armed.Started = true;
        armed.StartedClock = clock;
        Post(RenderEventKind.TransitionBegan, armed.Out, armed);
    }

    /// <summary>Porta un deck a un punto del brano, subito. Sotto <see cref="Sync"/>.</summary>
    public void SeekNow(Deck d, long frame)
    {
        d.Source?.Seek(frame / (double)SampleRate);
        d.Position = frame;
        d.SegmentStart = frame;
        d.HasEnded = false;
        d.Starved = false;
        d.Chain.Reset();
    }

    /// <summary>Una rampa d'uscita (pausa, salto, uscita di scena). Sotto <see cref="Sync"/>.</summary>
    public void SetRamp(Deck d, float target, double seconds, RampAction action)
    {
        var frames = Math.Max((int)Rounding.Nearest(seconds * SampleRate), 1);
        d.RampTarget = target;
        d.RampStep = Math.Max(Math.Abs(target - d.Ramp) / frames, 1e-6f);
        d.RampAction = action;
    }

    private static int RampFramesLeft(Deck d) =>
        d.Ramp == d.RampTarget ? 0 : (int)Math.Ceiling(Math.Abs(d.RampTarget - d.Ramp) / d.RampStep);

    private static void ApplyRamp(Deck d, Span<float> piece, int frames)
    {
        if (d.Ramp == 1 && d.RampTarget == 1) return;
        var level = d.Ramp;
        for (var i = 0; i < frames; i++)
        {
            if (level < d.RampTarget) level = Math.Min(level + d.RampStep, d.RampTarget);
            else if (level > d.RampTarget) level = Math.Max(level - d.RampStep, d.RampTarget);
            piece[2 * i] *= level;
            piece[2 * i + 1] *= level;
        }
        d.Ramp = level;
    }

    private void Post(RenderEventKind kind, Deck d, ArmedTransition? transition = null)
    {
        Events.Enqueue(new RenderEvent(kind, d, d.Generation, Clock, transition));
        signal = true;
    }
}
