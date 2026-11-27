// Il file remoto scaricato a pezzi, in memoria, mentre lo si suona. Prende il posto del caricamento progressivo che
// sul Mac fa AVPlayer: una richiesta sola, in ordine, con le intestazioni del brano.
using System.Net;

namespace PlayerAudio;

/// <summary>
/// Scarica un indirizzo in memoria e lo offre come flusso che si può spostare: chi legge un tratto non ancora arrivato
/// aspetta che arrivi (o che il trasferimento finisca o si rompa). Chi si sposta in avanti, per esempio un formato che
/// legge la coda del file all'apertura, aspetta che lo scaricamento arrivi lì.
/// </summary>
internal sealed class ProgressiveDownload : IDisposable
{
    private const int ChunkSize = 64 * 1024;

    private readonly object gate = new();
    private readonly List<byte[]> chunks = [];
    private readonly CancellationTokenSource cancel = new();
    private long downloaded;
    private bool completed;
    private Exception? error;
    private bool disposed;

    /// <summary>La lunghezza dichiarata dal server; -1 se non la dice (si sa a scaricamento finito).</summary>
    public long DeclaredLength { get; }
    public string? ContentType { get; }
    public int StatusCode { get; }
    public Uri Url { get; }

    private ProgressiveDownload(Uri url, long declaredLength, string? contentType, int statusCode)
    {
        Url = url;
        DeclaredLength = declaredLength;
        ContentType = contentType;
        StatusCode = statusCode;
    }

