// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/EQModel.swift.
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace PlayerDSP;

/// <summary>Le dieci bande dell'equalizzatore, uguali su ogni piattaforma (vedi il file condiviso dei preset).</summary>
public static class EQBands
{
    public const int Count = 10;
    public static readonly IReadOnlyList<double> Frequencies = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
    /// <summary>Ogni cursore va da -12 a +12 dB.</summary>
    public const float GainLimitDB = 12;
    /// <summary>Le otto bande di mezzo sono campane larghe un'ottava.</summary>
    public const double PeakingQ = 1.414;
    /// <summary>La prima e l'ultima sono scaffali con pendenza 1 (Q 0,707): la curva non fa gobbe.</summary>
    public const double ShelfQ = 0.7071067811865476;
    /// <summary>Una banda sopra questa parte della frequenza di campionamento non si può disegnare bene: resta spenta.</summary>
    public const double BypassRatio = 0.45;

    public static bool IsActive(int band, double sampleRate) => Frequencies[band] <= BypassRatio * sampleRate;

    /// <summary>I coefficienti di una banda a un certo guadagno.</summary>
    public static BiquadCoefficients Coefficients(int band, double gainDB, double sampleRate)
    {
        if (!IsActive(band, sampleRate)) return BiquadCoefficients.Identity;
        var f = Frequencies[band];
        if (band == 0) return BiquadCoefficients.LowShelf(f, gainDB, sampleRate, ShelfQ);
        if (band == Count - 1) return BiquadCoefficients.HighShelf(f, gainDB, sampleRate, ShelfQ);
        return BiquadCoefficients.Peaking(f, gainDB, PeakingQ, sampleRate);
    }

    internal static float Clamp(float gain) => float.IsFinite(gain) ? Math.Min(Math.Max(gain, -GainLimitDB), GainLimitDB) : 0;
}

/// <summary>
/// Le impostazioni dell'equalizzatore come le salva l'app. I campi JSON sono quelli di Swift; quelli che mancano
/// prendono il valore di serie e i limiti valgono anche in lettura.
/// </summary>
public sealed record EQSettings
{
    private readonly float[] gains = new float[EQBands.Count];
    private readonly float preampDB;

    [JsonPropertyName("enabled")] public bool Enabled { get; init; }

    /// <summary>Dieci guadagni in dB, uno per banda: sempre dieci, sempre dentro i limiti.</summary>
    [JsonPropertyName("gains")]
    public IReadOnlyList<float> Gains { get => gains; init => gains = Normalized(value); }

    /// <summary>Guadagno generale prima dei filtri, in dB (da -24 a +12).</summary>
    [JsonPropertyName("preampDB")]
    public float PreampDB { get => preampDB; init => preampDB = float.IsFinite(value) ? Math.Min(Math.Max(value, -24), 12) : 0; }

    /// <summary>"Evita la distorsione": abbassa da solo il guadagno generale di quanto la curva intera sale sopra lo zero.</summary>
    [JsonPropertyName("autoPreamp")] public bool AutoPreamp { get; init; } = true;

    public EQSettings() { }

    public EQSettings(bool enabled, IEnumerable<float>? gains = null, float preampDB = 0, bool autoPreamp = true)
    {
        Enabled = enabled;
        Gains = gains?.ToArray() ?? [];
        PreampDB = preampDB;
        AutoPreamp = autoPreamp;
    }

    public static readonly EQSettings Flat = new();

    /// <summary>Vero se la curva non cambia niente.</summary>
    [JsonIgnore] public bool IsFlat => !Enabled || (gains.All(g => g == 0) && preampDB == 0);

    /// <summary>Le stesse impostazioni con i guadagni di un preset.</summary>
    public EQSettings Applying(EQPreset preset) => this with { Gains = preset.Gains, Enabled = true };

    internal static float[] Normalized(IEnumerable<float>? values)
    {
        var output = new float[EQBands.Count];
        if (values is null) return output;
        var i = 0;
        foreach (var v in values)
        {
            if (i >= EQBands.Count) break;
            output[i++] = EQBands.Clamp(v);
        }
        return output;
    }

    public bool Equals(EQSettings? other) =>
        other is not null && Enabled == other.Enabled && gains.AsSpan().SequenceEqual(other.gains) &&
        preampDB.Equals(other.preampDB) && AutoPreamp == other.AutoPreamp;

