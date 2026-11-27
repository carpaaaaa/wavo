// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Library.swift.
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Cosa c'è nella libreria: brani piaciuti, album salvati, artisti seguiti.</summary>
[JsonConverter(typeof(OpenValueConverter<LibraryKind>))]
public readonly record struct LibraryKind(string RawValue) : IOpenValue<LibraryKind>
{
    public static LibraryKind Create(string rawValue) => new(rawValue);
    public static readonly LibraryKind Track = new("track");
    public static readonly LibraryKind Album = new("album");
    public static readonly LibraryKind Artist = new("artist");
    public override string ToString() => RawValue;
}

/// <summary>Una voce della libreria. Con <c>since</c> arrivano anche le cose tolte: <see cref="Removed"/> è vero e l'istantanea manca.</summary>
public sealed record LibraryEntry
{
    [JsonPropertyName("kind")] public required LibraryKind Kind { get; init; }
    [JsonPropertyName("key")] public required string Key { get; init; }
    /// <summary>L'istantanea com'è stata mandata. Per leggerla col suo tipo: <see cref="Track"/>, <see cref="Album"/>, <see cref="Artist"/>.</summary>
    [JsonPropertyName("snapshot")] public JsonValue? Snapshot { get; init => field = value is { IsNull: true } ? null : value; }
    [JsonPropertyName("removed")] public bool Removed { get; init; }
    [JsonPropertyName("added_at")] public ServerTime? AddedAt { get; init; }
    /// <summary>L'ultimo <see cref="UpdatedAt"/> ricevuto è il prossimo <c>since</c>.</summary>
    [JsonPropertyName("updated_at")] public required ServerTime UpdatedAt { get; init; }

    [JsonIgnore] public string Id => $"{Kind.RawValue}\n{Key}";

    [JsonIgnore]
    public Track? Track
    {
        get
        {
            if (Kind != LibraryKind.Track || Snapshot is null) return null;
            try
            {
                using var document = JsonDocument.Parse(Snapshot.ToJson());
                return TolerantTrack.Read(document.RootElement);
            }
            catch (JsonException) { return null; }
        }
    }

    [JsonIgnore] public AlbumSnapshot? Album => Kind == LibraryKind.Album && Snapshot is not null ? TryDecode<AlbumSnapshot>(Snapshot) : null;
    [JsonIgnore] public ArtistSnapshot? Artist => Kind == LibraryKind.Artist && Snapshot is not null ? TryDecode<ArtistSnapshot>(Snapshot) : null;

    static T? TryDecode<T>(JsonValue value) where T : class
    {
        try { return value.Decoded<T>(); }
        catch (Exception error) when (error is JsonException or FormatException or InvalidOperationException or NotSupportedException) { return null; }
    }
}

sealed record ImportResult
{
    [JsonPropertyName("added")] public required int Added { get; init; }
}

/// <summary>Tutto quello che è cambiato nella libreria da un certo momento, e da dove ripartire la volta dopo.</summary>
public sealed record LibraryChanges(
    ValueList<LibraryEntry> Entries,
    // Il prossimo `since`: l'ultimo `updatedAt` ricevuto, o quello di partenza se non è cambiato niente.
    ServerTime? Since);
