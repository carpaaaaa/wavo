// Traduzione di Packages/PlayerModels/Sources/PlayerModels/Track.swift. Stessi nomi, stesso JSON.
using System.Text.Json.Serialization;

namespace PlayerModels;

/// <summary>Un artista come lo si cita accanto a un brano: il nome basta, l'identificativo serve solo per aprire la sua pagina.</summary>
public sealed record ArtistRef(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("id")] string? Id = null);

/// <summary>L'album come lo si cita accanto a un brano.</summary>
public sealed record AlbumRef(
    [property: JsonPropertyName("title")] string Title,
    [property: JsonPropertyName("id")] string? Id = null);

/// <summary>
/// Un brano. È la registrazione, non il posto da cui arriva l'audio: la stessa <see cref="Key"/> vale qualunque sorgente
/// la suoni. È anche la fotografia che il server conserva nelle playlist, nei preferiti e in «cosa ascoltano gli amici»
/// (al massimo 2 KB in JSON).
/// </summary>
public sealed record Track
{
    /// <summary>
    /// <c>isrc:&lt;codice&gt;</c> quando si sa, se no l'identificativo di un catalogo (<c>dz:&lt;id&gt;</c>, <c>it:&lt;id&gt;</c>,
    /// <c>au:&lt;id&gt;</c>, <c>ia:&lt;id&gt;</c>, <c>file:&lt;impronta&gt;</c>) o <c>h:&lt;impronta&gt;</c>. Si costruisce con <see cref="TrackKey"/>.
    /// </summary>
    [JsonPropertyName("key")] public required string Key { get; init; }
    [JsonPropertyName("title")] public required string Title { get; init; }
    [JsonPropertyName("artists")] public IReadOnlyList<ArtistRef> Artists { get; init; } = [];
    [JsonPropertyName("album")] public AlbumRef? Album { get; init; }
    [JsonPropertyName("duration_ms")] public int? DurationMs { get; init; }
    [JsonPropertyName("isrc")] public string? Isrc { get; init; }
    [JsonPropertyName("artwork")] public Uri? Artwork { get; init; }
    [JsonPropertyName("explicit")] public bool? Explicit { get; init; }
    /// <summary>Gli identificativi dello stesso brano nei cataloghi e nelle sorgenti: <c>deezer</c>, <c>itunes</c>, <c>musicbrainz</c>, <c>audius</c>…</summary>
    [JsonPropertyName("refs")] public IReadOnlyDictionary<string, string> Refs { get; init; } = new Dictionary<string, string>();
    /// <summary>Un'anteprima di trenta secondi, quando il catalogo la dà.</summary>
    [JsonPropertyName("preview")] public Uri? Preview { get; init; }

    [JsonIgnore] public string Id => Key;
    /// <summary>Gli artisti in una riga: «A, B, C».</summary>
    [JsonIgnore] public string ArtistLine => string.Join(", ", Artists.Select(a => a.Name));
    [JsonIgnore] public string PrimaryArtist => Artists.Count > 0 ? Artists[0].Name : "";
    [JsonIgnore] public double? Duration => DurationMs is int ms ? ms / 1000.0 : null;

    // Come Hashable in Swift: due brani sono uguali se lo sono tutti i campi, liste e dizionari compresi.
    public bool Equals(Track? other) =>
        other is not null && Key == other.Key && Title == other.Title && Artists.SequenceEqual(other.Artists) &&
        Album == other.Album && DurationMs == other.DurationMs && Isrc == other.Isrc && Artwork == other.Artwork &&
        Explicit == other.Explicit && Preview == other.Preview && Collections.SameMap(Refs, other.Refs);

    public override int GetHashCode() => HashCode.Combine(Key, Title, DurationMs, Isrc);
}

/// <summary>Come nasce la <c>key</c> di un brano.</summary>
public static class TrackKey
{
    public static string Isrc(string code) => "isrc:" + new string(code.ToUpperInvariant().Where(char.IsLetterOrDigit).ToArray());
    public static string Provider(string prefix, string id) => $"{prefix}:{id}";

