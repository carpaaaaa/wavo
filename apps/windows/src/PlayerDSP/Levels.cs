// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Levels.swift.
namespace PlayerDSP;

/// <summary>Picco e livello medio di un canale, in dBFS.</summary>
public readonly record struct ChannelLevel(float PeakDB, float RmsDB)
{
    public static readonly ChannelLevel Silent = new(Decibels.Floor, Decibels.Floor);
}

/// <summary>I livelli dei due canali da mostrare nell'interfaccia.</summary>
public readonly record struct Levels(ChannelLevel Left, ChannelLevel Right)
{
    public static readonly Levels Silent = new(ChannelLevel.Silent, ChannelLevel.Silent);
}

/// <summary>
/// Misuratore di un canale con la balistica di uno strumento vero:
/// il picco sale subito e scende a velocità fissa, il livello medio segue con una costante di tempo.
/// </summary>
public struct LevelMeter
{
    private readonly float peakDecay;       // fattore per campione
    private readonly float rmsCoefficient;
    public float Peak { get; private set; }
    public float MeanSquare { get; private set; }

    /// <param name="peakFallDBPerSecond">Quanto in fretta scende la lancetta del picco.</param>
    /// <param name="rmsSeconds">Costante di tempo del livello medio.</param>
    public LevelMeter(double sampleRate, double peakFallDBPerSecond = 20, double rmsSeconds = 0.3)
    {
        peakDecay = (float)Math.Pow(10, -peakFallDBPerSecond / 20 / sampleRate);
        rmsCoefficient = (float)(1 - Math.Exp(-1 / (rmsSeconds * sampleRate)));
        Peak = 0;
        MeanSquare = 0;
    }

    public void Reset()
    {
        Peak = 0;
        MeanSquare = 0;
    }

    public void Process(ReadOnlySpan<float> samples, int count, int stride = 1)
    {
        var p = Peak;
        var ms = MeanSquare;
        var index = 0;
        for (var i = 0; i < count; i++)
        {
            var x = samples[index];
            index += stride;
            var a = MathF.Abs(x);
            p = MathF.Max(a, p * peakDecay);
            ms += (x * x - ms) * rmsCoefficient;
        }
        // Sotto questa soglia è silenzio: si azzera per non trascinare numeri minuscoli.
        Peak = p < 1e-9f ? 0 : p;
        MeanSquare = ms < 1e-18f ? 0 : ms;
    }

    /// <summary>Fa passare del tempo senza audio (pausa): le lancette scendono lo stesso.</summary>
    public void Decay(int frames)
    {
        if (frames <= 0) return;
        Peak *= MathF.Pow(peakDecay, frames);
        MeanSquare *= MathF.Pow(1 - rmsCoefficient, frames);
        if (Peak < 1e-9f) Peak = 0;
        if (MeanSquare < 1e-18f) MeanSquare = 0;
    }

    public readonly ChannelLevel Level => new(Decibels.FromLinear(Peak), Decibels.FromLinear(MathF.Sqrt(MeanSquare)));
}
