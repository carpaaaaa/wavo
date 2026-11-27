// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Loudness.swift.
using System.Runtime.CompilerServices;

namespace PlayerDSP;

/// <summary>
/// La pesatura K di ITU-R BS.1770: uno scaffale che alza gli alti e un passa alto che toglie i bassi profondi.
/// I due filtri si ricavano dai prototipi analogici, così valgono a qualunque frequenza di campionamento (la norma dà i
/// numeri solo per 48 kHz).
/// </summary>
public static class KWeighting
{
    public const double ShelfFrequency = 1681.974450955533;
    public const double ShelfGainDB = 3.999843853973347;
    public const double ShelfQ = 0.7071752369554196;
    public const double HighPassFrequency = 38.13547087602444;
    public const double HighPassQ = 0.5003270373238773;

    /// <summary>Lo scaffale alto ("pre filtro").</summary>
    public static BiquadCoefficients Shelf(double sampleRate)
    {
        var k = Math.Tan(Math.PI * ShelfFrequency / sampleRate);
        var vh = Math.Pow(10, ShelfGainDB / 20);
        var vb = Math.Pow(vh, 0.4996667741545416);
        var a0 = 1 + k / ShelfQ + k * k;
        return new((vh + vb * k / ShelfQ + k * k) / a0,
                   2 * (k * k - vh) / a0,
                   (vh - vb * k / ShelfQ + k * k) / a0,
                   2 * (k * k - 1) / a0,
                   (1 - k / ShelfQ + k * k) / a0);
    }

    /// <summary>
    /// Il passa alto ("filtro RLB"). La norma a 48 kHz lascia il numeratore a 1, -2, 1 senza dividerlo: il filtro
    /// guadagna un filo (+0,04 dB) in banda passante. Alle altre frequenze si tiene lo stesso guadagno, così la misura
    /// non cambia di qualche centesimo solo perché il file ha un altro campionamento.
    /// </summary>
    public static BiquadCoefficients HighPass(double sampleRate)
    {
        var k = Math.Tan(Math.PI * HighPassFrequency / sampleRate);
        var a0 = 1 + k / HighPassQ + k * k;
        var k48 = Math.Tan(Math.PI * HighPassFrequency / 48_000);
        var g = (1 + k48 / HighPassQ + k48 * k48) / a0;
        return new(g, -2 * g, g, 2 * (k * k - 1) / a0, (1 - k / HighPassQ + k * k) / a0);
    }

    /// <summary>La risposta dei due filtri in cascata, in dB.</summary>
    public static double ResponseDB(double frequency, double sampleRate) =>
        Shelf(sampleRate).FrequencyResponse(frequency, sampleRate) + HighPass(sampleRate).FrequencyResponse(frequency, sampleRate);
}

/// <summary>
/// Stima del picco vero: ricostruisce il segnale a quattro volte la frequenza di campionamento e guarda il massimo,
/// perché fra due campioni l'onda può salire più dei campioni stessi.
/// </summary>
public struct TruePeakMeter
{
    internal const int Phases = 4;
    internal const int TapsPerPhase = 12;

    [InlineArray(TapsPerPhase)]
    private struct History
    {
        private float element0;
    }

    /// <summary>I coefficienti per fase, calcolati una volta: seno cardinale con finestra di Kaiser.</summary>
    internal static readonly float[] Table = MakeTable();

    private static float[] MakeTable()
    {
        const int total = Phases * TapsPerPhase;
        var center = (total - 1) / 2.0;
        const double beta = 7.0;
        static double Bessel(double x)
        {
            double sum = 1.0, term = 1.0;
            for (var k = 1; k < 40; k++)
            {
                term *= (x / 2) / k;
                sum += term * term;
            }
            return sum;
        }
        var h = new double[total];
        for (var n = 0; n < total; n++)
        {
            var t = (n - center) / Phases;
            var sinc = Math.Abs(t) < 1e-12 ? 1 : Math.Sin(Math.PI * t) / (Math.PI * t);
            var r = (n - center) / center;
            h[n] = sinc * Bessel(beta * Math.Sqrt(1 - r * r)) / Bessel(beta);
        }
        var output = new float[total];
        for (var p = 0; p < Phases; p++)
        {
            var sum = 0.0;
            for (var k = 0; k < TapsPerPhase; k++) sum += h[p + k * Phases];
            // Ogni fase ha guadagno uno in continua: un segnale costante resta costante.
            for (var k = 0; k < TapsPerPhase; k++) output[p * TapsPerPhase + k] = (float)(h[p + k * Phases] / sum);
        }
        return output;
    }

