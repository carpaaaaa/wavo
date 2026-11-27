// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Support/CloudClock.swift.
namespace PlayerCloud;

/// <summary>
/// L'ora e l'attesa, da fuori: chi manda l'ascolto, le stanze e le notifiche aspettano e misurano il tempo solo
/// attraverso questo, così le prove usano un orologio finto e non aspettano davvero.
/// </summary>
public interface ICloudClock
{
    DateTimeOffset Now();

    /// <summary>Aspetta <paramref name="seconds"/> secondi. Lancia <see cref="OperationCanceledException"/> se il lavoro viene annullato.</summary>
    Task SleepAsync(double seconds, CancellationToken cancellationToken = default);
}

/// <summary>L'orologio vero.</summary>
public sealed class SystemCloudClock : ICloudClock
{
    public static readonly SystemCloudClock Shared = new();

    public DateTimeOffset Now() => DateTimeOffset.UtcNow;

    public Task SleepAsync(double seconds, CancellationToken cancellationToken = default)
    {
        if (seconds <= 0) return cancellationToken.IsCancellationRequested ? Task.FromCanceled(cancellationToken) : Task.CompletedTask;
        return Task.Delay(TimeSpan.FromSeconds(seconds), cancellationToken);
    }
}

/// <summary>Quanto aspettare dopo un certo numero di errori di fila: raddoppia ogni volta, fino a un tetto.</summary>
public readonly record struct Backoff(double Base, double Maximum)
{
    /// <summary><paramref name="afterFailures"/> parte da 1 (il primo errore aspetta <see cref="Base"/>).</summary>
    public double Delay(int afterFailures)
    {
        if (afterFailures <= 0) return 0;
        // Oltre 30 raddoppi il numero non ha più senso: vale il tetto.
        var factor = Math.Pow(2, Math.Min(afterFailures - 1, 30));
        return Math.Min(Maximum, Base * factor);
    }
}
