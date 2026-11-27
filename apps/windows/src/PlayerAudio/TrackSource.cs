// Il brano pronto per la resa: decodificato, in stereo, alla frequenza del motore. Sul Mac questo lavoro lo fa AVPlayer
// prima del tap; qui lo fa il motore, così i due deck arrivano al mixer già allineati sullo stesso orologio.
using NAudio.Dsp;

namespace PlayerAudio;

/// <summary>Come sta la sorgente dopo una lettura che ha reso meno del chiesto.</summary>
internal enum SourceStatus { Playing, Starved, Ended, Failed }

/// <summary>
/// Un brano a pezzi: stereo intrecciato in virgola mobile alla frequenza del motore. <see cref="Read"/> e
/// <see cref="Seek"/> si chiamano solo dal thread di resa (o a resa ferma, sotto il suo lucchetto).
/// </summary>
internal interface ITrackSource : IDisposable
{
    /// <summary>La durata in secondi; zero se non si sa.</summary>
    double Duration { get; }
    bool IsRemote { get; }
    /// <summary>Rende i campioni pronti, al più <paramref name="frames"/>. Se sono meno, <see cref="Status"/> dice perché.</summary>
    int Read(Span<float> stereo, int frames);
    SourceStatus Status { get; }
    string? Failure { get; }
    /// <summary>Va a un punto del brano, in secondi.</summary>
    void Seek(double seconds);
    /// <summary>Vero se c'è abbastanza per suonare senza fermarsi subito.</summary>
    bool IsLikelyToKeepUp { get; }
    IReadOnlyList<TimeRange> BufferedRanges { get; }
    /// <summary>Un segno che cresce quando arrivano dati dalla rete (per capire se si sta aspettando per niente).</summary>
    long Progress { get; }
    /// <summary>Aspetta che ci siano dati da leggere (o la fine, o un errore). Per la resa fuori linea.</summary>
    bool WaitForData(TimeSpan timeout);
}

/// <summary>Decodificatore, poi stereo, poi la frequenza del motore (ricampionatore di NAudio, modo di serie).</summary>
internal sealed class StereoPipeline : IDisposable
{
    private readonly OpenedAudio audio;
    private readonly WdlResampler? resampler;
    private float[] scratch = [];
    private bool sourceEnded;

    public int EngineRate { get; }
    public double Duration => audio.Duration;
    public string Backend => audio.Backend;

    public StereoPipeline(OpenedAudio audio, int engineRate)
    {
        this.audio = audio;
        EngineRate = engineRate;
        if (audio.SampleRate != engineRate)
        {
            // Interpolazione con due filtri passa basso: il ritardo è di un paio di campioni e a fine file si svuota
            // tutto, così due brani attaccati restano attaccati anche dopo il cambio di frequenza.
            resampler = new WdlResampler();
            resampler.SetMode(true, 2, false);
            resampler.SetFilterParms();
            resampler.SetFeedMode(false);
            resampler.SetRates(audio.SampleRate, engineRate);
        }
    }

    /// <summary>Riempie <paramref name="stereo"/> con al più <paramref name="frames"/> campioni. Meno del chiesto: fine del file.</summary>
    public int Read(Span<float> stereo, int frames)
    {
        if (resampler is null) return ReadStereo(stereo, frames);
        var produced = 0;
        while (produced < frames)
        {
            var need = resampler.ResamplePrepare(frames - produced, 2, out var input);
            var got = sourceEnded ? 0 : ReadStereo(input, need);
            if (got < need) sourceEnded = true;
            // Con meno campioni del chiesto il ricampionatore svuota quello che ha dentro: succede solo a fine file.
            var made = resampler.ResampleOut(stereo[(produced * 2)..], got, frames - produced, 2);
            produced += made;
            if (made == 0 && sourceEnded) break;
        }
        return produced;
    }

    /// <summary>Legge alla frequenza del file, mono raddoppiato.</summary>
    private int ReadStereo(Span<float> stereo, int frames)
    {
        if (audio.OutputChannels == 2) return audio.Read(stereo, frames);
        if (scratch.Length < frames) scratch = new float[frames];
        var got = audio.Read(scratch, frames);
        for (var i = 0; i < got; i++)
        {
            stereo[2 * i] = scratch[i];
            stereo[2 * i + 1] = scratch[i];
        }
        return got;
    }

    public void Seek(double seconds)
    {
        audio.Seek(seconds);
        resampler?.Reset();
        sourceEnded = false;
    }

