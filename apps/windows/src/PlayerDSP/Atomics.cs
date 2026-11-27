// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/Atomics.swift.
namespace PlayerDSP;

/// <summary>
/// Un byte condiviso fra il thread audio e un thread di controllo.
///
/// Due versioni dietro la stessa faccia: quella vera (<see cref="Interlocked"/>) e una di ripiego fatta con un
/// cancello che si prova soltanto e non si aspetta mai. Su .NET quella vera c'è sempre: il ripiego resta perché le
/// prove lo fanno girare come nel Swift. Il lato audio usa solo i metodi <c>Try…</c>: non resta mai fermo, al massimo
/// rinuncia per un giro.
/// </summary>
public abstract class AtomicByte
{
    private protected AtomicByte() { }

    /// <summary>Scambia il valore e rende quello vecchio. Per il lato che può permettersi un istante di attesa.</summary>
    public abstract byte Exchange(byte value);
    /// <summary>Come <see cref="Exchange"/>, ma senza attese: <c>null</c> se l'altro lato è nel mezzo di un'operazione.</summary>
    public abstract byte? TryExchange(byte value);
    /// <summary>Legge senza attese: <c>null</c> se l'altro lato è nel mezzo di un'operazione.</summary>
    public abstract byte? TryLoad();
    /// <summary>Vero se questa cella usa la versione di ripiego.</summary>
    public virtual bool UsesFallback => false;

    /// <summary><paramref name="forceFallback"/> serve alle prove: fa girare la versione di ripiego.</summary>
    public static AtomicByte Make(byte initial = 0, bool forceFallback = false) =>
        forceFallback ? new FallbackAtomicByte(initial) : new NativeAtomicByte(initial);
}

sealed class NativeAtomicByte(byte initial) : AtomicByte
{
    private int cell = initial;

    public override byte Exchange(byte value) => (byte)Interlocked.Exchange(ref cell, value);
    public override byte? TryExchange(byte value) => (byte)Interlocked.Exchange(ref cell, value);
    public override byte? TryLoad() => (byte)Volatile.Read(ref cell);
}

/// <summary>Ripiego: il valore sta dietro un cancello che nessuno aspetta. Chi controlla riprova finché entra, l'audio prova una volta sola.</summary>
sealed class FallbackAtomicByte(byte initial) : AtomicByte
{
    private readonly object gate = new();
    private byte value = initial;

    public override bool UsesFallback => true;

    public override byte Exchange(byte newValue)
    {
        var spin = new SpinWait();
        while (!Monitor.TryEnter(gate)) spin.SpinOnce();
        var old = value;
        value = newValue;
        Monitor.Exit(gate);
        return old;
    }

    public override byte? TryExchange(byte newValue)
    {
        if (!Monitor.TryEnter(gate)) return null;
        var old = value;
        value = newValue;
        Monitor.Exit(gate);
        return old;
    }

    public override byte? TryLoad()
    {
        if (!Monitor.TryEnter(gate)) return null;
        var current = value;
        Monitor.Exit(gate);
        return current;
    }
}

/// <summary>
/// L'ultimo valore pubblicato da uno scrittore, per un lettore solo, senza che nessuno dei due resti fermo.
///
/// Tre caselle già allocate: una in mano a chi scrive, una in mano a chi legge, una di mezzo. Pubblicare o prendere
/// è uno scambio atomico dell'indice di mezzo; i valori si copiano, niente memoria nuova. Regola d'uso: un solo
/// thread scrive e un solo thread legge. Il lato audio usa <see cref="TryPublish"/> e <see cref="Take"/>.
/// </summary>
public sealed class LatestValue<T> where T : unmanaged
{
    private readonly T[] slots = new T[3];
    private readonly AtomicByte state;
    private byte writeIndex;
    private byte readIndex = 2;
    private const byte FreshBit = 4;

    public LatestValue(T initial, bool forceFallback = false)
    {
        slots[0] = initial;
        slots[1] = initial;
        slots[2] = initial;
        state = AtomicByte.Make(1, forceFallback);
    }

    /// <summary>Vero se sotto c'è la versione di ripiego.</summary>
    public bool UsesFallback => state.UsesFallback;

    /// <summary>Scrive e pubblica. Per uno scrittore che non è in tempo reale.</summary>
    public void Publish(T value)
    {
        slots[writeIndex] = value;
        var old = state.Exchange((byte)(writeIndex | FreshBit));
        writeIndex = (byte)(old & 3);
    }

    /// <summary>Scrive e prova a pubblicare senza mai aspettare. Se non riesce il valore parte con la prossima chiamata.</summary>
    public bool TryPublish(T value)
    {
        slots[writeIndex] = value;
        if (state.TryExchange((byte)(writeIndex | FreshBit)) is not { } old) return false;
        writeIndex = (byte)(old & 3);
        return true;
    }

    /// <summary>Se c'è un valore nuovo lo copia in <paramref name="value"/> e rende vero. Non aspetta mai.</summary>
    public bool Take(ref T value)
    {
        if (state.TryLoad() is not { } seen || (seen & FreshBit) == 0) return false;
        if (state.TryExchange(readIndex) is not { } old) return false;
        readIndex = (byte)(old & 3);
        value = slots[readIndex];
        return true;
    }
}
