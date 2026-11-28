// L'uscita audio: una sola per motore, che tira i campioni dal mixer. Su Windows WASAPI in modo condiviso; altrove
// (prove, build dal Mac) un'uscita muta che i campioni li tira lo stesso.
using NAudio.Wave;

namespace PlayerAudio;

/// <summary>Un'uscita audio che chiede campioni a un <see cref="ISampleProvider"/> (stereo, virgola mobile).</summary>
public interface IAudioOutput : IDisposable
{
    /// <summary>La frequenza a cui il motore deve rendere (quella del dispositivo, quando si sa).</summary>
    int SampleRate { get; }
    /// <summary>Il ritardo fra un campione reso e il momento in cui si sente, in secondi.</summary>
    double Latency { get; }
    /// <summary>Vero se tira i campioni col passo dell'orologio vero. Falso: chi la usa decide quando.</summary>
    bool IsRealTime { get; }
    /// <summary>Vero se può aspettare una sorgente che sta ancora scaricando invece di andare avanti col silenzio (resa fuori linea).</summary>
    bool WaitsForSources { get; }
    /// <summary>L'uscita scelta (<c>null</c>: quella di sistema, seguita quando cambia).</summary>
    string? DeviceUid { get; }
    /// <summary>Da chiamare una volta, prima di tutto il resto.</summary>
    void Init(ISampleProvider source);
    void Play();
    void Pause();
    /// <summary>Passa a un'altra uscita (<c>null</c>: quella di sistema). Riprende da sola se stava suonando.</summary>
    void SelectDevice(string? uid);
    /// <summary>L'uscita si è fermata da sola (dispositivo sparito, errore del driver).</summary>
    event EventHandler<Exception?>? Stopped;
}

/// <summary>
/// Un'uscita senza dispositivo. Fuori linea (di serie) i campioni li tira chi la usa con <see cref="Pull"/>, e una
/// sorgente che scarica viene aspettata: così le prove sono ripetibili. In tempo reale un thread li tira col passo
/// dell'orologio e li butta: serve alla build dal Mac, dove il motore deve andare avanti come se suonasse.
/// </summary>
public sealed class NullAudioOutput : IAudioOutput
{
    private readonly object gate = new();
    private ISampleProvider? source;
    private bool playing;
    private bool disposed;
    private Thread? clock;

    public int SampleRate { get; }
    /// <summary>Zero di serie; le prove ne danno uno finto, come quello del buffer di un dispositivo vero.</summary>
    public double Latency { get; init; }
    public bool IsRealTime { get; }
    public bool WaitsForSources { get; set; }
    public string? DeviceUid { get; private set; }
    public bool IsPlaying { get { lock (gate) return playing; } }
    public event EventHandler<Exception?>? Stopped;

    public NullAudioOutput(int sampleRate = 48_000, bool realTime = false)
    {
        SampleRate = sampleRate;
        IsRealTime = realTime;
        WaitsForSources = !realTime;
    }

    public void Init(ISampleProvider provider)
    {
        lock (gate) source = provider;
        if (IsRealTime)
        {
            clock = new Thread(Run) { IsBackground = true, Name = "player-null-output" };
            clock.Start();
        }
    }

    public void Play() { lock (gate) playing = true; }
    public void Pause() { lock (gate) playing = false; }
    public void SelectDevice(string? uid) => DeviceUid = uid;

    /// <summary>Tira <paramref name="frames"/> campioni dal mixer e li rende (stereo intrecciato). Solo fuori linea.</summary>
    public float[] Pull(int frames)
    {
        if (IsRealTime) throw new InvalidOperationException("a real-time output pulls by itself");
        var buffer = new float[frames * 2];
        var provider = source ?? throw new InvalidOperationException("not initialised");
        var filled = 0;
        while (filled < buffer.Length)
        {
            var n = provider.Read(buffer.AsSpan(filled));
            if (n <= 0) break;
            filled += n;
        }
        return buffer;
    }

    private void Run()
    {
        // Pezzi da 10 ms, col passo dell'orologio: quello che conta è che il tempo del motore avanzi.
        var frames = Math.Max(SampleRate / 100, 1);
        var buffer = new float[frames * 2];
        var watch = System.Diagnostics.Stopwatch.StartNew();
        long served = 0;
        while (true)
        {
            ISampleProvider? provider;
            bool active;
            lock (gate)
            {
                if (disposed) return;
                provider = source;
                active = playing;
            }
            var due = (long)(watch.Elapsed.TotalSeconds * SampleRate);
            if (!active || provider is null)
            {
                served = due;
                Thread.Sleep(10);
                continue;
            }
            if (served + frames > due)
            {
                Thread.Sleep(Math.Max((int)((served + frames - due) * 1000 / SampleRate), 1));
                continue;
            }
            try
            {
                provider.Read(buffer);
            }
            catch (Exception e)
            {
                lock (gate) playing = false;
                Stopped?.Invoke(this, e);
            }
            served += frames;
        }
    }

    public void Dispose()
    {
        lock (gate) disposed = true;
        clock?.Join(TimeSpan.FromSeconds(1));
    }
}