    public void Dispose() => audio.Dispose();
}

/// <summary>Un file sul disco: si decodifica dentro la resa, quando serve. Non resta mai senza dati.</summary>
internal sealed class DirectSource(StereoPipeline pipeline) : ITrackSource
{
    public static DirectSource Open(string path, string? mime, int engineRate) =>
        new(new StereoPipeline(AudioFileDecoder.Open(path, mime), engineRate));

    public double Duration => pipeline.Duration;
    public bool IsRemote => false;
    public SourceStatus Status { get; private set; } = SourceStatus.Playing;
    public string? Failure { get; private set; }
    public bool IsLikelyToKeepUp => true;
    public IReadOnlyList<TimeRange> BufferedRanges => Duration > 0 ? [new TimeRange(0, Duration)] : [];
    public long Progress => 0;

    public int Read(Span<float> stereo, int frames)
    {
        if (Status is SourceStatus.Ended or SourceStatus.Failed) return 0;
        try
        {
            var got = pipeline.Read(stereo, frames);
            if (got < frames) Status = SourceStatus.Ended;
            return got;
        }
        catch (Exception e)
        {
            Status = SourceStatus.Failed;
            Failure = $"cannot read the file: {e.Message}";
            return 0;
        }
    }

    public void Seek(double seconds)
    {
        if (Status == SourceStatus.Failed) return;
        try
        {
            pipeline.Seek(seconds);
            Status = SourceStatus.Playing;
        }
        catch (Exception e)
        {
            Status = SourceStatus.Failed;
            Failure = $"cannot seek in the file: {e.Message}";
        }
    }

    public bool WaitForData(TimeSpan timeout) => true;

    public void Dispose() => pipeline.Dispose();
}

/// <summary>
/// Un file remoto: lo scaricamento va avanti in sottofondo e un lavoratore decodifica qualche secondo in anticipo in un
/// nastro. La resa legge solo dal nastro e non aspetta mai la rete: se il nastro è vuoto la sorgente è a secco.
/// </summary>
internal sealed class PrefetchSource : ITrackSource
{
    private readonly ProgressiveDownload download;
    private readonly Stream stream;
    private readonly StereoPipeline pipeline;
    private readonly object gate = new();
    private readonly float[] ring;          // stereo intrecciato
    private readonly int capacity;          // in campioni
    private readonly int keepUpFrames;
    private int head;                       // dove legge la resa
    private int count;                      // campioni pronti
    private bool ended;
    private string? failure;
    private double? pendingSeek;
    private int generation;
    private bool disposed;
    private readonly Thread worker;

    private PrefetchSource(ProgressiveDownload download, Stream stream, StereoPipeline pipeline, int engineRate)
    {
        this.download = download;
        this.stream = stream;
        this.pipeline = pipeline;
        capacity = engineRate * 6;
        keepUpFrames = engineRate * 2;
        ring = new float[capacity * 2];
        worker = new Thread(Feed) { IsBackground = true, Name = "player-prefetch" };
        worker.Start();
    }

    /// <summary>Comincia a scaricare, apre il decodificatore sui primi byte e parte col lavoratore.</summary>
    public static async Task<PrefetchSource> OpenAsync(HttpClient http, EngineItem item, int engineRate, CancellationToken cancellation)
    {
        var download = await ProgressiveDownload.StartAsync(http, item.Url, item.Headers, cancellation).ConfigureAwait(false);
        try
        {
            var type = item.Mime ?? download.ContentType;
            if (type is not null && (type.Contains("mpegurl", StringComparison.OrdinalIgnoreCase) || type.Contains("x-mpegURL", StringComparison.OrdinalIgnoreCase)))
                throw EngineException.Unsupported("HLS playlists cannot be processed");
            var stream = download.OpenStream();
            var name = Path.GetFileName(item.Url.AbsolutePath);
            OpenedAudio audio;
            try
            {
                audio = await Task.Run(() => AudioFileDecoder.Open(stream, type, string.IsNullOrEmpty(name) ? null : name), cancellation).ConfigureAwait(false);
            }
            catch (AudioFileDecoder.DecodeException e) when (e.Kind == AudioFileDecoder.DecodeErrorKind.NoAudioTrack)
            {
                throw EngineException.Unsupported("no audio track that can be processed (HLS or not audio)");
            }
            catch (AudioFileDecoder.DecodeException e)
            {
                throw EngineException.LoadFailed(e.Message);
            }
            return new PrefetchSource(download, stream, new StereoPipeline(audio, engineRate), engineRate);
        }
        catch
        {
            download.Dispose();
            throw;
        }
    }

