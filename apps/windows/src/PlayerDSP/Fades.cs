// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Fades.swift.
namespace PlayerDSP;

/// <summary>La forma di una dissolvenza.</summary>
public enum FadeCurve : byte
{
    /// <summary>Ampiezza in linea retta: giusta per i tagli brevi contro i clic.</summary>
    Linear = 0,
    /// <summary>Seno e coseno: mentre uno scende e l'altro sale la potenza totale resta costante.</summary>
    EqualPower = 1,
}

public static class FadeCurveExtensions
{
    /// <summary>Il guadagno di chi entra, con <paramref name="t"/> da 0 a 1.</summary>
    public static float GainIn(this FadeCurve curve, double t)
    {
        var x = Math.Min(Math.Max(t, 0), 1);
        return curve == FadeCurve.Linear ? (float)x : (float)Math.Sin(x * Math.PI / 2);
    }

    /// <summary>Il guadagno di chi esce, con <paramref name="t"/> da 0 a 1.</summary>
    public static float GainOut(this FadeCurve curve, double t)
    {
        var x = Math.Min(Math.Max(t, 0), 1);
        return curve == FadeCurve.Linear ? (float)(1 - x) : (float)Math.Cos(x * Math.PI / 2);
    }
}

/// <summary>Un tratto di dissolvenza sulla linea del tempo del brano, in campioni. Lunghezza zero: nessuna dissolvenza.</summary>
public readonly struct FadeSegment : IEquatable<FadeSegment>
{
    public long Start { get; }
    public long Length { get; }
    public FadeCurve Curve { get; }

    public FadeSegment(long start, long length, FadeCurve curve = FadeCurve.EqualPower)
    {
        Start = start;
        Length = Math.Max(length, 0);
        Curve = curve;
    }

    public static readonly FadeSegment None = new(0, 0);

    public bool Equals(FadeSegment other) => Start == other.Start && Length == other.Length && Curve == other.Curve;
    public override bool Equals(object? obj) => obj is FadeSegment other && Equals(other);
    public override int GetHashCode() => HashCode.Combine(Start, Length, Curve);
    public static bool operator ==(FadeSegment a, FadeSegment b) => a.Equals(b);
    public static bool operator !=(FadeSegment a, FadeSegment b) => !a.Equals(b);
    public override string ToString() => $"FadeSegment(start: {Start}, length: {Length}, curve: {Curve})";
}

/// <summary>
/// L'inviluppo di un brano: un'entrata e un'uscita, valutate campione per campione sulla sua posizione.
/// Essendo legato alla posizione e non all'orologio, non fa clic e non dipende da quando arriva l'audio.
/// </summary>
public struct FadeEnvelope : IEquatable<FadeEnvelope>
{
    /// <summary>Prima di <c>Start</c> è muto, dopo <c>Start + Length</c> è pieno.</summary>
    public FadeSegment FadeIn;
    /// <summary>Prima di <c>Start</c> è pieno, dopo <c>Start + Length</c> è muto.</summary>
    public FadeSegment FadeOut;

    public FadeEnvelope() : this(FadeSegment.None, FadeSegment.None) { }

    public FadeEnvelope(FadeSegment fadeIn, FadeSegment fadeOut)
    {
        FadeIn = fadeIn;
        FadeOut = fadeOut;
    }

    public static FadeEnvelope WithFadeIn(FadeSegment fadeIn) => new(fadeIn, FadeSegment.None);
    public static FadeEnvelope WithFadeOut(FadeSegment fadeOut) => new(FadeSegment.None, fadeOut);

    public static readonly FadeEnvelope Unity = new();

    /// <summary>Il guadagno alla posizione data.</summary>
    public readonly float Gain(long position)
    {
        float g = 1;
        if (FadeIn.Length > 0)
        {
            if (position < FadeIn.Start) return 0;
            if (position < FadeIn.Start + FadeIn.Length)
                g = FadeIn.Curve.GainIn((double)(position - FadeIn.Start) / FadeIn.Length);
        }
        if (FadeOut.Length > 0)
        {
            if (position >= FadeOut.Start + FadeOut.Length) return 0;
            if (position >= FadeOut.Start)
                g *= FadeOut.Curve.GainOut((double)(position - FadeOut.Start) / FadeOut.Length);
        }
        return g;
    }

    /// <summary>Vero se in tutto il tratto il guadagno è uno: non c'è niente da moltiplicare.</summary>
    public readonly bool IsUnity(long position, int count)
    {
        var end = position + count;
        var inDone = FadeIn.Length == 0 || position >= FadeIn.Start + FadeIn.Length;
        var outFar = FadeOut.Length == 0 || end <= FadeOut.Start;
        return inDone && outFar;
    }

