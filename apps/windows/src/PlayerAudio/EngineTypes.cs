// Traduzione di Packages/PlayerAudio/Sources/PlayerAudio/EngineTypes.swift.
using System.Text.Json.Serialization;
using PlayerDSP;
using PlayerModels;

namespace PlayerAudio;

/// <summary>Quello che il motore deve sapere di un brano per suonarlo. Volutamente piccolo.</summary>
public sealed record EngineItem
{
    /// <summary>Identificativo stabile del brano: è anche la chiave con cui si ricordano le misure di volume.</summary>
    public string Id { get; init; }
    /// <summary>File locale o file remoto scaricato a pezzi (WAV, FLAC, MP3, AAC…). Le liste HLS non sono ammesse.</summary>
    public Uri Url { get; init; }
    /// <summary>Intestazioni da mandare con la richiesta (un token, per esempio).</summary>
    public IReadOnlyDictionary<string, string> Headers { get; init; }
    /// <summary>La durata che la sorgente dichiara, mostrata finché quella vera non è nota.</summary>
    public double? DurationHint { get; init; }
    /// <summary>Il volume percepito in LUFS, se la sorgente lo sa.</summary>
    public double? LoudnessLUFS { get; init; }
    /// <summary>Brani con lo stesso album di fila non vengono dissolti (in modo "intelligente") e possono condividere il guadagno.</summary>
    public string? AlbumId { get; init; }
    /// <summary>Vero se è solo un'anteprima.</summary>
    public bool IsPreview { get; init; }
    /// <summary>Il tipo dichiarato dalla sorgente (<c>audio/mpeg</c>…), aiuta a scegliere il decodificatore.</summary>
    public string? Mime { get; init; }

    public EngineItem(string id, Uri url, IReadOnlyDictionary<string, string>? headers = null, double? durationHint = null,
                      double? loudnessLUFS = null, string? albumId = null, bool isPreview = false, string? mime = null)
    {
        Id = id;
        Url = url;
        Headers = headers ?? new Dictionary<string, string>();
        DurationHint = durationHint;
        LoudnessLUFS = loudnessLUFS;
        AlbumId = albumId;
        IsPreview = isPreview;
        Mime = mime;
    }

    /// <summary>Il brano del motore per quello che una sorgente ha trovato (come fa il lettore sul Mac).</summary>
    public static EngineItem From(Playable playable, string id, double? durationHint = null, string? albumId = null) =>
        new(id, playable.Url, playable.Headers, playable.DurationMs is { } ms ? ms / 1000.0 : durationHint,
            playable.LoudnessLufs, albumId, playable.IsPreview, playable.Mime);

    /// <summary>Vero se è un file sul disco.</summary>
    public bool IsLocal => Url.IsFile;

    public bool Equals(EngineItem? other) =>
        other is not null && Id == other.Id && Url == other.Url && Collections.SameMap(Headers, other.Headers) &&
        DurationHint == other.DurationHint && LoudnessLUFS == other.LoudnessLUFS && AlbumId == other.AlbumId &&
        IsPreview == other.IsPreview && Mime == other.Mime;

    public override int GetHashCode() => HashCode.Combine(Id, Url, AlbumId, IsPreview);

    public override string ToString() => $"EngineItem({Id})";
}

/// <summary>Le impostazioni audio che l'app salva e rimette. I campi JSON sono quelli di Swift.</summary>
public sealed record AudioSettings
{
    public const double MaximumCrossfade = 12.0;

    private readonly double crossfadeSeconds;

