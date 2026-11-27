// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Models/Common.swift.
using System.Diagnostics.CodeAnalysis;
using System.Text.Json.Serialization;
using PlayerModels;

namespace PlayerCloud;

/// <summary>
/// Un'immagine salvata sul server. <see cref="Url"/> è un percorso su questo server (<c>/v1/media/&lt;chiave&gt;</c>):
/// l'indirizzo intero lo dà <see cref="ApiClient.MediaUrl"/>.
/// </summary>
public sealed record MediaImage(
    [property: JsonPropertyName("url")] string Url,
    [property: JsonPropertyName("type")] string Type,
    // Vero per un GIF con più di un'immagine e per un WebP animato.
    [property: JsonPropertyName("animated")] bool Animated = false)
{
    /// <summary>La chiave dell'immagine, l'ultimo pezzo del percorso.</summary>
    [JsonIgnore] public string Key => Url.Split('/', StringSplitOptions.RemoveEmptyEntries) is { Length: > 0 } parts ? parts[^1] : Url;
}

/// <summary>Un utente dentro agli elenchi: amici, proprietario di una playlist, classifica, notifiche.</summary>
public record CompactUser
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("handle")] public required string Handle { get; init; }
    [JsonPropertyName("display_name")] public required string DisplayName { get; init; }
    [JsonPropertyName("avatar")] public MediaImage? Avatar { get; init; }
    [JsonPropertyName("accent")] public string? Accent { get; init; }

    public CompactUser() { }

    [SetsRequiredMembers]
    public CompactUser(string id, string handle, string displayName, MediaImage? avatar = null, string? accent = null)
    {
        Id = id; Handle = handle; DisplayName = displayName; Avatar = avatar; Accent = accent;
    }

    /// <summary>Solo l'utente compatto, anche quando questo è un amico (con <c>since</c>).</summary>
    [JsonIgnore] public CompactUser User => new(Id, Handle, DisplayName, Avatar, Accent);
}

/// <summary>Una pagina di un elenco che può crescere. <see cref="NextCursor"/> è nullo sull'ultima.</summary>
public sealed record Page<T>
{
    [JsonPropertyName("items")] public ValueList<T> Items { get; init => field = value ?? []; } = [];
    [JsonPropertyName("next_cursor")] public string? NextCursor { get; init; }

    public Page() { }

    public Page(IEnumerable<T> items, string? nextCursor = null)
    {
        Items = items.ToValueList(); NextCursor = nextCursor;
    }
}

/// <summary>Un elenco senza pagine: <c>{ items }</c>.</summary>
sealed record ItemList<T>
{
    [JsonPropertyName("items")] public ValueList<T> Items { get; init => field = value ?? []; } = [];
}

/// <summary>Il peso delle istantanee: il server ne accetta al massimo 2 kB l'una.</summary>
public static class Snapshot
{
    public const int MaxBytes = 2048;

    /// <summary>Quanti byte pesa un'istantanea com'è scritta nelle richieste.</summary>
    public static int ByteCount<T>(T value)
    {
        try { return Coding.Encode(value).Length; }
        catch { return int.MaxValue; }
    }

    /// <summary>
    /// Il brano com'è, se sta nel limite; se no senza le parti di cui il server e gli altri client possono fare a
    /// meno, tolte una alla volta: l'anteprima (scade), gli identificativi nei cataloghi, la copertina.
    /// </summary>
    public static Track Fitting(Track track)
    {
        var copy = track;
        if (ByteCount(copy) <= MaxBytes) return copy;
        copy = copy with { Preview = null };
        if (ByteCount(copy) <= MaxBytes) return copy;
        copy = copy with { Refs = new Dictionary<string, string>() };
        if (ByteCount(copy) <= MaxBytes) return copy;
        return copy with { Artwork = null };
    }
}

/// <summary>L'istantanea di un album nella libreria: al server basta la chiave, il resto serve a chi la rilegge.</summary>
public sealed record AlbumSnapshot
{
    [JsonPropertyName("key")] public required string Key { get; init; }
    [JsonPropertyName("title")] public string Title { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("artists"), JsonConverter(typeof(LenientConverter<ValueList<ArtistRef>>))]
    public ValueList<ArtistRef> Artists { get; init => field = value ?? []; } = [];
    [JsonPropertyName("artwork"), JsonConverter(typeof(LenientUrlConverter))] public Uri? Artwork { get; init; }
    [JsonPropertyName("year"), JsonConverter(typeof(LenientConverter<int?>))] public int? Year { get; init; }
    [JsonPropertyName("refs"), JsonConverter(typeof(LenientConverter<ValueMap<string>>))]
    public ValueMap<string> Refs { get; init => field = value ?? ValueMap<string>.Empty; } = ValueMap<string>.Empty;

    public AlbumSnapshot() { }

    [SetsRequiredMembers]
    public AlbumSnapshot(string key, string title, IEnumerable<ArtistRef>? artists = null, Uri? artwork = null, int? year = null,
                         IReadOnlyDictionary<string, string>? refs = null)
    {
        Key = key; Title = title; Artists = artists?.ToValueList() ?? []; Artwork = artwork; Year = year;
        Refs = refs is null ? ValueMap<string>.Empty : new ValueMap<string>(refs);
    }

    /// <summary>Da un album del catalogo. <paramref name="key"/> identifica l'album come le chiavi dei brani identificano i brani.</summary>
    [SetsRequiredMembers]
    public AlbumSnapshot(Album album, string key) : this(key, album.Title, album.Artists, album.Artwork, album.Year, album.Refs) { }
}

/// <summary>L'istantanea di un artista nella libreria.</summary>
public sealed record ArtistSnapshot
{
    [JsonPropertyName("key")] public required string Key { get; init; }
    [JsonPropertyName("name")] public string Name { get; init => field = value ?? ""; } = "";
    [JsonPropertyName("image"), JsonConverter(typeof(LenientUrlConverter))] public Uri? Image { get; init; }
    [JsonPropertyName("refs"), JsonConverter(typeof(LenientConverter<ValueMap<string>>))]
    public ValueMap<string> Refs { get; init => field = value ?? ValueMap<string>.Empty; } = ValueMap<string>.Empty;

    public ArtistSnapshot() { }

    [SetsRequiredMembers]
    public ArtistSnapshot(string key, string name, Uri? image = null, IReadOnlyDictionary<string, string>? refs = null)
    {
        Key = key; Name = name; Image = image; Refs = refs is null ? ValueMap<string>.Empty : new ValueMap<string>(refs);
    }

    [SetsRequiredMembers]
    public ArtistSnapshot(Artist artist, string key) : this(key, artist.Name, artist.Image, artist.Refs) { }
}