    private History history;
    private int cursor;
    /// <summary>Il massimo dei campioni così come sono.</summary>
    public float SamplePeak { get; private set; }
    /// <summary>Il massimo del segnale ricostruito (mai sotto <see cref="SamplePeak"/>).</summary>
    public float TruePeak { get; private set; }

    public TruePeakMeter() { }

    public void Reset()
    {
        this = new TruePeakMeter();
    }

    public void Process(ReadOnlySpan<float> samples, int count, int stride = 1)
    {
        var table = Table;
        Span<float> h = history;
        const int taps = TapsPerPhase;
        var index = 0;
        var peak = SamplePeak;
        var tp = TruePeak;
        var pos = cursor;
        for (var s = 0; s < count; s++)
        {
            var x = samples[index];
            index += stride;
            h[pos] = x;
            pos = pos + 1 == taps ? 0 : pos + 1;
            var a = MathF.Abs(x);
            if (a > peak) peak = a;
            for (var p = 0; p < Phases; p++)
            {
                float acc = 0;
                var j = pos;
                // Il campione più vecchio va col coefficiente più avanti: è una convoluzione.
                for (var k = 0; k < taps; k++)
                {
                    acc += h[j] * table[p * taps + (taps - 1 - k)];
                    j = j + 1 == taps ? 0 : j + 1;
                }
                var v = MathF.Abs(acc);
                if (v > tp) tp = v;
            }
        }
        SamplePeak = peak;
        TruePeak = MathF.Max(tp, peak);
        cursor = pos;
    }
}

/// <summary>
/// Misuratore di volume percepito secondo ITU-R BS.1770-4 / EBU R128.
///
/// Riceve l'audio a pezzi, in qualunque misura; tiene blocchi di 400 ms sovrapposti al 75 %, scarta quelli sotto
/// -70 LUFS e poi quelli più di 10 LU sotto la media, e rende il volume integrato. Dà anche il valore momentaneo
/// (400 ms), quello a breve termine (3 s), il picco dei campioni e il picco vero. Non alloca memoria mentre misura:
/// i blocchi finiscono in un istogramma a passi di 0,1 LU.
/// </summary>
public sealed class LoudnessMeter
{
    public double SampleRate { get; }
    public int Channels { get; }
    /// <summary>Un file mono suona da tutte e due le casse: con questo acceso conta come due canali uguali.</summary>
    public bool DualMono { get; }

    private Biquad shelf;
    private Biquad highPass;
    private TruePeakMeter peakLeft = new();
    private TruePeakMeter peakRight = new();

    private readonly int stepFrames;          // 100 ms
    private int stepFill;
    private double stepEnergy;                // somma dei quadrati pesati nel passo corrente
    private readonly double[] recent = new double[30];   // energia media degli ultimi 30 passi (3 s)
    private int recentCount;
    private int recentCursor;

    private const int HistogramBins = 800;   // da -70 a +10 LUFS
    private const double BinWidth = 0.1;
    private readonly uint[] binCount = new uint[HistogramBins];
    private readonly double[] binEnergy = new double[HistogramBins];

    public double Momentary { get; private set; } = double.NegativeInfinity;
    public double ShortTerm { get; private set; } = double.NegativeInfinity;
    /// <summary>Quanti campioni sono passati.</summary>
    public long FramesProcessed { get; private set; }

    public const double AbsoluteGate = -70.0;
    public const double RelativeGate = -10.0;

    public LoudnessMeter(double sampleRate, int channels, bool dualMono = true)
    {
        SampleRate = sampleRate;
        Channels = Math.Min(Math.Max(channels, 1), 2);
        DualMono = dualMono;
        shelf = new Biquad(KWeighting.Shelf(sampleRate));
        highPass = new Biquad(KWeighting.HighPass(sampleRate));
        stepFrames = Math.Max((int)Rounding.Nearest(sampleRate * 0.1), 1);
    }

    public void Reset()
    {
        shelf.Reset();
        highPass.Reset();
        peakLeft = new TruePeakMeter();
        peakRight = new TruePeakMeter();
        stepFill = 0;
        stepEnergy = 0;
        recentCount = 0;
        recentCursor = 0;
        Array.Clear(recent);
        Array.Clear(binCount);
        Array.Clear(binEnergy);
        Momentary = double.NegativeInfinity;
        ShortTerm = double.NegativeInfinity;
        FramesProcessed = 0;
    }