    [JsonPropertyName("eq")] public EQSettings Eq { get; init; } = EQSettings.Flat;
    [JsonPropertyName("normalization")] public NormalizationTarget Normalization { get; init; } = NormalizationTarget.Normal;
    /// <summary>
    /// Un guadagno solo per tutti i brani di un album. Il volume dell'album è quello dato con
    /// <see cref="AudioEngine.SetAlbumLoudness"/>; se manca, la stima dai brani dell'album già misurati, rifatta a ogni
    /// brano misurato in più (con un brano solo l'album vale quanto lui). Senza nessuna misura dell'album vale il brano.
    /// </summary>
    [JsonPropertyName("albumMode")] public bool AlbumMode { get; init; }
    /// <summary>Da 0 a 12 secondi. Zero è spento davvero: i brani si attaccano senza sovrapporsi.</summary>
    [JsonPropertyName("crossfadeSeconds")]
    public double CrossfadeSeconds { get => crossfadeSeconds; init => crossfadeSeconds = ClampCrossfade(value); }
    /// <summary>Niente dissolvenza fra due brani di fila dello stesso album.</summary>
    [JsonPropertyName("smartCrossfade")] public bool SmartCrossfade { get; init; } = true;
    /// <summary>Salta il silenzio in coda a un brano e in testa al successivo.</summary>
    [JsonPropertyName("trimSilence")] public bool TrimSilence { get; init; }
    [JsonPropertyName("limiterEnabled")] public bool LimiterEnabled { get; init; } = true;
    [JsonPropertyName("mono")] public bool Mono { get; init; }
    /// <summary>Ricorda una curva di equalizzatore per ogni uscita audio e la rimette quando l'uscita cambia.</summary>
    [JsonPropertyName("rememberEQPerDevice")] public bool RememberEQPerDevice { get; init; }
    /// <summary>Identificativo dell'uscita → curva ricordata.</summary>
    [JsonPropertyName("deviceEQ")] public IReadOnlyDictionary<string, EQSettings> DeviceEQ { get; init; } = new Dictionary<string, EQSettings>();

    public AudioSettings() { }

    public AudioSettings(EQSettings? eq = null, NormalizationTarget normalization = NormalizationTarget.Normal, bool albumMode = false,
                         double crossfadeSeconds = 0, bool smartCrossfade = true, bool trimSilence = false, bool limiterEnabled = true,
                         bool mono = false, bool rememberEQPerDevice = false, IReadOnlyDictionary<string, EQSettings>? deviceEQ = null)
    {
        Eq = eq ?? EQSettings.Flat;
        Normalization = normalization;
        AlbumMode = albumMode;
        CrossfadeSeconds = crossfadeSeconds;
        SmartCrossfade = smartCrossfade;
        TrimSilence = trimSilence;
        LimiterEnabled = limiterEnabled;
        Mono = mono;
        RememberEQPerDevice = rememberEQPerDevice;
        DeviceEQ = deviceEQ ?? new Dictionary<string, EQSettings>();
    }

    /// <summary>Le stesse impostazioni con una curva ricordata per un'uscita in più (o cambiata).</summary>
    public AudioSettings RememberingEQ(string deviceUid, EQSettings eq)
    {
        var map = new Dictionary<string, EQSettings>(DeviceEQ) { [deviceUid] = eq };
        return this with { DeviceEQ = map };
    }

    internal static double ClampCrossfade(double value) => double.IsFinite(value) ? Math.Min(Math.Max(value, 0), MaximumCrossfade) : 0;

    public bool Equals(AudioSettings? other) =>
        other is not null && Eq == other.Eq && Normalization == other.Normalization && AlbumMode == other.AlbumMode &&
        crossfadeSeconds.Equals(other.crossfadeSeconds) && SmartCrossfade == other.SmartCrossfade && TrimSilence == other.TrimSilence &&
        LimiterEnabled == other.LimiterEnabled && Mono == other.Mono && RememberEQPerDevice == other.RememberEQPerDevice &&
        Collections.SameMap(DeviceEQ, other.DeviceEQ);

    public override int GetHashCode() => HashCode.Combine(Eq, Normalization, AlbumMode, crossfadeSeconds, SmartCrossfade, TrimSilence, LimiterEnabled, Mono);
}

/// <summary>I tipi di stato del motore.</summary>
public enum EngineStateKind
{
    Idle,
    Loading,
    Playing,
    Paused,
    /// <summary>La rete non tiene il passo: l'audio riparte da solo appena c'è abbastanza da suonare. Dopo
    /// <see cref="AudioEngine.BufferingTimeout"/> senza progressi diventa <see cref="Failed"/>.</summary>
    Buffering,
    /// <summary>Il brano è finito e non ce n'era un altro pronto.</summary>
    Ended,
    Failed,
}

