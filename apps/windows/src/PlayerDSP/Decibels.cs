// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Decibels.swift.
namespace PlayerDSP;

/// <summary>Conversioni fra decibel e ampiezza lineare.</summary>
public static class Decibels
{
    /// <summary>Sotto questo valore il silenzio è silenzio: evita meno infinito nei conti e nelle interfacce.</summary>
    public const float Floor = -160f;

    public static float ToLinear(float dB) => MathF.Pow(10f, dB / 20f);
    public static double ToLinear(double dB) => Math.Pow(10, dB / 20);

    public static float FromLinear(float value) => value > 1e-8f ? MathF.Max(20f * MathF.Log10(value), Floor) : Floor;

    public static double FromLinear(double value) => value > 1e-8 ? Math.Max(20 * Math.Log10(value), Floor) : Floor;
}

/// <summary>
/// L'arrotondamento di Swift: a metà strada si va lontano dallo zero (220,5 diventa 221). Quello di serie di .NET va
/// al pari più vicino e cambierebbe di un campione finestre e ritardi.
/// </summary>
public static class Rounding
{
    public static double Nearest(double value) => Math.Round(value, MidpointRounding.AwayFromZero);
}
