// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/GraphicEQ.swift.
using System.Runtime.CompilerServices;

namespace PlayerDSP;

/// <summary>Dieci numeri in fila, senza riferimenti: attraversano i thread copiandosi.</summary>
[InlineArray(EQBands.Count)]
public struct EQGainArray
{
    private float element0;
}

/// <summary>
/// L'equalizzatore a dieci bande che gira sul thread audio.
///
/// Le impostazioni arrivano da un thread di controllo con <see cref="Set"/> e passano al thread audio senza lucchetti
/// (<see cref="LatestValue{T}"/>). Ogni cambio viene steso su circa 20 ms: i guadagni scivolano verso il nuovo valore e
/// i coefficienti dei filtri vengono ricalcolati ogni 32 campioni e interpolati in mezzo, così un cursore trascinato
/// non fa mai clic. Con la curva piatta l'audio passa intatto, bit per bit.
/// </summary>
public sealed class GraphicEQ
{
    /// <summary>Il blocco di parametri che attraversa i thread: solo numeri, si copia e basta.</summary>
    public struct Parameters
    {
        public EQGainArray Gains;
        public float PreampDB;
        public bool Enabled;

        public static Parameters Flat => default;

        internal readonly float Gain(int band) => Gains[band];
    }

    private struct Band
    {
        public bool Active;
        public double Gain;         // dB, valore corrente
        public double Target;       // dB, dove deve arrivare
        public double Step;         // dB per campione
        public int Remaining;       // campioni di rampa rimasti
        public BiquadCoefficients Coefficients;
        public double Z1L, Z1R, Z2L, Z2R;
        public bool Resting;        // a 0 dB e con lo stato spento: si salta
    }

    public double SampleRate { get; }
    public int Channels { get; }
    /// <summary>Quanti campioni dura una rampa (circa 20 ms).</summary>
    public int RampFrames { get; }

    /// <summary>Quanti numeri occupa lo stato dei filtri (per passarlo a un altro equalizzatore).</summary>
    public const int StateCount = EQBands.Count * 4;

    private readonly LatestValue<Parameters> mailbox;
    private readonly Band[] bands = new Band[EQBands.Count];
    private readonly double[] scratch = new double[SubBlock * 2];
    private Parameters pending = Parameters.Flat;
    private double preamp = 1.0;
    private double preampTarget = 1.0;
    private double preampStep;
    private int preampRemaining;
    private bool bypassed = true;

    private const int SubBlock = 32;
    private const double RestThreshold = 1e-12;

    public GraphicEQ(double sampleRate, int channels = 2, bool forceFallbackAtomics = false)
    {
        SampleRate = sampleRate;
        Channels = Math.Min(Math.Max(channels, 1), 2);
        RampFrames = Math.Max((int)Rounding.Nearest(sampleRate * 0.02), 1);
        mailbox = new LatestValue<Parameters>(Parameters.Flat, forceFallbackAtomics);
        for (var i = 0; i < EQBands.Count; i++)
        {
            bands[i].Active = EQBands.IsActive(i, sampleRate);
            bands[i].Coefficients = EQBands.Coefficients(i, 0, sampleRate);
            bands[i].Resting = true;
        }
    }

    // Lato di controllo

    /// <summary>
    /// Consegna nuove impostazioni. Da un thread di controllo alla volta, mai dal thread audio: il guadagno automatico
    /// qui dentro costa qualche centinaio di conti.
    /// </summary>
    public void Set(EQSettings settings) => mailbox.Publish(ParametersFor(settings, SampleRate));

    /// <summary>Le impostazioni tradotte nel blocco che va al thread audio, col guadagno generale già risolto.</summary>
    public static Parameters ParametersFor(EQSettings settings, double sampleRate)
    {
        var p = new Parameters
        {
            PreampDB = (float)EQDesign.EffectivePreampDB(settings, sampleRate),
            Enabled = settings.Enabled,
        };
        for (var i = 0; i < EQBands.Count; i++) p.Gains[i] = settings.Gains[i];
        return p;
    }

    // Lato audio

    /// <summary>Vero se in questo momento l'audio passa senza essere toccato.</summary>
    public bool IsBypassed => bypassed;