/// <summary>Lo stato del motore, da osservare nell'interfaccia. Solo <see cref="EngineStateKind.Failed"/> porta un messaggio.</summary>
public readonly record struct EngineState(EngineStateKind Kind, string? Message = null)
{
    public static readonly EngineState Idle = new(EngineStateKind.Idle);
    public static readonly EngineState Loading = new(EngineStateKind.Loading);
    public static readonly EngineState Playing = new(EngineStateKind.Playing);
    public static readonly EngineState Paused = new(EngineStateKind.Paused);
    public static readonly EngineState Buffering = new(EngineStateKind.Buffering);
    public static readonly EngineState Ended = new(EngineStateKind.Ended);
    public static EngineState Failed(string message) => new(EngineStateKind.Failed, message);

    public bool IsFailed => Kind == EngineStateKind.Failed;

    public override string ToString() => Message is null ? Kind.ToString() : $"{Kind}({Message})";
}

/// <summary>Quello che il motore racconta a chi lo usa.</summary>
public abstract record AudioEngineEvent
{
    private AudioEngineEvent() { }

    /// <summary>Un brano è arrivato in fondo da solo.</summary>
    public sealed record ItemEnded(EngineItem Item) : AudioEngineEvent;
    /// <summary>Si è passati da un brano a un altro (da solo, o con un salto).</summary>
    public sealed record Transition(EngineItem? From, EngineItem To) : AudioEngineEvent;
    /// <summary>Il brano sta per finire e non c'è un seguito pronto: è il momento di chiamare <see cref="AudioEngine.PrepareNext"/>.</summary>
    public sealed record NeedsNext(EngineItem After) : AudioEngineEvent;
    /// <summary>Un brano non si è potuto suonare.</summary>
    public sealed record Failed(EngineItem? Item, string Message) : AudioEngineEvent;
}

/// <summary>Perché un brano non si può suonare.</summary>
public enum EngineErrorKind
{
    /// <summary>Formato che questo motore non tratta (liste HLS, o nessuna traccia audio).</summary>
    Unsupported,
    LoadFailed,
    Superseded,
}

public sealed class EngineException(EngineErrorKind kind, string why = "") : Exception(Describe(kind, why))
{
    public EngineErrorKind Kind { get; } = kind;
    public string Why { get; } = why;

    public static EngineException Unsupported(string why) => new(EngineErrorKind.Unsupported, why);
    public static EngineException LoadFailed(string why) => new(EngineErrorKind.LoadFailed, why);
    public static EngineException Superseded() => new(EngineErrorKind.Superseded);

    private static string Describe(EngineErrorKind kind, string why) => kind switch
    {
        EngineErrorKind.Unsupported => $"unsupported: {why}",
        EngineErrorKind.Superseded => "superseded",
        _ => why,
    };
}

/// <summary>Un'uscita audio del sistema.</summary>
public sealed record OutputDevice(string Uid, string Name, bool IsDefault)
{
    public string Id => Uid;
}

/// <summary>Un tratto di brano in secondi (per esempio quello già scaricato).</summary>
public readonly record struct TimeRange(double Start, double End);

/// <summary>Quando misurare da soli il volume dei brani che non lo dichiarano.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<LoudnessAnalysisPolicy>))]
public enum LoudnessAnalysisPolicy
{
    /// <summary>Mai: si usa solo quello che dichiara la sorgente o che è già in memoria.</summary>
    [JsonStringEnumMemberName("never")] Never,
    /// <summary>Solo i file sul disco (misurarli non costa rete).</summary>
    [JsonStringEnumMemberName("localFiles")] LocalFiles,
    /// <summary>Anche i file remoti: vengono scaricati una seconda volta per essere misurati.</summary>
    [JsonStringEnumMemberName("all")] All,
}
