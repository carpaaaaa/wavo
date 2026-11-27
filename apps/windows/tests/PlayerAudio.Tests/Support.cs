// Traduzione di Packages/PlayerAudio/Tests/PlayerAudioTests/Support.swift (e del server di prova di RemoteTests e
// CuttingServer), per un motore che rende fuori linea: niente dispositivo, niente attese di orologio, i campioni che
// escono si leggono tutti.
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using PlayerDSP;

namespace PlayerAudio.Tests;

/// <summary>Una cartella di passaggio per i file generati dalle prove, cancellata alla fine.</summary>
sealed class Scratch : IDisposable
{
    public string Directory { get; } = Path.Combine(Path.GetTempPath(), "player-audio-tests-" + Guid.NewGuid().ToString("N"));

    public Scratch() => System.IO.Directory.CreateDirectory(Directory);

    public string Url(string name) => Path.Combine(Directory, name);

    /// <summary>Scrive un WAV in virgola mobile a 32 bit: quello che si scrive è quello che il lettore rilegge, al bit.</summary>
    public string WriteWav(string name, float[][] channels, double sampleRate)
    {
        var path = Url(name);
        File.WriteAllBytes(path, WavBytes(channels, sampleRate));
        return path;
    }

    public static byte[] WavBytes(float[][] channels, double sampleRate)
    {
        var frames = channels[0].Length;
        var count = channels.Length;
        var bytes = frames * count * 4;
        using var memory = new MemoryStream(44 + bytes);
        using var w = new BinaryWriter(memory);
        w.Write(Encoding.ASCII.GetBytes("RIFF")); w.Write((uint)(36 + bytes)); w.Write(Encoding.ASCII.GetBytes("WAVE"));
        w.Write(Encoding.ASCII.GetBytes("fmt ")); w.Write(16u); w.Write((ushort)3); w.Write((ushort)count); w.Write((uint)sampleRate);
        w.Write((uint)sampleRate * (uint)count * 4); w.Write((ushort)(count * 4)); w.Write((ushort)32);
        w.Write(Encoding.ASCII.GetBytes("data")); w.Write((uint)bytes);
        for (var i = 0; i < frames; i++)
            for (var c = 0; c < count; c++) w.Write(channels[c][i]);
        w.Flush();
        return memory.ToArray();
    }

    /// <summary>Un tono uguale su tutti i canali.</summary>
    public string WriteTone(string name, double frequency, double dBFS, double seconds, double sampleRate = 44_100, int channels = 2)
    {
        var tone = Aiuti.Sine(frequency, Math.Pow(10, dBFS / 20), sampleRate, (int)(seconds * sampleRate));
        return WriteWav(name, Enumerable.Repeat(tone, channels).ToArray(), sampleRate);
    }

    public void Dispose()
    {
        try { System.IO.Directory.Delete(Directory, recursive: true); } catch (Exception) { }
    }
}

static class Aiuti
{
    public static float[] Sine(double frequency, double amplitude, double sampleRate, int frames, double phase = 0)
    {
        var output = new float[frames];
        for (var i = 0; i < frames; i++) output[i] = (float)(amplitude * Math.Sin(2 * Math.PI * frequency * i / sampleRate + phase));
        return output;
    }

    public static double ToDecibels(double linear) => 20 * Math.Log10(Math.Max(linear, 1e-30));

    public static double Rms(ReadOnlySpan<float> x)
    {
        if (x.IsEmpty) return 0;
        var sum = 0.0;
        foreach (var v in x) sum += (double)v * v;
        return Math.Sqrt(sum / x.Length);
    }

    /// <summary>L'ampiezza della componente a <paramref name="frequency"/> in un tratto.</summary>
    public static double Amplitude(ReadOnlySpan<float> x, double frequency, double sampleRate)
    {
        double re = 0, im = 0;
        for (var i = 0; i < x.Length; i++)
        {
            var a = 2 * Math.PI * frequency * i / sampleRate;
            re += x[i] * Math.Cos(a);
            im += x[i] * Math.Sin(a);
        }
        return 2 * Math.Sqrt(re * re + im * im) / Math.Max(x.Length, 1);
    }

    public static float Peak(ReadOnlySpan<float> x)
    {
        float p = 0;
        foreach (var v in x) p = MathF.Max(p, MathF.Abs(v));
        return p;
    }
}

/// <summary>Rumore ripetibile per le prove.</summary>
struct Noise(ulong seed)
{
    private ulong state = seed;

    public Noise() : this(0x9E37_79B9_7F4A_7C15) { }

    public float Next()
    {
        state = unchecked(state * 6364136223846793005UL + 1442695040888963407UL);
        return (float)unchecked((int)(uint)(state >> 32)) / (float)int.MaxValue;
    }

    public float[] Samples(int count, float amplitude = 1)
    {
        var output = new float[count];
        for (var i = 0; i < count; i++) output[i] = Next() * amplitude;
        return output;
    }
}

