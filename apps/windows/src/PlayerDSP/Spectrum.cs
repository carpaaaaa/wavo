// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Spectrum.swift.
using System.Numerics;

namespace PlayerDSP;

/// <summary>Trasformata di Fourier veloce a base 2. Le tabelle si fanno una volta, i conti sono sul posto.</summary>
public sealed class FFT
{
    public int Size { get; }
    private readonly int stages;
    private readonly float[] cosTable;
    private readonly float[] sinTable;
    private readonly int[] reversed;

    /// <summary><paramref name="size"/> deve essere una potenza di due.</summary>
    public FFT(int size)
    {
        if (size < 2 || (size & (size - 1)) != 0) throw new ArgumentException("la misura deve essere una potenza di due", nameof(size));
        Size = size;
        stages = BitOperations.TrailingZeroCount(size);
        cosTable = new float[size / 2];
        sinTable = new float[size / 2];
        reversed = new int[size];
        for (var i = 0; i < size / 2; i++)
        {
            var angle = -2 * Math.PI * i / size;
            cosTable[i] = (float)Math.Cos(angle);
            sinTable[i] = (float)Math.Sin(angle);
        }
        for (var i = 0; i < size; i++)
        {
            var r = 0;
            var v = i;
            for (var s = 0; s < stages; s++)
            {
                r = (r << 1) | (v & 1);
                v >>= 1;
            }
            reversed[i] = r;
        }
    }

    /// <summary>Trasforma sul posto: <paramref name="real"/> e <paramref name="imag"/> hanno <see cref="Size"/> elementi.</summary>
    public void Forward(Span<float> real, Span<float> imag)
    {
        for (var i = 0; i < Size; i++)
        {
            var j = reversed[i];
            if (j > i)
            {
                (real[i], real[j]) = (real[j], real[i]);
                (imag[i], imag[j]) = (imag[j], imag[i]);
            }
        }
        var half = 1;
        while (half < Size)
        {
            var stride = Size / (half * 2);
            var start = 0;
            while (start < Size)
            {
                var k = 0;
                for (var j = start; j < start + half; j++)
                {
                    var wr = cosTable[k];
                    var wi = sinTable[k];
                    var xr = real[j + half] * wr - imag[j + half] * wi;
                    var xi = real[j + half] * wi + imag[j + half] * wr;
                    real[j + half] = real[j] - xr;
                    imag[j + half] = imag[j] - xi;
                    real[j] += xr;
                    imag[j] += xi;
                    k += stride;
                }
                start += half * 2;
            }
            half *= 2;
        }
    }
}

/// <summary>
/// Lo spettro per l'interfaccia: poche bande distribuite in modo logaritmico, in dBFS.
/// Si usa fuori dal thread audio, su una fotografia degli ultimi campioni.
/// </summary>
public sealed class SpectrumAnalyzer
{
    public int FftSize { get; }
    public int BandCount { get; }
    public double SampleRate { get; }
    /// <summary>La frequenza centrale di ogni banda.</summary>
    public IReadOnlyList<double> BandFrequencies { get; }

    private readonly FFT fft;
    private readonly float[] window;
    private readonly float[] real;
    private readonly float[] imag;
    private readonly float[] power;
    private readonly double[] bandLow;    // in numero di riga, con la virgola
    private readonly double[] bandHigh;
    private readonly float scale;

    public SpectrumAnalyzer(double sampleRate, int fftSize = 1024, int bandCount = 32, double lowestFrequency = 30,
                            double highestFrequency = 18_000)
    {
        FftSize = fftSize;
        BandCount = bandCount;
        SampleRate = sampleRate;
        fft = new FFT(fftSize);
        window = new float[fftSize];
        real = new float[fftSize];
        imag = new float[fftSize];
        power = new float[fftSize / 2 + 1];
        bandLow = new double[bandCount];
        bandHigh = new double[bandCount];
        float sum = 0;
        for (var i = 0; i < fftSize; i++)
        {
            // Finestra di Hann: senza, una nota sporcherebbe tutte le bande.
            window[i] = (float)(0.5 - 0.5 * Math.Cos(2 * Math.PI * i / fftSize));
            sum += window[i];
        }
        // Con questa scala un seno a fondo scala legge 0 dB.
        scale = 2 / sum;
        var top = Math.Min(highestFrequency, sampleRate / 2 * 0.98);
        var low = Math.Min(lowestFrequency, top / 2);
        var ratio = Math.Pow(top / low, 1.0 / bandCount);
        var centers = new double[bandCount];
        var binWidth = sampleRate / fftSize;
        for (var b = 0; b < bandCount; b++)
        {
            var f0 = low * Math.Pow(ratio, b);
            var f1 = f0 * ratio;
            centers[b] = Math.Sqrt(f0 * f1);
            bandLow[b] = f0 / binWidth;
            bandHigh[b] = f1 / binWidth;
        }
        BandFrequencies = centers;
    }

    /// <summary>Analizza <see cref="FftSize"/> campioni e scrive <see cref="BandCount"/> valori in dBFS.</summary>
    public void Analyze(ReadOnlySpan<float> samples, Span<float> bands)
    {
        for (var i = 0; i < FftSize; i++)
        {
            real[i] = samples[i] * window[i];
            imag[i] = 0;
        }
        fft.Forward(real, imag);
        var half = FftSize / 2;
        for (var i = 0; i <= half; i++)
        {
            var re = real[i] * scale;
            var im = imag[i] * scale;
            power[i] = re * re + im * im;
        }
        for (var b = 0; b < BandCount; b++)
        {
            var lo = bandLow[b];
            var hi = bandHigh[b];
            float value = 0;
            var first = (int)Math.Ceiling(lo);
            var last = (int)Math.Floor(hi);
            if (first <= last)
            {
                // La banda contiene delle righe: vale la più forte.
                for (var i = Math.Max(first, 0); i <= Math.Min(last, half); i++) value = MathF.Max(value, power[i]);
            }
            // In basso le bande sono più strette di una riga: si legge fra le due righe vicine.
            var center = (lo + hi) / 2;
            var i0 = Math.Min(Math.Max((int)Math.Floor(center), 0), half);
            var i1 = Math.Min(i0 + 1, half);
            var t = (float)(center - i0);
            value = MathF.Max(value, power[i0] * (1 - t) + power[i1] * t);
            bands[b] = value > 1e-16f ? MathF.Max(10 * MathF.Log10(value), Decibels.Floor) : Decibels.Floor;
        }
    }

    /// <summary>Comodità per le prove e per chi ha un array.</summary>
    public float[] Analyze(float[] samples)
    {
        if (samples.Length < FftSize) throw new ArgumentException("servono almeno FftSize campioni", nameof(samples));
        var output = new float[BandCount];
        Analyze(samples, output);
        return output;
    }
}
