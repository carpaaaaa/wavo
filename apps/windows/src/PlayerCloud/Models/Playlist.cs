// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Playlist.swift (Field sta in ProfilePatch.cs).
using System.Text.Json;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>Chi può vedere una playlist: solo chi la fa (<c>private</c>), chi ha l'id (<c>link</c>), tutti dal profilo (<c>public</c>).</summary>
[JsonConverter(typeof(OpenValueConverter<PlaylistVisibility>))]
public readonly record struct PlaylistVisibility(string RawValue) : IOpenValue<PlaylistVisibility>
{
    public static PlaylistVisibility Create(string rawValue) => new(rawValue);
    public static readonly PlaylistVisibility Private = new("private");
    public static readonly PlaylistVisibility Link = new("link");
    public static readonly PlaylistVisibility Public = new("public");
    public override string ToString() => RawValue;
}

/// <summary>Cosa è chi guarda per questa playlist.</summary>
[JsonConverter(typeof(OpenValueConverter<PlaylistRole>))]
public readonly record struct PlaylistRole(string RawValue) : IOpenValue<PlaylistRole>
{
    public static PlaylistRole Create(string rawValue) => new(rawValue);
    public static readonly PlaylistRole Owner = new("owner");
    public static readonly PlaylistRole Collaborator = new("collaborator");
    public static readonly PlaylistRole Follower = new("follower");
    public static readonly PlaylistRole Viewer = new("viewer");
    public override string ToString() => RawValue;
}

public sealed record Playlist
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("name")] public required string Name { get; init; }
    [JsonPropertyName("description")] public string Description { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("visibility")] public PlaylistVisibility Visibility { get; init; } = PlaylistVisibility.Private;
    /// <summary>A più mani: i collaboratori possono aggiungere, togliere e spostare i brani.</summary>
    [JsonPropertyName("collaborative")] public bool Collaborative { get; init; }
    [JsonPropertyName("accent")] public string? Accent { get; init; }
    [JsonPropertyName("cover")] public MediaImage? Cover { get; init; }
    [JsonPropertyName("owner")] public required CompactUser Owner { get; init; }
    [JsonPropertyName("item_count")] public int ItemCount { get; init; }
    [JsonPropertyName("followers")] public int Followers { get; init; }
    [JsonPropertyName("role")] public PlaylistRole Role { get; init; } = PlaylistRole.Viewer;
    /// <summary>Vale solo per il proprietario; gli altri vedono sempre falso.</summary>
    [JsonPropertyName("pinned")] public bool Pinned { get; init; }
    [JsonPropertyName("created_at")] public required ServerTime CreatedAt { get; init; }
    [JsonPropertyName("updated_at")] public required ServerTime UpdatedAt { get; init; }
    /// <summary>C'è solo nelle risposte su una playlist sola, non negli elenchi.</summary>
    [JsonPropertyName("collaborators")] public ValueList<CompactUser>? Collaborators { get; init; }
    /// <summary>
    /// La figura del primo brano che ne ha una: c'è solo negli elenchi della scoperta (ricerca e più seguite), per le
    /// playlist senza copertina. Un indirizzo scritto male vale nessuna figura, non un errore dell'elenco.
    /// </summary>
    [JsonPropertyName("artwork"), JsonConverter(typeof(LenientUrlConverter))] public Uri? Artwork { get; init; }

    /// <summary>Vero se chi guarda può aggiungere, togliere e spostare i brani.</summary>
    [JsonIgnore] public bool CanEditItems => Role == PlaylistRole.Owner || (Role == PlaylistRole.Collaborator && Collaborative);
}

/// <summary>Un brano in una playlist, con chi l'ha aggiunto e quando. È anche la forma di un elemento della coda di una stanza.</summary>
public sealed record PlaylistItem(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("track"), JsonConverter(typeof(TolerantTrackConverter))] Track Track,
    // L'id di chi l'ha aggiunto, o nullo se quell'account non esiste più.
    [property: JsonPropertyName("added_by")] string? AddedBy,
    [property: JsonPropertyName("added_at")] ServerTime AddedAt,
    // Nelle stanze: messo dalla riproduzione automatica di chi ospita, non da una persona.
    [property: JsonPropertyName("autoplay")] bool Autoplay = false);

/// <summary><c>GET /v1/playlists/:id</c>: la playlist e una pagina dei suoi brani.</summary>
public sealed record PlaylistPage
{
    [JsonPropertyName("playlist")] public required Playlist Playlist { get; init; }
    [JsonPropertyName("items")] public ValueList<PlaylistItem> Items { get; init => field = value ?? []; } = [];
    [JsonPropertyName("next_cursor")] public string? NextCursor { get; init; }
}

sealed record PlaylistEnvelope
{
    [JsonPropertyName("playlist")] public required Playlist Playlist { get; init; }
}

sealed record PlaylistItemsEnvelope
{
    [JsonPropertyName("items")] public required ValueList<PlaylistItem> Items { get; init; }
}

/// <summary>Dove entrano i brani aggiunti a una playlist.</summary>
public abstract record PlaylistPosition
{
    /// <summary>In fondo.</summary>
    public sealed record End : PlaylistPosition;
    /// <summary>In cima.</summary>
    public sealed record Start : PlaylistPosition;
    /// <summary>Subito dopo un brano.</summary>
    public sealed record After(string ItemId) : PlaylistPosition;
}

/// <summary>Le modifiche a una playlist: solo i campi messi partono.</summary>
[JsonConverter(typeof(PlaylistPatchConverter))]
public sealed record PlaylistPatch
{
    public string? Name { get; init; }
    public string? Description { get; init; }
    public PlaylistVisibility? Visibility { get; init; }
    public bool? Collaborative { get; init; }
    public Field<string> Accent { get; init; }
    public bool? Pinned { get; init; }
}

sealed class PlaylistPatchConverter : JsonConverter<PlaylistPatch>
{
    public override PlaylistPatch Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        throw new NotSupportedException("A playlist patch is only written.");

    public override void Write(Utf8JsonWriter writer, PlaylistPatch value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        PatchWriter.Optional(writer, "name", value.Name, options);
        PatchWriter.Optional(writer, "description", value.Description, options);
        PatchWriter.Optional(writer, "visibility", value.Visibility, options);
        PatchWriter.Optional(writer, "collaborative", value.Collaborative, options);
        value.Accent.Write(writer, "accent", options);
        PatchWriter.Optional(writer, "pinned", value.Pinned, options);
        writer.WriteEndObject();
    }
}
