// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/FadeCurve.swift.
using System.Text.Json.Serialization;

namespace PlayerWeb;

/// <summary>La forma di una dissolvenza.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<FadeCurve>))]
public enum FadeCurve
{
    /// <summary>Il guadagno cambia in linea retta: va bene per abbassare o alzare un brano solo.</summary>
    [JsonStringEnumMemberName("linear")] Linear,
    /// <summary>La potenza cambia in linea retta: due brani che si incrociano tengono insieme lo stesso volume.</summary>
    [JsonStringEnumMemberName("equalPower")] EqualPower,
}

public static class FadeCurves
{
    public static readonly IReadOnlyList<FadeCurve> All = [FadeCurve.Linear, FadeCurve.EqualPower];

    /// <summary>Il guadagno a <paramref name="progress"/> (da 0 a 1) andando da <paramref name="from"/> a <paramref name="to"/>.</summary>
    public static double Gain(this FadeCurve curve, double from, double to, double progress)
    {
        var p = Math.Min(1, Math.Max(0, double.IsFinite(progress) ? progress : 1));
        switch (curve)
        {
            case FadeCurve.EqualPower:
                // si interpola la potenza: da uno a zero esce il coseno, da zero a uno il seno, e i due quadrati fanno sempre uno
                var s = Math.Sin(p * Math.PI / 2);
                var weight = s * s;
                return Math.Sqrt(from * from * (1 - weight) + to * to * weight);
            default:
                return from + (to - from) * p;
        }
    }
}

/// <summary>
/// Una dissolvenza in corso su una piastra: da dove, verso dove, in quanto tempo, e quanto ne è già passato.
/// Il tempo avanza solo quando glielo si dice, così una pausa la ferma dov'è.
/// </summary>
public struct GainRamp : IEquatable<GainRamp>
{
    public double From { get; }
    public double To { get; }
    public double Duration { get; }
    public FadeCurve Curve { get; }
    public double Elapsed { get; private set; }

    public GainRamp(double from, double to, double duration, FadeCurve curve)
    {
        From = Math.Min(1, Math.Max(0, from)); To = Math.Min(1, Math.Max(0, to));
        Duration = Math.Max(0, duration); Curve = curve; Elapsed = 0;
    }

    public readonly bool IsDone => Elapsed >= Duration;
    public readonly double Progress => Duration <= 0 ? 1 : Math.Min(1, Elapsed / Duration);
    public readonly double Value => Curve.Gain(From, To, Progress);

    /// <summary>Fa passare <paramref name="seconds"/> e dice il guadagno a quel punto.</summary>
    public double Advance(double seconds)
    {
        Elapsed = Math.Min(Duration, Elapsed + Math.Max(0, seconds));
        return Value;
    }

    public readonly bool Equals(GainRamp other) =>
        From == other.From && To == other.To && Duration == other.Duration && Curve == other.Curve && Elapsed == other.Elapsed;

    public override readonly bool Equals(object? obj) => obj is GainRamp other && Equals(other);
    public override readonly int GetHashCode() => HashCode.Combine(From, To, Duration, Curve, Elapsed);
}
