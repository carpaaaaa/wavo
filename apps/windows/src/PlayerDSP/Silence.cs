// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Silence.swift.
namespace PlayerDSP;

/// <summary>
/// Trova il silenzio in testa e in coda a un brano: tutto quello che resta sotto la soglia (di serie -60 dBFS).
/// Serve a decidere se e quanto accorciare gli stacchi fra un brano e il successivo.
/// </summary>
public struct SilenceDetector
{
    public readonly float Threshold;
    /// <summary>Campioni passati in tutto.</summary>
    public long TotalFrames { get; private set; }
    private long firstLoud;
    private long lastLoud;

    public SilenceDetector() : this(-60) { }

    public SilenceDetector(float thresholdDB)
    {
        Threshold = Decibels.ToLinear(thresholdDB);
        TotalFrames = 0;
        firstLoud = -1;
        lastLoud = -1;
    }

    public void Reset()
    {
        TotalFrames = 0;
        firstLoud = -1;
        lastLoud = -1;
    }

    /// <summary>Guarda un pezzo di audio. <paramref name="right"/> vuoto per il mono.</summary>
    public void Process(ReadOnlySpan<float> left, ReadOnlySpan<float> right, int frames, int stride = 1)
    {
        var index = 0;
        var stereo = !right.IsEmpty;
        for (var i = 0; i < frames; i++)
        {
            var a = MathF.Max(MathF.Abs(left[index]), stereo ? MathF.Abs(right[index]) : 0);
            index += stride;
            if (a > Threshold)
            {
                var position = TotalFrames + i;
                if (firstLoud < 0) firstLoud = position;
                lastLoud = position;
            }
        }
        TotalFrames += frames;
    }

    /// <summary>Vero se non c'è stato nessun campione sopra la soglia.</summary>
    public readonly bool IsAllSilent => firstLoud < 0;

    /// <summary>Quanti campioni di silenzio prima del primo suono (tutti, se non c'è suono).</summary>
    public readonly long LeadingFrames => firstLoud < 0 ? TotalFrames : firstLoud;

    /// <summary>Quanti campioni di silenzio dopo l'ultimo suono (zero se non c'è suono: non c'è niente da tagliare due volte).</summary>
    public readonly long TrailingFrames => lastLoud < 0 ? 0 : TotalFrames - 1 - lastLoud;

    /// <summary>Silenzio in testa a un buffer, in campioni.</summary>
    public static int LeadingSilence(ReadOnlySpan<float> left, ReadOnlySpan<float> right, int frames, int stride = 1,
                                     float thresholdDB = -60)
    {
        var t = Decibels.ToLinear(thresholdDB);
        var stereo = !right.IsEmpty;
        var index = 0;
        for (var i = 0; i < frames; i++)
        {
            if (MathF.Max(MathF.Abs(left[index]), stereo ? MathF.Abs(right[index]) : 0) > t) return i;
            index += stride;
        }
        return frames;
    }

    /// <summary>Silenzio in coda a un buffer, in campioni.</summary>
    public static int TrailingSilence(ReadOnlySpan<float> left, ReadOnlySpan<float> right, int frames, int stride = 1,
                                      float thresholdDB = -60)
    {
        var t = Decibels.ToLinear(thresholdDB);
        var stereo = !right.IsEmpty;
        for (var i = frames - 1; i >= 0; i--)
        {
            if (MathF.Max(MathF.Abs(left[i * stride]), stereo ? MathF.Abs(right[i * stride]) : 0) > t) return frames - 1 - i;
        }
        return frames;
    }
}
