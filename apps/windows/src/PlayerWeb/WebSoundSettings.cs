// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebSoundSettings.swift.
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PlayerWeb;

/// <summary>
/// Come deve suonare una piastra: l'app ci copia sopra le sue impostazioni dell'audio.
///
/// Con la strada «solo volume» conta solo <see cref="NormalizationGainDb"/>, e solo per abbassare. Con il grafo
/// (la strada di serie su Windows) valgono tutti: equalizzatore, preamplificatore, limitatore e mono.
/// </summary>
public sealed record WebSoundSettings
{
    [JsonPropertyName("eqEnabled")] public bool EqEnabled { get; init; }
    /// <summary>Dieci guadagni in dB, uno per banda di <see cref="WebEqualizer.Frequencies"/>, fra -12 e +12.</summary>
    [JsonPropertyName("gains")] public IReadOnlyList<double> Gains { get; init; } = new double[WebEqualizer.BandCount];
    /// <summary>Il preamplificatore scelto a mano, in dB. A questo si somma quello automatico contro la distorsione.</summary>
    [JsonPropertyName("preampDB")] public double PreampDb { get; init; }
    /// <summary>Il guadagno che porta il brano al volume percepito voluto, in dB.</summary>
    [JsonPropertyName("normalizationGainDB")] public double NormalizationGainDb { get; init; }
    [JsonPropertyName("limiterEnabled")] public bool LimiterEnabled { get; init; } = true;
    [JsonPropertyName("mono")] public bool Mono { get; init; }

    /// <summary>I dieci guadagni come vanno davvero al grafo: sempre dieci, sempre dentro il limite.</summary>
    [JsonIgnore]
    public double[] ClampedGains
    {
        get
        {
            var result = new double[WebEqualizer.BandCount];
            for (var i = 0; i < result.Length; i++)
            {
                var g = i < Gains.Count ? Gains[i] : 0;
                result[i] = double.IsFinite(g) ? Math.Min(WebEqualizer.LimitDb, Math.Max(-WebEqualizer.LimitDb, g)) : 0;
            }
            return result;
        }
    }

    /// <summary>Il preamplificatore automatico: quanto abbassare perché la curva, nel suo punto più alto, non superi zero dB.</summary>
    [JsonIgnore] public double AutoPreampDb => EqEnabled ? WebEqualizer.AutoPreampDb(ClampedGains) : 0;

    /// <summary>Il messaggio unico che va alla pagina.</summary>
    [JsonIgnore]
    public WebSoundMessage Message => new(
        Eq: EqEnabled, Gains: ClampedGains, PreampDb: EqEnabled ? PreampDb + AutoPreampDb : 0,
        NormalizationGainDb: double.IsFinite(NormalizationGainDb) ? NormalizationGainDb : 0,
        Limiter: LimiterEnabled, Mono: Mono);

    public bool Equals(WebSoundSettings? other) =>
        other is not null && EqEnabled == other.EqEnabled && Gains.SequenceEqual(other.Gains) && PreampDb == other.PreampDb &&
        NormalizationGainDb == other.NormalizationGainDb && LimiterEnabled == other.LimiterEnabled && Mono == other.Mono;

    public override int GetHashCode() => HashCode.Combine(EqEnabled, PreampDb, NormalizationGainDb, LimiterEnabled, Mono);
}

/// <summary>Quello che <c>sound.js</c> riceve: i parametri già pronti, col preamplificatore automatico già sommato.</summary>
public sealed record WebSoundMessage(
    [property: JsonPropertyName("eq")] bool Eq,
    [property: JsonPropertyName("gains")] IReadOnlyList<double> Gains,
    [property: JsonPropertyName("preampDB")] double PreampDb,
    [property: JsonPropertyName("normalizationGainDB")] double NormalizationGainDb,
    [property: JsonPropertyName("limiter")] bool Limiter,
    [property: JsonPropertyName("mono")] bool Mono)
{
    /// <summary>Il testo JSON, con le chiavi in ordine: uguale a ogni chiamata, così si può confrontare.</summary>
    public string Json()
    {
        // un numero che non è un numero non si scrive in JSON: come in Swift, il messaggio resta vuoto
        if (!double.IsFinite(PreampDb) || !double.IsFinite(NormalizationGainDb) || Gains.Any(g => !double.IsFinite(g))) return "{}";
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream))
        {
            w.WriteStartObject();
            w.WriteBoolean("eq", Eq);
            w.WriteStartArray("gains");
            foreach (var g in Gains) w.WriteNumberValue(g);
            w.WriteEndArray();
            w.WriteBoolean("limiter", Limiter);
            w.WriteBoolean("mono", Mono);
            w.WriteNumber("normalizationGainDB", NormalizationGainDb);
            w.WriteNumber("preampDB", PreampDb);
            w.WriteEndObject();
        }
        return Encoding.UTF8.GetString(stream.ToArray());
    }

    public bool Equals(WebSoundMessage? other) =>
        other is not null && Eq == other.Eq && Gains.SequenceEqual(other.Gains) && PreampDb == other.PreampDb &&
        NormalizationGainDb == other.NormalizationGainDb && Limiter == other.Limiter && Mono == other.Mono;

    public override int GetHashCode() => HashCode.Combine(Eq, PreampDb, NormalizationGainDb, Limiter, Mono);
}