    public override int GetHashCode()
    {
        var hash = new HashCode();
        hash.Add(Enabled);
        foreach (var g in gains) hash.Add(g);
        hash.Add(preampDB);
        hash.Add(AutoPreamp);
        return hash.ToHashCode();
    }

    public override string ToString() =>
        $"EQSettings(enabled: {Enabled}, gains: [{string.Join(", ", gains)}], preampDB: {preampDB}, autoPreamp: {AutoPreamp})";
}

/// <summary>Una curva pronta, con il suo nome nelle lingue dell'app.</summary>
public sealed record EQPreset
{
    public string Id { get; init; }
    /// <summary>Il nome per lingua (<c>it</c>, <c>en</c>…).</summary>
    public IReadOnlyDictionary<string, string> Names { get; init; }
    public IReadOnlyList<float> Gains { get; init; }

    public EQPreset(string id, IReadOnlyDictionary<string, string> names, IEnumerable<float> gains)
    {
        Id = id;
        Names = new Dictionary<string, string>(names);
        Gains = EQSettings.Normalized(gains);
    }

    /// <summary>Il nome nella lingua chiesta, poi in inglese, poi l'identificativo.</summary>
    public string Name(string language)
    {
        if (Names.TryGetValue(language, out var name)) return name;
        if (Names.TryGetValue("en", out var english)) return english;
        return Names.Values.OrderBy(v => v, StringComparer.Ordinal).FirstOrDefault() ?? Id;
    }

    public bool Equals(EQPreset? other) =>
        other is not null && Id == other.Id && Gains.SequenceEqual(other.Gains) &&
        Names.Count == other.Names.Count && Names.All(p => other.Names.TryGetValue(p.Key, out var v) && v == p.Value);

    public override int GetHashCode() => HashCode.Combine(Id, Names.Count);
}

/// <summary>I preset del file condiviso, letti dalla copia incorporata nella libreria (collegata a <c>spec/eq-presets.json</c>).</summary>
public static class EQPresetLibrary
{
    public enum LoadErrorKind { MissingResource, Malformed }

    public sealed class LoadError(LoadErrorKind kind) : Exception(kind == LoadErrorKind.MissingResource ? "missing resource" : "malformed")
    {
        public LoadErrorKind Kind { get; } = kind;
    }

    /// <summary>Il nome della risorsa incorporata.</summary>
    public const string ResourceName = "PlayerDSP.eq-presets.json";

    /// <summary>Apre la copia incorporata, se c'è.</summary>
    public static Stream? OpenBundledFile() => typeof(EQPresetLibrary).Assembly.GetManifestResourceStream(ResourceName);

    private static readonly Lazy<IReadOnlyList<EQPreset>> Loaded = new(() =>
    {
        try { return Load(); } catch { return []; }
    });

    /// <summary>Tutti i preset, nell'ordine del file. Vuoto solo se la risorsa manca o è rotta.</summary>
    public static IReadOnlyList<EQPreset> All => Loaded.Value;

    public static EQPreset? Preset(string id) => All.FirstOrDefault(p => p.Id == id);

    public static IReadOnlyList<EQPreset> Load()
    {
        using var stream = OpenBundledFile() ?? throw new LoadError(LoadErrorKind.MissingResource);
        using var memory = new MemoryStream();
        stream.CopyTo(memory);
        return Parse(memory.ToArray());
    }

    /// <summary>Legge il formato del file condiviso: <c>preset</c> è una lista di oggetti con <c>id</c>, <c>db</c> e un nome per lingua.</summary>
    public static IReadOnlyList<EQPreset> Parse(byte[] data)
    {
        JsonDocument document;
        try { document = JsonDocument.Parse(data); }
        catch (JsonException) { throw new LoadError(LoadErrorKind.Malformed); }
        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("preset", out var list) || list.ValueKind != JsonValueKind.Array)
                throw new LoadError(LoadErrorKind.Malformed);
            var output = new List<EQPreset>();
            foreach (var entry in list.EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.Object ||
                    !entry.TryGetProperty("id", out var id) || id.ValueKind != JsonValueKind.String ||
                    !entry.TryGetProperty("db", out var db) || db.ValueKind != JsonValueKind.Array || db.GetArrayLength() != EQBands.Count)
                    throw new LoadError(LoadErrorKind.Malformed);
                var gains = new List<float>();
                foreach (var value in db.EnumerateArray())
                {
                    if (value.ValueKind != JsonValueKind.Number) throw new LoadError(LoadErrorKind.Malformed);
                    gains.Add((float)value.GetDouble());
                }
                var names = new Dictionary<string, string>();
                foreach (var property in entry.EnumerateObject())
                {
                    if (property.Name is "id" or "db") continue;
                    if (property.Value.ValueKind == JsonValueKind.String) names[property.Name] = property.Value.GetString()!;
                }
                output.Add(new EQPreset(id.GetString()!, names, gains));
            }
            return output;
        }
    }
}