    /// <summary>
    /// La parte del tetto che spetta a questo brano mentre si sovrappone a un altro, da 0 a 1.
    ///
    /// Durante una dissolvenza i brani sono due e ognuno ha il suo limitatore, che non vede la somma. Se ognuno si
    /// tiene sotto <c>tetto × g / (g + g dell'altro)</c>, la somma non supera mai il tetto, nemmeno se i due segnali
    /// sono identici e in fase. Con le curve a potenza costante a metà dissolvenza vuol dire 3 dB di margine in più per
    /// ciascuno. Fuori dalle dissolvenze vale uno: il tetto è tutto suo.
    /// </summary>
    public readonly float OverlapShare(long position)
    {
        float share = 1;
        if (FadeIn.Length > 0)
        {
            if (position < FadeIn.Start) return 0;
            if (position < FadeIn.Start + FadeIn.Length)
            {
                var t = (double)(position - FadeIn.Start) / FadeIn.Length;
                float mine = FadeIn.Curve.GainIn(t), other = FadeIn.Curve.GainOut(t);
                share = mine / (mine + other);
            }
        }
        if (FadeOut.Length > 0)
        {
            if (position >= FadeOut.Start + FadeOut.Length) return 0;
            if (position >= FadeOut.Start)
            {
                var t = (double)(position - FadeOut.Start) / FadeOut.Length;
                float mine = FadeOut.Curve.GainOut(t), other = FadeOut.Curve.GainIn(t);
                share *= mine / (mine + other);
            }
        }
        return share;
    }

    /// <summary>Applica l'inviluppo sul posto a un tratto che comincia a <paramref name="position"/>.</summary>
    public readonly void Apply(Span<float> left, Span<float> right, int frames, long position, int stride = 1)
    {
        if (IsUnity(position, frames)) return;
        var stereo = !right.IsEmpty;
        var index = 0;
        for (var i = 0; i < frames; i++)
        {
            var g = Gain(position + i);
            if (g != 1)
            {
                left[index] *= g;
                if (stereo) right[index] *= g;
            }
            index += stride;
        }
    }

    public readonly bool Equals(FadeEnvelope other) => FadeIn == other.FadeIn && FadeOut == other.FadeOut;
    public override readonly bool Equals(object? obj) => obj is FadeEnvelope other && Equals(other);
    public override readonly int GetHashCode() => HashCode.Combine(FadeIn, FadeOut);
    public static bool operator ==(FadeEnvelope a, FadeEnvelope b) => a.Equals(b);
    public static bool operator !=(FadeEnvelope a, FadeEnvelope b) => !a.Equals(b);
    public override readonly string ToString() => $"FadeEnvelope(fadeIn: {FadeIn}, fadeOut: {FadeOut})";
}

/// <summary>
/// Una rampa breve (di serie 10 ms) per togliere i clic quando l'audio parte o si ferma di colpo:
/// pausa, ripresa, salto nel brano.
/// </summary>
public struct AntiClickRamp
{
    public readonly int RampFrames;
    private float level;
    private float target;
    private readonly float step;

    public AntiClickRamp(double sampleRate, double seconds = 0.010)
    {
        RampFrames = Math.Max((int)Rounding.Nearest(sampleRate * seconds), 1);
        step = 1f / RampFrames;
        level = 1;
        target = 1;
    }

    /// <summary>Vero se la rampa è ferma a volume pieno: niente da fare.</summary>
    public readonly bool IsIdle => level == 1 && target == 1;
    public readonly float CurrentLevel => level;

    /// <summary>Riparte da zero e sale.</summary>
    public void FadeIn() { level = 0; target = 1; }
    /// <summary>Scende fino a zero da dove si trova.</summary>
    public void FadeOut() { target = 0; }
    /// <summary>Salta a un livello senza rampa.</summary>
    public void Snap(float value) { level = value; target = value; }

    public void Process(Span<float> left, Span<float> right, int frames, int stride = 1)
    {
        if (IsIdle) return;
        var stereo = !right.IsEmpty;
        var index = 0;
        var l = level;
        for (var i = 0; i < frames; i++)
        {
            if (l < target) l = MathF.Min(l + step, target); else if (l > target) l = MathF.Max(l - step, target);
            if (l != 1)
            {
                left[index] *= l;
                if (stereo) right[index] *= l;
            }
            index += stride;
        }
        level = l;
    }

    /// <summary>Sfuma verso zero la coda di un tratto che finisce qui (gli ultimi <see cref="RampFrames"/> campioni, o meno).</summary>
    public readonly void FadeOutTail(Span<float> left, Span<float> right, int frames, int stride = 1)
    {
        var n = Math.Min(frames, RampFrames);
        if (n <= 0) return;
        var stereo = !right.IsEmpty;
        var index = (frames - n) * stride;
        for (var i = 0; i < n; i++)
        {
            var g = (float)(n - 1 - i) / n;
            left[index] *= g;
            if (stereo) right[index] *= g;
            index += stride;
        }
    }
}
