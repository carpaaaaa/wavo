// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/LoudnessAnalyzer.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerDSP;
using PlayerModels;

namespace PlayerAudio;

/// <summary>Quello che si è misurato di un brano una volta per tutte. I campi JSON sono quelli di Swift.</summary>
public sealed record TrackAnalysis
{
    /// <summary>Volume integrato in LUFS. <c>null</c> se il brano è tutto sotto la soglia (silenzio).</summary>
    [JsonPropertyName("integratedLUFS")] public double? IntegratedLUFS { get; init; }
    /// <summary>Picco vero stimato, in dBTP.</summary>
    [JsonPropertyName("truePeakDB")] public double TruePeakDB { get; init; }
    /// <summary>Picco dei campioni, in dBFS.</summary>
    [JsonPropertyName("samplePeakDB")] public double SamplePeakDB { get; init; }
    /// <summary>Silenzio in testa e in coda (sotto -60 dBFS), in secondi.</summary>
    [JsonPropertyName("leadingSilence")] public double LeadingSilence { get; init; }
    [JsonPropertyName("trailingSilence")] public double TrailingSilence { get; init; }
    [JsonPropertyName("duration")] public double Duration { get; init; }
    /// <summary>L'album a cui appartiene, per il guadagno d'album.</summary>
    [JsonPropertyName("albumID")] public string? AlbumId { get; init; }

    public TrackAnalysis() { }

    public TrackAnalysis(double? integratedLUFS, double truePeakDB, double samplePeakDB, double leadingSilence, double trailingSilence,
                         double duration, string? albumId = null)
    {
        IntegratedLUFS = integratedLUFS;
        TruePeakDB = truePeakDB;
        SamplePeakDB = samplePeakDB;
        LeadingSilence = leadingSilence;
        TrailingSilence = trailingSilence;
        Duration = duration;
        AlbumId = albumId;
    }

    [JsonIgnore] public TrackTiming Timing => new(Duration, LeadingSilence, TrailingSilence);
}

/// <summary>
/// Misura il volume dei brani più in fretta del tempo reale e ricorda i risultati in un piccolo file JSON.
///
/// I file remoti vengono prima scaricati nella cartella di appoggio (con le intestazioni del brano), misurati e
/// cancellati. La chiave con cui si ricorda una misura la sceglie chi chiama: di solito l'identificativo del brano.
/// Un attore in Swift: qui un lucchetto asincrono.
/// </summary>
public sealed class LoudnessAnalyzer
{
    public enum AnalysisErrorKind { Download, NoAudio }

    public sealed class AnalysisException(AnalysisErrorKind kind, string message) : Exception(message)
    {
        public AnalysisErrorKind Kind { get; } = kind;
    }

    private static readonly HttpClient SharedHttp = new();

    public string CacheDirectory { get; }
    private readonly HttpClient http;
    private readonly SemaphoreSlim gate = new(1, 1);
    private Dictionary<string, TrackAnalysis> entries = [];
    private bool loaded;
    private readonly Dictionary<string, Task<TrackAnalysis>> running = [];

