// Traduzione di Packages/PlayerModels/Sources/PlayerModels/Playable.swift.
using System.Text.Json.Serialization;

namespace PlayerModels;

/// <summary>L'audio di un brano come lo dà una sorgente: un indirizzo da suonare, e quello che la sorgente sa di lui.</summary>
public sealed record Playable
{
    [JsonPropertyName("url")] public required Uri Url { get; init; }
    /// <summary>Intestazioni da mandare con la richiesta (un token, per esempio).</summary>
    [JsonPropertyName("headers")] public IReadOnlyDictionary<string, string> Headers { get; init; } = new Dictionary<string, string>();
    /// <summary>La sorgente che l'ha trovato: <c>local</c>, <c>audius</c>, <c>archive</c>, <c>subsonic</c>, <c>preview</c>…</summary>
    [JsonPropertyName("sourceID")] public required string SourceId { get; init; }
    /// <summary>Vero se è solo un'anteprima di trenta secondi.</summary>
    [JsonPropertyName("isPreview")] public bool IsPreview { get; init; }
    [JsonPropertyName("durationMs")] public int? DurationMs { get; init; }
    [JsonPropertyName("mime")] public string? Mime { get; init; }
    /// <summary>Il volume percepito del brano in LUFS, se la sorgente lo sa.</summary>
    [JsonPropertyName("loudnessLUFS")] public double? LoudnessLufs { get; init; }

    public bool Equals(Playable? other) =>
        other is not null && Url == other.Url && SourceId == other.SourceId && IsPreview == other.IsPreview &&
        DurationMs == other.DurationMs && Mime == other.Mime && LoudnessLufs == other.LoudnessLufs &&
        Collections.SameMap(Headers, other.Headers);

    public override int GetHashCode() => HashCode.Combine(Url, SourceId, IsPreview);
}
