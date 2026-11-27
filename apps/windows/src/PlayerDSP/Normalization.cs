// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Normalization.swift.
using System.Text.Json.Serialization;

namespace PlayerDSP;

/// <summary>A che volume percepito portare ogni brano. Nel JSON i nomi sono quelli di Swift, in minuscolo.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<NormalizationTarget>))]
public enum NormalizationTarget
{
    [JsonStringEnumMemberName("off")] Off,
    [JsonStringEnumMemberName("quiet")] Quiet,
    [JsonStringEnumMemberName("normal")] Normal,
    [JsonStringEnumMemberName("loud")] Loud,
}

public static class NormalizationTargetExtensions
{
    /// <summary>Il traguardo in LUFS; <c>null</c> se la normalizzazione è spenta.</summary>
    public static double? Lufs(this NormalizationTarget target) => target switch
    {
        NormalizationTarget.Quiet => -19,
        NormalizationTarget.Normal => -14,
        NormalizationTarget.Loud => -11,
        _ => null,
    };

    /// <summary>Solo il livello "forte" accetta di far lavorare il limitatore pur di arrivare al traguardo.</summary>
    public static bool AllowsLimiter(this NormalizationTarget target) => target == NormalizationTarget.Loud;
}

/// <summary>Il conto del guadagno di normalizzazione.</summary>
public static class NormalizationGain
{
    /// <summary>I picchi veri non devono superare questo valore dopo il guadagno (dBTP).</summary>
    public const double PeakCeilingDB = -1.0;
    /// <summary>Il volume di riferimento dei guadagni in stile ReplayGain.</summary>
    public const double ReplayGainReferenceLUFS = -18.0;
    /// <summary>Oltre questi limiti una misura è quasi certamente sbagliata: non la si insegue.</summary>
    public const double MaximumGainDB = 20.0;
    public const double MinimumGainDB = -30.0;

    /// <summary>
    /// Il guadagno in dB da dare a un brano (o a un album intero) misurato a <paramref name="measuredLUFS"/>.
    /// Guadagno = traguardo meno misura. Se è positivo viene tagliato perché picco più guadagno resti sotto -1 dBTP,
    /// a meno che il traguardo ammetta il limitatore. Senza il picco si suppone che il brano tocchi già lo zero: nessun
    /// aumento finché non lo si conosce. <paramref name="limiterAvailable"/> falso (limitatore spento dall'utente)
    /// toglie l'eccezione anche al livello forte.
    /// </summary>
    public static double GainDB(double measuredLUFS, double? truePeakDB, NormalizationTarget target, bool limiterAvailable = true)
    {
        if (target.Lufs() is not { } goal || !double.IsFinite(measuredLUFS)) return 0;
        var gain = goal - measuredLUFS;
        if (gain > 0 && !(target.AllowsLimiter() && limiterAvailable))
        {
            var headroom = Math.Max(0, PeakCeilingDB - (truePeakDB ?? 0));
            gain = Math.Min(gain, headroom);
        }
        return Math.Min(Math.Max(gain, MinimumGainDB), MaximumGainDB);
    }

    /// <summary>Da guadagno in stile ReplayGain (relativo a -18 LUFS) a volume misurato.</summary>
    public static double Lufs(double fromReplayGainDB) => ReplayGainReferenceLUFS - fromReplayGainDB;

    /// <summary>Da volume misurato a guadagno in stile ReplayGain.</summary>
    public static double ReplayGainDB(double fromLUFS) => ReplayGainReferenceLUFS - fromLUFS;

    /// <summary>Da picco lineare (come nei tag ReplayGain, 1.0 = fondo scala) a dB.</summary>
    public static double PeakDB(double fromLinear) => Decibels.FromLinear(fromLinear);

    /// <summary>
    /// Il volume di un album dai suoi brani: media delle energie pesata sulle durate.
    /// È una stima (la misura vera vuole tutto l'audio di fila), buona entro qualche decimo.
    /// </summary>
    public static double? AlbumLUFS(IEnumerable<(double Lufs, double Duration)> tracks)
    {
        var energy = 0.0;
        var total = 0.0;
        foreach (var t in tracks)
        {
            if (!double.IsFinite(t.Lufs) || !(t.Duration > 0)) continue;
            energy += Math.Pow(10, t.Lufs / 10) * t.Duration;
            total += t.Duration;
        }
        if (!(total > 0) || !(energy > 0)) return null;
        return 10 * Math.Log10(energy / total);
    }
}