/// <summary>
/// L'equalizzatore a dieci bande di <c>spec/eq-presets.json</c>, in numeri: serve per calcolare qui, senza la pagina,
/// quanto la curva sale e quindi di quanto abbassare prima.
/// </summary>
public static class WebEqualizer
{
    public static readonly IReadOnlyList<double> Frequencies = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
    public const double Q = 1.414;
    public const double LimitDb = 12.0;
    public const int BandCount = 10;

    internal enum Kind { LowShelf, Peaking, HighShelf }

    internal static Kind KindOf(int band) => band == 0 ? Kind.LowShelf : (band == BandCount - 1 ? Kind.HighShelf : Kind.Peaking);

    /// <summary>Il guadagno in dB di una banda sola a una frequenza: le stesse formule dei filtri di Web Audio.</summary>
    internal static double BandResponseDb(Kind kind, double center, double gainDb, double frequency, double sampleRate)
    {
        if (gainDb == 0) return 0;
        var a = Math.Pow(10, gainDb / 40);
        var w0 = 2 * Math.PI * center / sampleRate;
        var cosw = Math.Cos(w0);
        var sinw = Math.Sin(w0);
        double b0, b1, b2, a0, a1, a2;
        switch (kind)
        {
            case Kind.Peaking:
            {
                var alpha = sinw / (2 * Q);
                b0 = 1 + alpha * a; b1 = -2 * cosw; b2 = 1 - alpha * a;
                a0 = 1 + alpha / a; a1 = -2 * cosw; a2 = 1 - alpha / a;
                break;
            }
            case Kind.LowShelf:
            {
                // pendenza uno: lo scaffale di Web Audio non usa Q
                var k = 2 * (sinw / 2 * Math.Sqrt(2.0)) * Math.Sqrt(a);
                b0 = a * ((a + 1) - (a - 1) * cosw + k); b1 = 2 * a * ((a - 1) - (a + 1) * cosw); b2 = a * ((a + 1) - (a - 1) * cosw - k);
                a0 = (a + 1) + (a - 1) * cosw + k; a1 = -2 * ((a - 1) + (a + 1) * cosw); a2 = (a + 1) + (a - 1) * cosw - k;
                break;
            }
            default:
            {
                var k = 2 * (sinw / 2 * Math.Sqrt(2.0)) * Math.Sqrt(a);
                b0 = a * ((a + 1) + (a - 1) * cosw + k); b1 = -2 * a * ((a - 1) + (a + 1) * cosw); b2 = a * ((a + 1) + (a - 1) * cosw - k);
                a0 = (a + 1) - (a - 1) * cosw + k; a1 = 2 * ((a - 1) - (a + 1) * cosw); a2 = (a + 1) - (a - 1) * cosw - k;
                break;
            }
        }
        var w = 2 * Math.PI * frequency / sampleRate;
        var c1 = Math.Cos(w);
        var c2 = Math.Cos(2 * w);
        var top = b0 * b0 + b1 * b1 + b2 * b2 + 2 * (b0 * b1 + b1 * b2) * c1 + 2 * b0 * b2 * c2;
        var bottom = a0 * a0 + a1 * a1 + a2 * a2 + 2 * (a0 * a1 + a1 * a2) * c1 + 2 * a0 * a2 * c2;
        if (!(top > 0) || !(bottom > 0)) return 0;
        return 10 * Math.Log10(top / bottom);
    }

    /// <summary>Il guadagno in dB di tutta la curva a una frequenza.</summary>
    public static double ResponseDb(IReadOnlyList<double> gains, double frequency, double sampleRate = 48_000)
    {
        var total = 0.0;
        for (var i = 0; i < Math.Min(BandCount, gains.Count); i++)
            total += BandResponseDb(KindOf(i), Frequencies[i], gains[i], frequency, sampleRate);
        return total;
    }

    /// <summary>Il punto più alto della curva fra 20 Hz e 20 kHz, in dB (mai sotto zero).</summary>
    public static double PeakDb(IReadOnlyList<double> gains, double sampleRate = 48_000)
    {
        var peak = 0.0;
        const int steps = 240;
        for (var i = 0; i <= steps; i++)
        {
            var f = 20 * Math.Pow(1000, (double)i / steps);
            if (!(f < sampleRate / 2)) break;
            peak = Math.Max(peak, ResponseDb(gains, f, sampleRate));
        }
        return peak;
    }

    /// <summary>Di quanto abbassare prima dell'equalizzatore perché le bande alzate non distorcano: l'opposto del punto più alto.</summary>
    public static double AutoPreampDb(IReadOnlyList<double> gains, double sampleRate = 48_000)
    {
        var peak = PeakDb(gains, sampleRate);
        return peak > 0 ? -peak : 0;
    }
}
