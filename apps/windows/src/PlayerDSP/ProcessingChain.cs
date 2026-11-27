// Traduzione di Packages/PlayerAudio/Sources/PlayerDSP/ProcessingChain.swift.
namespace PlayerDSP;

/// <summary>
/// Un guadagno in dB che scivola verso il suo valore d'arrivo invece di saltare. Lo usa la normalizzazione: quando il
/// volume di un brano si scopre a metà ascolto, ci si arriva piano.
/// </summary>
public struct SmoothedGain
{
    public readonly double SampleRate;
    private double currentDB;
    private double targetDB;
    private double stepDB;          // per campione
    private int remaining;
    private float linear;

    public SmoothedGain(double sampleRate)
    {
        SampleRate = sampleRate;
        currentDB = 0;
        targetDB = 0;
        stepDB = 0;
        remaining = 0;
        linear = 1;
    }

    public readonly double Target => targetDB;
    public readonly double Current => currentDB;
    /// <summary>Vero se è fermo a 0 dB: non c'è niente da moltiplicare.</summary>
    public readonly bool IsUnity => remaining == 0 && currentDB == 0;

    /// <summary>Nuovo valore d'arrivo, raggiunto in <paramref name="glideSeconds"/> (zero: subito).</summary>
    public void Set(double dB, double glideSeconds)
    {
        var value = double.IsFinite(dB) ? dB : 0;
        targetDB = value;
        var frames = (int)Rounding.Nearest(glideSeconds * SampleRate);
        if (frames <= 0 || value == currentDB)
        {
            Snap();
        }
        else
        {
            remaining = frames;
            stepDB = (value - currentDB) / frames;
        }
    }

    /// <summary>Salta al valore d'arrivo.</summary>
    public void Snap()
    {
        currentDB = targetDB;
        remaining = 0;
        stepDB = 0;
        linear = (float)Decibels.ToLinear(currentDB);
    }

    public void Process(Span<float> left, Span<float> right, int frames, int stride = 1)
    {
        if (IsUnity) return;
        var stereo = !right.IsEmpty;
        var offset = 0;
        while (offset < frames)
        {
            if (remaining == 0)
            {
                var g = linear;
                var index = offset * stride;
                for (var i = offset; i < frames; i++)
                {
                    left[index] *= g;
                    if (stereo) right[index] *= g;
                    index += stride;
                }
                return;
            }
            // In rampa: il guadagno in dB cambia poco per volta, fra un punto e l'altro si va in linea retta.
            var n = Math.Min(Math.Min(64, frames - offset), remaining);
            var startLinear = linear;
            currentDB += stepDB * n;
            remaining -= n;
            if (remaining == 0) currentDB = targetDB;
            var endLinear = (float)Decibels.ToLinear(currentDB);
            var delta = (endLinear - startLinear) / n;
            var gain = startLinear;
            var at = offset * stride;
            for (var i = 0; i < n; i++)
            {
                gain += delta;
                left[at] *= gain;
                if (stereo) right[at] *= gain;
                at += stride;
            }
            linear = endLinear;
            offset += n;
        }
    }
}

/// <summary>
/// La catena di un deck, nell'ordine in cui lavora: guadagno di normalizzazione, inviluppo di dissolvenza (e rampa
/// contro i clic), mono se chiesto, equalizzatore, limitatore.
///
/// Durante una dissolvenza i deck sono due e la somma la fa chi sta a valle: il limitatore di ognuno non la vede. Per
/// questo, finché l'inviluppo è in dissolvenza, ogni limitatore si tiene sotto la sua parte del tetto
/// (<see cref="FadeEnvelope.OverlapShare"/>): a metà di una dissolvenza a potenza costante sono 3 dB di margine in più
/// per deck, e la somma dei due non supera il tetto. Il prezzo: due brani tutti e due vicini al tetto vengono limitati
/// un po' di più proprio a metà dissolvenza.
///
/// <see cref="Process(Span{float}, Span{float}, int, long, int)"/> e tutti i metodi che non dicono altro vanno chiamati
/// dal thread che elabora (o a catena ferma): non allocano, non aspettano. L'unica porta aperta agli altri thread è
/// <see cref="SetEQ"/>, che passa per la casella senza lucchetti dell'equalizzatore.
/// </summary>
public sealed class ProcessingChain
{
    public enum LimiterMode
    {
        /// <summary>Guarda avanti ritardando l'audio (<see cref="LatencyFrames"/> campioni). Per l'elaborazione fuori linea.</summary>
        LookAhead,
        /// <summary>Nessun ritardo: guarda avanti solo dentro il blocco. Per il lettore.</summary>
        BlockBounded,
    }

    public double SampleRate { get; }
    public int Channels { get; }
    public int MaxFrames { get; }
    public LimiterMode Mode { get; }

    public GraphicEQ Equalizer { get; }
    public Limiter Limiter { get; }
    private SmoothedGain gain;
    private AntiClickRamp antiClick;
    /// <summary>L'inviluppo di dissolvenza, sulla posizione nel brano.</summary>
    public FadeEnvelope Fade { get; set; } = FadeEnvelope.Unity;

    private float monoAmount;
    private float monoTarget;
    private readonly float monoStep;
    private readonly float[] share;    // la parte del tetto, campione per campione, durante una dissolvenza