    /// <summary>Senza codice né catalogo: un'impronta di titolo, primo artista e durata arrotondata a due secondi.</summary>
    public static string Hashed(string title, string artist, int? durationMs)
    {
        var seconds = durationMs is int ms ? ms / 1000 / 2 * 2 : 0;
        return "h:" + Fnv1a($"{Normalize.Key(artist)}|{Normalize.Key(title)}|{seconds}");
    }

    /// <summary>La chiave migliore che si può dare: il codice ISRC, se c'è; se no quella del catalogo; se no l'impronta.</summary>
    public static string Best(string? isrc, (string Prefix, string Id)? provider, string title, string artist, int? durationMs)
    {
        if (isrc is { Length: >= 12 }) return Isrc(isrc);
        if (provider is { } p) return Provider(p.Prefix, p.Id);
        return Hashed(title, artist, durationMs);
    }

    /// <summary>FNV-1a a 64 bit, in esadecimale minuscolo senza zeri davanti: uguale a quello di Swift.</summary>
    internal static string Fnv1a(string text)
    {
        ulong hash = 0xcbf29ce484222325;
        foreach (var b in System.Text.Encoding.UTF8.GetBytes(text))
        {
            hash ^= b;
            unchecked { hash *= 0x100000001b3; }
        }
        return hash.ToString("x");
    }
}

/// <summary>Un album del catalogo, con i suoi brani quando sono stati chiesti.</summary>
public sealed record Album
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("title")] public required string Title { get; init; }
    [JsonPropertyName("artists")] public IReadOnlyList<ArtistRef> Artists { get; init; } = [];
    [JsonPropertyName("artwork")] public Uri? Artwork { get; init; }
    [JsonPropertyName("year")] public int? Year { get; init; }
    [JsonPropertyName("trackCount")] public int? TrackCount { get; init; }
    /// <summary><c>album</c>, <c>single</c>, <c>ep</c>, <c>compilation</c>.</summary>
    [JsonPropertyName("kind")] public string? Kind { get; init; }
    [JsonPropertyName("tracks")] public IReadOnlyList<Track>? Tracks { get; init; }
    [JsonPropertyName("refs")] public IReadOnlyDictionary<string, string> Refs { get; init; } = new Dictionary<string, string>();

    [JsonIgnore] public string ArtistLine => string.Join(", ", Artists.Select(a => a.Name));

    // Come Hashable in Swift: uguali se lo sono tutti i campi, liste e dizionari compresi.
    public bool Equals(Album? other) =>
        other is not null && Id == other.Id && Title == other.Title && Artists.SequenceEqual(other.Artists) &&
        Artwork == other.Artwork && Year == other.Year && TrackCount == other.TrackCount && Kind == other.Kind &&
        (Tracks is null ? other.Tracks is null : other.Tracks is not null && Tracks.SequenceEqual(other.Tracks)) &&
        Collections.SameMap(Refs, other.Refs);

    public override int GetHashCode() => HashCode.Combine(Id, Title, Year, TrackCount);
}

/// <summary>Un artista del catalogo.</summary>
public sealed record Artist
{
    [JsonPropertyName("id")] public required string Id { get; init; }
    [JsonPropertyName("name")] public required string Name { get; init; }
    [JsonPropertyName("image")] public Uri? Image { get; init; }
    [JsonPropertyName("fans")] public int? Fans { get; init; }
    [JsonPropertyName("refs")] public IReadOnlyDictionary<string, string> Refs { get; init; } = new Dictionary<string, string>();

    public bool Equals(Artist? other) =>
        other is not null && Id == other.Id && Name == other.Name && Image == other.Image && Fans == other.Fans &&
        Collections.SameMap(Refs, other.Refs);

    public override int GetHashCode() => HashCode.Combine(Id, Name, Fans);
}

/// <summary>Piccoli aiuti per confrontare raccolte per valore, come fa Swift.</summary>
public static class Collections
{
    public static bool SameMap<TK, TV>(IReadOnlyDictionary<TK, TV>? a, IReadOnlyDictionary<TK, TV>? b) where TK : notnull
    {
        if (ReferenceEquals(a, b)) return true;
        if (a is null || b is null || a.Count != b.Count) return false;
        foreach (var (k, v) in a)
            if (!b.TryGetValue(k, out var w) || !EqualityComparer<TV>.Default.Equals(v, w)) return false;
        return true;
    }
}
