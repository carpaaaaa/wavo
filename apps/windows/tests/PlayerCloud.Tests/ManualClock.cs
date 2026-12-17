// L'orologio finto di Support.swift.
namespace PlayerCloud.Tests;

/// <summary>
/// Un orologio che va avanti solo quando la prova lo sposta. Chi «dorme» resta fermo finché il tempo non passa la sua
/// sveglia.
/// </summary>
sealed class ManualClock(double start = 1_800_000_000) : ICloudClock
{
    sealed record Sleeper(DateTimeOffset Deadline, TaskCompletionSource Done);

    readonly Lock gate = new();
    DateTimeOffset current = DateTimeOffset.UnixEpoch.AddSeconds(start);
    readonly Dictionary<Guid, Sleeper> sleepers = [];
    readonly List<double> naps = [];

    public DateTimeOffset Now()
    {
        lock (gate) return current;
    }

    public Task SleepAsync(double seconds, CancellationToken cancellationToken = default)
    {
        var id = Guid.NewGuid();
        var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (gate)
        {
            naps.Add(seconds);
            if (cancellationToken.IsCancellationRequested) return Task.FromCanceled(cancellationToken);
            if (seconds <= 0) return Task.CompletedTask;
        }
        // L'annullamento si aggancia prima che la sveglia si veda, fuori dal lucchetto (se il lavoro è già annullato
        // gira subito). Così chi annulla la toglie prima di tornare, e una prova che conta le sveglie non trova mai
        // quella di un lavoro già annullato.
        if (cancellationToken.CanBeCanceled) cancellationToken.Register(() => Cancel(id, cancellationToken));
        lock (gate)
        {
            if (cancellationToken.IsCancellationRequested) return Task.FromCanceled(cancellationToken);
            sleepers[id] = new Sleeper(current.AddSeconds(seconds), done);
        }
        return done.Task;
    }

    void Cancel(Guid id, CancellationToken token)
    {
        Sleeper? sleeper;
        lock (gate)
        {
            sleepers.Remove(id, out sleeper);
        }
        sleeper?.Done.TrySetCanceled(token);
    }

    /// <summary>Sposta il tempo in avanti e sveglia chi doveva svegliarsi.</summary>
    public void Advance(double seconds)
    {
        List<Sleeper> due;
        lock (gate)
        {
            current = current.AddSeconds(seconds);
            due = sleepers.Where(s => s.Value.Deadline <= current).OrderBy(s => s.Value.Deadline).Select(s => s.Value).ToList();
            foreach (var key in sleepers.Where(s => s.Value.Deadline <= current).Select(s => s.Key).ToList()) sleepers.Remove(key);
        }
        foreach (var sleeper in due) sleeper.Done.TrySetResult();
    }

    /// <summary>Quanti stanno dormendo adesso.</summary>
    public int SleeperCount
    {
        get { lock (gate) return sleepers.Count; }
    }

    /// <summary>Fra quanti secondi suonano le sveglie di chi dorme, dalla più vicina.</summary>
    public List<double> Alarms
    {
        get
        {
            lock (gate)
                return sleepers.Values.Select(s => Math.Round((s.Deadline - current).TotalSeconds * 1000, MidpointRounding.AwayFromZero) / 1000)
                    .Order().ToList();
        }
    }

    /// <summary>Tutte le attese chieste finora, in ordine.</summary>
    public List<double> Requested
    {
        get { lock (gate) return [.. naps]; }
    }
}
