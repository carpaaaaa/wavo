// Il caso come in Swift: un generatore che dà numeri a 64 bit, e i conti di Swift per farne un intero in un intervallo
// e per mescolare. Così, con lo stesso numero di partenza, le prove escono uguali sulle due piattaforme.
namespace PlayerCore;

/// <summary>Come <c>RandomNumberGenerator</c> di Swift: dà numeri a caso a 64 bit.</summary>
public interface IRandomNumberGenerator
{
    ulong Next();
}

/// <summary>Il caso vero, del sistema.</summary>
public sealed class SystemRandomNumberGenerator : IRandomNumberGenerator
{
    public static readonly SystemRandomNumberGenerator Shared = new();

    public ulong Next()
    {
        Span<byte> bytes = stackalloc byte[8];
        System.Security.Cryptography.RandomNumberGenerator.Fill(bytes);
        return BitConverter.ToUInt64(bytes);
    }
}

/// <summary>Un generatore casuale che, dato lo stesso numero di partenza, rifà sempre la stessa serie: per le prove.</summary>
internal sealed class SplitMix64(ulong seed) : IRandomNumberGenerator
{
    ulong state = seed;

    public ulong Next()
    {
        unchecked
        {
            state += 0x9E3779B97F4A7C15;
            var z = state;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
            return z ^ (z >> 31);
        }
    }
}

internal static class RandomExtensions
{
    /// <summary>Come <c>next(upperBound:)</c> di Swift (il metodo di Lemire): un numero da 0 a <paramref name="upperBound"/> escluso.</summary>
    internal static ulong Next(this IRandomNumberGenerator generator, ulong upperBound)
    {
        if (upperBound == 0) throw new ArgumentOutOfRangeException(nameof(upperBound));
        var random = generator.Next();
        var high = Math.BigMul(random, upperBound, out var low);
        if (low < upperBound)
        {
            var t = unchecked(0 - upperBound) % upperBound;
            while (low < t)
            {
                random = generator.Next();
                high = Math.BigMul(random, upperBound, out low);
            }
        }
        return high;
    }

    /// <summary>Come <c>Int.random(in: 0...max, using:)</c>.</summary>
    internal static int UpTo(this IRandomNumberGenerator generator, int max) => (int)generator.Next((ulong)max + 1);

    /// <summary>Come <c>shuffle(using:)</c> di Swift: dal primo all'ultimo, ogni posto si scambia con uno a caso fra quelli che restano.</summary>
    internal static void Shuffle<T>(this IRandomNumberGenerator generator, IList<T> items)
    {
        if (items.Count <= 1) return;
        var amount = items.Count;
        var current = 0;
        while (amount > 1)
        {
            var random = (int)generator.Next((ulong)amount);
            amount--;
            (items[current], items[current + random]) = (items[current + random], items[current]);
            current++;
        }
    }

    /// <summary>Come <c>shuffled(using:)</c>: una copia mescolata.</summary>
    internal static List<T> Shuffled<T>(this IRandomNumberGenerator generator, IEnumerable<T> items)
    {
        var list = items.ToList();
        generator.Shuffle(list);
        return list;
    }
}
