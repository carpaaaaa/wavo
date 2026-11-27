// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Limiter.swift.
namespace PlayerDSP;

/// <summary>
/// Limitatore di picco: nessun campione esce sopra il tetto (di serie -1 dBFS).
///
/// Due modi d'uso, da non mescolare sulla stessa istanza senza un <see cref="Reset"/>:
/// - <see cref="Process"/>: guarda avanti di circa 5 ms ritardando l'audio di altrettanto. Il guadagno scende in linea
///   retta lungo la finestra e arriva giusto sul picco, poi risale in circa 100 ms. Sotto il tetto l'audio esce
///   identico, solo ritardato.
/// - <see cref="ProcessWithoutLatency"/>: nessun ritardo. Guarda avanti solo dentro il blocco che ha in mano; un picco
///   nei primi millisecondi di un blocco trova una discesa più corta. Serve dove un ritardo farebbe perdere la coda dei
///   brani (il lettore).
/// I due canali condividono lo stesso guadagno, così l'immagine stereo non si sposta.
/// </summary>
public sealed class Limiter
{
    public double SampleRate { get; }
    public int Channels { get; }
    /// <summary>Il tetto in ampiezza lineare.</summary>
    public float Ceiling { get; }
    /// <summary>La finestra in campioni: è anche il ritardo di <see cref="Process"/>.</summary>
    public int LookaheadFrames { get; }
    /// <summary>Spento: non riduce più niente (ma <see cref="Process"/> continua a ritardare, così il tempo non salta).</summary>
    public bool IsEnabled { get; set; } = true;
    /// <summary>L'ultima riduzione applicata, in dB (0 = nessuna). Per l'interfaccia.</summary>
    public float GainReductionDB { get; private set; }

    private readonly double releaseCoefficient;
    private readonly float attackSlope;

    // Modo con ritardo
    private readonly float[] delay;        // due canali di fila
    private int delayIndex;
    private double envelope = 1.0;         // in doppia precisione: in singola la risalita si ferma un pelo sotto uno
    private readonly float[] dequeValue;
    private readonly long[] dequeIndex;
    private readonly int dequeCapacity;
    private int dequeHead;
    private int dequeCount;
    private long sampleCounter;
    private readonly float[] box;
    private int boxIndex;
    private double boxSum;
    private int cleanRun;

    // Modo senza ritardo
    private readonly float[] scratch;
    private readonly int scratchCapacity;
    private double blockGain = 1.0;

    public Limiter(double sampleRate, int channels = 2, float ceilingDB = -1, double lookaheadSeconds = 0.005,
                   double releaseSeconds = 0.1, int maxBlockFrames = 4096)
    {
        SampleRate = sampleRate;
        Channels = Math.Min(Math.Max(channels, 1), 2);
        Ceiling = Decibels.ToLinear(ceilingDB);
        LookaheadFrames = Math.Max((int)Rounding.Nearest(sampleRate * lookaheadSeconds), 1);
        releaseCoefficient = 1 - Math.Exp(-1 / (releaseSeconds * sampleRate));
        attackSlope = 1f / LookaheadFrames;
        delay = new float[LookaheadFrames * 2];
        dequeCapacity = LookaheadFrames + 2;
        dequeValue = new float[dequeCapacity];
        Array.Fill(dequeValue, 1f);
        dequeIndex = new long[dequeCapacity];
        box = new float[LookaheadFrames];
        Array.Fill(box, 1f);
        boxSum = LookaheadFrames;
        cleanRun = LookaheadFrames;
        scratchCapacity = Math.Max(maxBlockFrames, 64);
        scratch = new float[scratchCapacity];
        Array.Fill(scratch, 1f);
    }

    /// <summary>Il ritardo di <see cref="Process"/> in campioni.</summary>
    public int LatencyFrames => LookaheadFrames;

    /// <summary>
    /// Il guadagno a cui è arrivato il modo senza ritardo (1 = nessuna riduzione). Si può leggere a fine brano e
    /// rimettere nel limitatore del brano che segue, così la riduzione continua da dov'era invece di ripartire da zero.
    /// Solo dal thread che elabora.
    /// </summary>
    public double HeldGain
    {
        get => blockGain;
        set => blockGain = double.IsFinite(value) ? Math.Min(Math.Max(value, 0), 1) : 1;
    }

    public void Reset()
    {
        Array.Clear(delay);
        Array.Fill(box, 1f);
        delayIndex = 0;
        envelope = 1;
        dequeHead = 0;
        dequeCount = 0;
        sampleCounter = 0;
        boxIndex = 0;
        boxSum = LookaheadFrames;
        cleanRun = LookaheadFrames;
        blockGain = 1;
        GainReductionDB = 0;
    }

    // Con ritardo