    /// <summary>Filtra sul posto. <paramref name="right"/> vuoto per il mono; <paramref name="stride"/> è il passo (2 se intrecciati).</summary>
    public void Process(Span<float> left, Span<float> right, int frames, int stride = 1)
    {
        if (mailbox.Take(ref pending)) ApplyTargets(pending);
        if (bypassed || frames <= 0) return;

        var channelCount = right.IsEmpty ? 1 : Channels;
        var offset = 0;
        while (offset < frames)
        {
            var n = Math.Min(SubBlock, frames - offset);
            // Entrata: in doppia precisione, col guadagno generale (che può essere in rampa).
            var startPreamp = preamp;
            for (var ch = 0; ch < channelCount; ch++)
            {
                var source = ch == 0 ? left : right;
                var buffer = scratch.AsSpan(ch * SubBlock, SubBlock);
                var p = startPreamp;
                var index = offset * stride;
                if (preampRemaining > 0)
                {
                    var rampLeft = preampRemaining;
                    for (var i = 0; i < n; i++)
                    {
                        if (rampLeft > 0) { p += preampStep; rampLeft--; }
                        buffer[i] = source[index] * p;
                        index += stride;
                    }
                }
                else if (p == 1)
                {
                    for (var i = 0; i < n; i++) { buffer[i] = source[index]; index += stride; }
                }
                else
                {
                    for (var i = 0; i < n; i++) { buffer[i] = source[index] * p; index += stride; }
                }
            }
            if (preampRemaining > 0)
            {
                var used = Math.Min(n, preampRemaining);
                preampRemaining -= used;
                preamp = preampRemaining == 0 ? preampTarget : preamp + preampStep * used;
            }

            for (var b = 0; b < EQBands.Count; b++)
            {
                if (!bands[b].Active || bands[b].Resting) continue;
                if (bands[b].Remaining > 0) RunRamping(b, n, channelCount);
                else RunSteady(b, n, channelCount);
            }

            for (var ch = 0; ch < channelCount; ch++)
            {
                var target = ch == 0 ? left : right;
                var buffer = scratch.AsSpan(ch * SubBlock, SubBlock);
                var index = offset * stride;
                for (var i = 0; i < n; i++) { target[index] = (float)buffer[i]; index += stride; }
            }
            offset += n;
        }
        Settle();
    }

    /// <summary>Azzera la memoria dei filtri e salta subito ai valori d'arrivo: dopo un salto nel brano non c'è niente da stendere.</summary>
    public void Reset()
    {
        if (mailbox.Take(ref pending)) ApplyTargets(pending);
        for (var b = 0; b < EQBands.Count; b++)
        {
            ref var band = ref bands[b];
            band.Z1L = band.Z1R = band.Z2L = band.Z2R = 0;
            band.Gain = band.Target;
            band.Remaining = 0;
            band.Step = 0;
            band.Coefficients = EQBands.Coefficients(b, band.Target, SampleRate);
            band.Resting = band.Target == 0;
        }
        preamp = preampTarget;
        preampRemaining = 0;
        preampStep = 0;
        UpdateBypass();
    }

    /// <summary>Copia la memoria dei filtri (<see cref="StateCount"/> numeri). Solo dal thread audio.</summary>
    public void CopyState(Span<double> buffer)
    {
        for (var b = 0; b < EQBands.Count; b++)
        {
            buffer[b * 4] = bands[b].Z1L;
            buffer[b * 4 + 1] = bands[b].Z2L;
            buffer[b * 4 + 2] = bands[b].Z1R;
            buffer[b * 4 + 3] = bands[b].Z2R;
        }
    }

    /// <summary>
    /// Riprende la memoria dei filtri da un altro equalizzatore con le stesse impostazioni: serve a continuare un brano
    /// nel successivo senza che i bassi ripartano da zero. Solo dal thread audio.
    /// </summary>
    public void LoadState(ReadOnlySpan<double> buffer)
    {
        var any = false;
        for (var b = 0; b < EQBands.Count; b++)
        {
            ref var band = ref bands[b];
            band.Z1L = buffer[b * 4];
            band.Z1R = buffer[b * 4 + 2];
            band.Z2L = buffer[b * 4 + 1];
            band.Z2R = buffer[b * 4 + 3];
            var live = buffer[b * 4] != 0 || buffer[b * 4 + 1] != 0 || buffer[b * 4 + 2] != 0 || buffer[b * 4 + 3] != 0;
            if (live && band.Active) { band.Resting = false; any = true; }
        }
        if (any) bypassed = false;
    }

    // Dentro