/// <summary>Un elenco di uscite finto, che si può cambiare a mano.</summary>
sealed class FakeDevices : IOutputDeviceProvider
{
    public List<OutputDevice> List { get; set; } = [];
    public string? Default { get; set; }
    public event Action? Changed;
    public IReadOnlyList<OutputDevice> Devices() => List.Select(d => d with { IsDefault = d.Uid == Default }).ToList();
    public string? DefaultDeviceUid() => Default;
    public void RaiseChanged() => Changed?.Invoke();
    public void Dispose() { }
}

/// <summary>
/// Un motore con l'uscita fuori linea a 44,1 kHz e il battito girato a mano: ogni pezzo reso è seguito da un giro, e tutto
/// quello che esce resta nella registrazione (<see cref="Left"/>, <see cref="Right"/>).
/// </summary>
sealed class Rig : IDisposable
{
    public const int Rate = 44_100;
    /// <summary>Dieci millisecondi per pezzo.</summary>
    public const int Chunk = 441;

    public Scratch Scratch { get; } = new();
    public NullAudioOutput Output { get; }
    public AudioEngine Engine { get; }
    public List<float> Left { get; } = [];
    public List<float> Right { get; } = [];
    private readonly Lock gate = new();
    private readonly List<AudioEngineEvent> events = [];

    public Rig(AudioSettings? settings = null, HttpClient? http = null, IOutputDeviceProvider? devices = null, bool waitForSources = true)
    {
        Output = new NullAudioOutput(Rate) { WaitsForSources = waitForSources };
        var analyzer = new LoudnessAnalyzer(Scratch.Url("cache"), http);
        Engine = new AudioEngine(settings ?? new AudioSettings(normalization: NormalizationTarget.Off), analyzer, Output, http,
                                 devices ?? new NoOutputDevices(), null, autoTick: false)
        {
            LoudnessAnalysis = LoudnessAnalysisPolicy.Never,
        };
        Engine.OnItemEnded = item => Record(new AudioEngineEvent.ItemEnded(item));
        Engine.OnTransition = (from, to) => Record(new AudioEngineEvent.Transition(from, to));
        Engine.OnNeedsNext = item => Record(new AudioEngineEvent.NeedsNext(item));
    }

    public void Record(AudioEngineEvent e)
    {
        lock (gate) events.Add(e);
    }

    public List<AudioEngineEvent> Events { get { lock (gate) return [.. events]; } }
    public List<AudioEngineEvent> Transitions => Events.Where(e => e is AudioEngineEvent.Transition).ToList();
    public List<AudioEngineEvent> Endings => Events.Where(e => e is AudioEngineEvent.ItemEnded).ToList();
    /// <summary>Gli eventi senza le richieste del seguito, che possono arrivare in qualunque momento.</summary>
    public List<AudioEngineEvent> Ordered => Events.Where(e => e is not AudioEngineEvent.NeedsNext).ToList();

    public EngineItem Item(string name, string? id = null, string? album = null, double? lufs = null) =>
        new(id ?? name, new Uri(Scratch.Url(name)), loudnessLUFS: lufs, albumId: album);

    /// <summary>Quanto è uscito finora, in secondi.</summary>
    public double Elapsed => Left.Count / (double)Rate;

    /// <summary>Rende <paramref name="frames"/> campioni e fa un giro del battito.</summary>
    public void Pull(int frames = Chunk)
    {
        var buffer = Output.Pull(frames);
        for (var i = 0; i < frames; i++)
        {
            Left.Add(buffer[2 * i]);
            Right.Add(buffer[2 * i + 1]);
        }
        Engine.Tick();
    }

    /// <summary>Rende tanti secondi di audio, a pezzi da dieci millisecondi.</summary>
    public void Render(double seconds)
    {
        var frames = (int)Math.Round(seconds * Rate);
        while (frames > 0)
        {
            var n = Math.Min(Chunk, frames);
            Pull(n);
            frames -= n;
        }
    }

    /// <summary>Rende finché la condizione è vera, al più <paramref name="maxSeconds"/> di audio. Falso se non arriva.</summary>
    public bool RenderUntil(Func<bool> condition, double maxSeconds)
    {
        var limit = Left.Count + (int)(maxSeconds * Rate);
        while (!condition())
        {
            if (Left.Count >= limit) return false;
            Pull();
        }
        return true;
    }

    /// <summary>
    /// Come <see cref="RenderUntil"/>, ma lasciando un attimo agli altri thread fra un pezzo e l'altro: per le condizioni
    /// che dipendono da un carico o da una misura che lavorano in sottofondo.
    /// </summary>
    public async Task<bool> Until(Func<bool> condition, double maxSeconds)
    {
        var limit = Left.Count + (int)(maxSeconds * Rate);
        while (!condition())
        {
            if (Left.Count >= limit) return false;
            await Task.Delay(1);
            Pull();
        }
        return true;
    }

    /// <summary>Aspetta senza rendere (al più qualche secondo vero): per quello che non dipende dall'audio.</summary>
    public static async Task<bool> Eventually(Func<bool> condition, double seconds = 3)
    {
        var deadline = DateTime.UtcNow.AddSeconds(seconds);
        while (!condition())
        {
            if (DateTime.UtcNow > deadline) return false;
            await Task.Delay(5);
        }
        return true;
    }