    /// <summary>
    /// Manda la richiesta e aspetta le intestazioni della risposta. Uno stato che non è un successo diventa un errore
    /// che lo dice (<c>(HTTP 404)</c>). Il corpo arriva poi da solo, in sottofondo.
    /// </summary>
    public static async Task<ProgressiveDownload> StartAsync(HttpClient http, Uri url, IReadOnlyDictionary<string, string> headers,
                                                             CancellationToken cancellation)
    {
        var request = new HttpRequestMessage(HttpMethod.Get, url);
        foreach (var (name, value) in headers) request.Headers.TryAddWithoutValidation(name, value);
        HttpResponseMessage response;
        try
        {
            response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellation).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception e)
        {
            throw EngineException.LoadFailed($"cannot reach the server: {e.Message}");
        }
        if (!response.IsSuccessStatusCode)
        {
            var code = (int)response.StatusCode;
            response.Dispose();
            throw EngineException.LoadFailed($"the server refused the file: {Reason(response.StatusCode)} (HTTP {code})");
        }
        var type = response.Content.Headers.ContentType?.MediaType;
        var length = response.Content.Headers.ContentLength ?? -1;
        var download = new ProgressiveDownload(url, length, type, (int)response.StatusCode);
        _ = Task.Run(() => download.Copy(response));
        return download;
    }

    private static string Reason(HttpStatusCode code) => code switch
    {
        HttpStatusCode.NotFound => "not found",
        HttpStatusCode.Forbidden => "forbidden",
        HttpStatusCode.Unauthorized => "unauthorized",
        _ => code.ToString(),
    };

    private async Task Copy(HttpResponseMessage response)
    {
        try
        {
            using (response)
            await using (var body = await response.Content.ReadAsStreamAsync(cancel.Token).ConfigureAwait(false))
            {
                while (true)
                {
                    var chunk = new byte[ChunkSize];
                    var filled = 0;
                    while (filled < ChunkSize)
                    {
                        var n = await body.ReadAsync(chunk.AsMemory(filled), cancel.Token).ConfigureAwait(false);
                        if (n <= 0) break;
                        filled += n;
                        // Si pubblica subito quello che è arrivato: chi aspetta pochi byte non aspetta il pezzo intero.
                        Publish(chunk, filled);
                    }
                    if (filled < ChunkSize)
                    {
                        Finish(null);
                        return;
                    }
                }
            }
        }
        catch (Exception e)
        {
            Finish(e is OperationCanceledException && cancel.IsCancellationRequested ? null : e);
        }
    }

    private void Publish(byte[] chunk, int filled)
    {
        lock (gate)
        {
            var index = (int)(downloaded / ChunkSize);
            if (index == chunks.Count) chunks.Add(chunk);
            downloaded = (long)index * ChunkSize + filled;
            Monitor.PulseAll(gate);
        }
    }

    private void Finish(Exception? failure)
    {
        lock (gate)
        {
            completed = true;
            error = failure;
            Monitor.PulseAll(gate);
        }
    }

    /// <summary>I byte arrivati finora.</summary>
    public long Downloaded { get { lock (gate) return downloaded; } }
    /// <summary>Vero se il trasferimento è finito (bene o male).</summary>
    public bool Completed { get { lock (gate) return completed; } }
    /// <summary>L'errore che ha interrotto il trasferimento, se c'è.</summary>
    public Exception? Error { get { lock (gate) return error; } }

    /// <summary>La lunghezza totale, se si sa già.</summary>
    public long KnownLength
    {
        get
        {
            lock (gate)
            {
                if (completed && error is null) return downloaded;
                return DeclaredLength;
            }
        }
    }

    /// <summary>Quanto è arrivato, da 0 a 1 (0 se la lunghezza non si sa).</summary>
    public double Fraction
    {
        get
        {
            lock (gate)
            {
                if (completed && error is null) return 1;
                return DeclaredLength > 0 ? Math.Min((double)downloaded / DeclaredLength, 1) : 0;
            }
        }
    }

    /// <summary>Un lettore nuovo, dall'inizio. Ogni lettore ha la sua posizione.</summary>
    public Stream OpenStream() => new Reader(this);

    /// <summary>Copia da <paramref name="offset"/> aspettando i byte che mancano. Zero solo a fine file.</summary>
    private int ReadAt(long offset, Span<byte> buffer)
    {
        lock (gate)
        {
            while (true)
            {
                if (disposed) throw new ObjectDisposedException(nameof(ProgressiveDownload));
                if (offset < downloaded)
                {
                    var available = (int)Math.Min(buffer.Length, downloaded - offset);
                    var copied = 0;
                    while (copied < available)
                    {
                        var position = offset + copied;
                        var chunk = chunks[(int)(position / ChunkSize)];
                        var inside = (int)(position % ChunkSize);
                        var n = Math.Min(available - copied, ChunkSize - inside);
                        chunk.AsSpan(inside, n).CopyTo(buffer[copied..]);
                        copied += n;
                    }
                    return copied;
                }
                if (completed)
                {
                    if (error is not null) throw new IOException(Describe(error), error);
                    return 0;
                }
                if (DeclaredLength >= 0 && offset >= DeclaredLength) return 0;
                Monitor.Wait(gate, 250);
            }
        }
    }

    /// <summary>Aspetta che la lunghezza sia nota (subito, se il server l'ha detta).</summary>
    private long WaitForLength()
    {
        lock (gate)
        {
            while (true)
            {
                if (DeclaredLength >= 0) return DeclaredLength;
                if (completed) return downloaded;
                if (disposed) throw new ObjectDisposedException(nameof(ProgressiveDownload));
                Monitor.Wait(gate, 250);
            }
        }
    }

    /// <summary>La descrizione di un errore di rete, con lo stato HTTP se c'è.</summary>
    public static string Describe(Exception error) => error switch
    {
        HttpRequestException { StatusCode: { } code } => $"{error.Message} (HTTP {(int)code})",
        _ => error.Message,
    };

    public void Dispose()
    {
        lock (gate)
        {
            if (disposed) return;
            disposed = true;
            Monitor.PulseAll(gate);
        }
        cancel.Cancel();
    }

    private sealed class Reader(ProgressiveDownload owner) : Stream, IFlussoCheCresce
    {
        private long position;

        public bool Completo => owner.Completed && owner.Error is null;

        public override bool CanRead => true;
        public override bool CanSeek => true;
        public override bool CanWrite => false;
        public override long Length => owner.WaitForLength();

        public override long Position
        {
            get => position;
            set => position = Math.Max(value, 0);
        }

        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

        public override int Read(Span<byte> buffer)
        {
            if (buffer.IsEmpty) return 0;
            var n = owner.ReadAt(position, buffer);
            position += n;
            return n;
        }

        public override long Seek(long offset, SeekOrigin origin)
        {
            Position = origin switch
            {
                SeekOrigin.Begin => offset,
                SeekOrigin.Current => position + offset,
                _ => Length + offset,
            };
            return position;
        }

        public override void Flush() { }
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