    /// <summary>
    /// Limita sul posto. L'uscita è l'entrata di <see cref="LookaheadFrames"/> campioni fa. <paramref name="ceilingScale"/>,
    /// se c'è, dà per ogni campione la parte del tetto disponibile (da 0 a 1): serve quando due brani si sovrappongono e
    /// il tetto va diviso fra i due.
    /// </summary>
    public void Process(Span<float> left, Span<float> right, int frames, int stride = 1, ReadOnlySpan<float> ceilingScale = default)
    {
        var d = LookaheadFrames;
        var window = d + 1;
        var stereo = !right.IsEmpty;
        var scaled = !ceilingScale.IsEmpty;
        var index = 0;
        float lastGain = 1;
        for (var i = 0; i < frames; i++)
        {
            var l = left[index];
            var r = stereo ? right[index] : 0;
            var peak = MathF.Max(MathF.Abs(l), MathF.Abs(r));
            var limit = scaled ? Ceiling * ceilingScale[i] : Ceiling;
            var need = (IsEnabled && peak > limit) ? limit / peak : 1f;

            // Rilascio: il guadagno risale piano verso uno, ma scende subito se serve.
            var risen = envelope + (1 - envelope) * releaseCoefficient;
            // Arrivato a un decimillesimo da uno chiude il conto: il salto che resta sta 80 dB sotto il segnale.
            if (risen > 0.9999) risen = 1;
            if (need < risen) risen = need;
            envelope = risen;
            var env = (float)risen;

            // Minimo sugli ultimi d+1 valori, con una coda che resta ordinata: costo medio costante.
            while (dequeCount > 0)
            {
                var last = (dequeHead + dequeCount - 1) % dequeCapacity;
                if (dequeValue[last] >= env) dequeCount--; else break;
            }
            var slot = (dequeHead + dequeCount) % dequeCapacity;
            dequeValue[slot] = env;
            dequeIndex[slot] = sampleCounter;
            dequeCount++;
            if (dequeIndex[dequeHead] <= sampleCounter - window)
            {
                dequeHead = (dequeHead + 1) % dequeCapacity;
                dequeCount--;
            }
            var held = dequeValue[dequeHead];
            sampleCounter++;

            // Media sugli ultimi d valori del minimo: è la discesa in linea retta che arriva giusta sul picco.
            boxSum += (double)held - box[boxIndex];
            box[boxIndex] = held;
            boxIndex = boxIndex + 1 == d ? 0 : boxIndex + 1;
            float gain;
            if (held >= 1)
            {
                cleanRun++;
                if (cleanRun >= d)
                {
                    // Tutta la finestra è a uno: guadagno esattamente uno, e via l'errore accumulato nella somma.
                    cleanRun = d;
                    boxSum = d;
                    gain = 1;
                }
                else
                {
                    gain = (float)(boxSum / d);
                }
            }
            else
            {
                cleanRun = 0;
                gain = (float)(boxSum / d);
            }
            if (gain > 1) gain = 1;
            lastGain = gain;

            var delayedLeft = delay[delayIndex];
            delay[delayIndex] = l;
            left[index] = gain == 1 ? delayedLeft : Math.Min(Math.Max(delayedLeft * gain, -Ceiling), Ceiling);
            if (stereo)
            {
                var delayedRight = delay[d + delayIndex];
                delay[d + delayIndex] = r;
                right[index] = gain == 1 ? delayedRight : Math.Min(Math.Max(delayedRight * gain, -Ceiling), Ceiling);
            }
            delayIndex = delayIndex + 1 == d ? 0 : delayIndex + 1;
            index += stride;
        }
        GainReductionDB = lastGain < 1 ? -Decibels.FromLinear(lastGain) : 0;
    }

    // Senza ritardo

    /// <summary>Limita sul posto senza ritardare. Blocchi più lunghi della capienza vengono spezzati. Per <paramref name="ceilingScale"/> vedi <see cref="Process"/>.</summary>
    public void ProcessWithoutLatency(Span<float> left, Span<float> right, int frames, int stride = 1, ReadOnlySpan<float> ceilingScale = default)
    {
        var offset = 0;
        while (offset < frames)
        {
            var n = Math.Min(scratchCapacity, frames - offset);
            var r = right.IsEmpty ? default : right[(offset * stride)..];
            var scale = ceilingScale.IsEmpty ? default : ceilingScale[offset..];
            LimitBlock(left[(offset * stride)..], r, stride, n, scale);
            offset += n;
        }
    }

    private void LimitBlock(Span<float> left, Span<float> right, int stride, int n, ReadOnlySpan<float> ceilingScale)
    {
        var stereo = !right.IsEmpty;
        var scaled = !ceilingScale.IsEmpty;
        // Primo giro: di quanto bisognerebbe abbassare ogni campione.
        var over = false;
        var index = 0;
        if (IsEnabled)
        {
            for (var i = 0; i < n; i++)
            {
                var peak = MathF.Max(MathF.Abs(left[index]), stereo ? MathF.Abs(right[index]) : 0);
                var limit = scaled ? Ceiling * ceilingScale[i] : Ceiling;
                if (peak > limit)
                {
                    scratch[i] = limit / peak;
                    over = true;
                }
                else
                {
                    scratch[i] = 1;
                }
                index += stride;
            }
        }
        if (!over && blockGain >= 1)
        {
            GainReductionDB = 0;
            return;
        }
        if (!over) Array.Fill(scratch, 1f, 0, n);

        // All'indietro: prima di ogni picco il guadagno scende in linea retta invece di cadere di colpo.
        if (over && n > 1)
        {
            var next = scratch[n - 1];
            for (var i = n - 2; i >= 0; i--)
            {
                var limit = next + attackSlope;
                if (scratch[i] > limit) scratch[i] = limit;
                next = scratch[i];
            }
        }

        // In avanti: dopo il picco il guadagno risale piano.
        var gain = blockGain;
        index = 0;
        for (var i = 0; i < n; i++)
        {
            gain += (1 - gain) * releaseCoefficient;
            if (gain > 0.9999) gain = 1;
            if (scratch[i] < gain) gain = scratch[i];
            if (gain < 1)
            {
                var g = (float)gain;
                left[index] = Math.Min(Math.Max(left[index] * g, -Ceiling), Ceiling);
                if (stereo) right[index] = Math.Min(Math.Max(right[index] * g, -Ceiling), Ceiling);
            }
            index += stride;
        }
        blockGain = gain;
        GainReductionDB = gain < 1 ? -Decibels.FromLinear((float)gain) : 0;
    }
}
