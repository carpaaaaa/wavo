// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/TapeRing.swift.
namespace PlayerDSP;

/// <summary>
/// Un nastro ad anello con gli ultimi campioni usciti dal thread audio, da cui l'interfaccia prende fotografie
/// (livelli, spettro) senza lucchetti. Uno scrive, uno legge.
///
/// Chi scrive copia i campioni e pubblica dov'è arrivato; chi legge copia il tratto che gli serve e poi controlla che
/// nel frattempo non sia stato sovrascritto: se sì, butta via la fotografia.
/// </summary>
public sealed class TapeRing
{
    /// <summary>Dov'è arrivato chi scrive: campioni scritti in tutto, e la posizione nel brano subito dopo l'ultimo.</summary>
    public readonly record struct Head(long Written, long EndPosition);

    public int Capacity { get; }
    public int Channels { get; }
    private readonly long mask;
    private readonly float[] storage;   // un canale dopo l'altro
    private readonly LatestValue<Head> head;
    private long written;               // solo chi scrive
    // Fin dove chi scrive sta per arrivare, pubblicato PRIMA di toccare i campioni. La testa può arrivare in ritardo
    // (TryPublish rinuncia se il lucchetto di riserva è occupato), la prenotazione no: chi legge controlla questa per
    // sapere se il tratto copiato è stato sovrascritto. Senza, su ARM una fotografia poteva uscire spezzata.
    private long reserved;
    private Head seen;                  // solo chi legge

    /// <summary><paramref name="minimumFrames"/> viene arrotondato alla potenza di due successiva.</summary>
    public TapeRing(int minimumFrames, int channels, bool forceFallbackAtomics = false)
    {
        var size = 1024;
        while (size < minimumFrames) size <<= 1;
        Capacity = size;
        mask = size - 1;
        Channels = Math.Min(Math.Max(channels, 1), 2);
        storage = new float[size * Channels];
        head = new LatestValue<Head>(new Head(0, 0), forceFallbackAtomics);
    }

    // Chi scrive (thread audio)

    /// <summary>Aggiunge campioni. <paramref name="endPosition"/> è la posizione nel brano dopo l'ultimo di questi.</summary>
    public void Write(ReadOnlySpan<float> left, ReadOnlySpan<float> right, int frames, long endPosition, int stride = 1)
    {
        if (frames <= 0) return;
        // Se arriva più di un giro intero, conta solo la fine.
        var skip = Math.Max(0, frames - Capacity);
        // barriera piena: chi legge vede la prenotazione prima di qualunque campione nuovo
        Interlocked.Exchange(ref reserved, written + frames);
        var w = (int)((written + skip) & mask);
        var index = skip * stride;
        var stereo = !right.IsEmpty;
        for (var i = skip; i < frames; i++)
        {
            storage[w] = left[index];
            if (Channels == 2) storage[Capacity + w] = stereo ? right[index] : left[index];
            index += stride;
            w = (int)((w + 1) & mask);
        }
        written += frames;
        head.TryPublish(new Head(written, endPosition));
    }

    /// <summary>Segna un taglio (salto nel brano): quello che c'era prima non va più letto come continuo.</summary>
    public void MarkDiscontinuity(long position)
    {
        head.TryPublish(new Head(written, position));
    }

    // Chi legge (interfaccia)

    /// <summary>L'ultimo punto pubblicato da chi scrive.</summary>
    public Head LatestHead()
    {
        head.Take(ref seen);
        return seen;
    }

    /// <summary>
    /// Copia <paramref name="frames"/> campioni che finiscono alla posizione <paramref name="endingAt"/> del brano. Falso se
    /// quel tratto non c'è (troppo vecchio, non ancora scritto) o se è stato sovrascritto durante la copia.
    /// </summary>
    public bool Read(long endingAt, int frames, Span<float> left, Span<float> right)
    {
        var h = LatestHead();
        var back = h.EndPosition - endingAt;   // quanti campioni prima della testa
        if (back < 0 || frames <= 0) return false;
        var end = h.Written - back;
        var start = end - frames;
        if (start < 0 || h.Written - start > Capacity - 64) return false;
        Copy(start, frames, left, right);
        return Untouched(start);
    }

    /// <summary>Copia gli ultimi <paramref name="frames"/> campioni scritti, qualunque posizione abbiano. Rende la posizione finale.</summary>
    public long? ReadLatest(int frames, Span<float> left, Span<float> right)
    {
        var h = LatestHead();
        var start = h.Written - frames;
        if (start < 0 || frames > Capacity - 64) return null;
        Copy(start, frames, left, right);
        return Untouched(start) ? h.EndPosition : null;
    }

    /// <summary>Vero se nessuna scrittura, finita o in corso, è arrivata a coprire il tratto che parte da <paramref name="start"/>.</summary>
    private bool Untouched(long start)
    {
        // le letture dei campioni non devono scivolare dopo il controllo (ARM riordina le letture)
        Interlocked.MemoryBarrier();
        return Volatile.Read(ref reserved) - start <= Capacity;
    }

    private void Copy(long start, int frames, Span<float> left, Span<float> right)
    {
        var r = (int)(start & mask);
        var stereo = !right.IsEmpty;
        for (var i = 0; i < frames; i++)
        {
            left[i] = storage[r];
            if (stereo) right[i] = Channels == 2 ? storage[Capacity + r] : storage[r];
            r = (int)((r + 1) & mask);
        }
    }
}