    /// <summary>Il deck numero <paramref name="index"/> (il primo brano caricato va nel deck 0).</summary>
    internal Deck Deck(int index) => Engine.DecksForTests[index];

    /// <summary>L'indice della registrazione da cui il deck ha cominciato a suonare l'ultima volta.</summary>
    internal int StartIndex(int deck) => (int)Engine.DecksForTests[deck].StartClock;

    /// <summary>L'ultimo campione non muto della registrazione (dove l'audio si è fermato).</summary>
    public int LastSound()
    {
        for (var i = Left.Count - 1; i >= 0; i--) if (Left[i] != 0) return i;
        return -1;
    }

    /// <summary>Aspetta un compito del motore (un carico) rendendo intanto: un deck che sfuma ha bisogno di audio per finire.</summary>
    public async Task Run(Task task, double maxSeconds = 10)
    {
        var limit = Left.Count + (int)(maxSeconds * Rate);
        while (!task.IsCompleted && Left.Count < limit)
        {
            await Task.Delay(2);
            if (!task.IsCompleted) Pull();
        }
        await task;
    }

    /// <summary>Il livello del tono intorno a un istante della registrazione, su 50 ms, rispetto a <paramref name="full"/>.</summary>
    public double Level(double atSeconds, double frequency, double full)
    {
        var center = (int)(atSeconds * Rate);
        if (center - 1100 < 0 || center + 1105 > Left.Count) return -1;
        return Aiuti.Amplitude(Left.ToArray().AsSpan(center - 1100, 2205), frequency, Rate) / full;
    }

    public float[] LeftArray => [.. Left];

    public void Dispose()
    {
        Engine.Dispose();
        Scratch.Dispose();
    }
}

/// <summary>Come si interrompe una risposta servita a metà.</summary>
enum Cut
{
    /// <summary>La connessione si chiude con un errore.</summary>
    Error,
    /// <summary>Non arriva più niente, e la risposta non finisce mai.</summary>
    Stall,
}

/// <summary>
/// Un server HTTP finto dentro il client: niente esce sulla rete. Serve i file che gli si danno, ricorda le richieste e
/// le intestazioni (nomi in minuscolo), risponde 404 al resto, e può interrompere un file a un certo byte.
/// </summary>
sealed class FakeServer : HttpMessageHandler
{
    private sealed record Served(byte[] Data, string Type, int? Cap, Cut Style);

    private readonly Lock gate = new();
    private readonly Dictionary<string, Served> files = [];
    private readonly List<Dictionary<string, string>> headers = [];
    private readonly List<string> requests = [];

    public HttpClient Client() => new(this, disposeHandler: false) { BaseAddress = new Uri("http://127.0.0.1:9/") };

    public static Uri Address(string path) => new("http://127.0.0.1:9" + path);

    public void Serve(string path, byte[] data, string type, int? cap = null, Cut style = Cut.Error)
    {
        lock (gate) files[path] = new Served(data, type, cap, style);
    }

    public List<Dictionary<string, string>> ReceivedHeaders { get { lock (gate) return [.. headers]; } }
    public List<string> ReceivedRequests { get { lock (gate) return [.. requests]; } }

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
    {
        var path = request.RequestUri!.AbsolutePath;
        Served? file;
        lock (gate)
        {
            var seen = new Dictionary<string, string>();
            foreach (var (name, values) in request.Headers) seen[name.ToLowerInvariant()] = string.Join(",", values);
            headers.Add(seen);
            requests.Add($"{request.Method} {path}");
            file = files.GetValueOrDefault(path);
        }
        if (file is null) return Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound) { RequestMessage = request, Content = new ByteArrayContent([]) });
        var content = new StreamContent(new CuttingStream(file.Data, file.Cap, file.Style));
        content.Headers.ContentType = new MediaTypeHeaderValue(file.Type);
        content.Headers.ContentLength = file.Data.Length;
        return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { RequestMessage = request, Content = content });
    }

    /// <summary>Un corpo che si ferma a <c>cap</c> byte: con un errore o restando appeso.</summary>
    private sealed class CuttingStream(byte[] data, int? cap, Cut style) : Stream
    {
        private int position;

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => data.Length;
        public override long Position { get => position; set => throw new NotSupportedException(); }

        public override int Read(byte[] buffer, int offset, int count) => ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            var end = Math.Min(cap ?? data.Length, data.Length);
            if (position >= end)
            {
                if (end >= data.Length) return 0;
                if (style == Cut.Error) throw new IOException("the connection was closed by the server");
                await Task.Delay(Timeout.Infinite, cancellationToken);
            }
            // A pezzi piccoli, come arriva dalla rete.
            var n = Math.Min(Math.Min(buffer.Length, end - position), 16 * 1024);
            data.AsSpan(position, n).CopyTo(buffer.Span);
            position += n;
            return n;
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