    /// <summary>Frequenze fra 22,05 e 192 kHz, uno o due canali.</summary>
    public ProcessingChain(double sampleRate, int channels, int maxFrames = 4096, LimiterMode limiterMode = LimiterMode.LookAhead,
                           bool forceFallbackAtomics = false)
    {
        SampleRate = sampleRate;
        Channels = Math.Min(Math.Max(channels, 1), 2);
        MaxFrames = Math.Max(maxFrames, 64);
        Mode = limiterMode;
        Equalizer = new GraphicEQ(sampleRate, Channels, forceFallbackAtomics);
        Limiter = new Limiter(sampleRate, Channels, maxBlockFrames: MaxFrames);
        gain = new SmoothedGain(sampleRate);
        antiClick = new AntiClickRamp(sampleRate);
        monoStep = 1f / (float)Math.Max(sampleRate * 0.02, 1);
        share = new float[MaxFrames];
        Array.Fill(share, 1f);
    }

    /// <summary>Di quanti campioni l'uscita è in ritardo sull'entrata.</summary>
    public int LatencyFrames => Mode == LimiterMode.LookAhead ? Limiter.LatencyFrames : 0;

    // Parametri

    /// <summary>Nuove impostazioni dell'equalizzatore. Si può chiamare da un thread di controllo mentre l'audio gira.</summary>
    public void SetEQ(EQSettings settings) => Equalizer.Set(settings);

    /// <summary>Guadagno di normalizzazione in dB, raggiunto in <paramref name="glideSeconds"/>.</summary>
    public void SetGain(double dB, double glideSeconds = 0) => gain.Set(dB, glideSeconds);

    public double GainTargetDB => gain.Target;
    public double GainCurrentDB => gain.Current;

    public bool IsLimiterEnabled
    {
        get => Limiter.IsEnabled;
        set => Limiter.IsEnabled = value;
    }

    /// <summary>Somma i due canali in uno solo (su tutte e due le uscite). Il cambio è steso su 20 ms.</summary>
    public bool IsMono
    {
        get => monoTarget == 1;
        set => monoTarget = value ? 1 : 0;
    }

    /// <summary>Fa ripartire l'audio da zero con una rampa di 10 ms (dopo un salto o una ripresa).</summary>
    public void BeginAntiClickFadeIn() => antiClick.FadeIn();

    /// <summary>Quanti campioni dura la rampa contro i clic.</summary>
    public int AntiClickFrames => antiClick.RampFrames;

    /// <summary>Sfuma la coda di un tratto appena elaborato (l'audio si ferma qui).</summary>
    public void FadeOutTail(Span<float> left, Span<float> right, int frames, int stride = 1) =>
        antiClick.FadeOutTail(left, right, frames, stride);

    /// <summary>Dimentica tutto il passato: filtri, limitatore, rampe. I valori in corsa saltano all'arrivo.</summary>
    public void Reset()
    {
        Equalizer.Reset();
        Limiter.Reset();
        gain.Snap();
        antiClick.Snap(1);
        monoAmount = monoTarget;
    }

    // Audio

    /// <summary>
    /// Elabora sul posto. <paramref name="right"/> vuoto per il mono, <paramref name="stride"/> è il passo (2 se
    /// intrecciati), <paramref name="position"/> è la posizione nel brano del primo campione (serve all'inviluppo).
    /// </summary>
    public void Process(Span<float> left, Span<float> right, int frames, long position, int stride = 1)
    {
        var offset = 0;
        // Pezzi non più lunghi della memoria di lavoro presa all'inizio.
        while (offset < frames)
        {
            var n = Math.Min(MaxFrames, frames - offset);
            var r = Channels == 2 && !right.IsEmpty ? right[(offset * stride)..] : default;
            ProcessPiece(left[(offset * stride)..], r, stride, n, position + offset);
            offset += n;
        }
    }

    private void ProcessPiece(Span<float> left, Span<float> r, int stride, int frames, long position)
    {
        gain.Process(left, r, frames, stride);
        // Durante una dissolvenza il limitatore di questo deck ha diritto solo alla sua parte del tetto.
        ReadOnlySpan<float> scale = default;
        var fade = Fade;
        if (!fade.IsUnity(position, frames))
        {
            for (var i = 0; i < frames; i++) share[i] = fade.OverlapShare(position + i);
            scale = share.AsSpan(0, frames);
            fade.Apply(left, r, frames, position, stride);
        }
        antiClick.Process(left, r, frames, stride);
        if (!r.IsEmpty && (monoAmount != 0 || monoTarget != 0)) MixMono(left, r, stride, frames);
        Equalizer.Process(left, r, frames, stride);
        if (Mode == LimiterMode.LookAhead) Limiter.Process(left, r, frames, stride, scale);
        else Limiter.ProcessWithoutLatency(left, r, frames, stride, scale);
    }

    /// <summary>Due canali separati.</summary>
    public void ProcessPlanar(Span<float> left, Span<float> right, long position)
    {
        var frames = right.IsEmpty ? left.Length : Math.Min(right.Length, left.Length);
        Process(left, right, frames, position, 1);
    }

    /// <summary>Un buffer intrecciato (sinistra, destra, sinistra, destra…) o mono.</summary>
    public void ProcessInterleaved(Span<float> interleaved, long position)
    {
        if (interleaved.IsEmpty) return;
        if (Channels == 1) Process(interleaved, default, interleaved.Length, position, 1);
        else Process(interleaved, interleaved[1..], interleaved.Length / 2, position, 2);
    }

    private void MixMono(Span<float> left, Span<float> right, int stride, int frames)
    {
        var amount = monoAmount;
        var index = 0;
        for (var i = 0; i < frames; i++)
        {
            if (amount < monoTarget) amount = MathF.Min(amount + monoStep, monoTarget);
            else if (amount > monoTarget) amount = MathF.Max(amount - monoStep, monoTarget);
            var l = left[index];
            var rr = right[index];
            var mid = (l + rr) * 0.5f;
            left[index] = l + (mid - l) * amount;
            right[index] = rr + (mid - rr) * amount;
            index += stride;
        }
        monoAmount = amount;
    }
}
