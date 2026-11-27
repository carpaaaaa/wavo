// Traduzione di Packages/PlayerAudio/Tests/PlayerDSPTests/Support.swift.
namespace PlayerDSP.Tests;

/// <summary>Scatola per condividere un valore fra due thread nelle prove. Col lucchetto: qui non c'è niente in tempo reale.</summary>
sealed class Box<T>(T value)
{
    private readonly Lock gate = new();
    private T stored = value;

    public T Value
    {
        get { lock (gate) return stored; }
        set { lock (gate) stored = value; }
    }
}

delegate void StereoBlock(Span<float> left, Span<float> right, int frames, long position);
delegate void MonoBlock(Span<float> samples, int frames, long position);

/// <summary>Rumore ripetibile: stesso seme, stessi numeri.</summary>
struct Noise(ulong seed = 0x9E37_79B9_7F4A_7C15)
{
    private ulong state = seed;

    public Noise() : this(0x9E37_79B9_7F4A_7C15) { }

    public float Next()
    {
        state = unchecked(state * 6364136223846793005UL + 1442695040888963407UL);
        return (float)unchecked((int)(uint)(state >> 32)) / (float)int.MaxValue;
    }

    public float[] Samples(int count, float amplitude = 1)
    {
        var output = new float[count];
        for (var i = 0; i < count; i++) output[i] = Next() * amplitude;
        return output;
    }
}

static class Aiuti
{
    /// <summary>Un seno: <paramref name="amplitude"/> è il picco.</summary>
    public static float[] Sine(double frequency, double amplitude, double sampleRate, int frames, double phase = 0)
    {
        var output = new float[frames];
        for (var i = 0; i < frames; i++) output[i] = (float)(amplitude * Math.Sin(2 * Math.PI * frequency * i / sampleRate + phase));
        return output;
    }

    public static double ToDecibels(double linear) => 20 * Math.Log10(Math.Max(linear, 1e-30));

    public static double Rms(ReadOnlySpan<float> x)
    {
        if (x.IsEmpty) return 0;
        var sum = 0.0;
        foreach (var v in x) sum += (double)v * v;
        return Math.Sqrt(sum / x.Length);
    }

    public static float Peak(ReadOnlySpan<float> x)
    {
        float p = 0;
        foreach (var v in x) p = MathF.Max(p, MathF.Abs(v));
        return p;
    }

    /// <summary>L'ampiezza della componente a <paramref name="frequency"/> in un tratto (correlazione con seno e coseno).</summary>
    public static double Amplitude(ReadOnlySpan<float> x, double frequency, double sampleRate)
    {
        double re = 0, im = 0;
        for (var i = 0; i < x.Length; i++)
        {
            var a = 2 * Math.PI * frequency * i / sampleRate;
            re += x[i] * Math.Cos(a);
            im += x[i] * Math.Sin(a);
        }
        return 2 * Math.Sqrt(re * re + im * im) / x.Length;
    }

    /// <summary>Il salto più grande fra due campioni vicini.</summary>
    public static float LargestStep(ReadOnlySpan<float> x)
    {
        float worst = 0;
        for (var i = 1; i < x.Length; i++) worst = MathF.Max(worst, MathF.Abs(x[i] - x[i - 1]));
        return worst;
    }

    public static bool All(ReadOnlySpan<float> x, Func<float, bool> condition)
    {
        foreach (var v in x) if (!condition(v)) return false;
        return true;
    }

    public static float[] Concat(params float[][] parts) => parts.SelectMany(p => p).ToArray();

    public static float[] Repeat(float value, int count)
    {
        var output = new float[count];
        Array.Fill(output, value);
        return output;
    }

    /// <summary>Fa passare due canali a blocchi dentro <paramref name="body"/> (sinistra, destra, campioni, posizione del primo).</summary>
    public static void RunStereo(float[] left, float[] right, int block, StereoBlock body)
    {
        var total = Math.Min(left.Length, right.Length);
        var offset = 0;
        while (offset < total)
        {
            var n = Math.Min(block, total - offset);
            body(left.AsSpan(offset), right.AsSpan(offset), n, offset);
            offset += n;
        }
    }

    public static void RunStereo(float[] left, float[] right, StereoBlock body) => RunStereo(left, right, 512, body);

    /// <summary>Lo stesso per un canale solo.</summary>
    public static void RunMono(float[] samples, int block, MonoBlock body)
    {
        var offset = 0;
        while (offset < samples.Length)
        {
            var n = Math.Min(block, samples.Length - offset);
            body(samples.AsSpan(offset), n, offset);
            offset += n;
        }
    }

    public static void RunMono(float[] samples, MonoBlock body) => RunMono(samples, 512, body);
}
