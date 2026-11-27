// Traduzione di MeterState in Packages/PlayerAudio/Sources/PlayerAudio/AudioEngine.swift.
using PlayerDSP;

namespace PlayerAudio;

/// <summary>La memoria di lavoro per livelli e spettro, presa una volta per frequenza di campionamento. Un lettore solo.</summary>
internal sealed class MeterState
{
    public double SampleRate { get; }
    private readonly SpectrumAnalyzer analyzer;
    private LevelMeter left;
    private LevelMeter right;
    private const int Capacity = 8192;
    private readonly float[] bufferL = new float[Capacity];
    private readonly float[] bufferR = new float[Capacity];
    private readonly float[] scratch;
    private long lastPosition = -1;

    public float[] Bands { get; }

    public MeterState(double sampleRate)
    {
        SampleRate = sampleRate;
        analyzer = new SpectrumAnalyzer(sampleRate);
        left = new LevelMeter(sampleRate);
        right = new LevelMeter(sampleRate);
        Bands = Enumerable.Repeat(Decibels.Floor, analyzer.BandCount).ToArray();
        scratch = new float[analyzer.BandCount];
    }

    public Levels Levels => new(left.Level, right.Level);

    public void Decay(double seconds)
    {
        var frames = (int)(seconds * SampleRate);
        left.Decay(frames);
        right.Decay(frames);
        for (var i = 0; i < Bands.Length; i++) Bands[i] = MathF.Max(Bands[i] - (float)seconds * 40, Decibels.Floor);
    }

    public void Update(TapeRing ring, long position)
    {
        // Livelli: i campioni suonati dall'ultimo giro (al più la capienza).
        var window = lastPosition >= 0 ? (int)Math.Clamp(position - lastPosition, int.MinValue, int.MaxValue) : (int)(SampleRate / 30);
        lastPosition = position;
        if (window <= 0 || window > Capacity) window = Math.Min(Math.Max((int)(SampleRate / 30), 1), Capacity);
        if (ring.Read(position, window, bufferL, bufferR))
        {
            left.Process(bufferL, window);
            right.Process(bufferR, window);
        }
        else
        {
            left.Decay(window);
            right.Decay(window);
        }
        // Spettro: gli ultimi 1024 campioni, i due canali sommati.
        var size = analyzer.FftSize;
        var fall = (float)window / (float)SampleRate * 40;
        if (ring.Read(position, size, bufferL, bufferR))
        {
            for (var i = 0; i < size; i++) bufferL[i] = (bufferL[i] + bufferR[i]) * 0.5f;
            analyzer.Analyze(bufferL, scratch);
            // Sale subito, scende piano: così le barre non tremano.
            for (var i = 0; i < Bands.Length; i++) Bands[i] = MathF.Max(scratch[i], Bands[i] - fall);
        }
        else
        {
            for (var i = 0; i < Bands.Length; i++) Bands[i] = MathF.Max(Bands[i] - fall, Decibels.Floor);
        }
    }
}