    public double Duration => pipeline.Duration;
    public bool IsRemote => true;
    public int? HttpStatus => download.StatusCode;

    public SourceStatus Status
    {
        get
        {
            lock (gate)
            {
                if (count > 0) return SourceStatus.Playing;
                if (failure is not null) return SourceStatus.Failed;
                if (ended && pendingSeek is null) return SourceStatus.Ended;
                return SourceStatus.Starved;
            }
        }
    }

    public string? Failure { get { lock (gate) return failure; } }

    public bool IsLikelyToKeepUp
    {
        get
        {
            lock (gate) return count >= keepUpFrames || (ended && pendingSeek is null) || failure is not null || download.Completed;
        }
    }

    public IReadOnlyList<TimeRange> BufferedRanges
    {
        get
        {
            var fraction = download.Fraction;
            return Duration > 0 && fraction > 0 ? [new TimeRange(0, Duration * fraction)] : [];
        }
    }

    public long Progress => download.Downloaded;

    public int Read(Span<float> stereo, int frames)
    {
        lock (gate)
        {
            var n = Math.Min(frames, count);
            var first = Math.Min(n, capacity - head);
            ring.AsSpan(head * 2, first * 2).CopyTo(stereo);
            if (n > first) ring.AsSpan(0, (n - first) * 2).CopyTo(stereo[(first * 2)..]);
            head = (head + n) % capacity;
            count -= n;
            if (n > 0) Monitor.PulseAll(gate);
            return n;
        }
    }

    public void Seek(double seconds)
    {
        lock (gate)
        {
            // Quello che c'è nel nastro è del punto di prima: via subito, il lavoratore riparte da qui.
            pendingSeek = seconds;
            generation++;
            head = 0;
            count = 0;
            ended = false;
            Monitor.PulseAll(gate);
        }
    }

    public bool WaitForData(TimeSpan timeout)
    {
        var deadline = DateTime.UtcNow + timeout;
        lock (gate)
        {
            while (count == 0 && failure is null && !(ended && pendingSeek is null) && !disposed)
            {
                var left = deadline - DateTime.UtcNow;
                if (left <= TimeSpan.Zero) return false;
                Monitor.Wait(gate, left);
            }
            return true;
        }
    }

    private void Feed()
    {
        const int chunk = 4096;
        var buffer = new float[chunk * 2];
        while (true)
        {
            int mine;
            double? seek;
            lock (gate)
            {
                while (!disposed && pendingSeek is null && (ended || failure is not null || capacity - count < chunk))
                    Monitor.Wait(gate, 250);
                if (disposed) return;
                seek = pendingSeek;
                pendingSeek = null;
                mine = generation;
            }
            int got;
            try
            {
                if (seek is { } seconds) pipeline.Seek(seconds);
                got = pipeline.Read(buffer, chunk);
            }
            catch (Exception e) when (e is not ObjectDisposedException)
            {
                lock (gate)
                {
                    if (mine == generation && failure is null) failure = Describe(e);
                    Monitor.PulseAll(gate);
                }
                continue;
            }
            catch (ObjectDisposedException)
            {
                return;
            }
            lock (gate)
            {
                // Un salto chiesto mentre si decodificava rende vecchio questo pezzo.
                if (mine != generation) continue;
                var tail = (head + count) % capacity;
                var first = Math.Min(got, capacity - tail);
                buffer.AsSpan(0, first * 2).CopyTo(ring.AsSpan(tail * 2));
                if (got > first) buffer.AsSpan(first * 2, (got - first) * 2).CopyTo(ring);
                count += got;
                if (got < chunk) ended = true;
                Monitor.PulseAll(gate);
            }
        }
    }

    private string Describe(Exception e)
    {
        var inner = e is IOException { InnerException: { } cause } ? cause : e;
        return $"network error: {ProgressiveDownload.Describe(inner)}";
    }

    public void Dispose()
    {
        lock (gate)
        {
            disposed = true;
            Monitor.PulseAll(gate);
        }
        download.Dispose();
        if (Thread.CurrentThread != worker) worker.Join(TimeSpan.FromSeconds(2));
        pipeline.Dispose();
        stream.Dispose();
    }
}
