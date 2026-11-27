// Il posto di AsyncStream di Swift: un flusso di valori che si legge con await foreach. Chi lo crea lo registra subito
// (non alla prima lettura), così chi si iscrive e poi fa partire qualcosa non perde i primi valori.
using System.Threading.Channels;

namespace PlayerCloud;

/// <summary>
/// Un flusso di valori che arrivano col tempo. Tiene al massimo gli ultimi <c>capacity</c> valori non ancora letti
/// (i più vecchi si perdono, come <c>bufferingNewest</c> in Swift). Finisce quando chi lo dà lo chiude; smettere di
/// leggerlo (uscire dal ciclo) lo toglie da chi lo alimenta.
/// </summary>
public sealed class AsyncStream<T> : IAsyncEnumerable<T>
{
    readonly Channel<T> channel;
    Action? onTermination;
    int terminated;

    internal AsyncStream(int capacity)
    {
        channel = Channel.CreateBounded<T>(new BoundedChannelOptions(capacity)
        {
            FullMode = BoundedChannelFullMode.DropOldest,
            SingleReader = true,
            SingleWriter = false,
        });
    }

    /// <summary>Si chiama una volta sola, quando chi legge smette o il flusso finisce.</summary>
    internal Action? OnTermination
    {
        set => onTermination = value;
    }

    internal void Yield(T value) => channel.Writer.TryWrite(value);

    internal void Finish() => channel.Writer.TryComplete();

    public async IAsyncEnumerator<T> GetAsyncEnumerator(CancellationToken cancellationToken = default)
    {
        try
        {
            while (await channel.Reader.WaitToReadAsync(cancellationToken).ConfigureAwait(false))
                while (channel.Reader.TryRead(out var item))
                    yield return item;
        }
        finally
        {
            Terminate();
        }
    }

    void Terminate()
    {
        if (Interlocked.Exchange(ref terminated, 1) != 0) return;
        channel.Writer.TryComplete();
        onTermination?.Invoke();
    }
}
