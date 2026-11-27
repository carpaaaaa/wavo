// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Jam/JamClock.swift.
namespace PlayerCloud;

/// <summary>
/// Lo scarto fra l'orologio di qui e quello del server, stimato dai giri <c>ping</c>/<c>pong</c>.
///
/// A ogni giro: il viaggio è durato <c>ricevuto - mandato</c>, e si suppone che l'andata e il ritorno durino uguale, quindi
/// il server ha letto la sua ora a metà del viaggio. Lo scarto di quel giro è <c>ora del server - (mandato + viaggio / 2)</c>.
/// Fra gli ultimi 8 giri vale quello col viaggio più corto: è quello in cui la supposizione sbaglia di meno.
/// </summary>
public sealed class ClockSync
{
    /// <param name="RoundTrip">Quanto è durato il giro, in secondi.</param>
    /// <param name="Offset">Ora del server meno ora di qui, in secondi.</param>
    public readonly record struct Sample(double RoundTrip, double Offset);

    /// <summary>Quanti giri si tengono.</summary>
    public const int Window = 8;

    readonly List<Sample> samples = [];

    public IReadOnlyList<Sample> Samples => samples;

    /// <summary>Un giro finito. Un viaggio negativo (l'orologio di qui è stato spostato nel mezzo) non dice niente e si scarta.</summary>
    public void Record(DateTimeOffset sentAt, DateTimeOffset receivedAt, ServerTime serverTime)
    {
        var roundTrip = (receivedAt - sentAt).TotalSeconds;
        if (roundTrip < 0) return;
        var midpoint = sentAt.AddSeconds(roundTrip / 2);
        samples.Add(new Sample(roundTrip, (serverTime.Date - midpoint).TotalSeconds));
        if (samples.Count > Window) samples.RemoveRange(0, samples.Count - Window);
    }

    /// <summary>Il giro migliore fra quelli tenuti: quello col viaggio più corto (a parità il più recente).</summary>
    public Sample? Best
    {
        get
        {
            Sample? chosen = null;
            foreach (var sample in samples)
                if (chosen is null || sample.RoundTrip <= chosen.Value.RoundTrip) chosen = sample;
            return chosen;
        }
    }

    /// <summary>Lo scarto da usare, in secondi; nullo finché non è finito nemmeno un giro.</summary>
    public double? Offset => Best?.Offset;

    /// <summary>L'ora del server in un istante di qui.</summary>
    public DateTimeOffset? ServerTime(DateTimeOffset local) => Offset is double offset ? local.AddSeconds(offset) : null;

    /// <summary>Una copia, da dare fuori senza che cambi sotto le mani di chi la legge.</summary>
    public ClockSync Copy()
    {
        var copy = new ClockSync();
        copy.samples.AddRange(samples);
        return copy;
    }
}

/// <summary>Il tempo di una stanza, come lo calcola il server (src/timeline.js): funzioni pure, l'istante arriva da fuori.</summary>
public static class JamTimeline
{
    /// <summary>La durata che vale per il server: quella dell'istantanea, se è un numero maggiore di zero.</summary>
    public static int? Duration(PlaylistItem? item) => item?.Track.DurationMs is int duration && duration > 0 ? duration : null;

    /// <summary>Dove è arrivata la riproduzione all'istante <paramref name="serverNowMs"/> (ora del server, in millisecondi), senza uscire dal brano.</summary>
    public static int PositionMs(JamCurrent current, int? durationMs, long serverNowMs)
    {
        var raw = current.Playing ? current.PositionMs + (serverNowMs - current.At.Milliseconds) : current.PositionMs;
        var capped = durationMs is int duration ? Math.Min(raw, duration) : raw;
        return (int)Math.Max(0, capped);
    }
}

/// <summary>Dove dovrebbe essere la riproduzione adesso.</summary>
/// <param name="ItemId">L'elemento della coda in corso.</param>
public readonly record struct JamPlayhead(string ItemId, int PositionMs, bool Playing)
{
    /// <summary>La posizione in secondi.</summary>
    public double Position => PositionMs / 1000.0;
}

/// <summary>Cosa fare per restare a tempo con la stanza, data la posizione di qui e quella attesa.</summary>
public abstract record SyncAdvice
{
    /// <summary>Lo scarto non si sente: niente da fare.</summary>
    public sealed record InSync : SyncAdvice;
    /// <summary>Uno scarto piccolo: si recupera suonando un po' più veloce o più lento (<paramref name="Rate"/> fra 0,96 e 1,04), senza salti.</summary>
    public sealed record Nudge(double Rate) : SyncAdvice;
    /// <summary>Troppo lontani: si salta alla posizione attesa (in secondi).</summary>
    public sealed record Seek(double To) : SyncAdvice;

    /// <summary>Sotto i 40 ms si è a tempo.</summary>
    public const double Tolerance = 0.040;
    /// <summary>Sopra 1,5 s si salta.</summary>
    public const double SeekThreshold = 1.5;
    /// <summary>La velocità non cambia mai più del 4 %.</summary>
    public const double MaxRateChange = 0.04;
    /// <summary>Si punta a recuperare in due secondi, se il 4 % basta.</summary>
    public const double CorrectionWindow = 2;

    /// <param name="local">Dove è arrivato il lettore di qui, in secondi.</param>
    /// <param name="expected">Dove dovrebbe essere, in secondi (<see cref="JamClient.ExpectedPosition"/>).</param>
    /// <param name="playing">Falso se la stanza è ferma: da fermi non si rincorre, si va al punto giusto.</param>
    public static SyncAdvice Advise(double local, double expected, bool playing = true)
    {
        // In microsecondi interi: le soglie valgono esatte, senza gli scherzi dei numeri con la virgola.
        var drift = Coding.RoundedLong((expected - local) * 1_000_000);
        var size = Math.Abs(drift);
        if (size < (long)(Tolerance * 1_000_000)) return new InSync();
        if (size > (long)(SeekThreshold * 1_000_000) || !playing) return new Seek(expected);
        var change = Math.Min(MaxRateChange, size / 1_000_000.0 / CorrectionWindow);
        // Indietro rispetto alla stanza: più veloce. Avanti: più lento.
        return new Nudge(drift > 0 ? 1 + change : 1 - change);
    }
}