    /// <param name="cacheDirectory">Dove tenere il file delle misure e gli scaricamenti di passaggio. Di serie una cartella fra le cache dell'utente.</param>
    /// <param name="httpClient">Il client per i file remoti (le prove ne danno uno finto).</param>
    public LoudnessAnalyzer(string? cacheDirectory = null, HttpClient? httpClient = null)
    {
        CacheDirectory = cacheDirectory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolderOption.Create),
            "PlayerAudio");
        http = httpClient ?? SharedHttp;
    }

    private string CacheFile => Path.Combine(CacheDirectory, "loudness.json");

    // Memoria

    /// <summary>La misura ricordata per una chiave, se c'è.</summary>
    public async Task<TrackAnalysis?> Cached(string key)
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try
        {
            LoadIfNeeded();
            return entries.GetValueOrDefault(key);
        }
        finally { gate.Release(); }
    }

    /// <summary>Ricorda una misura fatta altrove (per esempio letta dai tag del file).</summary>
    public async Task Store(TrackAnalysis analysis, string key)
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try
        {
            LoadIfNeeded();
            entries[key] = analysis;
            Save();
        }
        finally { gate.Release(); }
    }

    public async Task RemoveAll()
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try
        {
            entries = [];
            loaded = true;
            try { File.Delete(CacheFile); } catch (Exception) { }
        }
        finally { gate.Release(); }
    }

    /// <summary>Volume e picco di un album, stimati dai suoi brani già misurati. <c>null</c> se non se ne conosce nessuno.</summary>
    public async Task<(double Lufs, double TruePeakDB)?> AlbumLoudness(string albumId)
    {
        await gate.WaitAsync().ConfigureAwait(false);
        try
        {
            LoadIfNeeded();
            var tracks = entries.Values.Where(t => t.AlbumId == albumId).ToList();
            var lufs = NormalizationGain.AlbumLUFS(tracks.Where(t => t.IntegratedLUFS is not null)
                                                         .Select(t => (t.IntegratedLUFS!.Value, t.Duration)));
            if (lufs is not { } value) return null;
            return (value, tracks.Count > 0 ? tracks.Max(t => t.TruePeakDB) : 0);
        }
        finally { gate.Release(); }
    }

    // Misura

    /// <summary>Misura un brano del motore, usando il suo identificativo come chiave.</summary>
    public Task<TrackAnalysis> Analyze(EngineItem item) => Analyze(item.Url, item.Headers, item.Id, item.AlbumId);

    /// <summary>Misura un file locale o remoto. Se la chiave è già in memoria rende subito quella misura.</summary>
    public async Task<TrackAnalysis> Analyze(Uri url, IReadOnlyDictionary<string, string>? headers, string key, string? albumId = null)
    {
        Task<TrackAnalysis> task;
        await gate.WaitAsync().ConfigureAwait(false);
        try
        {
            LoadIfNeeded();
            if (entries.TryGetValue(key, out var known)) return known;
            // Due richieste per lo stesso brano aspettano la stessa misura invece di farla due volte.
            if (!running.TryGetValue(key, out task!))
            {
                var directory = CacheDirectory;
                var client = http;
                task = Task.Run(async () =>
                {
                    TrackAnalysis analysis;
                    if (url.IsUnc) throw new InvalidOperationException("network paths are not measured");
                    if (url.IsFile)
                    {
                        analysis = Measure(url.LocalPath);
                    }
                    else
                    {
                        var (local, mime) = await Download(url, headers ?? new Dictionary<string, string>(), directory, client).ConfigureAwait(false);
                        try { analysis = Measure(local, mime); }
                        finally { try { File.Delete(local); } catch (Exception) { } }
                    }
                    return analysis with { AlbumId = albumId };
                });
                running[key] = task;
            }
        }
        finally { gate.Release(); }

        try
        {
            var result = await task.ConfigureAwait(false);
            await gate.WaitAsync().ConfigureAwait(false);
            try
            {
                entries[key] = result;
                Save();
            }
            finally { gate.Release(); }
            return result;
        }
        finally
        {
            await gate.WaitAsync().ConfigureAwait(false);
            try { if (running.TryGetValue(key, out var current) && current == task) running.Remove(key); }
            finally { gate.Release(); }
        }
    }

    /// <summary>Misura un file sul disco senza toccare la memoria delle misure.</summary>
    public static TrackAnalysis Measure(string path, string? mimeType = null)
    {
        LoudnessMeter? meter = null;
        var silence = new SilenceDetector();
        var rate = 0.0;
        try
        {
            AudioFileDecoder.Read(path, mimeType, (samples, frames, format) =>
            {
                if (meter is null)
                {
                    meter = new LoudnessMeter(format.SampleRate, format.Channels, dualMono: true);
                    rate = format.SampleRate;
                }
                meter.ProcessInterleaved(samples, frames);
                if (format.Channels == 1) silence.Process(samples, default, frames, 1);
                else silence.Process(samples, samples[1..], frames, 2);
            });
        }
        catch (AudioFileDecoder.DecodeException e) when (e.Kind == AudioFileDecoder.DecodeErrorKind.NoAudioTrack)
        {
            throw new AnalysisException(AnalysisErrorKind.NoAudio, e.Message);
        }
        if (meter is null || !(rate > 0)) throw new AnalysisException(AnalysisErrorKind.NoAudio, "no audio");
        var integrated = meter.Integrated;
        return new TrackAnalysis(double.IsFinite(integrated) ? integrated : null, meter.TruePeakDB, meter.SamplePeakDB,
                                 silence.LeadingFrames / rate, silence.TrailingFrames / rate, silence.TotalFrames / rate);
    }

    /// <summary>Scarica un file remoto nella cartella di appoggio. Rende dove l'ha messo e il tipo dichiarato dal server.</summary>
    internal static async Task<(string Path, string? Mime)> Download(Uri url, IReadOnlyDictionary<string, string> headers, string directory,
                                                                    HttpClient client)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        foreach (var (name, value) in headers) request.Headers.TryAddWithoutValidation(name, value);
        HttpResponseMessage response;
        try
        {
            response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead).ConfigureAwait(false);
        }
        catch (Exception e)
        {
            throw new AnalysisException(AnalysisErrorKind.Download, e.Message);
        }
        using (response)
        {
            if (!response.IsSuccessStatusCode)
                throw new AnalysisException(AnalysisErrorKind.Download, $"HTTP {(int)response.StatusCode}");
            var folder = Path.Combine(directory, "downloads");
            Directory.CreateDirectory(folder);
            // L'estensione aiuta a capire il formato; se manca ci pensa il tipo dichiarato dal server.
            var extension = Path.GetExtension(url.AbsolutePath);
            var destination = Path.Combine(folder, Guid.NewGuid().ToString("N") + (string.IsNullOrEmpty(extension) ? ".audio" : extension));
            try
            {
                await using var file = File.Create(destination);
                await response.Content.CopyToAsync(file).ConfigureAwait(false);
            }
            catch (Exception e)
            {
                try { File.Delete(destination); } catch (Exception) { }
                throw new AnalysisException(AnalysisErrorKind.Download, e.Message);
            }
            return (destination, string.IsNullOrEmpty(extension) ? response.Content.Headers.ContentType?.MediaType : null);
        }
    }

    // File

    private void LoadIfNeeded()
    {
        if (loaded) return;
        loaded = true;
        try
        {
            if (!File.Exists(CacheFile)) return;
            var decoded = JsonSerializer.Deserialize<Dictionary<string, TrackAnalysis>>(File.ReadAllBytes(CacheFile), Json.Options);
            if (decoded is not null) entries = decoded;
        }
        catch (Exception)
        {
            // Un file rotto vale come nessun file: le misure si rifanno.
        }
    }

    private void Save()
    {
        try
        {
            Directory.CreateDirectory(CacheDirectory);
            var sorted = new SortedDictionary<string, TrackAnalysis>(entries, StringComparer.Ordinal);
            var temporary = CacheFile + ".tmp";
            File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(sorted, Json.Options));
            File.Move(temporary, CacheFile, overwrite: true);
        }
        catch (Exception)
        {
            // Senza file le misure restano in memoria fino alla chiusura: si rifaranno, non si perde altro.
        }
    }
}
