// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Biquad.swift.
namespace PlayerDSP;

/// <summary>
/// I cinque coefficienti di un filtro del secondo ordine, già divisi per a0.
/// Le formule sono quelle del ricettario di Robert Bristow-Johnson (Audio EQ Cookbook).
/// </summary>
public readonly record struct BiquadCoefficients(double B0, double B1, double B2, double A1, double A2)
{
    public const double ButterworthQ = 0.7071067811865476;

    /// <summary>Il filtro che non fa niente.</summary>
    public static readonly BiquadCoefficients Identity = new(1, 0, 0, 0, 0);

    /// <summary>Campana: alza o abbassa intorno a <paramref name="frequency"/>.</summary>
    public static BiquadCoefficients Peaking(double frequency, double gainDB, double q, double sampleRate)
    {
        var a = Math.Pow(10, gainDB / 40);
        var w0 = 2 * Math.PI * frequency / sampleRate;
        var cosW = Math.Cos(w0);
        var alpha = Math.Sin(w0) / (2 * q);
        var a0 = 1 + alpha / a;
        return new((1 + alpha * a) / a0, (-2 * cosW) / a0, (1 - alpha * a) / a0, (-2 * cosW) / a0, (1 - alpha / a) / a0);
    }

    /// <summary>Scaffale basso: il guadagno pieno sta sotto <paramref name="frequency"/>, lì è a metà strada (in dB).</summary>
    public static BiquadCoefficients LowShelf(double frequency, double gainDB, double sampleRate, double q = ButterworthQ)
    {
        var a = Math.Pow(10, gainDB / 40);
        var w0 = 2 * Math.PI * frequency / sampleRate;
        var cosW = Math.Cos(w0);
        var beta = 2 * Math.Sqrt(a) * Math.Sin(w0) / (2 * q);
        var a0 = (a + 1) + (a - 1) * cosW + beta;
        return new(a * ((a + 1) - (a - 1) * cosW + beta) / a0,
                   2 * a * ((a - 1) - (a + 1) * cosW) / a0,
                   a * ((a + 1) - (a - 1) * cosW - beta) / a0,
                   -2 * ((a - 1) + (a + 1) * cosW) / a0,
                   ((a + 1) + (a - 1) * cosW - beta) / a0);
    }

    /// <summary>Scaffale alto: il guadagno pieno sta sopra <paramref name="frequency"/>.</summary>
    public static BiquadCoefficients HighShelf(double frequency, double gainDB, double sampleRate, double q = ButterworthQ)
    {
        var a = Math.Pow(10, gainDB / 40);
        var w0 = 2 * Math.PI * frequency / sampleRate;
        var cosW = Math.Cos(w0);
        var beta = 2 * Math.Sqrt(a) * Math.Sin(w0) / (2 * q);
        var a0 = (a + 1) - (a - 1) * cosW + beta;
        return new(a * ((a + 1) + (a - 1) * cosW + beta) / a0,
                   -2 * a * ((a - 1) + (a + 1) * cosW) / a0,
                   a * ((a + 1) + (a - 1) * cosW - beta) / a0,
                   2 * ((a - 1) - (a + 1) * cosW) / a0,
                   ((a + 1) - (a - 1) * cosW - beta) / a0);
    }

    /// <summary>Passa basso.</summary>
    public static BiquadCoefficients LowPass(double frequency, double sampleRate, double q = ButterworthQ)
    {
        var w0 = 2 * Math.PI * frequency / sampleRate;
        var cosW = Math.Cos(w0);
        var alpha = Math.Sin(w0) / (2 * q);
        var a0 = 1 + alpha;
        return new((1 - cosW) / 2 / a0, (1 - cosW) / a0, (1 - cosW) / 2 / a0, (-2 * cosW) / a0, (1 - alpha) / a0);
    }

    /// <summary>Passa alto.</summary>
    public static BiquadCoefficients HighPass(double frequency, double sampleRate, double q = ButterworthQ)
    {
        var w0 = 2 * Math.PI * frequency / sampleRate;
        var cosW = Math.Cos(w0);
        var alpha = Math.Sin(w0) / (2 * q);
        var a0 = 1 + alpha;
        return new((1 + cosW) / 2 / a0, -(1 + cosW) / a0, (1 + cosW) / 2 / a0, (-2 * cosW) / a0, (1 - alpha) / a0);
    }

    /// <summary>
    /// Il quadrato del modulo della risposta, dato <c>phi = sin²(w/2)</c>. Questa forma non perde cifre alle frequenze
    /// basse, dove quella coi coseni sottrae numeri quasi uguali.
    /// </summary>
    public double MagnitudeSquared(double phi)
    {
        var num = (B0 + B1 + B2) * (B0 + B1 + B2) - 4 * (B0 * B1 + 4 * B0 * B2 + B1 * B2) * phi + 16 * B0 * B2 * phi * phi;
        var den = (1 + A1 + A2) * (1 + A1 + A2) - 4 * (A1 + 4 * A2 + A1 * A2) * phi + 16 * A2 * phi * phi;
        return den > 0 ? Math.Max(num, 0) / den : 0;
    }

    /// <summary>Il modulo della risposta in dB a una frequenza. Serve alle prove e a disegnare la curva.</summary>
    public double FrequencyResponse(double frequency, double sampleRate)
    {
        var s = Math.Sin(Math.PI * frequency / sampleRate);
        var m = MagnitudeSquared(s * s);
        return m > 1e-30 ? 10 * Math.Log10(m) : -300;
    }
}

/// <summary>
/// Un filtro del secondo ordine in forma diretta II trasposta, con lo stato di due canali.
/// I conti sono in doppia precisione: a 31 Hz e 192 kHz la singola non basta.
/// </summary>
public struct Biquad
{
    public BiquadCoefficients Coefficients;
    private double z1L, z1R, z2L, z2R;

    public Biquad() : this(BiquadCoefficients.Identity) { }

    public Biquad(BiquadCoefficients coefficients)
    {
        Coefficients = coefficients;
        z1L = z1R = z2L = z2R = 0;
    }

    public void Reset()
    {
        z1L = z1R = z2L = z2R = 0;
    }

    /// <summary>Filtra sul posto <paramref name="count"/> campioni di un canale (0 o 1); <paramref name="stride"/> è il passo.</summary>
    public void Process(Span<float> samples, int count, int stride = 1, int channel = 0)
    {
        var c = Coefficients;
        var s1 = channel == 0 ? z1L : z1R;
        var s2 = channel == 0 ? z2L : z2R;
        var index = 0;
        for (var i = 0; i < count; i++)
        {
            double x = samples[index];
            var y = c.B0 * x + s1;
            s1 = c.B1 * x - c.A1 * y + s2;
            s2 = c.B2 * x - c.A2 * y;
            samples[index] = (float)y;
            index += stride;
        }
        if (channel == 0) { z1L = s1; z2L = s2; } else { z1R = s1; z2R = s2; }
    }

    /// <summary>Un campione alla volta, in doppia precisione (lo usa il misuratore di volume).</summary>
    public double Step(double x, int channel)
    {
        var c = Coefficients;
        if (channel == 0)
        {
            var y = c.B0 * x + z1L;
            z1L = c.B1 * x - c.A1 * y + z2L;
            z2L = c.B2 * x - c.A2 * y;
            return y;
        }
        else
        {
            var y = c.B0 * x + z1R;
            z1R = c.B1 * x - c.A1 * y + z2R;
            z2R = c.B2 * x - c.A2 * y;
            return y;
        }
    }
}
