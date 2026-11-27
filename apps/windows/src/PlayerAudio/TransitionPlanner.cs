// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/TransitionPlanner.swift.
using PlayerDSP;

namespace PlayerAudio;

/// <summary>Quello che serve sapere dei tempi di un brano per attaccarlo a un altro.</summary>
public readonly record struct TrackTiming
{
    public double Duration { get; }
    /// <summary>Silenzio in testa e in coda (sotto -60 dBFS), se è stato misurato.</summary>
    public double LeadingSilence { get; }
    public double TrailingSilence { get; }

    public TrackTiming(double duration, double leadingSilence = 0, double trailingSilence = 0)
    {
        Duration = Math.Max(duration, 0);
        LeadingSilence = Math.Max(leadingSilence, 0);
        TrailingSilence = Math.Max(trailingSilence, 0);
    }
}

/// <summary>Il tipo di passaggio fra due brani.</summary>
public enum TransitionKind
{
    /// <summary>Attaccati: il secondo parte nell'istante in cui il primo finisce.</summary>
    Gapless,
    /// <summary>Sovrapposti: il primo scende mentre il secondo sale.</summary>
    Crossfade,
}

/// <summary>Come si passa da un brano al successivo, in tempi dei due brani.</summary>
public readonly record struct TransitionPlan(
    TransitionKind Kind,
    double Overlap,
    double OutgoingStart,
    double OutgoingEnd,
    double IncomingStart,
    FadeCurve Curve)
{
    /// <summary>L'inviluppo del brano uscente, in campioni alla sua frequenza.</summary>
    public FadeEnvelope OutgoingEnvelope(double sampleRate)
    {
        if (!(Overlap > 0)) return FadeEnvelope.Unity;
        return FadeEnvelope.WithFadeOut(new FadeSegment((long)Rounding.Nearest(OutgoingStart * sampleRate),
                                                        (long)Rounding.Nearest(Overlap * sampleRate), Curve));
    }

    /// <summary>L'inviluppo del brano entrante, in campioni alla sua frequenza.</summary>
    public FadeEnvelope IncomingEnvelope(double sampleRate)
    {
        if (!(Overlap > 0)) return FadeEnvelope.Unity;
        return FadeEnvelope.WithFadeIn(new FadeSegment((long)Rounding.Nearest(IncomingStart * sampleRate),
                                                       (long)Rounding.Nearest(Overlap * sampleRate), Curve));
    }
}

/// <summary>Decide il passaggio fra due brani. Solo conti, niente audio: lo usano il motore e la resa fuori linea.</summary>
public static class TransitionPlanner
{
    /// <summary>Un salto chiesto a mano usa una dissolvenza corta, non quella lunga fra i brani.</summary>
    public const double ManualSkipFade = 0.15;

    /// <summary>Quanto prima della fine chiedere all'app il brano successivo: 30 secondi, o dissolvenza più 10 se è di più.</summary>
    public static double NeedsNextLead(double crossfadeSeconds) => Math.Max(30, AudioSettings.ClampCrossfade(crossfadeSeconds) + 10);

    /// <summary>Vero se fra questi due brani la dissolvenza va saltata perché sono dello stesso album.</summary>
    public static bool IsSameAlbum(EngineItem a, EngineItem b)
    {
        if (a.AlbumId is not { } x || b.AlbumId is not { } y || x.Length == 0) return false;
        return x == y;
    }

    /// <param name="earliestOutgoingStart">
    /// Il primo tempo del brano uscente in cui si fa ancora in tempo a far partire l'altro. Se la dissolvenza chiesta
    /// comincerebbe prima, viene accorciata.
    /// </param>
    public static TransitionPlan Plan(AudioSettings settings, EngineItem outgoing, TrackTiming outgoingTiming,
                                      EngineItem incoming, TrackTiming incomingTiming, double? earliestOutgoingStart = null)
    {
        var end = outgoingTiming.Duration;
        var start = 0.0;
        if (settings.TrimSilence)
        {
            // Mai tagliare più di quanto resta: un brano tutto silenzio non diventa di durata negativa.
            end = Math.Max(outgoingTiming.Duration - outgoingTiming.TrailingSilence, Math.Min(outgoingTiming.Duration, 0.05));
            start = Math.Min(incomingTiming.LeadingSilence, Math.Max(incomingTiming.Duration - 0.05, 0));
        }

        var overlap = AudioSettings.ClampCrossfade(settings.CrossfadeSeconds);
        if (settings.SmartCrossfade && IsSameAlbum(outgoing, incoming)) overlap = 0;
        // Mai più di metà di un brano: due brani corti non devono sciogliersi uno nell'altro per intero.
        overlap = Math.Min(Math.Min(overlap, end / 2), Math.Max(incomingTiming.Duration - start, 0) / 2);
        if (earliestOutgoingStart is { } earliest && end - overlap < earliest)
            overlap = Math.Max(0, end - earliest);
        if (overlap < 0.02) overlap = 0;

        return new TransitionPlan(overlap > 0 ? TransitionKind.Crossfade : TransitionKind.Gapless, overlap,
                                  end - overlap, end, start, FadeCurve.EqualPower);
    }
}
