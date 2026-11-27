// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/OfflineRenderer.swift.
using PlayerDSP;

namespace PlayerAudio;

/// <summary>
/// Rende l'audio senza suonarlo, con la stessa catena e gli stessi piani di passaggio del motore. Serve alle prove (qui i
/// conti si possono controllare al campione) e a chi vuole un'anteprima di un passaggio.
/// </summary>
public static class OfflineRenderer
{
    public sealed class SampleRateMismatchException() : Exception("the two tracks have different sample rates");

    /// <summary>La misura di blocco di serie (quella che il sistema dava al tap sul Mac a 44,1 kHz).</summary>
    public const int DefaultBlock = 3779;

    /// <summary>Un brano solo attraverso la catena di un deck.</summary>
    public static DecodedAudio Render(DecodedAudio audio, AudioSettings settings, double gainDB = 0, FadeEnvelope? envelope = null,
                                      int block = DefaultBlock)
    {
        var output = audio.Copy();
        var chain = MakeChain(audio.SampleRate, audio.Channels.Length, settings, gainDB, block);
        chain.Fade = envelope ?? FadeEnvelope.Unity;
        Process(output, chain, 0, block);
        return output;
    }

    /// <summary>
    /// Il passaggio fra due brani: il primo dall'inizio, il secondo che parte dove dice il piano. L'uscita comincia
    /// all'inizio del primo brano e finisce con la fine del secondo.
    /// </summary>
    public static DecodedAudio RenderTransition(DecodedAudio outgoing, DecodedAudio incoming, TransitionPlan plan, AudioSettings settings,
                                                double outgoingGainDB = 0, double incomingGainDB = 0, int block = DefaultBlock)
    {
        if (!outgoing.SampleRate.Equals(incoming.SampleRate)) throw new SampleRateMismatchException();
        var rate = outgoing.SampleRate;
        var outEnd = Math.Min((int)Rounding.Nearest(plan.OutgoingEnd * rate), outgoing.Frames);
        var overlapStart = Math.Min((int)Rounding.Nearest(plan.OutgoingStart * rate), outEnd);
        var inStart = Math.Min((int)Rounding.Nearest(plan.IncomingStart * rate), incoming.Frames);

        // Ogni deck la sua catena, come nel lettore: stessi parametri, memoria separata.
        var a = new DecodedAudio(rate, outgoing.Channels.Select(c => c[..outEnd]).ToArray());
        var chainA = MakeChain(rate, a.Channels.Length, settings, outgoingGainDB, block);
        chainA.Fade = plan.OutgoingEnvelope(rate);
        Process(a, chainA, 0, block);

        var b = new DecodedAudio(rate, incoming.Channels.Select(c => c[inStart..]).ToArray());
        var chainB = MakeChain(rate, b.Channels.Length, settings, incomingGainDB, block);
        chainB.Fade = plan.IncomingEnvelope(rate);
        if (plan.Kind == TransitionKind.Gapless && a.Channels.Length == b.Channels.Length)
        {
            // Attaccati: la memoria dei filtri passa dal primo al secondo, come fa il lettore.
            var state = new double[GraphicEQ.StateCount];
            chainA.Equalizer.CopyState(state);
            chainB.Equalizer.LoadState(state);
            chainB.Limiter.HeldGain = chainA.Limiter.HeldGain;
        }
        Process(b, chainB, inStart, block);

        // Nel lettore la somma la fa il mixer; qui la si fa a mano.
        var channelCount = Math.Max(a.Channels.Length, b.Channels.Length);
        var total = overlapStart + b.Frames;
        var mixed = new float[channelCount][];
        for (var c = 0; c < channelCount; c++)
        {
            mixed[c] = new float[Math.Max(total, a.Frames)];
            var sourceA = a.Channels[Math.Min(c, a.Channels.Length - 1)];
            for (var i = 0; i < a.Frames; i++) mixed[c][i] = sourceA[i];
            var sourceB = b.Channels[Math.Min(c, b.Channels.Length - 1)];
            for (var i = 0; i < b.Frames; i++) mixed[c][overlapStart + i] += sourceB[i];
        }
        return new DecodedAudio(rate, mixed);
    }

    internal static ProcessingChain MakeChain(double sampleRate, int channels, AudioSettings settings, double gainDB, int block)
    {
        var chain = new ProcessingChain(sampleRate, channels, Math.Max(block, 64), ProcessingChain.LimiterMode.BlockBounded);
        chain.SetEQ(settings.Eq);
        chain.SetGain(gainDB);
        chain.IsLimiterEnabled = settings.LimiterEnabled;
        chain.IsMono = settings.Mono;
        chain.Reset();
        return chain;
    }

    internal static void Process(DecodedAudio audio, ProcessingChain chain, long position, int block)
    {
        var frames = audio.Frames;
        if (frames <= 0) return;
        var left = audio.Channels[0];
        var right = audio.Channels.Length > 1 ? audio.Channels[1] : null;
        for (var offset = 0; offset < frames; offset += block)
        {
            var n = Math.Min(block, frames - offset);
            chain.Process(left.AsSpan(offset), right is null ? default : right.AsSpan(offset), n, position + offset);
        }
    }
}