    private void ApplyTargets(Parameters p)
    {
        for (var b = 0; b < EQBands.Count; b++)
        {
            ref var band = ref bands[b];
            var target = p.Enabled ? (double)EQBands.Clamp(p.Gain(b)) : 0;
            if (target != band.Target)
            {
                band.Target = target;
                band.Remaining = RampFrames;
                band.Step = (target - band.Gain) / RampFrames;
                band.Resting = false;
            }
        }
        var linear = p.Enabled ? Decibels.ToLinear((double)p.PreampDB) : 1;
        if (linear != preampTarget)
        {
            preampTarget = linear;
            preampRemaining = RampFrames;
            preampStep = (linear - preamp) / RampFrames;
        }
        UpdateBypass();
    }

    private void UpdateBypass()
    {
        var idle = preamp == 1 && preampRemaining == 0;
        if (idle)
        {
            for (var b = 0; b < EQBands.Count; b++)
            {
                if (bands[b].Active && !bands[b].Resting) { idle = false; break; }
            }
        }
        bypassed = idle;
    }

    private void RunSteady(int b, int n, int channelCount)
    {
        ref var band = ref bands[b];
        var c = band.Coefficients;
        for (var ch = 0; ch < channelCount; ch++)
        {
            var buffer = scratch.AsSpan(ch * SubBlock, SubBlock);
            var s1 = ch == 0 ? band.Z1L : band.Z1R;
            var s2 = ch == 0 ? band.Z2L : band.Z2R;
            for (var i = 0; i < n; i++)
            {
                var x = buffer[i];
                var y = c.B0 * x + s1;
                s1 = c.B1 * x - c.A1 * y + s2;
                s2 = c.B2 * x - c.A2 * y;
                buffer[i] = y;
            }
            if (ch == 0) { band.Z1L = s1; band.Z2L = s2; } else { band.Z1R = s1; band.Z2R = s2; }
        }
    }

    private void RunRamping(int b, int n, int channelCount)
    {
        ref var band = ref bands[b];
        var used = Math.Min(n, band.Remaining);
        var finishes = used == band.Remaining;
        var endGain = finishes ? band.Target : band.Gain + band.Step * used;
        var start = band.Coefficients;
        var end = EQBands.Coefficients(b, endGain, SampleRate);
        // I coefficienti camminano in linea retta fra i due filtri: la zona stabile è convessa, quindi restano stabili.
        var k = 1.0 / used;
        double d0 = (end.B0 - start.B0) * k, d1 = (end.B1 - start.B1) * k, d2 = (end.B2 - start.B2) * k;
        double e1 = (end.A1 - start.A1) * k, e2 = (end.A2 - start.A2) * k;
        for (var ch = 0; ch < channelCount; ch++)
        {
            var buffer = scratch.AsSpan(ch * SubBlock, SubBlock);
            var s1 = ch == 0 ? band.Z1L : band.Z1R;
            var s2 = ch == 0 ? band.Z2L : band.Z2R;
            double b0 = start.B0, b1 = start.B1, b2 = start.B2, a1 = start.A1, a2 = start.A2;
            for (var i = 0; i < n; i++)
            {
                if (i < used) { b0 += d0; b1 += d1; b2 += d2; a1 += e1; a2 += e2; }
                var x = buffer[i];
                var y = b0 * x + s1;
                s1 = b1 * x - a1 * y + s2;
                s2 = b2 * x - a2 * y;
                buffer[i] = y;
            }
            if (ch == 0) { band.Z1L = s1; band.Z2L = s2; } else { band.Z1R = s1; band.Z2R = s2; }
        }
        band.Coefficients = end;
        band.Gain = endGain;
        band.Remaining -= used;
        if (band.Remaining == 0) band.Step = 0;
    }

    /// <summary>
    /// A fine blocco: una banda tornata a 0 dB va a riposo appena la sua memoria si è spenta. Solo allora l'audio torna a
    /// passare intatto, e non restano numeri denormali a rallentare i conti.
    /// </summary>
    private void Settle()
    {
        var idle = preamp == 1 && preampRemaining == 0;
        for (var b = 0; b < EQBands.Count; b++)
        {
            ref var band = ref bands[b];
            if (!band.Active || band.Resting) continue;
            var quiet = Math.Abs(band.Z1L) < RestThreshold && Math.Abs(band.Z2L) < RestThreshold
                && Math.Abs(band.Z1R) < RestThreshold && Math.Abs(band.Z2R) < RestThreshold;
            if (band.Remaining == 0 && band.Gain == 0 && quiet)
            {
                band.Z1L = band.Z1R = band.Z2L = band.Z2R = 0;
                band.Resting = true;
            }
            else
            {
                idle = false;
            }
        }
        bypassed = idle;
    }
}