/// <summary>I conti sulla curva dell'equalizzatore che non stanno nel percorso audio: disegno e guadagno automatico.</summary>
public static class EQDesign
{
    /// <summary>La risposta di tutte le bande insieme, in dB, a una frequenza (senza il guadagno generale).</summary>
    public static double CombinedResponseDB(IReadOnlyList<float> gains, double frequency, double sampleRate)
    {
        var g = EQSettings.Normalized(gains);
        var s = Math.Sin(Math.PI * Math.Min(frequency, sampleRate / 2) / sampleRate);
        var total = 0.0;
        for (var band = 0; band < EQBands.Count; band++)
        {
            if (g[band] == 0 || !EQBands.IsActive(band, sampleRate)) continue;
            var m = EQBands.Coefficients(band, g[band], sampleRate).MagnitudeSquared(s * s);
            total += m > 1e-30 ? 10 * Math.Log10(m) : -300;
        }
        return total;
    }

    /// <summary>Il punto più alto della curva intera, in dB. Guarda da 0 Hz fino a Nyquist su una griglia fitta.</summary>
    public static double PeakDB(IReadOnlyList<float> gains, double sampleRate)
    {
        var g = EQSettings.Normalized(gains);
        var filters = new List<BiquadCoefficients>();
        for (var band = 0; band < EQBands.Count; band++)
        {
            if (g[band] == 0 || !EQBands.IsActive(band, sampleRate)) continue;
            filters.Add(EQBands.Coefficients(band, g[band], sampleRate));
        }
        if (filters.Count == 0) return 0;
        var nyquist = sampleRate / 2;
        const int points = 512;
        var peak = double.NegativeInfinity;
        for (var i = 0; i <= points + 1; i++)
        {
            // Griglia logaritmica da 5 Hz a Nyquist, più gli estremi: gli scaffali hanno il massimo proprio lì.
            double f;
            if (i == points) f = 0;
            else if (i == points + 1) f = nyquist;
            else f = Math.Min(5 * Math.Pow(nyquist / 5, (double)i / (points - 1)), nyquist);
            var s = Math.Sin(Math.PI * f / sampleRate);
            var total = 0.0;
            foreach (var c in filters)
            {
                var m = c.MagnitudeSquared(s * s);
                total += m > 1e-30 ? 10 * Math.Log10(m) : -300;
            }
            peak = Math.Max(peak, total);
        }
        return peak;
    }

    /// <summary>Di quanto abbassare perché la curva intera non superi lo zero. Mai positivo.</summary>
    public static double AutoPreampDB(IReadOnlyList<float> gains, double sampleRate) => -Math.Max(0, PeakDB(gains, sampleRate));

    /// <summary>Il guadagno generale che si applica davvero: quello scelto a mano, o quello automatico se è più basso.</summary>
    public static double EffectivePreampDB(EQSettings settings, double sampleRate)
    {
        if (!settings.Enabled) return 0;
        double manual = settings.PreampDB;
        if (!settings.AutoPreamp) return manual;
        return Math.Min(manual, AutoPreampDB(settings.Gains, sampleRate));
    }

    /// <summary>La curva da disegnare: un valore in dB per ogni frequenza chiesta, guadagno generale compreso.</summary>
    public static float[] ResponseCurve(EQSettings settings, IReadOnlyList<double> frequencies, double sampleRate)
    {
        var output = new float[frequencies.Count];
        if (!settings.Enabled) return output;
        var preamp = EffectivePreampDB(settings, sampleRate);
        for (var i = 0; i < frequencies.Count; i++)
            output[i] = (float)(CombinedResponseDB(settings.Gains, frequencies[i], sampleRate) + preamp);
        return output;
    }
}
