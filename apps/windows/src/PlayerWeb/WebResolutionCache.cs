// Traduzione di Packages/PlayerWeb/Sources/PlayerWeb/WebResolutionCache.swift. Lo stesso file JSON del Mac.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerWeb;

/// <summary>
/// La memoria di quale video corrisponde a quale brano: un piccolo file JSON, così lo stesso brano non si cerca due volte.
/// Si ricorda anche «non c'è», per qualche giorno. In Swift è un actor: qui un lucchetto.
/// </summary>
public sealed class WebResolutionCache
{
    public sealed record Entry
    {
        [JsonPropertyName("durationMs")] public int? DurationMs { get; init; }
        /// <summary>Secondi dal 1970, come il <c>secondsSince1970</c> di Swift.</summary>
        [JsonPropertyName("savedAt")] public double SavedAt { get; init; }
        [JsonPropertyName("videoID")] public string? VideoId { get; init; }
        /// <summary>
        /// Vero se il video non è la stessa registrazione trovata dalla ricerca ma una versione scelta (da chi ascolta, o
        /// da sola quando la ricerca stretta non trovava niente): la barra offre di cambiarla. Manca nei file vecchi.
        /// </summary>
        [JsonPropertyName("alternate"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? Alternate { get; init; }
    }

    public enum LookupKind
    {
        /// <summary>Mai cercato, o la memoria è scaduta.</summary>
        Unknown,
        /// <summary>Cercato e non trovato, di recente.</summary>
        Missing,
        Found,
    }

    public readonly record struct Lookup(LookupKind Kind, string? VideoId = null, int? DurationMs = null)
    {
        public static readonly Lookup Unknown = new(LookupKind.Unknown);
        public static readonly Lookup Missing = new(LookupKind.Missing);
        public static Lookup Found(string videoId, int? durationMs) => new(LookupKind.Found, videoId, durationMs);
    }

    public const string FileName = "youtube-resolutions.json";
    internal const double FoundLifetime = 180 * 86_400;
    internal const double MissingLifetime = 7 * 86_400;
    internal const int Limit = 5_000;
    /// <summary>
    /// I «non c'è» scritti prima del 3 dicembre 2026 non contano più: allora la ricerca non provava le altre versioni,
    /// e tanti brani finivano sull'anteprima di trenta secondi anche se il sito li aveva interi.
    /// </summary>
    internal const double MissingValidSince = 1_796_256_000;

    readonly string _file;
    readonly Func<DateTimeOffset> _now;
    readonly object _lock = new();
    Dictionary<string, Entry>? _entries;

    public WebResolutionCache(string directory, Func<DateTimeOffset>? now = null)
    {
        _file = Path.Combine(directory, FileName);
        _now = now ?? (() => DateTimeOffset.UtcNow);
    }

    double NowSeconds => (_now() - DateTimeOffset.UnixEpoch).TotalSeconds;

    public Lookup Find(string key)
    {
        lock (_lock)
        {
            if (!Load().TryGetValue(key, out var entry)) return Lookup.Unknown;
            var age = NowSeconds - entry.SavedAt;
            if (entry.VideoId is { } videoId) return age < FoundLifetime ? Lookup.Found(videoId, entry.DurationMs) : Lookup.Unknown;
            return age < MissingLifetime && entry.SavedAt >= MissingValidSince ? Lookup.Missing : Lookup.Unknown;
        }
    }

    public void Store(string key, string videoId, int? durationMs, bool alternate = false) =>
        Write(key, new Entry { VideoId = videoId, DurationMs = durationMs, SavedAt = NowSeconds, Alternate = alternate ? true : null });

    /// <summary>Vero se per quel brano si ricorda una versione scelta, non la stessa registrazione della ricerca.</summary>
    public bool IsAlternate(string key)
    {
        lock (_lock) return Load().TryGetValue(key, out var entry) && entry.VideoId is not null && entry.Alternate == true;
    }

    public void StoreMissing(string key) => Write(key, new Entry { SavedAt = NowSeconds });

    public void Forget(string key)
    {
        lock (_lock)
        {
            var all = Load();
            if (!all.Remove(key)) return;
            Save(all);
        }
    }

    public int Count { get { lock (_lock) return Load().Count; } }

    void Write(string key, Entry entry)
    {
        lock (_lock)
        {
            var all = Load();
            all[key] = entry;
            // troppi: via i più vecchi
            if (all.Count > Limit)
            {
                foreach (var old in all.OrderBy(p => p.Value.SavedAt).Take(all.Count - Limit).Select(p => p.Key).ToList()) all.Remove(old);
            }
            Save(all);
        }
    }

    Dictionary<string, Entry> Load()
    {
        if (_entries is not null) return _entries;
        Dictionary<string, Entry>? loaded = null;
        try
        {
            // un file rovinato non è un errore: si riparte da vuoto
            if (File.Exists(_file)) loaded = JsonSerializer.Deserialize<Dictionary<string, Entry>>(File.ReadAllBytes(_file), Json.Options);
        }
        catch (Exception e) when (e is JsonException or IOException or UnauthorizedAccessException) { }
        _entries = loaded ?? new Dictionary<string, Entry>(StringComparer.Ordinal);
        return _entries;
    }

    void Save(Dictionary<string, Entry> all)
    {
        try
        {
            // le chiavi in ordine, come le scrive Swift
            var sorted = new SortedDictionary<string, Entry>(all, StringComparer.Ordinal);
            var data = JsonSerializer.SerializeToUtf8Bytes(sorted, Json.Options);
            Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
            var temp = _file + ".tmp";
            File.WriteAllBytes(temp, data);
            File.Move(temp, _file, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