    /// <summary>Misura un pezzo di audio. <paramref name="right"/> vuoto per il mono; <paramref name="stride"/> è il passo.</summary>
    public void Process(ReadOnlySpan<float> left, ReadOnlySpan<float> right, int frames, int stride = 1)
    {
        if (frames <= 0) return;
        var stereo = !right.IsEmpty;
        peakLeft.Process(left, frames, stride);
        if (stereo) peakRight.Process(right, frames, stride);
        var monoWeight = (!stereo && DualMono) ? 2.0 : 1.0;
        var index = 0;
        for (var i = 0; i < frames; i++)
        {
            var l = highPass.Step(shelf.Step(left[index], 0), 0);
            var energy = l * l * monoWeight;
            if (stereo)
            {
                var r = highPass.Step(shelf.Step(right[index], 1), 1);
                energy += r * r;
            }
            index += stride;
            stepEnergy += energy;
            stepFill++;
            if (stepFill == stepFrames) CloseStep();
        }
        FramesProcessed += frames;
    }

    /// <summary>Lo stesso per un buffer intrecciato (sinistra, destra, sinistra, destra…).</summary>
    public void ProcessInterleaved(ReadOnlySpan<float> interleaved, int frames)
    {
        if (Channels == 1) Process(interleaved, default, frames, 1);
        else Process(interleaved, interleaved[1..], frames, 2);
    }

    /// <summary>Il volume integrato in LUFS. Meno infinito se niente ha superato la soglia (silenzio).</summary>
    public double Integrated
    {
        get
        {
            var count = 0.0;
            var sum = 0.0;
            for (var i = 0; i < HistogramBins; i++)
            {
                if (binCount[i] == 0) continue;
                count += binCount[i];
                sum += binEnergy[i];
            }
            if (!(count > 0)) return double.NegativeInfinity;
            var relative = Loudness(sum / count) + RelativeGate;
            var gatedCount = 0.0;
            var gatedSum = 0.0;
            for (var i = 0; i < HistogramBins; i++)
            {
                if (binCount[i] == 0) continue;
                // Un cassetto sta dentro o fuori tutto intero: decide il suo volume medio.
                if (Loudness(binEnergy[i] / binCount[i]) > relative)
                {
                    gatedCount += binCount[i];
                    gatedSum += binEnergy[i];
                }
            }
            if (!(gatedCount > 0)) return double.NegativeInfinity;
            return Loudness(gatedSum / gatedCount);
        }
    }

    /// <summary>Il picco dei campioni in dBFS.</summary>
    public double SamplePeakDB => Decibels.FromLinear(MathF.Max(peakLeft.SamplePeak, peakRight.SamplePeak));

    /// <summary>Il picco vero stimato in dBTP.</summary>
    public double TruePeakDB => Decibels.FromLinear(MathF.Max(peakLeft.TruePeak, peakRight.TruePeak));

    /// <summary>Da energia media pesata a LUFS.</summary>
    public static double Loudness(double energy) => energy > 1e-30 ? -0.691 + 10 * Math.Log10(energy) : double.NegativeInfinity;

    private void CloseStep()
    {
        recent[recentCursor] = stepEnergy / stepFrames;
        recentCursor = recentCursor + 1 == 30 ? 0 : recentCursor + 1;
        recentCount = Math.Min(recentCount + 1, 30);
        stepEnergy = 0;
        stepFill = 0;

        if (recentCount >= 4)
        {
            // Blocco da 400 ms: gli ultimi quattro passi. Ne nasce uno ogni 100 ms, cioè sovrapposti al 75 %.
            var block = 0.0;
            for (var k = 1; k <= 4; k++) block += recent[(recentCursor - k + 30) % 30];
            block /= 4;
            Momentary = Loudness(block);
            if (Momentary > AbsoluteGate)
            {
                var bin = Math.Min(Math.Max((int)((Momentary - AbsoluteGate) / BinWidth), 0), HistogramBins - 1);
                binCount[bin]++;
                binEnergy[bin] += block;
            }
        }
        var longSum = 0.0;
        for (var k = 0; k < recentCount; k++) longSum += recent[k];
        ShortTerm = recentCount >= 4 ? Loudness(longSum / recentCount) : double.NegativeInfinity;
    }
}
